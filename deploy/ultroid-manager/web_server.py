#!/usr/bin/env python3
"""HTTPS-fronted Telegram Mini App backend; Nginx terminates TLS on the public domain."""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
import os
import re
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qsl, urlsplit

from manager_bot import MAX_DAYS, MAX_USER_ID, Settings, Store

LOG = logging.getLogger("ultroid_manager.web")
WEB_DIR = Path(__file__).resolve().parent / "web"
MAX_BODY_BYTES = 8192
MAX_INIT_DATA_AGE = 24 * 60 * 60
HASH_RE = re.compile(r"^[0-9a-f]{64}$")


class WebAuthError(ValueError):
    """Invalid or stale Telegram Mini App initData."""


def validate_init_data(raw: str, bot_token: str, now: int | None = None) -> dict[str, Any]:
    """Verify Telegram Web App initData using the bot token and return its user object."""
    if not raw or len(raw) > MAX_BODY_BYTES:
        raise WebAuthError("missing or oversized initData")
    try:
        pairs = parse_qsl(raw, keep_blank_values=True, strict_parsing=True, max_num_fields=64)
    except ValueError as exc:
        raise WebAuthError("malformed initData") from exc
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise WebAuthError("duplicate initData fields")

    supplied_hash = fields.pop("hash", "")
    if not HASH_RE.fullmatch(supplied_hash):
        raise WebAuthError("missing initData hash")
    data_check_string = "\n".join(f"{key}={value}" for key, value in sorted(fields.items()))
    secret_key = hmac.new(b"WebAppData", bot_token.encode("utf-8"), hashlib.sha256).digest()
    expected_hash = hmac.new(
        secret_key, data_check_string.encode("utf-8"), hashlib.sha256
    ).hexdigest()
    if not hmac.compare_digest(expected_hash, supplied_hash):
        raise WebAuthError("invalid initData signature")

    try:
        auth_date = int(fields["auth_date"])
        user = json.loads(fields["user"])
    except (KeyError, TypeError, ValueError, json.JSONDecodeError) as exc:
        raise WebAuthError("invalid initData user or auth_date") from exc
    current_time = int(time.time()) if now is None else now
    if auth_date > current_time + 60 or current_time - auth_date > MAX_INIT_DATA_AGE:
        raise WebAuthError("initData has expired")
    if (
        not isinstance(user, dict)
        or type(user.get("id")) is not int
        or not 0 < user["id"] <= MAX_USER_ID
    ):
        raise WebAuthError("invalid Telegram user")
    if user.get("is_bot"):
        raise WebAuthError("bot accounts are not accepted")
    return user


def public_subscription(store: Store, user_id: int) -> dict[str, Any] | None:
    subscription = store.get_subscription(user_id)
    if not subscription:
        return None
    return {
        "status": subscription["status"],
        "plan": subscription["plan"],
        "expires_at": subscription["expires_at"],
    }


class AppHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address: tuple[str, int], settings: Settings):
        super().__init__(address, AppHandler)
        self.settings = settings


class AppHandler(BaseHTTPRequestHandler):
    server: AppHTTPServer
    protocol_version = "HTTP/1.1"

    def log_message(self, format_string: str, *args: Any) -> None:
        # Never log query parameters: some Telegram clients may bootstrap WebApp data in the URL fragment/query.
        path = urlsplit(self.path).path
        LOG.info("%s %s %s", self.client_address[0], self.command, path)

    def _send_bytes(self, status: int, body: bytes, content_type: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        if content_type.startswith("text/html"):
            self.send_header(
                "Content-Security-Policy",
                "default-src 'self'; script-src 'self' https://telegram.org; "
                "style-src 'self' 'unsafe-inline'; img-src 'self' data:; "
                "connect-src 'self'; object-src 'none'; form-action 'self'; base-uri 'none'; "
                "frame-ancestors 'self' https://web.telegram.org https://*.telegram.org",
            )
        self.end_headers()
        self.wfile.write(body)

    def _send_json(self, status: int, payload: dict[str, Any]) -> None:
        body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self._send_bytes(status, body, "application/json; charset=utf-8")

    def _serve_static(self, path: str) -> None:
        static_files = {
            "/": ("index.html", "text/html; charset=utf-8"),
            "/app.js": ("app.js", "text/javascript; charset=utf-8"),
            "/style.css": ("style.css", "text/css; charset=utf-8"),
        }
        item = static_files.get(path)
        if not item:
            self._send_json(404, {"error": "not_found"})
            return
        filename, content_type = item
        try:
            body = (WEB_DIR / filename).read_bytes()
        except OSError:
            self._send_json(500, {"error": "app_files_missing"})
            return
        self._send_bytes(200, body, content_type)

    def _validate_origin(self) -> None:
        expected = urlsplit(self.server.settings.mini_app_url)
        try:
            request_host = urlsplit(f"//{self.headers.get('Host', '')}")
            host_port = request_host.port
        except ValueError as exc:
            raise WebAuthError("invalid Host header") from exc
        if (
            request_host.hostname is None
            or request_host.hostname.lower() != (expected.hostname or "").lower()
            or request_host.username
            or request_host.password
            or request_host.path
            or request_host.query
            or request_host.fragment
            or host_port not in {None, 443}
        ):
            raise WebAuthError("unexpected Host header")
        origin = self.headers.get("Origin")
        if origin:
            try:
                parsed_origin = urlsplit(origin)
                origin_port = parsed_origin.port
            except ValueError as exc:
                raise WebAuthError("invalid Origin header") from exc
            if (
                parsed_origin.scheme != "https"
                or parsed_origin.hostname is None
                or parsed_origin.hostname.lower() != (expected.hostname or "").lower()
                or parsed_origin.username
                or parsed_origin.password
                or origin_port not in {None, 443}
                or parsed_origin.path
                or parsed_origin.query
                or parsed_origin.fragment
            ):
                raise WebAuthError("unexpected Origin header")

    def _telegram_user(self) -> dict[str, Any]:
        self._validate_origin()
        raw = self.headers.get("X-Telegram-Init-Data", "")
        return validate_init_data(raw, self.server.settings.bot_token)

    def _read_json(self) -> dict[str, Any]:
        raw_length = self.headers.get("Content-Length", "0")
        if not raw_length.isdigit():
            raise ValueError("invalid content length")
        length = int(raw_length)
        if length > MAX_BODY_BYTES:
            raise ValueError("request too large")
        body = self.rfile.read(length) if length else b"{}"
        payload = json.loads(body.decode("utf-8"))
        if not isinstance(payload, dict):
            raise ValueError("JSON object required")
        return payload

    def _with_store(self, callback):
        store = Store(self.server.settings.db_path)
        try:
            return callback(store)
        finally:
            store.close()

    def _api_get(self, path: str, query: str) -> None:
        try:
            user = self._telegram_user()
        except WebAuthError:
            self._send_json(401, {"error": "telegram_auth_required"})
            return
        user_id = user["id"]
        is_admin = user_id in self.server.settings.admin_ids

        def read(store: Store) -> tuple[int, dict[str, Any]]:
            store.ensure_user(user_id, user.get("username", ""), user.get("first_name", ""))
            if path == "/api/me":
                return 200, {
                    "user": {
                        "id": user_id,
                        "username": user.get("username", ""),
                        "first_name": user.get("first_name", ""),
                    },
                    "is_admin": is_admin,
                    "beta_enabled": store.beta_enabled(self.server.settings.beta_enabled),
                    "subscription": public_subscription(store, user_id),
                }
            if not is_admin:
                return 403, {"error": "admin_only"}
            if path == "/api/admin/summary":
                return 200, {
                    "stats": store.stats(),
                    "beta_enabled": store.beta_enabled(self.server.settings.beta_enabled),
                }
            if path == "/api/admin/users":
                if len(query) > 128:
                    return 400, {"error": "invalid_page"}
                try:
                    pairs = parse_qsl(query, keep_blank_values=True, strict_parsing=True, max_num_fields=4)
                except ValueError:
                    return 400, {"error": "invalid_page"}
                params = dict(pairs)
                if len(params) != len(pairs) or set(params) - {"page"}:
                    return 400, {"error": "invalid_page"}
                page_text = params.get("page", "1")
                if (
                    not page_text.isascii()
                    or not page_text.isdigit()
                    or len(page_text) > 5
                    or not 1 <= int(page_text) <= 10_000
                ):
                    return 400, {"error": "invalid_page"}
                page = int(page_text)
                rows = store.list_users(limit=15, offset=(page - 1) * 15)
                return 200, {
                    "page": page,
                    "users": [
                        {
                            "user_id": row["user_id"],
                            "username": row["username"],
                            "first_name": row["first_name"],
                            "status": row["status"] or "none",
                            "expires_at": row["expires_at"],
                        }
                        for row in rows
                    ],
                }
            return 404, {"error": "not_found"}

        try:
            status, payload = self._with_store(read)
            self._send_json(status, payload)
        except Exception:
            LOG.exception("Mini App GET failed")
            self._send_json(500, {"error": "server_error"})

    def _api_post(self, path: str) -> None:
        try:
            user = self._telegram_user()
            payload = self._read_json()
        except WebAuthError:
            self._send_json(401, {"error": "telegram_auth_required"})
            return
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            self._send_json(400, {"error": "invalid_request"})
            return

        user_id = user["id"]
        is_admin = user_id in self.server.settings.admin_ids

        def update(store: Store) -> tuple[int, dict[str, Any]]:
            store.ensure_user(user_id, user.get("username", ""), user.get("first_name", ""))
            if path == "/api/trial":
                sub, result = store.enroll_beta(
                    user_id,
                    user.get("username", ""),
                    user.get("first_name", ""),
                    store.beta_enabled(self.server.settings.beta_enabled),
                    self.server.settings.beta_days,
                )
                messages = {
                    "granted": "دسترسی آزمایشی رایگان فعال شد.",
                    "already_active": "دسترسی شما از قبل فعال است.",
                    "already_used": "تست رایگان قبلاً استفاده شده یا دسترسی لغو شده است.",
                    "disabled": "ثبت‌نام تست رایگان فعلاً بسته است.",
                }
                return (200 if result in {"granted", "already_active"} else 409), {
                    "ok": result in {"granted", "already_active"},
                    "message": messages[result],
                    "subscription": public_subscription(store, user_id),
                }

            if not is_admin:
                return 403, {"error": "admin_only"}
            if path == "/api/admin/beta":
                enabled = payload.get("enabled")
                if type(enabled) is not bool:
                    return 400, {"error": "enabled_must_be_boolean"}
                store.set_beta_enabled(enabled)
                return 200, {"ok": True, "beta_enabled": enabled}
            if path == "/api/admin/grant":
                target = payload.get("user_id")
                days = payload.get("days")
                if (
                    type(target) is not int
                    or not 0 < target <= MAX_USER_ID
                    or type(days) is not int
                    or not 0 <= days <= MAX_DAYS
                ):
                    return 400, {"error": "invalid_user_or_days"}
                store.grant(target, days, user_id)
                return 200, {"ok": True, "subscription": public_subscription(store, target)}
            if path == "/api/admin/revoke":
                target = payload.get("user_id")
                if type(target) is not int or not 0 < target <= MAX_USER_ID:
                    return 400, {"error": "invalid_user_id"}
                if not store.revoke(target):
                    return 404, {"error": "subscription_not_found"}
                return 200, {"ok": True}
            return 404, {"error": "not_found"}

        try:
            status, response = self._with_store(update)
            self._send_json(status, response)
        except Exception:
            LOG.exception("Mini App POST failed")
            self._send_json(500, {"error": "server_error"})

    def do_GET(self) -> None:
        parsed = urlsplit(self.path)
        if parsed.path == "/healthz":
            self._send_json(200, {"ok": True})
        elif parsed.path.startswith("/api/"):
            self._api_get(parsed.path, parsed.query)
        else:
            self._serve_static(parsed.path)

    def do_POST(self) -> None:
        parsed = urlsplit(self.path)
        if not parsed.path.startswith("/api/"):
            self._send_json(404, {"error": "not_found"})
            return
        self._api_post(parsed.path)


def main() -> int:
    logging.basicConfig(
        level=os.environ.get("LOG_LEVEL", "INFO").upper(),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    try:
        settings = Settings.from_env()
        if not settings.mini_app_url:
            raise ValueError("MINI_APP_URL is required for the Mini App backend")
        bind = os.environ.get("WEB_BIND", "127.0.0.1")
        port = int(os.environ.get("WEB_PORT", "8765"))
        if bind != "127.0.0.1" or not 1024 <= port <= 65535:
            raise ValueError("WEB_BIND must remain localhost and WEB_PORT must be 1024-65535")
        server = AppHTTPServer((bind, port), settings)
        LOG.info("Mini App backend listening on %s:%s", bind, port)
        server.serve_forever(poll_interval=0.5)
    except KeyboardInterrupt:
        LOG.info("Mini App backend stopped")
        return 0
    except Exception as exc:
        LOG.error("Mini App backend could not start: %s", exc)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
