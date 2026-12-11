from __future__ import annotations

import hashlib
import hmac
import json
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import parse_qsl, urlencode
from urllib.request import Request, urlopen

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from manager_bot import Settings
from web_server import AppHTTPServer, AppHandler, WebAuthError, validate_init_data


BOT_TOKEN = "123456:" + "A" * 30
APP_URL = "https://panel.example.test"


def signed_init_data(user: dict[str, object], auth_date: int | None = None) -> str:
    fields = {
        "auth_date": str(int(time.time()) if auth_date is None else auth_date),
        "user": json.dumps(user, ensure_ascii=False, separators=(",", ":")),
    }
    check_string = "\n".join(f"{key}={value}" for key, value in sorted(fields.items()))
    secret_key = hmac.new(b"WebAppData", BOT_TOKEN.encode(), hashlib.sha256).digest()
    fields["hash"] = hmac.new(secret_key, check_string.encode(), hashlib.sha256).hexdigest()
    return urlencode(fields)


class InitDataTests(unittest.TestCase):
    def test_valid_init_data_returns_telegram_user(self):
        raw = signed_init_data({"id": 9001, "first_name": "Ava", "is_bot": False}, now := int(time.time()))
        user = validate_init_data(raw, BOT_TOKEN, now=now)
        self.assertEqual(user["id"], 9001)
        self.assertEqual(user["first_name"], "Ava")

    def test_modified_payload_is_rejected(self):
        raw = signed_init_data({"id": 9002, "first_name": "Member"})
        fields = dict(parse_qsl(raw))
        fields["user"] = json.dumps({"id": 9003, "first_name": "Attacker"}, separators=(",", ":"))
        with self.assertRaises(WebAuthError):
            validate_init_data(urlencode(fields), BOT_TOKEN)

    def test_missing_or_duplicate_fields_are_rejected(self):
        with self.assertRaises(WebAuthError):
            validate_init_data("", BOT_TOKEN)
        raw = signed_init_data({"id": 9004})
        with self.assertRaises(WebAuthError):
            validate_init_data(raw + "&auth_date=1", BOT_TOKEN)

    def test_expired_future_and_bot_users_are_rejected(self):
        now = int(time.time())
        with self.assertRaises(WebAuthError):
            validate_init_data(signed_init_data({"id": 9005}, now - 24 * 60 * 60 - 1), BOT_TOKEN, now)
        with self.assertRaises(WebAuthError):
            validate_init_data(signed_init_data({"id": 9005}, now + 61), BOT_TOKEN, now)
        with self.assertRaises(WebAuthError):
            validate_init_data(signed_init_data({"id": 9005, "is_bot": True}), BOT_TOKEN, now)

    def test_non_integer_or_non_positive_user_id_is_rejected(self):
        for value in (True, 0, -1, "9006"):
            with self.subTest(value=value), self.assertRaises(WebAuthError):
                validate_init_data(signed_init_data({"id": value}), BOT_TOKEN)

    def test_access_log_omits_query_parameters(self):
        handler = object.__new__(AppHandler)
        handler.client_address = ("127.0.0.1", 12345)
        handler.command = "GET"
        handler.path = "/?initData=private-value"
        with self.assertLogs("ultroid_manager.web", level="INFO") as logs:
            handler.log_message('"%s" %s', handler.path, 200)
        self.assertNotIn("private-value", " ".join(logs.output))


class MiniAppHTTPTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        settings = Settings(
            bot_token=BOT_TOKEN,
            admin_ids=frozenset({42}),
            db_path=Path(self.tmp.name) / "manager.sqlite3",
            mini_app_url=APP_URL,
        )
        self.server = AppHTTPServer(("127.0.0.1", 0), settings)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=3)
        self.tmp.cleanup()

    def request(
        self,
        method: str,
        path: str,
        user_id: int | None = None,
        *,
        body: dict[str, object] | None = None,
        host: str = "panel.example.test",
        origin: str = "https://panel.example.test",
    ) -> tuple[int, dict[str, object] | bytes, dict[str, str]]:
        headers = {"Host": host}
        if origin:
            headers["Origin"] = origin
        if user_id is not None:
            headers["X-Telegram-Init-Data"] = signed_init_data(
                {"id": user_id, "first_name": f"User {user_id}", "is_bot": False}
            )
        payload = None
        if body is not None:
            payload = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        request = Request(
            f"http://127.0.0.1:{self.server.server_port}{path}",
            data=payload,
            headers=headers,
            method=method,
        )
        try:
            response = urlopen(request, timeout=3)
        except HTTPError as error:
            response = error
        with response:
            content = response.read()
            content_type = response.headers.get("Content-Type", "")
            data: dict[str, object] | bytes
            data = json.loads(content.decode("utf-8")) if "application/json" in content_type else content
            return response.status, data, dict(response.headers.items())

    def test_mini_app_serves_static_entry_with_security_headers(self):
        status, body, headers = self.request("GET", "/")
        self.assertEqual(status, 200)
        self.assertIsInstance(body, bytes)
        self.assertIn("پنل کاربری".encode(), body)
        self.assertIn("frame-ancestors", headers["Content-Security-Policy"])
        self.assertEqual(headers["Cache-Control"], "no-store")

    def test_me_endpoint_requires_verified_telegram_init_data(self):
        status, payload, _ = self.request("GET", "/api/me")
        self.assertEqual(status, 401)
        self.assertEqual(payload["error"], "telegram_auth_required")

        status, payload, _ = self.request("GET", "/api/me", user_id=1234)
        self.assertEqual(status, 200)
        self.assertEqual(payload["user"]["id"], 1234)
        self.assertFalse(payload["is_admin"])

    def test_subscriber_can_start_free_trial_but_cannot_access_admin_api(self):
        status, payload, _ = self.request("POST", "/api/trial", user_id=1235, body={})
        self.assertEqual(status, 200)
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["subscription"]["status"], "beta")

        status, payload, _ = self.request("GET", "/api/admin/summary", user_id=1235)
        self.assertEqual(status, 403)
        self.assertEqual(payload["error"], "admin_only")

        status, payload, _ = self.request(
            "POST", "/api/admin/grant", user_id=1235, body={"user_id": 9999, "days": 30}
        )
        self.assertEqual(status, 403)
        self.assertEqual(payload["error"], "admin_only")

    def test_admin_can_view_stats_users_and_manage_entitlements(self):
        status, payload, _ = self.request("GET", "/api/admin/summary", user_id=42)
        self.assertEqual(status, 200)
        self.assertTrue(payload["beta_enabled"])

        status, payload, _ = self.request(
            "POST", "/api/admin/grant", user_id=42, body={"user_id": 7777, "days": 14}
        )
        self.assertEqual(status, 200)
        self.assertEqual(payload["subscription"]["status"], "active")

        status, payload, _ = self.request("GET", "/api/admin/users?page=1", user_id=42)
        self.assertEqual(status, 200)
        self.assertIn(7777, [row["user_id"] for row in payload["users"]])

        status, payload, _ = self.request("POST", "/api/admin/revoke", user_id=42, body={"user_id": 7777})
        self.assertEqual(status, 200)

    def test_host_and_origin_checks_reject_cross_site_requests(self):
        status, payload, _ = self.request("GET", "/api/me", user_id=4321, host="attacker.example.test")
        self.assertEqual(status, 401)
        self.assertEqual(payload["error"], "telegram_auth_required")

        status, payload, _ = self.request(
            "POST", "/api/trial", user_id=4322, origin="https://attacker.example.test", body={}
        )
        self.assertEqual(status, 401)
        self.assertEqual(payload["error"], "telegram_auth_required")

    def test_health_endpoint_is_minimal(self):
        status, payload, _ = self.request("GET", "/healthz")
        self.assertEqual(status, 200)
        self.assertEqual(payload, {"ok": True})


if __name__ == "__main__":
    unittest.main()
