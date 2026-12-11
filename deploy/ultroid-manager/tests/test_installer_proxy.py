"""Safety checks for choosing and configuring the Mini App reverse proxy."""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path


INSTALLER = Path(__file__).resolve().parents[1] / "install-ubuntu.sh"
SOURCE = INSTALLER.read_text(encoding="utf-8")


def bash_function(name: str) -> str:
    match = re.search(rf"(?ms)^{re.escape(name)}\(\) \{{.*?^\}}", SOURCE)
    if match is None:
        raise AssertionError(f"Could not find Bash function {name}()")
    return match.group(0)


class ProxySelectionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.harness = "\n".join(
            (
                "set -euo pipefail",
                "die() { printf 'FAIL: %s\\n' \"$*\" >&2; exit 20; }",
                "warn() { printf 'WARN: %s\\n' \"$*\" >&2; }",
                "have() { [[ \"$1\" == ss && \"${SS_AVAILABLE:-1}\" == 1 ]]; }",
                "systemctl() {",
                "  [[ \"$1\" == is-active ]] || return 1",
                "  case \"$3\" in",
                "    apache2.service) [[ \"${APACHE_ACTIVE:-0}\" == 1 ]] ;;",
                "    nginx.service) [[ \"${NGINX_ACTIVE:-0}\" == 1 ]] ;;",
                "    *) return 1 ;;",
                "  esac",
                "}",
                "ss() {",
                "  local port='' arg owner=''",
                "  for arg in \"$@\"; do",
                "    case \"$arg\" in *:80) port=80 ;; *:443) port=443 ;; esac",
                "  done",
                "  case \"$port\" in",
                "    80) owner=\"${PORT80_OWNER:-}\" ;;",
                "    443) owner=\"${PORT443_OWNER:-}\" ;;",
                "  esac",
                "  [[ -n \"$owner\" ]] || return 1",
                "  printf 'LISTEN 0 128 *:%s users:((\\\"%s\\\",pid=42,fd=3))\\n' \"$port\" \"$owner\"",
                "}",
                "NGINX_SITE=/etc/nginx/sites-available/ultroid-manager.conf",
                "NGINX_ENABLED=/etc/nginx/sites-enabled/ultroid-manager.conf",
                "APACHE_SITE=/etc/apache2/sites-available/ultroid-manager.conf",
                "APACHE_ENABLED=/etc/apache2/sites-enabled/ultroid-manager.conf",
                "RENEWAL_HOOK_DIR=/etc/letsencrypt/renewal-hooks/deploy",
                "WEB_SERVER='' PROXY_SERVICE='' PROXY_SITE='' PROXY_ENABLED=''",
                "DETECTED_WEB_SERVER=''",
                bash_function("select_proxy"),
                bash_function("detect_proxy"),
                bash_function("assert_proxy_port_available"),
                "detect_proxy",
                "assert_proxy_port_available 80",
                "assert_proxy_port_available 443",
                "printf '%s|%s|%s|%s|%s|%s\\n' \"$WEB_SERVER\" \"$PROXY_SERVICE\" \"$PROXY_SITE\" \"$PROXY_ENABLED\" \"$RENEWAL_HOOK\" \"$DETECTED_WEB_SERVER\"",
            )
        )

    def probe(self, **settings: str) -> subprocess.CompletedProcess[str]:
        env = os.environ.copy()
        env.update(
            {
                "APACHE_ACTIVE": "0",
                "NGINX_ACTIVE": "0",
                "PORT80_OWNER": "",
                "PORT443_OWNER": "",
                "SS_AVAILABLE": "1",
            }
        )
        env.update(settings)
        return subprocess.run(
            ["bash", "-c", self.harness],
            check=False,
            capture_output=True,
            text=True,
            env=env,
        )

    def test_active_apache_is_selected_without_stopping_it(self) -> None:
        result = self.probe(APACHE_ACTIVE="1", PORT80_OWNER="apache2")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.strip(),
            "apache|apache2|/etc/apache2/sites-available/ultroid-manager.conf|"
            "/etc/apache2/sites-enabled/ultroid-manager.conf|"
            "/etc/letsencrypt/renewal-hooks/deploy/ultroid-manager-reload-apache|apache",
        )

    def test_active_nginx_is_selected_when_apache_is_inactive(self) -> None:
        result = self.probe(NGINX_ACTIVE="1", PORT80_OWNER="nginx")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(result.stdout.startswith("nginx|nginx|/etc/nginx/"))

    def test_fresh_host_uses_nginx_only_when_ports_are_free(self) -> None:
        result = self.probe()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(result.stdout.startswith("nginx|nginx|/etc/nginx/"))

    def test_refuses_to_choose_between_two_active_proxies(self) -> None:
        result = self.probe(APACHE_ACTIVE="1", NGINX_ACTIVE="1")
        self.assertEqual(result.returncode, 20)
        self.assertIn("Both Apache and Nginx are active", result.stderr)

    def test_refuses_to_take_an_unmanaged_port_80_listener(self) -> None:
        result = self.probe(PORT80_OWNER="other-service")
        self.assertEqual(result.returncode, 20)
        self.assertIn("Port 80 is in use", result.stderr)

    def test_refuses_to_continue_without_port_inspection(self) -> None:
        result = self.probe(SS_AVAILABLE="0")
        self.assertEqual(result.returncode, 20)
        self.assertIn("Cannot safely inspect port 80", result.stderr)

    def test_refuses_a_foreign_listener_on_https_port(self) -> None:
        result = self.probe(APACHE_ACTIVE="1", PORT80_OWNER="apache2", PORT443_OWNER="other-service")
        self.assertEqual(result.returncode, 20)
        self.assertIn("Port 443 is also used", result.stderr)


class ProxyConfigurationSafetyTests(unittest.TestCase):
    def run_vhost_check(self, root: Path, server: str, domain: str = "m.vortexnett.shop") -> subprocess.CompletedProcess[str]:
        marker = SOURCE.index("<<'PY'", SOURCE.index("Refuse to take over a hostname"))
        start = SOURCE.index("\n", marker) + 1
        end = SOURCE.index("\nPY\n", start)
        checker = SOURCE[start:end]
        own_site = root / "sites-available" / "ultroid-manager.conf"
        return subprocess.run(
            ["python3", "-c", checker, domain, str(own_site), str(root), server],
            check=False,
            capture_output=True,
            text=True,
        )

    def test_apache_hostname_check_detects_exact_and_wildcard_aliases(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            sites = root / "sites-enabled"
            sites.mkdir()
            config = sites / "existing.conf"
            config.write_text(
                "<VirtualHost *:80>\nServerName m.vortexnett.shop\n</VirtualHost>\n",
                encoding="utf-8",
            )
            result = self.run_vhost_check(root, "apache")
            self.assertEqual(result.returncode, 1)
            self.assertIn("m.vortexnett.shop", result.stderr)

            config.write_text(
                "<VirtualHost *:80>\nServerName www.vortexnett.shop\n"
                "ServerAlias *.vortexnett.shop\n</VirtualHost>\n",
                encoding="utf-8",
            )
            result = self.run_vhost_check(root, "apache")
            self.assertEqual(result.returncode, 1)
            self.assertIn("*.vortexnett.shop", result.stderr)

    def test_nginx_hostname_check_allows_an_unrelated_server_name(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            sites = root / "sites-enabled"
            sites.mkdir()
            (sites / "existing.conf").write_text(
                "server { server_name www.example.net; }\n", encoding="utf-8"
            )
            result = self.run_vhost_check(root, "nginx")
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_apache_vhost_is_dedicated_and_uses_localhost_backend(self) -> None:
        self.assertIn('APACHE_SITE="/etc/apache2/sites-available/ultroid-manager.conf"', SOURCE)
        self.assertIn('Alias /.well-known/acme-challenge/', SOURCE)
        self.assertIn('ProxyPass / http://127.0.0.1:$WEB_PORT/', SOURCE)
        self.assertIn('RequestHeader set X-Forwarded-Proto "https"', SOURCE)
        self.assertIn('CustomLog /dev/null combined', SOURCE)

    def test_proxy_choice_is_persisted_for_safe_upgrades(self) -> None:
        self.assertIn('printf \'MINI_APP_PROXY=%s\\n\' "$WEB_SERVER"', SOURCE)
        self.assertIn('old_proxy="$(config_value MINI_APP_PROXY)"', SOURCE)
        self.assertIn('Refusing to switch proxies automatically', SOURCE)

    def test_existing_apache_is_never_stopped_or_disabled(self) -> None:
        self.assertNotIn('systemctl stop apache2', SOURCE)
        self.assertNotIn('systemctl disable apache2', SOURCE)


if __name__ == "__main__":
    unittest.main()
