from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
import sys
import urllib.error
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from manager_bot import (
    ConfigurationError,
    ManagerBot,
    PollingService,
    Settings,
    Store,
    TelegramAPI,
    TelegramAPIError,
    parse_admin_ids,
)


class FakeAPI:
    def __init__(self):
        self.calls = []

    def call(self, method, payload=None):
        self.calls.append((method, payload or {}))
        if method == "getMe":
            return {"username": "manager_test_bot"}
        if method == "getWebhookInfo":
            return {"url": ""}
        return None

    def messages(self):
        return [payload for method, payload in self.calls if method == "sendMessage"]


class ManagerBotTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db_path = Path(self.tmp.name) / "manager.sqlite3"
        self.store = Store(self.db_path)
        self.api = FakeAPI()
        self.settings = Settings(
            bot_token="123456:" + "A" * 30,
            admin_ids=frozenset({42}),
            db_path=self.db_path,
            beta_enabled=True,
            beta_days=0,
        )
        self.bot = ManagerBot(self.settings, self.store, self.api)

    def tearDown(self):
        self.store.close()
        self.tmp.cleanup()

    @staticmethod
    def message_update(user_id, text, username="tester"):
        return {
            "update_id": 10,
            "message": {
                "from": {
                    "id": user_id,
                    "is_bot": False,
                    "username": username,
                    "first_name": "Test User",
                },
                "chat": {"id": user_id, "type": "private"},
                "text": text,
            },
        }

    def test_beta_is_free_and_can_be_claimed_only_once(self):
        sub, result = self.store.enroll_beta(1001, "alice", "Alice", True, 0)
        self.assertEqual(result, "granted")
        self.assertEqual(sub["status"], "beta")
        self.assertIsNone(sub["expires_at"])

        self.store.revoke(1001)
        sub, result = self.store.enroll_beta(1001, "alice", "Alice", True, 0)
        self.assertEqual(result, "already_used")
        self.assertEqual(sub["status"], "revoked")

    def test_beta_can_be_disabled(self):
        sub, result = self.store.enroll_beta(1002, "bob", "Bob", False, 0)
        self.assertEqual(result, "disabled")
        self.assertIsNone(sub)

    def test_admin_grant_and_revoke(self):
        granted = self.store.grant(1003, 14, 42)
        self.assertEqual(granted["status"], "active")
        self.assertIsNotNone(granted["expires_at"])
        self.assertTrue(self.store.revoke(1003))
        self.assertEqual(self.store.get_subscription(1003)["status"], "revoked")
        self.assertFalse(self.store.revoke(9999))

    def test_non_admin_cannot_grant_access(self):
        self.bot.handle_update(self.message_update(1004, "/grant 2000 30"))
        self.assertIsNone(self.store.get_subscription(2000))
        self.assertIn("فقط برای مدیر", self.api.messages()[-1]["text"])

    def test_admin_can_grant_with_command(self):
        self.bot.handle_update(self.message_update(42, "/grant 2001 0", username="owner"))
        self.assertEqual(self.store.get_subscription(2001)["status"], "active")
        self.assertIn("بدون تاریخ انقضا", self.api.messages()[-1]["text"])

    def test_beta_button_starts_access_and_persists_user(self):
        update = {
            "update_id": 11,
            "callback_query": {
                "id": "callback-1",
                "from": {"id": 1005, "is_bot": False, "username": "new_user"},
                "message": {"chat": {"id": 1005, "type": "private"}},
                "data": "beta_start",
            },
        }
        self.bot.handle_update(update)
        self.assertEqual(self.store.get_subscription(1005)["status"], "beta")
        self.assertTrue(any(method == "answerCallbackQuery" for method, _ in self.api.calls))
        self.assertIn("دسترسی رایگان آزمایشی شما", self.api.messages()[-1]["text"])

    def test_admin_can_close_beta_without_revoking_existing_access(self):
        self.store.enroll_beta(1006, "member", "Member", True, 0)
        self.bot.handle_update(self.message_update(42, "/beta off", username="owner"))
        self.assertFalse(self.store.beta_enabled(True))
        self.assertTrue(self.store.is_active(1006))

    def test_active_user_keeps_status_when_beta_is_closed(self):
        self.store.enroll_beta(1008, "member", "Member", True, 0)
        self.store.set_beta_enabled(False)
        self.bot.handle_update(self.message_update(1008, "/trial"))
        self.assertIn("وضعیت شما: تست رایگان فعال", self.api.messages()[-1]["text"])

    def test_user_keyboard_button_starts_trial_and_reappears_on_reply(self):
        self.bot.handle_update(self.message_update(1005, "🎁 شروع تست رایگان"))
        self.assertEqual(self.store.get_subscription(1005)["status"], "beta")
        markup = self.api.messages()[-1]["reply_markup"]
        self.assertTrue(markup["is_persistent"])
        self.assertIn("📊 وضعیت اشتراک", [button["text"] for row in markup["keyboard"] for button in row])

    def test_non_admin_cannot_use_admin_keyboard_action(self):
        self.bot.handle_update(self.message_update(1006, "➕ فعال‌سازی دسترسی"))
        self.assertNotIn(1006, self.bot.pending_admin_actions)
        self.assertIn("فقط برای مدیر", self.api.messages()[-1]["text"])

    def test_user_id_command(self):
        self.bot.handle_update(self.message_update(1007, "/id"))
        self.assertIn("1007", self.api.messages()[-1]["text"])

    def test_telegram_api_errors_do_not_include_the_bot_token(self):
        token = "123456:" + "A" * 30
        api = TelegramAPI(token)
        error = urllib.error.HTTPError(
            f"https://api.telegram.org/bot{token}/getMe", 401, "Unauthorized", {}, None
        )
        with patch("manager_bot.urllib.request.urlopen", side_effect=error):
            with self.assertRaises(TelegramAPIError) as caught:
                api.call("getMe")
        self.assertNotIn(token, str(caught.exception))

    def test_admin_id_parser(self):
        self.assertEqual(parse_admin_ids("42, 73\n99"), frozenset({42, 73, 99}))
        with self.assertRaises(ConfigurationError):
            parse_admin_ids("42,not-a-number")
        with self.assertRaises(ConfigurationError):
            parse_admin_ids("")

    def test_settings_load_without_payment_or_customer_secrets(self):
        env = {
            "MANAGER_BOT_TOKEN": "123456:" + "A" * 30,
            "MANAGER_ADMIN_IDS": "42,73",
            "MANAGER_DB_PATH": "/tmp/manager-test.sqlite3",
            "BETA_ENABLED": "true",
            "BETA_DAYS": "0",
            "MINI_APP_URL": "https://panel.example.com",
        }
        with patch.dict(os.environ, env, clear=True):
            settings = Settings.from_env()
        self.assertEqual(settings.admin_ids, frozenset({42, 73}))
        self.assertEqual(settings.beta_days, 0)
        self.assertTrue(settings.beta_enabled)
        self.assertEqual(settings.mini_app_url, "https://panel.example.com")

    def test_settings_reject_non_https_or_non_subdomain_mini_app_url(self):
        env = {
            "MANAGER_BOT_TOKEN": "123456:" + "A" * 30,
            "MANAGER_ADMIN_IDS": "42",
            "MINI_APP_URL": "http://panel.example.com",
        }
        with patch.dict(os.environ, env, clear=True):
            with self.assertRaises(ConfigurationError):
                Settings.from_env()
        for invalid_url in (
            "https://example.com",
            "https://panel.example.com:8443",
            "https://panel.example.com/another-path",
        ):
            env["MINI_APP_URL"] = invalid_url
            with patch.dict(os.environ, env, clear=True):
                with self.subTest(url=invalid_url), self.assertRaises(ConfigurationError):
                    Settings.from_env()

    def test_reply_keyboard_is_persistent_and_role_specific(self):
        settings = Settings(
            bot_token=self.settings.bot_token,
            admin_ids=self.settings.admin_ids,
            db_path=self.db_path,
            mini_app_url="https://panel.example.com",
        )
        bot = ManagerBot(settings, self.store, self.api)
        client_keyboard = bot._buttons(1009)
        admin_keyboard = bot._buttons(42)
        self.assertTrue(client_keyboard["is_persistent"])
        client_buttons = [button for row in client_keyboard["keyboard"] for button in row]
        admin_buttons = [button for row in admin_keyboard["keyboard"] for button in row]
        self.assertTrue(any(button.get("web_app", {}).get("url") == settings.mini_app_url for button in client_buttons))
        self.assertFalse(any(button.get("text") == "📈 آمار سامانه" for button in client_buttons))
        self.assertTrue(any(button.get("text") == "📈 آمار سامانه" for button in admin_buttons))
        self.assertTrue(any(button.get("text") == "➕ فعال‌سازی دسترسی" for button in admin_buttons))
        self.assertTrue(any(button.get("text") == "➖ لغو دسترسی" for button in admin_buttons))
        self.assertTrue(any(button.get("text") == "🧩 پنل مدیریت" for button in admin_buttons))

    def test_admin_keyboard_grant_and_revoke_actions_prompt_for_ids(self):
        self.bot.handle_update(self.message_update(42, "➕ فعال‌سازی دسترسی", username="owner"))
        self.assertEqual(self.bot.pending_admin_actions[42], "grant")
        self.bot.handle_update(self.message_update(42, "2010 7", username="owner"))
        self.assertNotIn(42, self.bot.pending_admin_actions)
        self.assertEqual(self.store.get_subscription(2010)["status"], "active")

        self.bot.handle_update(self.message_update(42, "➖ لغو دسترسی", username="owner"))
        self.assertEqual(self.bot.pending_admin_actions[42], "revoke")
        self.bot.handle_update(self.message_update(42, "2010", username="owner"))
        self.assertNotIn(42, self.bot.pending_admin_actions)
        self.assertEqual(self.store.get_subscription(2010)["status"], "revoked")

    def test_polling_service_registers_mini_app_menu_button(self):
        settings = Settings(
            bot_token=self.settings.bot_token,
            admin_ids=self.settings.admin_ids,
            db_path=self.db_path,
            mini_app_url="https://panel.example.com",
        )
        bot = ManagerBot(settings, self.store, self.api)
        PollingService(settings, self.store, self.api, bot).prepare()
        menu_calls = [payload for method, payload in self.api.calls if method == "setChatMenuButton"]
        self.assertEqual(menu_calls[0]["menu_button"]["type"], "web_app")
        self.assertEqual(
            menu_calls[0]["menu_button"]["web_app"]["url"], settings.mini_app_url
        )

    def test_persistent_admin_keyboard_buttons_run_admin_actions(self):
        self.bot.handle_update(self.message_update(42, "🚫 بستن ثبت‌نام تست", username="owner"))
        self.assertFalse(self.store.beta_enabled(True))
        self.assertIn("ثبت‌نام تست رایگان بسته شد", self.api.messages()[-1]["text"])
        markup = self.api.messages()[-1]["reply_markup"]
        self.assertTrue(markup["is_persistent"])
        self.assertIn("✅ بازکردن ثبت‌نام تست", [button["text"] for row in markup["keyboard"] for button in row])


if __name__ == "__main__":
    unittest.main()
