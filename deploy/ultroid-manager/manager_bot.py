#!/usr/bin/env python3
"""Small, dependency-free Telegram Bot API manager for the Ultroid free beta.

This service manages beta access only. It does not collect BotFather tokens,
MTProto StringSessions, phone numbers, login codes, or passwords from customers,
and it does not provision customer UserBots yet.
"""

from __future__ import annotations

import json
import logging
import os
import re
import sqlite3
import sys
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

LOG = logging.getLogger("ultroid_manager")
BOT_TOKEN_RE = re.compile(r"^[0-9]{5,}:[A-Za-z0-9_-]{20,}$")
ACTIVE_STATUSES = ("beta", "active")
MAX_DAYS = 36_500


class ConfigurationError(ValueError):
    """Raised when required manager settings are missing or malformed."""


class TelegramAPIError(RuntimeError):
    """A sanitized Telegram Bot API error; never contains the bot token or URL."""


def utc_now() -> datetime:
    return datetime.now(timezone.utc).replace(microsecond=0)


def timestamp(value: datetime | None = None) -> str:
    return (value or utc_now()).isoformat(timespec="seconds")


def clean_text(value: Any, limit: int = 80) -> str:
    """Strip control characters before storing or displaying Telegram profile text."""
    text = str(value or "")
    text = "".join(char for char in text if char >= " " and char != "\x7f")
    return text.strip()[:limit]


def parse_admin_ids(raw: str) -> frozenset[int]:
    values = [part.strip() for part in re.split(r"[,\s]+", raw.strip()) if part.strip()]
    if not values:
        raise ConfigurationError("MANAGER_ADMIN_IDS must contain at least one numeric Telegram user ID")
    ids: set[int] = set()
    for value in values:
        if not value.isdigit() or int(value) <= 0:
            raise ConfigurationError("MANAGER_ADMIN_IDS must be comma-separated positive numeric IDs")
        ids.add(int(value))
    return frozenset(ids)


def parse_bool(name: str, raw: str | None, default: bool) -> bool:
    if raw is None or raw == "":
        return default
    value = raw.strip().lower()
    if value in {"1", "true", "yes", "on"}:
        return True
    if value in {"0", "false", "no", "off"}:
        return False
    raise ConfigurationError(f"{name} must be true or false")


@dataclass(frozen=True)
class Settings:
    bot_token: str
    admin_ids: frozenset[int]
    db_path: Path
    beta_enabled: bool = True
    beta_days: int = 0
    poll_timeout: int = 25

    @classmethod
    def from_env(cls) -> "Settings":
        token = os.environ.get("MANAGER_BOT_TOKEN", "").strip()
        if not BOT_TOKEN_RE.fullmatch(token):
            raise ConfigurationError("MANAGER_BOT_TOKEN is missing or has an invalid BotFather token format")

        admin_ids = parse_admin_ids(os.environ.get("MANAGER_ADMIN_IDS", ""))
        try:
            beta_days = int(os.environ.get("BETA_DAYS", "0"))
            poll_timeout = int(os.environ.get("POLL_TIMEOUT", "25"))
        except ValueError as exc:
            raise ConfigurationError("BETA_DAYS and POLL_TIMEOUT must be integers") from exc
        if not 0 <= beta_days <= MAX_DAYS:
            raise ConfigurationError(f"BETA_DAYS must be between 0 and {MAX_DAYS}; 0 means no expiry")
        if not 1 <= poll_timeout <= 50:
            raise ConfigurationError("POLL_TIMEOUT must be between 1 and 50 seconds")

        return cls(
            bot_token=token,
            admin_ids=admin_ids,
            db_path=Path(os.environ.get("MANAGER_DB_PATH", "/var/lib/ultroid-manager/manager.sqlite3")),
            beta_enabled=parse_bool("BETA_ENABLED", os.environ.get("BETA_ENABLED"), True),
            beta_days=beta_days,
            poll_timeout=poll_timeout,
        )


class Store:
    """SQLite access for public profile metadata and beta entitlement only."""

    def __init__(self, db_path: str | Path):
        self.db_path = str(db_path)
        if self.db_path != ":memory:":
            path = Path(self.db_path)
            path.parent.mkdir(mode=0o750, parents=True, exist_ok=True)
        self.connection = sqlite3.connect(self.db_path, timeout=15)
        self.connection.row_factory = sqlite3.Row
        self.connection.execute("PRAGMA foreign_keys = ON")
        if self.db_path != ":memory:":
            self.connection.execute("PRAGMA journal_mode = WAL")
        self._create_schema()
        if self.db_path != ":memory:" and Path(self.db_path).exists():
            os.chmod(self.db_path, 0o600)

    def _create_schema(self) -> None:
        self.connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS users (
                user_id INTEGER PRIMARY KEY,
                username TEXT NOT NULL DEFAULT '',
                first_name TEXT NOT NULL DEFAULT '',
                created_at TEXT NOT NULL,
                last_seen TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS subscriptions (
                user_id INTEGER PRIMARY KEY REFERENCES users(user_id) ON DELETE CASCADE,
                status TEXT NOT NULL CHECK (status IN ('beta', 'active', 'expired', 'revoked')),
                plan TEXT NOT NULL,
                started_at TEXT NOT NULL,
                expires_at TEXT,
                granted_by INTEGER,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS app_meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            """
        )
        self.connection.commit()

    def close(self) -> None:
        self.connection.close()

    def ensure_user(self, user_id: int, username: str = "", first_name: str = "") -> None:
        if user_id <= 0:
            raise ValueError("Telegram user ID must be positive")
        now = timestamp()
        self.connection.execute(
            """
            INSERT INTO users (user_id, username, first_name, created_at, last_seen)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(user_id) DO UPDATE SET
                username = excluded.username,
                first_name = excluded.first_name,
                last_seen = excluded.last_seen
            """,
            (user_id, clean_text(username, 64), clean_text(first_name, 80), now, now),
        )
        self.connection.commit()

    def _expire_due(self) -> None:
        now = timestamp()
        self.connection.execute(
            """
            UPDATE subscriptions SET status = 'expired', updated_at = ?
            WHERE status IN ('beta', 'active') AND expires_at IS NOT NULL AND expires_at <= ?
            """,
            (now, now),
        )
        self.connection.commit()

    def get_subscription(self, user_id: int) -> dict[str, Any] | None:
        self._expire_due()
        row = self.connection.execute(
            "SELECT * FROM subscriptions WHERE user_id = ?", (user_id,)
        ).fetchone()
        return dict(row) if row else None

    def is_active(self, user_id: int) -> bool:
        row = self.get_subscription(user_id)
        return bool(row and row["status"] in ACTIVE_STATUSES)

    def enroll_beta(
        self,
        user_id: int,
        username: str,
        first_name: str,
        enabled: bool,
        beta_days: int,
    ) -> tuple[dict[str, Any] | None, str]:
        self.ensure_user(user_id, username, first_name)
        existing = self.get_subscription(user_id)
        if existing and existing["status"] in ACTIVE_STATUSES:
            return existing, "already_active"
        if not enabled:
            return existing, "disabled"
        if existing:
            return existing, "already_used"

        now = utc_now()
        expiry = timestamp(now + timedelta(days=beta_days)) if beta_days else None
        self.connection.execute(
            """
            INSERT INTO subscriptions
                (user_id, status, plan, started_at, expires_at, granted_by, updated_at)
            VALUES (?, 'beta', 'free-beta', ?, ?, NULL, ?)
            """,
            (user_id, timestamp(now), expiry, timestamp(now)),
        )
        self.connection.commit()
        return self.get_subscription(user_id), "granted"

    def grant(self, user_id: int, days: int, granted_by: int) -> dict[str, Any]:
        if user_id <= 0:
            raise ValueError("Target Telegram ID must be positive")
        if not 0 <= days <= MAX_DAYS:
            raise ValueError(f"Days must be between 0 and {MAX_DAYS}; 0 means no expiry")
        self.ensure_user(user_id)
        now = utc_now()
        expiry = timestamp(now + timedelta(days=days)) if days else None
        self.connection.execute(
            """
            INSERT INTO subscriptions
                (user_id, status, plan, started_at, expires_at, granted_by, updated_at)
            VALUES (?, 'active', 'admin-grant', ?, ?, ?, ?)
            ON CONFLICT(user_id) DO UPDATE SET
                status = 'active', plan = 'admin-grant', started_at = excluded.started_at,
                expires_at = excluded.expires_at, granted_by = excluded.granted_by,
                updated_at = excluded.updated_at
            """,
            (user_id, timestamp(now), expiry, granted_by, timestamp(now)),
        )
        self.connection.commit()
        result = self.get_subscription(user_id)
        assert result is not None
        return result

    def revoke(self, user_id: int) -> bool:
        now = timestamp()
        cursor = self.connection.execute(
            "UPDATE subscriptions SET status = 'revoked', updated_at = ? WHERE user_id = ?",
            (now, user_id),
        )
        self.connection.commit()
        return cursor.rowcount > 0

    def beta_enabled(self, default: bool) -> bool:
        row = self.connection.execute(
            "SELECT value FROM app_meta WHERE key = 'beta_enabled'"
        ).fetchone()
        if row is None:
            return default
        return row["value"] == "1"

    def set_beta_enabled(self, enabled: bool) -> None:
        self.connection.execute(
            "INSERT INTO app_meta (key, value) VALUES ('beta_enabled', ?) "
            "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            ("1" if enabled else "0",),
        )
        self.connection.commit()

    def get_update_offset(self) -> int:
        row = self.connection.execute(
            "SELECT value FROM app_meta WHERE key = 'update_offset'"
        ).fetchone()
        return int(row["value"]) if row else 0

    def set_update_offset(self, value: int) -> None:
        self.connection.execute(
            "INSERT INTO app_meta (key, value) VALUES ('update_offset', ?) "
            "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            (str(value),),
        )
        self.connection.commit()

    def list_users(self, limit: int = 20, offset: int = 0) -> list[dict[str, Any]]:
        self._expire_due()
        rows = self.connection.execute(
            """
            SELECT u.user_id, u.username, u.first_name, u.created_at, u.last_seen,
                   s.status, s.plan, s.expires_at
            FROM users AS u LEFT JOIN subscriptions AS s ON s.user_id = u.user_id
            ORDER BY u.last_seen DESC, u.user_id ASC LIMIT ? OFFSET ?
            """,
            (limit, offset),
        ).fetchall()
        return [dict(row) for row in rows]

    def stats(self) -> dict[str, int]:
        self._expire_due()
        total = self.connection.execute("SELECT COUNT(*) FROM users").fetchone()[0]
        active = self.connection.execute(
            "SELECT COUNT(*) FROM subscriptions WHERE status IN ('beta', 'active')"
        ).fetchone()[0]
        beta = self.connection.execute(
            "SELECT COUNT(*) FROM subscriptions WHERE status = 'beta'"
        ).fetchone()[0]
        expired = self.connection.execute(
            "SELECT COUNT(*) FROM subscriptions WHERE status = 'expired'"
        ).fetchone()[0]
        revoked = self.connection.execute(
            "SELECT COUNT(*) FROM subscriptions WHERE status = 'revoked'"
        ).fetchone()[0]
        return {
            "users": int(total),
            "active": int(active),
            "beta": int(beta),
            "expired": int(expired),
            "revoked": int(revoked),
        }


class TelegramAPI:
    """Minimal Telegram Bot API client with sanitized errors and no URL logging."""

    def __init__(self, token: str):
        self.token = token

    def call(self, method: str, payload: dict[str, Any] | None = None) -> Any:
        url = f"https://api.telegram.org/bot{self.token}/{method}"
        body = json.dumps(payload or {}).encode("utf-8")
        request = urllib.request.Request(
            url,
            data=body,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(request, timeout=40) as response:
                result = json.loads(response.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            raise TelegramAPIError(f"Telegram API {method} failed (HTTP {exc.code})") from None
        except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError):
            raise TelegramAPIError(f"Telegram API {method} failed due to a network or response error") from None
        if not isinstance(result, dict) or not result.get("ok"):
            code = result.get("error_code", "unknown") if isinstance(result, dict) else "unknown"
            raise TelegramAPIError(f"Telegram API {method} returned error code {code}")
        return result.get("result")


class ManagerBot:
    def __init__(self, settings: Settings, store: Store, api: TelegramAPI):
        self.settings = settings
        self.store = store
        self.api = api

    @staticmethod
    def _user_from_update(update: dict[str, Any]) -> dict[str, Any] | None:
        message = update.get("message")
        if message:
            user = message.get("from") or {}
            chat = message.get("chat") or {}
            if chat.get("type") != "private":
                return None
            return {
                "user": user,
                "chat_id": chat.get("id"),
                "text": message.get("text", ""),
            }
        callback = update.get("callback_query")
        if callback:
            user = callback.get("from") or {}
            message = callback.get("message") or {}
            chat = message.get("chat") or {}
            if chat.get("type") != "private":
                return None
            return {
                "user": user,
                "chat_id": chat.get("id") or user.get("id"),
                "text": callback.get("data", ""),
                "callback_id": callback.get("id"),
            }
        return None

    def _send(self, chat_id: int, text: str, reply_markup: dict[str, Any] | None = None) -> None:
        payload: dict[str, Any] = {"chat_id": chat_id, "text": text[:4096]}
        if reply_markup:
            payload["reply_markup"] = reply_markup
        self.api.call("sendMessage", payload)

    def _buttons(self) -> dict[str, Any]:
        return {
            "inline_keyboard": [
                [{"text": "شروع تست رایگان", "callback_data": "beta_start"}],
                [{"text": "وضعیت من", "callback_data": "my_status"}],
                [{"text": "راهنما", "callback_data": "help"}],
            ]
        }

    def _ensure_user(self, user: dict[str, Any]) -> int:
        user_id = int(user.get("id", 0))
        self.store.ensure_user(
            user_id,
            clean_text(user.get("username", ""), 64),
            clean_text(user.get("first_name", ""), 80),
        )
        return user_id

    def _subscription_text(self, user_id: int) -> str:
        sub = self.store.get_subscription(user_id)
        if not sub:
            if self.store.beta_enabled(self.settings.beta_enabled):
                return "وضعیت شما: تست شروع نشده است. برای فعال‌کردن تست رایگان دکمهٔ زیر را بزنید."
            return "وضعیت شما: دسترسی فعال نیست. فعلاً ثبت‌نام تست رایگان بسته است."

        status = sub["status"]
        if status in ACTIVE_STATUSES:
            label = "تست رایگان فعال" if status == "beta" else "دسترسی فعال"
            expiry = sub["expires_at"]
            if expiry:
                return f"وضعیت شما: {label}\nاعتبار تا: {self._format_expiry(expiry)}"
            return f"وضعیت شما: {label}\nاعتبار: بدون تاریخ انقضا در دورهٔ آزمایشی"
        if status == "expired":
            return "وضعیت شما: دسترسی منقضی شده است. برای تمدید با مدیریت تماس بگیرید."
        return "وضعیت شما: دسترسی غیرفعال است. برای راهنمایی با مدیریت تماس بگیرید."

    @staticmethod
    def _format_expiry(value: str) -> str:
        try:
            dt = datetime.fromisoformat(value).astimezone(timezone.utc)
            return dt.strftime("%Y-%m-%d %H:%M UTC")
        except (TypeError, ValueError):
            return "نامشخص"

    def _start_trial(self, user: dict[str, Any], chat_id: int) -> None:
        user_id = self._ensure_user(user)
        enabled = self.store.beta_enabled(self.settings.beta_enabled)
        sub, result = self.store.enroll_beta(
            user_id,
            clean_text(user.get("username", ""), 64),
            clean_text(user.get("first_name", ""), 80),
            enabled,
            self.settings.beta_days,
        )
        if result == "granted":
            message = (
                "دسترسی رایگان آزمایشی شما در ربات مدیریت فعال شد.\n"
                + self._subscription_text(user_id)
                + "\nاین نسخه هنوز نمونهٔ UserBot را خودکار نصب نمی‌کند."
            )
        elif result == "disabled":
            message = "ثبت‌نام تست رایگان فعلاً بسته است."
        elif result == "already_active":
            message = self._subscription_text(user_id)
        else:
            message = "این حساب قبلاً از تست رایگان استفاده کرده یا دسترسی آن لغو شده است. برای بررسی با مدیریت تماس بگیرید."
        self._send(chat_id, message, self._buttons())

    def _help_text(self, user_id: int) -> str:
        text = (
            "دستورهای کاربر:\n"
            "/start — شروع و نمایش گزینه‌ها\n"
            "/trial — فعال‌کردن تست رایگان\n"
            "/status — وضعیت دسترسی\n"
            "/id — نمایش آیدی عددی تلگرام شما\n"
            "/help — راهنما\n\n"
            "این نسخه فقط مدیریت دسترسی آزمایشی را انجام می‌دهد؛ نصب خودکار UserBot و Mini App هنوز فعال نشده‌اند.\n"
            "توکن، کد ورود یا StringSession حساب تلگرام را در این ربات نفرستید."
        )
        if user_id in self.settings.admin_ids:
            text += (
                "\n\nدستورهای مدیر:\n"
                "/admin — راهنمای مدیر\n"
                "/stats — آمار کاربران\n"
                "/users [page] — فهرست کاربران\n"
                "/grant <user_id> <days> — فعال‌سازی دسترسی؛ 0 یعنی بدون انقضا\n"
                "/revoke <user_id> — لغو دسترسی\n"
                "/beta on|off — باز یا بسته‌کردن ثبت‌نام تست جدید"
            )
        return text

    def _admin_help(self, chat_id: int) -> None:
        self._send(
            chat_id,
            "پنل مدیر (فقط این ربات):\n"
            "/stats — آمار کاربران و اشتراک‌ها\n"
            "/users [page] — حداکثر 15 کاربر در هر صفحه\n"
            "/grant <user_id> <days> — فعال‌کردن؛ 0 یعنی بدون انقضا\n"
            "/revoke <user_id> — لغو دسترسی\n"
            "/beta on|off — کنترل ثبت‌نام رایگان جدید\n\n"
            "این دستورات وضعیت اشتراک را مدیریت می‌کنند؛ هنوز نمونهٔ Ultroid مشتری را نصب/کنترل نمی‌کنند."
        )

    def _admin_stats(self, chat_id: int) -> None:
        stats = self.store.stats()
        beta = "باز" if self.store.beta_enabled(self.settings.beta_enabled) else "بسته"
        self._send(
            chat_id,
            "آمار تست:\n"
            f"کاربران ثبت‌شده: {stats['users']}\n"
            f"دسترسی فعال: {stats['active']}\n"
            f"تست رایگان: {stats['beta']}\n"
            f"منقضی: {stats['expired']}\n"
            f"لغوشده: {stats['revoked']}\n"
            f"ثبت‌نام تست جدید: {beta}",
        )

    def _admin_users(self, chat_id: int, args: list[str]) -> None:
        try:
            page = int(args[0]) if args else 1
        except ValueError:
            self._send(chat_id, "شمارهٔ صفحه باید عدد باشد؛ نمونه: /users 1")
            return
        if not 1 <= page <= 10_000:
            self._send(chat_id, "شمارهٔ صفحه باید بین 1 و 10000 باشد.")
            return
        rows = self.store.list_users(limit=15, offset=(page - 1) * 15)
        if not rows:
            self._send(chat_id, "کاربری برای این صفحه پیدا نشد.")
            return
        lines = [f"کاربران — صفحهٔ {page}:"]
        for row in rows:
            label = clean_text(row["username"] or row["first_name"] or "بدون نام", 32)
            status = row["status"] or "بدون اشتراک"
            expiry = self._format_expiry(row["expires_at"]) if row["expires_at"] else "بدون انقضا"
            lines.append(f"{row['user_id']} | {label} | {status} | {expiry}")
        self._send(chat_id, "\n".join(lines))

    def _admin_command(self, chat_id: int, command: str, args: list[str], admin_id: int) -> None:
        if command == "admin":
            self._admin_help(chat_id)
            return
        if command == "stats":
            self._admin_stats(chat_id)
            return
        if command == "users":
            self._admin_users(chat_id, args)
            return
        if command == "grant":
            if len(args) != 2 or not args[0].isdigit() or not args[1].isdigit():
                self._send(chat_id, "فرمت: /grant <telegram_user_id> <days> — مقدار 0 یعنی بدون تاریخ انقضا")
                return
            target_id, days = int(args[0]), int(args[1])
            if target_id <= 0 or days > MAX_DAYS:
                self._send(chat_id, f"آیدی باید مثبت و days بین 0 تا {MAX_DAYS} باشد.")
                return
            self.store.grant(target_id, days, admin_id)
            expiry = "بدون تاریخ انقضا" if days == 0 else f"به‌مدت {days} روز"
            self._send(chat_id, f"دسترسی برای {target_id} فعال شد ({expiry}).")
            return
        if command == "revoke":
            if len(args) != 1 or not args[0].isdigit() or int(args[0]) <= 0:
                self._send(chat_id, "فرمت: /revoke <telegram_user_id>")
                return
            target_id = int(args[0])
            if self.store.revoke(target_id):
                self._send(chat_id, f"دسترسی {target_id} لغو شد.")
            else:
                self._send(chat_id, "برای این آیدی اشتراک فعالی پیدا نشد.")
            return
        if command == "beta":
            if len(args) != 1 or args[0].lower() not in {"on", "off"}:
                self._send(chat_id, "فرمت: /beta on یا /beta off")
                return
            enabled = args[0].lower() == "on"
            self.store.set_beta_enabled(enabled)
            self._send(chat_id, "ثبت‌نام تست رایگان باز شد." if enabled else "ثبت‌نام تست رایگان بسته شد؛ دسترسی‌های فعال تغییر نکردند.")
            return
        self._send(chat_id, "دستور مدیر ناشناخته است. /admin را بزنید.")

    def handle_update(self, update: dict[str, Any]) -> None:
        event = self._user_from_update(update)
        if event is None:
            return
        user = event["user"]
        if not isinstance(user, dict) or user.get("is_bot"):
            return
        try:
            user_id = self._ensure_user(user)
        except (TypeError, ValueError):
            return
        chat_id = int(event["chat_id"])

        if "callback_id" in event:
            callback_id = event["callback_id"]
            try:
                self.api.call("answerCallbackQuery", {"callback_query_id": callback_id})
            except TelegramAPIError:
                LOG.info("Could not answer a callback query")
            action = event["text"]
            if action == "beta_start":
                self._start_trial(user, chat_id)
            elif action == "my_status":
                self._send(chat_id, self._subscription_text(user_id), self._buttons())
            elif action == "help":
                self._send(chat_id, self._help_text(user_id), self._buttons())
            return

        text = str(event["text"] or "").strip()
        if not text.startswith("/"):
            self._send(chat_id, "برای دیدن گزینه‌ها /start را بزنید.", self._buttons())
            return
        command_parts = text.split()
        command = command_parts[0].split("@", 1)[0][1:].lower()
        args = command_parts[1:]

        if command == "start":
            state = self.store.get_subscription(user_id)
            if state and state["status"] in ACTIVE_STATUSES:
                message = "خوش آمدید.\n" + self._subscription_text(user_id)
            elif state:
                message = "خوش آمدید.\n" + self._subscription_text(user_id)
            elif self.store.beta_enabled(self.settings.beta_enabled):
                message = "به نسخهٔ آزمایشی مدیریت Ultroid خوش آمدید. برای فعال‌کردن تست رایگان دکمهٔ زیر را بزنید."
            else:
                message = "ثبت‌نام تست رایگان فعلاً بسته است."
            self._send(chat_id, message, self._buttons())
        elif command in {"trial", "beta"} and (command == "trial" or not args):
            self._start_trial(user, chat_id)
        elif command == "status":
            self._send(chat_id, self._subscription_text(user_id), self._buttons())
        elif command in {"id", "whoami"}:
            self._send(chat_id, f"آیدی عددی تلگرام شما: {user_id}")
        elif command == "help":
            self._send(chat_id, self._help_text(user_id), self._buttons())
        elif command in {"admin", "stats", "users", "grant", "revoke", "beta"}:
            if user_id not in self.settings.admin_ids:
                self._send(chat_id, "این دستور فقط برای مدیر سامانه است.")
            else:
                self._admin_command(chat_id, command, args, user_id)
        else:
            self._send(chat_id, "دستور شناخته نشد. /help را بزنید.", self._buttons())


class PollingService:
    def __init__(self, settings: Settings, store: Store, api: TelegramAPI, bot: ManagerBot):
        self.settings = settings
        self.store = store
        self.api = api
        self.bot = bot

    def prepare(self) -> None:
        me = self.api.call("getMe")
        webhook = self.api.call("getWebhookInfo")
        if webhook and webhook.get("url"):
            raise ConfigurationError(
                "This bot token already has a webhook configured. Use a dedicated manager bot or remove its webhook explicitly before starting polling."
            )
        commands = [
            {"command": "start", "description": "شروع و نمایش گزینه‌ها"},
            {"command": "trial", "description": "فعال‌کردن تست رایگان"},
            {"command": "status", "description": "وضعیت دسترسی من"},
            {"command": "id", "description": "نمایش آیدی عددی من"},
            {"command": "help", "description": "راهنما"},
        ]
        try:
            self.api.call("setMyCommands", {"commands": commands})
        except TelegramAPIError:
            LOG.warning("Could not register the command menu; polling will continue")
        LOG.info("Manager bot is ready as @%s", clean_text(me.get("username", "bot"), 32))

    def run(self) -> None:
        self.prepare()
        offset = self.store.get_update_offset()
        while True:
            try:
                updates = self.api.call(
                    "getUpdates",
                    {
                        "offset": offset,
                        "timeout": self.settings.poll_timeout,
                        "allowed_updates": ["message", "callback_query"],
                    },
                )
                for update in updates or []:
                    update_id = update.get("update_id")
                    try:
                        self.bot.handle_update(update)
                    except Exception:
                        LOG.exception("Failed to handle Telegram update %s", update_id)
                    if isinstance(update_id, int):
                        offset = update_id + 1
                        self.store.set_update_offset(offset)
            except TelegramAPIError as exc:
                LOG.warning("%s; retrying in 5 seconds", exc)
                time.sleep(5)
            except KeyboardInterrupt:
                raise
            except Exception:
                LOG.exception("Unexpected polling error; retrying in 5 seconds")
                time.sleep(5)


def main() -> int:
    logging.basicConfig(
        level=os.environ.get("LOG_LEVEL", "INFO").upper(),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    try:
        settings = Settings.from_env()
        store = Store(settings.db_path)
        api = TelegramAPI(settings.bot_token)
        bot = ManagerBot(settings, store, api)
        PollingService(settings, store, api, bot).run()
    except ConfigurationError as exc:
        LOG.error("Configuration error: %s", exc)
        return 2
    except KeyboardInterrupt:
        LOG.info("Manager bot stopped")
        return 0
    finally:
        if "store" in locals():
            store.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
