#!/usr/bin/env bash
# Install the Ultroid free-beta management bot on Ubuntu/Debian.
# This service manages access records only; it does not provision customer UserBots.
set -Eeuo pipefail
umask 077

SERVICE_USER="ultroid-manager"
SERVICE_NAME="ultroid-manager"
INSTALL_DIR="/opt/ultroid-manager"
STATE_DIR="/var/lib/ultroid-manager"
CONFIG_DIR="/etc/ultroid-manager"
ENV_FILE="${CONFIG_DIR}/manager.env"
SYSTEMD_UNIT="/etc/systemd/system/${SERVICE_NAME}.service"
REPO_URL="https://github.com/PersianGulf00/IRANAI.git"
REF="${ULTROID_MANAGER_REF:-main}"
SOURCE_DIR=""
TMP_ROOT=""
ENV_TMP=""
BOT_TOKEN=""
ADMIN_IDS=""
BETA_DAYS="0"
answer=""

info() { printf '[info] %s\n' "$*"; }
warn() { printf '[warn] %s\n' "$*" >&2; }
die() { printf '[fail] %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

usage() {
	cat <<'USAGE'
Ultroid Manager — free beta management bot installer

Usage:
  sudo bash deploy/ultroid-manager/install-ubuntu.sh [--ref REF] [--help]

The installer asks for a dedicated BotFather token and one or more numeric admin IDs.
Beta access is free. BETA_DAYS=0 means no automatic expiry until an admin revokes it.
This version stores Telegram IDs and access status only; it does not accept customer
BotFather tokens, MTProto StringSessions, phone numbers, login codes, or passwords.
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
[[ -r /etc/os-release ]] || die "Cannot identify the operating system."
# shellcheck disable=SC1091
. /etc/os-release
if [[ "${ID:-}" != ubuntu && "${ID:-}" != debian && " ${ID_LIKE:-} " != *" debian "* ]]; then
	die "Only Ubuntu/Debian is supported by this installer."
fi

[[ ! -e "$INSTALL_DIR" ]] || die "$INSTALL_DIR already exists; refusing to overwrite it."
[[ ! -e "$ENV_FILE" ]] || die "$ENV_FILE already exists; refusing to overwrite it."
[[ ! -e "$SYSTEMD_UNIT" ]] || die "$SYSTEMD_UNIT already exists; refusing to overwrite it."
! id -u "$SERVICE_USER" >/dev/null 2>&1 || die "System user '$SERVICE_USER' already exists; inspect the existing installation first."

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

cleanup() {
	[[ -z "$ENV_TMP" ]] || rm -f -- "$ENV_TMP"
	if [[ -n "$TMP_ROOT" && "$TMP_ROOT" == /tmp/iranai-manager.* ]]; then
		rm -rf -- "$TMP_ROOT"
	fi
}
trap cleanup EXIT

read_secret "Dedicated Manager Bot token from @BotFather (hidden): " BOT_TOKEN
[[ "$BOT_TOKEN" =~ ^[0-9]{5,}:[A-Za-z0-9_-]{20,}$ ]] || die "Bot token format looks invalid."
read_value "Your Telegram numeric user ID (additional admins comma-separated): " ADMIN_IDS
[[ "$ADMIN_IDS" =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]] || die "Enter positive numeric IDs separated by commas, without spaces."
read_value "Free beta length in days [0 = no expiry during testing]: " BETA_DAYS
BETA_DAYS="${BETA_DAYS:-0}"
[[ "$BETA_DAYS" =~ ^[0-9]{1,5}$ ]] || die "BETA_DAYS must be a number from 0 to 36500."
((10#$BETA_DAYS <= 36500)) || die "BETA_DAYS must be between 0 and 36500."

printf '\nThis will install a Telegram polling bot (no inbound port/domain required):\n'
printf '  Service: %s.service\n  Files:   %s\n  State:   %s\n  Beta:    %s days\n\n' \
	"$SERVICE_NAME" "$INSTALL_DIR" "$STATE_DIR" "$BETA_DAYS"
read_value "Continue? [y/N]: " answer
[[ "$answer" =~ ^([Yy]|[Yy][Ee][Ss])$ ]] || die "Cancelled; no installation changes were made."

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends ca-certificates git python3
python3 - <<'PY' || die "Python 3.10 or newer is required."
import sys
if sys.version_info < (3, 10):
    raise SystemExit(1)
PY

if [[ -z "$SOURCE_DIR" ]]; then
	TMP_ROOT="$(mktemp -d /tmp/iranai-manager.XXXXXX)"
	info "Fetching the manager bot from $REPO_URL (ref: $REF)..."
	git clone --depth 1 --filter=blob:none --sparse --branch "$REF" "$REPO_URL" "$TMP_ROOT/repo"
	git -C "$TMP_ROOT/repo" sparse-checkout set deploy/ultroid-manager
	SOURCE_DIR="$TMP_ROOT/repo/deploy/ultroid-manager"
fi
[[ -f "$SOURCE_DIR/manager_bot.py" ]] || die "Manager bot source was not found."

info "Creating the isolated service account and files..."
useradd --system --create-home --home-dir "$STATE_DIR" --shell /usr/sbin/nologin --user-group "$SERVICE_USER"
install -d -o "$SERVICE_USER" -g "$SERVICE_USER" -m 0750 "$STATE_DIR"
install -d -o root -g root -m 0755 "$INSTALL_DIR"
install -o root -g root -m 0644 "$SOURCE_DIR/manager_bot.py" "$INSTALL_DIR/manager_bot.py"
install -d -o root -g "$SERVICE_USER" -m 0750 "$CONFIG_DIR"
ENV_TMP="$(mktemp "$CONFIG_DIR/manager.env.XXXXXX")"
{
	printf 'MANAGER_BOT_TOKEN=%s\n' "$BOT_TOKEN"
	printf 'MANAGER_ADMIN_IDS=%s\n' "$ADMIN_IDS"
	printf 'MANAGER_DB_PATH=%s/manager.sqlite3\n' "$STATE_DIR"
	printf 'BETA_ENABLED=true\nBETA_DAYS=%s\nPOLL_TIMEOUT=25\n' "$BETA_DAYS"
} >"$ENV_TMP"
chown "root:$SERVICE_USER" "$ENV_TMP"
chmod 0640 "$ENV_TMP"
mv -- "$ENV_TMP" "$ENV_FILE"
ENV_TMP=""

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

systemctl daemon-reload
systemctl enable --now "${SERVICE_NAME}.service"
sleep 2
if ! systemctl is-active --quiet "${SERVICE_NAME}.service"; then
	journalctl -u "${SERVICE_NAME}.service" --no-pager -n 40 >&2 || true
	die "Manager bot did not start. Check the BotFather token, webhook status, and service log."
fi

unset BOT_TOKEN
printf '\nManager bot is active.\n'
printf '  Status: sudo systemctl status %s\n' "$SERVICE_NAME"
printf '  Logs:   sudo journalctl -u %s -f\n' "$SERVICE_NAME"
printf '  Config: sudoedit %s\n' "$ENV_FILE"
printf '  Admin commands: /admin, /stats, /users, /grant, /revoke, /beta on|off\n'
printf '  User commands: /start, /trial, /status, /id, /help\n'
printf 'This beta manager does not yet provision customer UserBot instances or include a Mini App.\n'
