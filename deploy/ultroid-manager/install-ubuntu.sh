#!/usr/bin/env bash
# Install or upgrade the Ultroid free-beta manager and its Telegram Mini App on Ubuntu/Debian.
# Customers never receive VPS/SSH access. This service manages entitlements; it does not provision UserBots.
set -Eeuo pipefail
umask 077

SERVICE_USER="ultroid-manager"
SERVICE_NAME="ultroid-manager"
WEB_SERVICE_NAME="ultroid-manager-web"
INSTALL_DIR="/opt/ultroid-manager"
STATE_DIR="/var/lib/ultroid-manager"
CONFIG_DIR="/etc/ultroid-manager"
ENV_FILE="${CONFIG_DIR}/manager.env"
SYSTEMD_UNIT="/etc/systemd/system/${SERVICE_NAME}.service"
WEB_SYSTEMD_UNIT="/etc/systemd/system/${WEB_SERVICE_NAME}.service"
NGINX_SITE="/etc/nginx/sites-available/ultroid-manager.conf"
NGINX_ENABLED="/etc/nginx/sites-enabled/ultroid-manager.conf"
APACHE_SITE="/etc/apache2/sites-available/ultroid-manager.conf"
APACHE_ENABLED="/etc/apache2/sites-enabled/ultroid-manager.conf"
PROXY_SERVICE=""
PROXY_SITE=""
PROXY_ENABLED=""
WEB_SERVER=""
DETECTED_WEB_SERVER=""
ACME_ROOT="/var/www/letsencrypt"
RENEWAL_HOOK_DIR="/etc/letsencrypt/renewal-hooks/deploy"
RENEWAL_HOOK=""
WEB_PORT="8765"
REPO_URL="https://github.com/PersianGulf00/IRANAI.git"
REF="${ULTROID_MANAGER_REF:-main}"
SOURCE_DIR=""
TMP_ROOT=""
BACKUP_ROOT=""
ENV_TMP=""
SITE_TMP=""
HOOK_TMP=""
BOT_TOKEN=""
ADMIN_IDS=""
BETA_DAYS="0"
APP_DOMAIN=""
TLS_EMAIL=""
EXISTING_APP_DOMAIN=""
UPGRADE_MODE=0
BACKUP_READY=0
INSTALL_COMPLETE=0
SITE_CREATED=0
RENEW_HOOK_CREATED=0
ORIGINAL_SITE_EXISTS=0
USER_CREATED=0
STATE_CREATED=0
INSTALL_DIR_CREATED=0
CONFIG_DIR_CREATED=0
BOT_UNIT_CREATED=0
WEB_UNIT_CREATED=0
APACHE_MODULES_CREATED=()
OLD_BOT_ACTIVE=0
OLD_WEB_ACTIVE=0
answer=""

info() { printf '[info] %s\n' "$*"; }
warn() { printf '[warn] %s\n' "$*" >&2; }
die() { printf '[fail] %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

select_proxy() {
	case "$WEB_SERVER" in
		nginx)
			PROXY_SERVICE="nginx"
			PROXY_SITE="$NGINX_SITE"
			PROXY_ENABLED="$NGINX_ENABLED"
			RENEWAL_HOOK="${RENEWAL_HOOK_DIR}/ultroid-manager-reload-nginx"
			;;
		apache)
			PROXY_SERVICE="apache2"
			PROXY_SITE="$APACHE_SITE"
			PROXY_ENABLED="$APACHE_ENABLED"
			RENEWAL_HOOK="${RENEWAL_HOOK_DIR}/ultroid-manager-reload-apache"
			;;
		*) die "Unsupported reverse proxy: $WEB_SERVER" ;;
	esac
}

proxy_configtest() {
	if [[ "$WEB_SERVER" == apache ]]; then
		apache2ctl configtest
	else
		nginx -t
	fi
}

proxy_reload() { systemctl reload "$PROXY_SERVICE"; }

detect_proxy() {
	local apache_active=0 nginx_active=0
	if systemctl is-active --quiet apache2.service 2>/dev/null; then apache_active=1; fi
	if systemctl is-active --quiet nginx.service 2>/dev/null; then nginx_active=1; fi
	if ((apache_active == 1 && nginx_active == 1)); then
		die "Both Apache and Nginx are active. Stop neither; select and configure a single reverse proxy before installing the Mini App."
	elif ((apache_active == 1)); then
		WEB_SERVER="apache"
	elif ((nginx_active == 1)); then
		WEB_SERVER="nginx"
	else
		WEB_SERVER="nginx"
		have ss || die "Cannot safely inspect port 80; install iproute2 (the ss command) and rerun."
		if ss -ltnp 'sport = :80' 2>/dev/null | grep -q LISTEN; then
			die "Port 80 is in use by an inactive or unmanaged service. Stop neither; inspect the listener before installing."
		fi
	fi
	DETECTED_WEB_SERVER="$WEB_SERVER"
	select_proxy
}

assert_proxy_port_available() {
	local port="$1" expected="" listeners=""
	have ss || die "Cannot safely inspect port $port; install iproute2 (the ss command) and rerun."
	listeners="$(ss -H -ltnp "sport = :$port" 2>/dev/null || true)"
	[[ -n "$listeners" ]] || return 0
	if [[ "$WEB_SERVER" == apache ]]; then expected="apache2"; else expected="nginx"; fi
	if printf '%s\n' "$listeners" | awk -v expected="$expected" 'index($0, expected) == 0 { conflict = 1 } END { exit !conflict }'; then
		die "Port $port is also used by a process other than $PROXY_SERVICE. Stop neither; resolve the listener conflict first."
	fi
}

usage() {
	cat <<'USAGE'
Ultroid Manager — free beta bot + Telegram Mini App installer

Usage:
  sudo bash deploy/ultroid-manager/install-ubuntu.sh [--ref REF] [--help]

The installer uses an active Apache or Nginx reverse proxy when available; if neither is
active, it may install Nginx only when ports 80 and 443 are available. It configures
Let's Encrypt HTTPS and a localhost-only Mini App backend. DNS must already point here;
ports 80/tcp and 443/tcp must be reachable. The installer does not change DNS records.

A dedicated BotFather token and one or more numeric manager IDs are requested only on
first install. On an existing manager installation, the token, IDs, database, and beta
settings are preserved while the web panel is added/upgraded. Customer secrets are
never requested. BETA_DAYS=0 means no automatic expiry until an admin revokes access.
USAGE
}

while (($#)); do
	case "$1" in
		--ref)
			(($# >= 2)) || die "--ref needs a value"
			REF="$2"
			shift 2
			;;
		-h|--help)
			usage
			exit 0
			;;
		*) die "Unknown option: $1 (use --help)" ;;
	esac
done
[[ "$REF" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ && "$REF" != *..* ]] || die "Invalid --ref value."

if ((EUID != 0)); then
	die "Run as root, for example: sudo bash install-ubuntu.sh"
fi
have apt-get || die "This installer requires Ubuntu/Debian with apt-get."
have systemctl || die "systemd is required."
have python3 || die "Python 3 is required."
[[ -r /etc/os-release ]] || die "Cannot identify the operating system."
# shellcheck disable=SC1091
. /etc/os-release
if [[ "${ID:-}" != ubuntu && "${ID:-}" != debian && " ${ID_LIKE:-} " != *" debian "* ]]; then
	die "Only Ubuntu/Debian is supported by this installer."
fi
python3 - <<'PY' || die "Python 3.10 or newer is required."
import sys
if sys.version_info < (3, 10):
    raise SystemExit(1)
PY

detect_proxy
assert_proxy_port_available 80
assert_proxy_port_available 443

if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
	SCRIPT_DIR="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
	if [[ -f "$SCRIPT_DIR/manager_bot.py" ]]; then
		SOURCE_DIR="$SCRIPT_DIR"
	fi
fi

read_value() {
	local prompt="$1" target="$2" value=""
	[[ -r /dev/tty && -w /dev/tty ]] || die "Interactive SSH terminal required."
	printf '%s' "$prompt" >/dev/tty
	IFS= read -r value </dev/tty || die "Could not read input from terminal."
	printf -v "$target" '%s' "$value"
}

read_secret() {
	local prompt="$1" target="$2" value=""
	[[ -r /dev/tty && -w /dev/tty ]] || die "Interactive SSH terminal required."
	printf '%s' "$prompt" >/dev/tty
	IFS= read -r -s value </dev/tty || die "Could not read secret from terminal."
	printf '\n' >/dev/tty
	printf -v "$target" '%s' "$value"
}

valid_domain() {
	local domain="$1" tld="${1##*.}"
	[[ ${#domain} -le 253 && "$domain" == *.*.* ]] || return 1
	[[ "$domain" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.){2,}[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || return 1
	[[ ${#tld} -ge 2 && "$tld" =~ [A-Za-z] ]] || return 1
}

valid_admin_ids() {
	python3 - "$1" <<'PY'
import sys

try:
    ids = sys.argv[1].split(',')
    if not ids or any(not value.isascii() or not value.isdigit() or len(value) > 19 for value in ids):
        raise ValueError
    if any(not 0 < int(value) <= 9_223_372_036_854_775_807 for value in ids):
        raise ValueError
except ValueError:
    raise SystemExit(1)
PY
}

config_value() {
	local key="$1" line=""
	if [[ -r "$ENV_FILE" ]]; then
		line="$(grep -m1 -F "${key}=" "$ENV_FILE" || true)"
	fi
	printf '%s' "${line#*=}"
}

cleanup() {
	local status=$?
	[[ -z "$ENV_TMP" ]] || rm -f -- "$ENV_TMP"
	[[ -z "$SITE_TMP" ]] || rm -f -- "$SITE_TMP"
	[[ -z "$HOOK_TMP" ]] || rm -f -- "$HOOK_TMP"
	if [[ -n "$TMP_ROOT" && "$TMP_ROOT" == /tmp/iranai-manager.* ]]; then
		rm -rf -- "$TMP_ROOT"
	fi

	if ((INSTALL_COMPLETE == 0 && UPGRADE_MODE == 1)); then
		if [[ -n "$BACKUP_ROOT" && "$BACKUP_ROOT" == /tmp/iranai-manager-upgrade.* ]] && ((BACKUP_READY == 1)); then
			warn "Upgrade did not complete; restoring the previous manager files and services."
			systemctl stop "${WEB_SERVICE_NAME}.service" "${SERVICE_NAME}.service" >/dev/null 2>&1 || true
			rm -rf -- "$INSTALL_DIR"
			cp -a "$BACKUP_ROOT/install-dir" "$INSTALL_DIR"
			install -d -o root -g root -m 0755 "$CONFIG_DIR"
			cp -a "$BACKUP_ROOT/manager.env" "$ENV_FILE"
			cp -a "$BACKUP_ROOT/manager.service" "$SYSTEMD_UNIT"
			if [[ -f "$BACKUP_ROOT/manager-web.service" ]]; then
				cp -a "$BACKUP_ROOT/manager-web.service" "$WEB_SYSTEMD_UNIT"
			else
				rm -f -- "$WEB_SYSTEMD_UNIT"
			fi
			if [[ -f "$BACKUP_ROOT/proxy-site" ]]; then
				install -d -o root -g root -m 0755 "$(dirname -- "$PROXY_SITE")"
				cp -a "$BACKUP_ROOT/proxy-site" "$PROXY_SITE"
			else
				rm -f -- "$PROXY_SITE"
			fi
			if [[ -L "$BACKUP_ROOT/proxy-enabled" ]]; then
				install -d -o root -g root -m 0755 "$(dirname -- "$PROXY_ENABLED")"
				cp -a "$BACKUP_ROOT/proxy-enabled" "$PROXY_ENABLED"
			else
				rm -f -- "$PROXY_ENABLED"
			fi
			systemctl daemon-reload >/dev/null 2>&1 || true
			if proxy_configtest >/dev/null 2>&1; then proxy_reload >/dev/null 2>&1 || true; fi
			if ((OLD_BOT_ACTIVE == 1)); then systemctl start "${SERVICE_NAME}.service" >/dev/null 2>&1 || true; fi
			if ((OLD_WEB_ACTIVE == 1)); then systemctl start "${WEB_SERVICE_NAME}.service" >/dev/null 2>&1 || true; fi
		elif ((SITE_CREATED == 1 && ORIGINAL_SITE_EXISTS == 0)); then
			# The temporary ACME vhost was the only change; the old bot was never stopped.
			rm -f -- "$PROXY_ENABLED" "$PROXY_SITE"
			if proxy_configtest >/dev/null 2>&1; then proxy_reload >/dev/null 2>&1 || true; fi
		fi
	elif ((INSTALL_COMPLETE == 0)); then
		if ((BOT_UNIT_CREATED == 1 || WEB_UNIT_CREATED == 1)); then
			systemctl disable --now "${WEB_SERVICE_NAME}.service" "${SERVICE_NAME}.service" >/dev/null 2>&1 || true
		fi
		((BOT_UNIT_CREATED == 0)) || rm -f -- "$SYSTEMD_UNIT"
		((WEB_UNIT_CREATED == 0)) || rm -f -- "$WEB_SYSTEMD_UNIT"
		systemctl daemon-reload >/dev/null 2>&1 || true
		if ((USER_CREATED == 1)); then userdel "$SERVICE_USER" >/dev/null 2>&1 || true; fi
		((STATE_CREATED == 0)) || rm -rf -- "$STATE_DIR"
		((INSTALL_DIR_CREATED == 0)) || rm -rf -- "$INSTALL_DIR"
		if ((CONFIG_DIR_CREATED == 1)); then rm -rf -- "$CONFIG_DIR"; fi
		if ((SITE_CREATED == 1)); then
			rm -f -- "$PROXY_ENABLED" "$PROXY_SITE"
			if proxy_configtest >/dev/null 2>&1; then proxy_reload >/dev/null 2>&1 || true; fi
		fi
	fi

	if ((INSTALL_COMPLETE == 0 && RENEW_HOOK_CREATED == 1)); then
		rm -f -- "$RENEWAL_HOOK"
	fi
	if [[ -n "$BACKUP_ROOT" && "$BACKUP_ROOT" == /tmp/iranai-manager-upgrade.* ]]; then
		rm -rf -- "$BACKUP_ROOT"
	fi
	if ((INSTALL_COMPLETE == 0)) && [[ "$WEB_SERVER" == apache ]] && ((${#APACHE_MODULES_CREATED[@]} > 0)); then
		for module in "${APACHE_MODULES_CREATED[@]}"; do a2dismod -f "$module" >/dev/null 2>&1 || true; done
		if systemctl is-active --quiet apache2.service 2>/dev/null && apache2ctl configtest >/dev/null 2>&1; then
			systemctl reload apache2.service >/dev/null 2>&1 || true
		fi
	fi
	if ((status != 0 && INSTALL_COMPLETE == 0)); then
		warn "Installation was not completed. DNS and firewall changes (if any) may need to be checked manually."
	fi
}
trap cleanup EXIT

# Detect a complete prior manager install so upgrades preserve its token, IDs, and database.
existing_any=0
for path in "$INSTALL_DIR" "$STATE_DIR" "$CONFIG_DIR" "$ENV_FILE" "$SYSTEMD_UNIT" "$WEB_SYSTEMD_UNIT" "$NGINX_SITE" "$NGINX_ENABLED" "$APACHE_SITE" "$APACHE_ENABLED"; do
	if [[ -e "$path" || -L "$path" ]]; then existing_any=1; fi
done
service_user_exists=0
if id -u "$SERVICE_USER" >/dev/null 2>&1; then service_user_exists=1; fi
if ((existing_any == 1)); then
	if [[ -d "$INSTALL_DIR" && -d "$STATE_DIR" && -d "$CONFIG_DIR" && -f "$ENV_FILE" && -f "$SYSTEMD_UNIT" ]] && ((service_user_exists == 1)); then
		UPGRADE_MODE=1
	else
		die "A partial or unrecognized manager installation already exists. Inspect $INSTALL_DIR, $CONFIG_DIR, and systemd before continuing."
	fi
fi

if ((UPGRADE_MODE == 1)); then
	BOT_TOKEN="$(config_value MANAGER_BOT_TOKEN)"
	ADMIN_IDS="$(config_value MANAGER_ADMIN_IDS)"
	BETA_DAYS="$(config_value BETA_DAYS)"
	[[ "$BOT_TOKEN" =~ ^[0-9]{5,}:[A-Za-z0-9_-]{20,}$ ]] || die "Existing MANAGER_BOT_TOKEN is missing or invalid; inspect $ENV_FILE."
	[[ "$ADMIN_IDS" =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]] && valid_admin_ids "$ADMIN_IDS" || die "Existing MANAGER_ADMIN_IDS is missing or invalid; inspect $ENV_FILE."
	BETA_DAYS="${BETA_DAYS:-0}"
	[[ "$BETA_DAYS" =~ ^[0-9]{1,5}$ ]] && ((10#$BETA_DAYS <= 36500)) || die "Existing BETA_DAYS is malformed; inspect $ENV_FILE."
	old_url="$(config_value MINI_APP_URL)"
	old_proxy="$(config_value MINI_APP_PROXY)"
	if [[ -n "$old_url" ]]; then
		[[ "$old_url" == https://* ]] || die "Existing MINI_APP_URL is malformed; inspect $ENV_FILE."
		EXISTING_APP_DOMAIN="${old_url#https://}"
		EXISTING_APP_DOMAIN="${EXISTING_APP_DOMAIN%/}"
		valid_domain "$EXISTING_APP_DOMAIN" || die "Existing MINI_APP_URL is not a supported public subdomain."
		if [[ -n "$old_proxy" ]]; then
			[[ "$old_proxy" == nginx || "$old_proxy" == apache ]] || die "Existing MINI_APP_PROXY is invalid; inspect $ENV_FILE."
			WEB_SERVER="$old_proxy"
		elif [[ -f "$NGINX_SITE" && ! -e "$APACHE_SITE" ]]; then
			WEB_SERVER="nginx"
		elif [[ -f "$APACHE_SITE" && ! -e "$NGINX_SITE" ]]; then
			WEB_SERVER="apache"
		else
			die "Could not identify the existing Mini App reverse proxy; inspect $NGINX_SITE and $APACHE_SITE."
		fi
		[[ "$WEB_SERVER" == "$DETECTED_WEB_SERVER" ]] || die "The existing Mini App uses $WEB_SERVER, but the active proxy is $DETECTED_WEB_SERVER. Refusing to switch proxies automatically; inspect both configurations first."
		select_proxy
		[[ -f "$PROXY_SITE" && -L "$PROXY_ENABLED" && -f "$WEB_SYSTEMD_UNIT" ]] || die "Existing Mini App configuration is incomplete; inspect its reverse-proxy and systemd files."
		ORIGINAL_SITE_EXISTS=1
	elif [[ -e "$NGINX_SITE" || -e "$NGINX_ENABLED" || -e "$APACHE_SITE" || -e "$APACHE_ENABLED" || -e "$WEB_SYSTEMD_UNIT" ]]; then
		die "Mini App files exist but MINI_APP_URL is not configured; inspect the existing installation before upgrading."
	fi
	if systemctl is-active --quiet "${SERVICE_NAME}.service"; then OLD_BOT_ACTIVE=1; fi
	if systemctl is-active --quiet "${WEB_SERVICE_NAME}.service"; then OLD_WEB_ACTIVE=1; fi
	info "Existing manager detected. Bot token, admin IDs, database, and beta settings will be preserved."
else
	read_secret "Dedicated Manager Bot token from @BotFather (hidden): " BOT_TOKEN
	[[ "$BOT_TOKEN" =~ ^[0-9]{5,}:[A-Za-z0-9_-]{20,}$ ]] || die "Bot token format looks invalid."
	read_value "Your Telegram numeric user ID (additional admins comma-separated): " ADMIN_IDS
	[[ "$ADMIN_IDS" =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]] && valid_admin_ids "$ADMIN_IDS" || die "Enter positive 64-bit numeric IDs separated by commas, without spaces."
	read_value "Free beta length in days [0 = no expiry during testing]: " BETA_DAYS
	BETA_DAYS="${BETA_DAYS:-0}"
	[[ "$BETA_DAYS" =~ ^[0-9]{1,5}$ ]] || die "BETA_DAYS must be a number from 0 to 36500."
	((10#$BETA_DAYS <= 36500)) || die "BETA_DAYS must be between 0 and 36500."
fi

if ((UPGRADE_MODE == 1)) && [[ -n "$EXISTING_APP_DOMAIN" ]]; then
	read_value "Public Mini App subdomain [${EXISTING_APP_DOMAIN}]: " APP_DOMAIN
	APP_DOMAIN="${APP_DOMAIN:-$EXISTING_APP_DOMAIN}"
	[[ "$APP_DOMAIN" == "$EXISTING_APP_DOMAIN" ]] || die "Changing the hostname of an existing Mini App is not an in-place operation; keep $EXISTING_APP_DOMAIN for this upgrade."
else
	read_value "Public Mini App subdomain (for example panel.example.com): " APP_DOMAIN
fi
APP_DOMAIN="${APP_DOMAIN,,}"
valid_domain "$APP_DOMAIN" || die "Enter a valid ASCII subdomain with at least three labels, such as panel.example.com."

read_value "Email for Let's Encrypt certificate notices (optional; blank to skip): " TLS_EMAIL
if [[ -n "$TLS_EMAIL" && ! "$TLS_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,63}$ ]]; then
	die "Enter a valid email address or leave it blank."
fi

printf '\nThe installer needs a public DNS A/AAAA record for %s pointing to this server.\n' "$APP_DOMAIN"
printf 'DNS records are not created or changed by this script. Let\x27s Encrypt needs inbound HTTP (port 80); visitors need HTTPS (port 443).\n'
printf '%s, Certbot, a localhost-only Mini App backend, and both manager services will be configured.\n\n' "$WEB_SERVER"
read_value "Continue? [y/N]: " answer
[[ "$answer" =~ ^([Yy]|[Yy][Ee][Ss])$ ]] || die "Cancelled; no installation changes were made."

if ! getent ahosts "$APP_DOMAIN" >/dev/null 2>&1; then
	die "$APP_DOMAIN does not resolve yet. Add the DNS A/AAAA record, wait for propagation, and rerun the installer."
fi

if ((UPGRADE_MODE == 0)); then
	for path in "$INSTALL_DIR" "$STATE_DIR" "$ENV_FILE" "$SYSTEMD_UNIT" "$WEB_SYSTEMD_UNIT" "$PROXY_SITE" "$PROXY_ENABLED"; do
		[[ ! -e "$path" && ! -L "$path" ]] || die "$path already exists; refusing to overwrite it."
	done
	((service_user_exists == 0)) || die "System user '$SERVICE_USER' already exists; inspect the existing installation first."
fi

# A complete pre-existing manager vhost may only be reused for its own hostname.
if ((UPGRADE_MODE == 1)) && [[ -n "$EXISTING_APP_DOMAIN" ]]; then
	[[ "$APP_DOMAIN" == "$EXISTING_APP_DOMAIN" ]] || die "The existing Mini App hostname must remain unchanged during an in-place upgrade."
fi

export DEBIAN_FRONTEND=noninteractive
info "Installing Python, Certbot, and the selected reverse proxy ($WEB_SERVER)..."
apt-get update
packages=(ca-certificates git python3 certbot)
if [[ "$WEB_SERVER" == nginx ]]; then packages+=(nginx); fi
apt-get install -y --no-install-recommends "${packages[@]}"

if [[ "$WEB_SERVER" == apache ]]; then
	for module in alias proxy proxy_http headers ssl rewrite; do
		if ! a2query -m "$module" >/dev/null 2>&1; then
			a2enmod "$module" >/dev/null
			APACHE_MODULES_CREATED+=("$module")
		fi
	done
	install -d -o root -g root -m 0755 "$(dirname -- "$APACHE_ENABLED")"
else
	install -d -o root -g root -m 0755 "$(dirname -- "$NGINX_ENABLED")"
fi

if [[ -z "$SOURCE_DIR" ]]; then
	TMP_ROOT="$(mktemp -d /tmp/iranai-manager.XXXXXX)"
	info "Fetching manager and Mini App source from $REPO_URL (ref: $REF)..."
	git clone --depth 1 --filter=blob:none --sparse --branch "$REF" "$REPO_URL" "$TMP_ROOT/repo"
	git -C "$TMP_ROOT/repo" sparse-checkout set deploy/ultroid-manager
	SOURCE_DIR="$TMP_ROOT/repo/deploy/ultroid-manager"
fi
for required in manager_bot.py web_server.py web/index.html web/app.js web/style.css; do
	[[ -f "$SOURCE_DIR/$required" ]] || die "Required manager file is missing: $SOURCE_DIR/$required"
done

if have ufw && ufw status 2>/dev/null | grep -q '^Status: active'; then
	info "UFW is active; allowing HTTP-01 validation and HTTPS on ports 80 and 443."
	ufw allow 80/tcp comment 'Ultroid Manager HTTP and ACME'
	ufw allow 443/tcp comment 'Ultroid Manager HTTPS'
fi
if have firewall-cmd && firewall-cmd --state >/dev/null 2>&1; then
	info "Firewalld is active; allowing HTTP and HTTPS services."
	firewall-cmd --permanent --add-service=http
	firewall-cmd --permanent --add-service=https
	firewall-cmd --reload
fi

# Refuse to take over a hostname already configured in the selected proxy.
if [[ "$WEB_SERVER" == apache ]]; then
	check_root=/etc/apache2
else
	check_root=/etc/nginx
fi
python3 - "$APP_DOMAIN" "$PROXY_SITE" "$check_root" "$WEB_SERVER" <<'PY' || die "The selected hostname is already claimed by another $WEB_SERVER virtual host."
from pathlib import Path
import re
import sys

domain = sys.argv[1].lower()
own_site = Path(sys.argv[2])
root = Path(sys.argv[3])
server = sys.argv[4]

def overlaps(value: str) -> bool:
    name = value.strip().strip("\"").strip("'").lower().rstrip('.')
    if name == domain:
        return True
    if name.startswith('*.') and domain.endswith(name[1:]):
        return True
    if name.startswith('.') and (domain == name[1:] or domain.endswith(name)):
        return True
    return name.startswith('~') and domain in name

for path in root.rglob('*'):
    try:
        if not path.is_file() or path.resolve() == own_site.resolve():
            continue
        if path.suffix not in {'.conf', ''}:
            continue
        content = path.read_text(encoding='utf-8', errors='ignore')
    except (OSError, RuntimeError):
        continue
    for line in content.splitlines():
        if server == 'apache':
            directive = line.split('#', 1)[0].strip()
            match = re.match(r'^(?:ServerName|ServerAlias)\s+(.+)$', directive, re.I)
        else:
            match = re.match(r'\s*server_name\s+([^;]+);', line)
        if match:
            names = match.group(1).split()
            if any(overlaps(item) for item in names):
                print(f'{path}: {match.group(1)}', file=sys.stderr)
                raise SystemExit(1)
PY

install -d -o root -g root -m 0755 "$ACME_ROOT"
if [[ ! -e "$PROXY_SITE" ]]; then
	SITE_TMP="$(mktemp "$(dirname -- "$PROXY_SITE")/ultroid-manager.XXXXXX")"
	if [[ "$WEB_SERVER" == apache ]]; then
		cat >"$SITE_TMP" <<APACHE
<VirtualHost *:80>
    ServerName $APP_DOMAIN
    CustomLog /dev/null combined
    ErrorLog /var/log/apache2/ultroid-manager-error.log
    Alias /.well-known/acme-challenge/ "$ACME_ROOT/.well-known/acme-challenge/"
    <Directory "$ACME_ROOT/.well-known/acme-challenge/">
        Options None
        AllowOverride None
        Require all granted
    </Directory>
    RedirectMatch 404 ^/(?!\.well-known/acme-challenge/).*
</VirtualHost>
APACHE
	else
		cat >"$SITE_TMP" <<NGINX
server {
    listen 80;
    listen [::]:80;
    server_name $APP_DOMAIN;
    access_log off;

    location ^~ /.well-known/acme-challenge/ {
        root $ACME_ROOT;
        default_type text/plain;
        try_files \$uri =404;
    }
    location / { return 404; }
}
NGINX
	fi
	chmod 0644 "$SITE_TMP"
	mv -- "$SITE_TMP" "$PROXY_SITE"
	SITE_TMP=""
	SITE_CREATED=1
	ln -s "$PROXY_SITE" "$PROXY_ENABLED"
elif [[ ! -L "$PROXY_ENABLED" ]]; then
	die "$PROXY_ENABLED exists but is not the manager's enabled-site symlink."
fi
proxy_configtest
if [[ "$WEB_SERVER" == apache ]]; then
	if ! systemctl is-active --quiet "$PROXY_SERVICE"; then
		die "Apache stopped while preparing the Mini App; it was not started or replaced."
	fi
	proxy_reload
else
	systemctl enable "$PROXY_SERVICE"
	if systemctl is-active --quiet "$PROXY_SERVICE"; then
		proxy_reload
	else
		systemctl start "$PROXY_SERVICE"
	fi
fi
CERTBOT_ARGS=(certonly --webroot --webroot-path "$ACME_ROOT" --cert-name "$APP_DOMAIN" -d "$APP_DOMAIN" --non-interactive --agree-tos --keep-until-expiring)
if [[ -n "$TLS_EMAIL" ]]; then
	CERTBOT_ARGS+=(--email "$TLS_EMAIL")
else
	CERTBOT_ARGS+=(--register-unsafely-without-email)
fi
info "Requesting or renewing the HTTPS certificate for $APP_DOMAIN..."
certbot "${CERTBOT_ARGS[@]}"
[[ -r "/etc/letsencrypt/live/$APP_DOMAIN/fullchain.pem" && -r "/etc/letsencrypt/live/$APP_DOMAIN/privkey.pem" ]] || die "Let's Encrypt did not create the expected certificate files."

if ((UPGRADE_MODE == 1)); then
	BACKUP_ROOT="$(mktemp -d /tmp/iranai-manager-upgrade.XXXXXX)"
	cp -a "$INSTALL_DIR" "$BACKUP_ROOT/install-dir"
	cp -a "$ENV_FILE" "$BACKUP_ROOT/manager.env"
	cp -a "$SYSTEMD_UNIT" "$BACKUP_ROOT/manager.service"
	[[ ! -f "$WEB_SYSTEMD_UNIT" ]] || cp -a "$WEB_SYSTEMD_UNIT" "$BACKUP_ROOT/manager-web.service"
	if ((ORIGINAL_SITE_EXISTS == 1)); then
		cp -a "$PROXY_SITE" "$BACKUP_ROOT/proxy-site"
		cp -a "$PROXY_ENABLED" "$BACKUP_ROOT/proxy-enabled"
	fi
	BACKUP_READY=1
	systemctl stop "${WEB_SERVICE_NAME}.service" "${SERVICE_NAME}.service" >/dev/null 2>&1 || true
else
	useradd --system --create-home --home-dir "$STATE_DIR" --shell /usr/sbin/nologin --user-group "$SERVICE_USER"
	USER_CREATED=1
	STATE_CREATED=1
	install -d -o "$SERVICE_USER" -g "$SERVICE_USER" -m 0750 "$STATE_DIR"
	install -d -o root -g root -m 0755 "$INSTALL_DIR"
	INSTALL_DIR_CREATED=1
	install -d -o root -g "$SERVICE_USER" -m 0750 "$CONFIG_DIR"
	CONFIG_DIR_CREATED=1
fi

info "Installing the manager bot and Mini App files..."
install -o root -g root -m 0644 "$SOURCE_DIR/manager_bot.py" "$INSTALL_DIR/manager_bot.py"
install -o root -g root -m 0644 "$SOURCE_DIR/web_server.py" "$INSTALL_DIR/web_server.py"
install -d -o root -g root -m 0755 "$INSTALL_DIR/web"
for asset in index.html app.js style.css; do
	install -o root -g root -m 0644 "$SOURCE_DIR/web/$asset" "$INSTALL_DIR/web/$asset"
done

ENV_TMP="$(mktemp "$CONFIG_DIR/manager.env.XXXXXX")"
if ((UPGRADE_MODE == 1)); then
	awk -v mini_url="https://$APP_DOMAIN" -v mini_proxy="$WEB_SERVER" '
		BEGIN { url_found = 0; proxy_found = 0 }
		/^MINI_APP_URL=/ {
			if (!url_found) print "MINI_APP_URL=" mini_url
			url_found = 1
			next
		}
		/^MINI_APP_PROXY=/ {
			if (!proxy_found) print "MINI_APP_PROXY=" mini_proxy
			proxy_found = 1
			next
		}
		{ print }
		END {
			if (!url_found) print "MINI_APP_URL=" mini_url
			if (!proxy_found) print "MINI_APP_PROXY=" mini_proxy
		}
	' "$ENV_FILE" >"$ENV_TMP"
else
	{
		printf 'MANAGER_BOT_TOKEN=%s\n' "$BOT_TOKEN"
		printf 'MANAGER_ADMIN_IDS=%s\n' "$ADMIN_IDS"
		printf 'MANAGER_DB_PATH=%s/manager.sqlite3\n' "$STATE_DIR"
		printf 'BETA_ENABLED=true\nBETA_DAYS=%s\nPOLL_TIMEOUT=25\n' "$BETA_DAYS"
		printf 'MINI_APP_URL=https://%s\n' "$APP_DOMAIN"
		printf 'MINI_APP_PROXY=%s\n' "$WEB_SERVER"
	} >"$ENV_TMP"
fi
chown "root:$SERVICE_USER" "$ENV_TMP"
chmod 0640 "$ENV_TMP"
mv -- "$ENV_TMP" "$ENV_FILE"
ENV_TMP=""

if ((UPGRADE_MODE == 0)); then BOT_UNIT_CREATED=1; fi
cat >"$SYSTEMD_UNIT" <<UNIT
[Unit]
Description=Ultroid Free Beta Manager Bot
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$SERVICE_USER
Group=$SERVICE_USER
WorkingDirectory=$INSTALL_DIR
EnvironmentFile=$ENV_FILE
Environment=PYTHONUNBUFFERED=1
ExecStart=/usr/bin/python3 $INSTALL_DIR/manager_bot.py
Restart=on-failure
RestartSec=5
TimeoutStopSec=20
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictSUIDSGID=true
ReadWritePaths=$STATE_DIR
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6

[Install]
WantedBy=multi-user.target
UNIT
chmod 0644 "$SYSTEMD_UNIT"

if ((UPGRADE_MODE == 0)); then WEB_UNIT_CREATED=1; fi
cat >"$WEB_SYSTEMD_UNIT" <<UNIT
[Unit]
Description=Ultroid Manager Telegram Mini App backend
After=network-online.target ultroid-manager.service
Wants=network-online.target

[Service]
Type=simple
User=$SERVICE_USER
Group=$SERVICE_USER
WorkingDirectory=$INSTALL_DIR
EnvironmentFile=$ENV_FILE
Environment=PYTHONUNBUFFERED=1
Environment=WEB_BIND=127.0.0.1
Environment=WEB_PORT=$WEB_PORT
ExecStart=/usr/bin/python3 $INSTALL_DIR/web_server.py
Restart=on-failure
RestartSec=5
TimeoutStopSec=20
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictSUIDSGID=true
ReadWritePaths=$STATE_DIR
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6

[Install]
WantedBy=multi-user.target
UNIT
chmod 0644 "$WEB_SYSTEMD_UNIT"

SITE_TMP="$(mktemp "$(dirname -- "$PROXY_SITE")/ultroid-manager.XXXXXX")"
if [[ "$WEB_SERVER" == apache ]]; then
	cat >"$SITE_TMP" <<APACHE
<VirtualHost *:80>
    ServerName $APP_DOMAIN
    CustomLog /dev/null combined
    ErrorLog /var/log/apache2/ultroid-manager-error.log
    Alias /.well-known/acme-challenge/ "$ACME_ROOT/.well-known/acme-challenge/"
    <Directory "$ACME_ROOT/.well-known/acme-challenge/">
        Options None
        AllowOverride None
        Require all granted
    </Directory>
    RewriteEngine On
    RewriteCond %{REQUEST_URI} !^/\.well-known/acme-challenge/
    RewriteRule ^ https://$APP_DOMAIN%{REQUEST_URI} [R=301,L]
</VirtualHost>

<VirtualHost *:443>
    ServerName $APP_DOMAIN
    CustomLog /dev/null combined
    ErrorLog /var/log/apache2/ultroid-manager-error.log
    SSLEngine on
    SSLCertificateFile /etc/letsencrypt/live/$APP_DOMAIN/fullchain.pem
    SSLCertificateKeyFile /etc/letsencrypt/live/$APP_DOMAIN/privkey.pem
    SSLProtocol all -SSLv3 -TLSv1 -TLSv1.1
    Header always set Strict-Transport-Security "max-age=31536000"
    Header always set X-Content-Type-Options "nosniff"
    Header always set Referrer-Policy "no-referrer"
    LimitRequestBody 16384
    ProxyRequests Off
    ProxyPreserveHost On
    RequestHeader set X-Forwarded-Proto "https"
    ProxyPass / http://127.0.0.1:$WEB_PORT/ connectiontimeout=5 timeout=30 retry=0
    ProxyPassReverse / http://127.0.0.1:$WEB_PORT/
</VirtualHost>
APACHE
else
	cat >"$SITE_TMP" <<NGINX
server {
    listen 80;
    listen [::]:80;
    server_name $APP_DOMAIN;
    access_log off;

    location ^~ /.well-known/acme-challenge/ {
        root $ACME_ROOT;
        default_type text/plain;
        try_files \$uri =404;
    }
    location / { return 301 https://$APP_DOMAIN\$request_uri; }
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name $APP_DOMAIN;
    access_log off;

    ssl_certificate /etc/letsencrypt/live/$APP_DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$APP_DOMAIN/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:ultroid_manager_tls:10m;
    ssl_session_timeout 1d;
    server_tokens off;
    client_max_body_size 16k;

    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "no-referrer" always;

    location / {
        proxy_pass http://127.0.0.1:$WEB_PORT;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_set_header X-Forwarded-Proto https;
        proxy_connect_timeout 5s;
        proxy_read_timeout 30s;
        proxy_send_timeout 30s;
    }
}
NGINX
fi
chmod 0644 "$SITE_TMP"
mv -- "$SITE_TMP" "$PROXY_SITE"
SITE_TMP=""
SITE_CREATED=1
proxy_configtest

systemctl daemon-reload
systemctl enable --now "${SERVICE_NAME}.service" "${WEB_SERVICE_NAME}.service"
sleep 2
if ! systemctl is-active --quiet "${SERVICE_NAME}.service"; then
	journalctl -u "${SERVICE_NAME}.service" --no-pager -n 40 >&2 || true
	die "Manager bot did not start. Check the BotFather token, webhook status, and service log."
fi
if ! systemctl is-active --quiet "${WEB_SERVICE_NAME}.service"; then
	journalctl -u "${WEB_SERVICE_NAME}.service" --no-pager -n 40 >&2 || true
	die "Mini App backend did not start. Check its service log."
fi
python3 - <<PY || die "Mini App backend health check failed on localhost:$WEB_PORT."
import urllib.request
with urllib.request.urlopen('http://127.0.0.1:$WEB_PORT/healthz', timeout=3) as response:
    if response.status != 200:
        raise SystemExit(1)
PY
proxy_reload
install -d -o root -g root -m 0755 "$RENEWAL_HOOK_DIR"
if [[ -e "$RENEWAL_HOOK" || -L "$RENEWAL_HOOK" ]]; then
	[[ -f "$RENEWAL_HOOK" && ! -L "$RENEWAL_HOOK" ]] || die "Unexpected Certbot deploy hook exists at $RENEWAL_HOOK."
	grep -Fq "/usr/bin/systemctl reload $PROXY_SERVICE" "$RENEWAL_HOOK" || die "A different hook already exists at $RENEWAL_HOOK; inspect it before continuing."
else
	HOOK_TMP="$(mktemp "${RENEWAL_HOOK_DIR}/ultroid-manager-reload.XXXXXX")"
	printf '#!/bin/sh\nexec /usr/bin/systemctl reload %s\n' "$PROXY_SERVICE" >"$HOOK_TMP"
	chmod 0750 "$HOOK_TMP"
	mv -- "$HOOK_TMP" "$RENEWAL_HOOK"
	HOOK_TMP=""
	RENEW_HOOK_CREATED=1
fi
systemctl enable --now certbot.timer

unset BOT_TOKEN
INSTALL_COMPLETE=1
printf '\nUltroid Manager and Mini App are active.\n'
printf '  Mini App: https://%s\n' "$APP_DOMAIN"
printf '  Bot:      sudo systemctl status %s\n' "$SERVICE_NAME"
printf '  Web:      sudo systemctl status %s\n' "$WEB_SERVICE_NAME"
printf '  Logs:     sudo journalctl -u %s -u %s -f\n' "$SERVICE_NAME" "$WEB_SERVICE_NAME"
printf '  Config:   sudoedit %s\n' "$ENV_FILE"
printf '  Proxy:    %s\n' "$PROXY_SERVICE"
if [[ "$WEB_SERVER" == apache ]]; then
	printf '  Check:    sudo apache2ctl configtest && sudo systemctl reload apache2\n'
else
	printf '  Check:    sudo nginx -t && sudo systemctl reload nginx\n'
fi
printf '  TLS:      automatic renewal is enabled by certbot.timer\n'
printf '  Admin:    /admin, /stats, /users, /grant, /revoke, /beta on|off and the persistent keyboard\n'
printf '  Users:    /start, /trial, /status, /id, /help and the persistent keyboard\n'
printf 'Customer sessions, passwords, login codes, and BotFather tokens are not collected.\n'
printf 'The beta manager does not yet provision or run customer UserBot instances.\n'
