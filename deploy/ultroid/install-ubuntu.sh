#!/usr/bin/env bash
# Secure, first-install deployment for the Ultroid Telegram userbot on Ubuntu.
# Source is copied from this repository (src/ultroid); no third-party installer is run.
set -Eeuo pipefail
umask 077

SERVICE_USER="ultroid"
SERVICE_NAME="ultroid"
INSTALL_DIR="/opt/ultroid"
CONFIG_DIR="/etc/ultroid"
ENV_FILE="${CONFIG_DIR}/ultroid.env"
SYSTEMD_UNIT="/etc/systemd/system/${SERVICE_NAME}.service"
REPO_URL="https://github.com/PersianGulf00/IRANAI.git"
REF="${ULTROID_REF:-main}"
DOMAIN=""
DOMAIN_SET=0
SKIP_OPTIONAL=0
ASSUME_YES=0
SCRIPT_DIR=""
REPO_ROOT=""
SOURCE_DIR=""
OPS_DIR=""
TMP_ROOT=""
SESSION_FILE=""
ENV_TMP=""
INSTALL_STARTED=0
CREATED_USER=0
CREATED_ENV=0
CREATED_UNIT=0

info() { printf '[info] %s\n' "$*"; }
warn() { printf '[warn] %s\n' "$*" >&2; }
ok()   { printf '[ ok ] %s\n' "$*"; }
die()  { printf '[fail] %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

usage() {
	cat <<'USAGE'
Ultroid — Ubuntu installer

Usage:
  sudo bash deploy/ultroid/install-ubuntu.sh [options]

Options:
  --domain FQDN          Informational only; no DNS, Nginx, or HTTPS is configured
  --ref REF              Git branch/tag used when source is fetched (default: main)
  --skip-optional-deps   Install core requirements only; media plugins may be unavailable
  -y, --yes              Skip the final confirmation (credentials are still prompted)
  -h, --help             Show this help

The installer prompts for Telegram API credentials, a BotFather token, and either an
existing Telethon StringSession or the login details to generate one locally.
Ultroid is an MTProto userbot, not a website; no ports, Nginx, DNS, or TLS are changed.
USAGE
}

parse_args() {
	while (($#)); do
		case "$1" in
			--domain)
				(($# >= 2)) || die "--domain needs a value"
				DOMAIN="$2"; DOMAIN_SET=1; shift 2 ;;
			--ref)
				(($# >= 2)) || die "--ref needs a value"
				REF="$2"; shift 2 ;;
			--skip-optional-deps) SKIP_OPTIONAL=1; shift ;;
			-y|--yes) ASSUME_YES=1; shift ;;
			-h|--help) usage; exit 0 ;;
			*) die "Unknown option: $1 (use --help)" ;;
		esac
	done
}

read_value() {
	local prompt="$1" target="$2" value=""
	[[ -r /dev/tty && -w /dev/tty ]] || die "Interactive terminal required; run this from an SSH terminal."
	printf '%s' "$prompt" >/dev/tty
	IFS= read -r value </dev/tty || die "Could not read input from terminal."
	printf -v "$target" '%s' "$value"
}

read_secret() {
	local prompt="$1" target="$2" value=""
	[[ -r /dev/tty && -w /dev/tty ]] || die "Interactive terminal required; run this from an SSH terminal."
	printf '%s' "$prompt" >/dev/tty
	IFS= read -r -s value </dev/tty || die "Could not read secret from terminal."
	printf '\n' >/dev/tty
	printf -v "$target" '%s' "$value"
}

confirm() {
	((ASSUME_YES)) && return 0
	local answer=""
	read_value "Continue and install Ultroid? [y/N]: " answer
	[[ "$answer" =~ ^([Yy]|[Yy][Ee][Ss])$ ]] || die "Cancelled; no installation changes were made."
}

validate_domain() {
	local value="$1"
	[[ "$value" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]
}

validate_session() {
	local value="$1"
	# Telethon StringSession is URL-safe base64-like text. Disallow whitespace and shell syntax.
	[[ ${#value} -ge 100 && "$value" =~ ^[A-Za-z0-9_+/-]+=*$ ]]
}

cleanup() {
	local rc=$?
	if ((rc != 0 && INSTALL_STARTED)); then
		warn "Install failed; cleaning up only the first-install files created by this run."
		systemctl disable --now "${SERVICE_NAME}.service" >/dev/null 2>&1 || true
		((CREATED_UNIT)) && rm -f -- "$SYSTEMD_UNIT" || true
		((CREATED_ENV)) && rm -f -- "$ENV_FILE" || true
		[[ -n "$ENV_TMP" ]] && rm -f -- "$ENV_TMP" || true
		if [[ -f "$INSTALL_DIR/.iranai-ultroid-managed" ]]; then
			rm -rf -- "$INSTALL_DIR"
		fi
		if ((CREATED_USER)); then
			userdel "$SERVICE_USER" >/dev/null 2>&1 || true
		fi
		systemctl daemon-reload >/dev/null 2>&1 || true
	fi
	if [[ -n "$TMP_ROOT" && "$TMP_ROOT" == /tmp/iranai-ultroid.* ]]; then
		rm -rf -- "$TMP_ROOT"
	fi
}

parse_args "$@"
[[ "$REF" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ && "$REF" != *..* ]] || die "Invalid --ref value."

if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
	SCRIPT_DIR="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
	candidate_root="$(cd -- "$SCRIPT_DIR/../.." 2>/dev/null && pwd -P || true)"
	if [[ -n "$candidate_root" && -f "$candidate_root/src/ultroid/pyUltroid/__init__.py" ]]; then
		REPO_ROOT="$candidate_root"
		SOURCE_DIR="$REPO_ROOT/src/ultroid"
		OPS_DIR="$REPO_ROOT/deploy/ultroid"
	fi
fi

if ((EUID != 0)); then
	die "Run as root, for example: sudo bash deploy/ultroid/install-ubuntu.sh"
fi
have apt-get || die "This installer requires Ubuntu/Debian with apt-get."
have systemctl || die "systemd is required on the target Ubuntu server."
[[ -r /etc/os-release ]] || die "Cannot identify the operating system."
# shellcheck disable=SC1091
. /etc/os-release
if [[ "${ID:-}" != ubuntu && " ${ID_LIKE:-} " != *" debian "* ]]; then
	warn "This script is intended for Ubuntu; continuing because apt-get is available."
fi

[[ ! -e "$INSTALL_DIR" ]] || die "$INSTALL_DIR already exists; refusing to overwrite or delete existing files."
[[ ! -e "$ENV_FILE" ]] || die "$ENV_FILE already exists; refusing to overwrite existing credentials."
[[ ! -e "$SYSTEMD_UNIT" ]] || die "$SYSTEMD_UNIT already exists; refusing to overwrite an existing service."
! id -u "$SERVICE_USER" >/dev/null 2>&1 || die "System user '$SERVICE_USER' already exists; inspect the existing installation first."

if ((!DOMAIN_SET)); then
	read_value "Optional domain (not used by this Telegram userbot; Enter to skip): " DOMAIN
fi
if [[ -n "$DOMAIN" ]] && ! validate_domain "$DOMAIN"; then
	die "Invalid FQDN. Use a hostname such as bot.example.com, or leave it blank."
fi

cat <<'NOTICE'

Ultroid is a Telegram userbot: it logs into a real Telegram account using MTProto.
It does not serve a website. A domain will not be connected to it, and this installer
will not configure Nginx/HTTPS or open any inbound ports.
NOTICE
if [[ -n "$DOMAIN" ]]; then
	info "Domain received: $DOMAIN (informational only; no DNS or TLS changes will be made)."
else
	info "No domain selected; that is normal for this userbot."
fi

while :; do
	read_value "Telegram API_ID (from my.telegram.org): " API_ID
	[[ "$API_ID" =~ ^[1-9][0-9]{0,11}$ ]] && break
	warn "API_ID must be a positive integer."
done
while :; do
	read_secret "Telegram API_HASH (hidden): " API_HASH
	[[ "$API_HASH" =~ ^[A-Fa-f0-9]{32}$ ]] && break
	warn "API_HASH must be 32 hexadecimal characters."
done

cat <<'TOKEN_NOTICE'

Enter a BotFather token for Ultroid's assistant bot. This installer requires one so the
userbot will not silently send /newbot commands to @BotFather on your behalf.
TOKEN_NOTICE
while :; do
	read_secret "BOT_TOKEN from @BotFather (hidden): " BOT_TOKEN
	[[ "$BOT_TOKEN" =~ ^[0-9]{5,}:[A-Za-z0-9_-]{20,}$ ]] && break
	warn "BOT_TOKEN format looks invalid; create/copy it from @BotFather."
done

read_value "Do you already have a Telethon StringSession? [y/N]: " HAS_SESSION
case "$HAS_SESSION" in
	[Yy]|[Yy][Ee][Ss])
		read_secret "Paste the StringSession (hidden): " SESSION
		validate_session "$SESSION" || die "The session string format looks invalid; no system changes were made."
		SESSION_MODE="provided"
		;;
	[Nn]|[Nn][Oo]|"") SESSION_MODE="generate" ;;
	*) die "Answer y or n." ;;
esac

info "Install location: $INSTALL_DIR"
info "systemd service: ${SERVICE_NAME}.service (runs as the unprivileged '$SERVICE_USER' user)"
info "Database: local file; no Redis/MongoDB service will be installed."
if ((SKIP_OPTIONAL)); then
	info "Optional media/plugin dependencies: skipped."
else
	info "Optional media/plugin dependencies: included (first install can take several minutes)."
fi
confirm

trap cleanup EXIT

info "Installing Ubuntu packages..."
export DEBIAN_FRONTEND=noninteractive
apt-get update
APT_PACKAGES=(ca-certificates curl git python3 python3-venv python3-pip python3-dev build-essential libffi-dev libssl-dev libjpeg-dev zlib1g-dev libpng-dev libwebp-dev ffmpeg)
if have apt-cache && apt-cache show mediainfo >/dev/null 2>&1; then
	APT_PACKAGES+=(mediainfo)
else
	warn "The 'mediainfo' package is unavailable in current apt sources; its plugin may be limited."
fi
apt-get install -y --no-install-recommends "${APT_PACKAGES[@]}"

python3 - <<'PY' || die "Python 3.10 or newer is required."
import sys
if sys.version_info < (3, 10):
    raise SystemExit(1)
PY

if [[ -z "$SOURCE_DIR" || ! -f "$SOURCE_DIR/requirements.txt" || ! -f "$OPS_DIR/session_wizard.py" ]]; then
	TMP_ROOT="$(mktemp -d /tmp/iranai-ultroid.XXXXXX)"
	info "Fetching Ultroid source from $REPO_URL (ref: $REF)..."
	git clone --depth 1 --filter=blob:none --sparse --branch "$REF" "$REPO_URL" "$TMP_ROOT/repo"
	git -C "$TMP_ROOT/repo" sparse-checkout set src/ultroid deploy/ultroid
	SOURCE_DIR="$TMP_ROOT/repo/src/ultroid"
	OPS_DIR="$TMP_ROOT/repo/deploy/ultroid"
fi
[[ -f "$SOURCE_DIR/pyUltroid/__init__.py" ]] || die "Ultroid source was not found at the expected repository path."
[[ -f "$SOURCE_DIR/resources/startup/optional-requirements.txt" ]] || die "Ultroid dependency manifest is missing."
[[ -f "$OPS_DIR/session_wizard.py" ]] || die "The local session wizard is missing."

info "Creating the dedicated system account and copying the source..."
INSTALL_STARTED=1
useradd --system --create-home --home-dir "$INSTALL_DIR" --shell /usr/sbin/nologin --user-group "$SERVICE_USER"
CREATED_USER=1
touch "$INSTALL_DIR/.iranai-ultroid-managed"
cp -a "$SOURCE_DIR/." "$INSTALL_DIR/"
install -m 0644 "$OPS_DIR/session_wizard.py" "$INSTALL_DIR/.session-wizard.py"
chown -R "$SERVICE_USER:$SERVICE_USER" "$INSTALL_DIR"

VENV="$INSTALL_DIR/venv"
runuser -u "$SERVICE_USER" -- python3 -m venv "$VENV"
runuser -u "$SERVICE_USER" -- "$VENV/bin/python" -m pip install --disable-pip-version-check --no-cache-dir --upgrade pip wheel setuptools
runuser -u "$SERVICE_USER" -- "$VENV/bin/python" -m pip install --disable-pip-version-check --no-cache-dir -r "$INSTALL_DIR/requirements.txt"
# Ultroid uses localdb.json when no external database is configured; install it up front
# so the bot never tries to install Python packages at runtime.
runuser -u "$SERVICE_USER" -- "$VENV/bin/python" -m pip install --disable-pip-version-check --no-cache-dir localdb.json
if ((!SKIP_OPTIONAL)); then
	runuser -u "$SERVICE_USER" -- "$VENV/bin/python" -m pip install --disable-pip-version-check --no-cache-dir -r "$INSTALL_DIR/resources/startup/optional-requirements.txt"
fi

SESSION_FILE="$(mktemp "$INSTALL_DIR/.session-bootstrap.XXXXXX")"
chmod 0600 "$SESSION_FILE"
if [[ "$SESSION_MODE" == provided ]]; then
	printf '%s' "$SESSION" >"$SESSION_FILE"
	unset SESSION
else
	info "Starting Telegram's official login flow locally. Phone, login code and 2FA prompts are hidden."
	if ! API_ID="$API_ID" API_HASH="$API_HASH" ULTROID_INSTALL_DIR="$INSTALL_DIR" \
		"$VENV/bin/python" "$INSTALL_DIR/.session-wizard.py" "$SESSION_FILE"; then
		die "Could not create a Telethon session. Check the login prompt/network and rerun after fixing the issue."
	fi
fi
SESSION_CHECK="$(<"$SESSION_FILE")"
if ! validate_session "$SESSION_CHECK"; then
	unset SESSION_CHECK
	die "The generated/provided session string did not pass validation."
fi
unset SESSION_CHECK
chown root:root "$SESSION_FILE"
chmod 0600 "$SESSION_FILE"

info "Writing private credentials and systemd service..."
install -d -o root -g "$SERVICE_USER" -m 0750 "$CONFIG_DIR"
ENV_TMP="$(mktemp "$CONFIG_DIR/ultroid.env.XXXXXX")"
{
	printf 'API_ID=%s\n' "$API_ID"
	printf 'API_HASH=%s\n' "$API_HASH"
	printf 'BOT_TOKEN=%s\n' "$BOT_TOKEN"
	printf 'ADDONS=False\nVCBOT=False\n'
	printf 'GOOGLE_API_KEY=\nGOOGLE_CX=\n'
	printf 'SESSION='
	cat "$SESSION_FILE"
	printf '\n'
} >"$ENV_TMP"
chown "root:$SERVICE_USER" "$ENV_TMP"
chmod 0640 "$ENV_TMP"
mv -- "$ENV_TMP" "$ENV_FILE"
ENV_TMP=""
CREATED_ENV=1
rm -f -- "$SESSION_FILE" "$INSTALL_DIR/.session-wizard.py"
SESSION_FILE=""
unset BOT_TOKEN API_HASH API_ID

cat >"$SYSTEMD_UNIT" <<UNIT
[Unit]
Description=Ultroid Telegram UserBot
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=120
StartLimitBurst=5

[Service]
Type=simple
User=$SERVICE_USER
Group=$SERVICE_USER
WorkingDirectory=$INSTALL_DIR
EnvironmentFile=$ENV_FILE
Environment=HOME=$INSTALL_DIR
Environment=PYTHONUNBUFFERED=1
ExecStart=$INSTALL_DIR/venv/bin/python -m pyUltroid
Restart=on-failure
RestartSec=10
TimeoutStartSec=90
TimeoutStopSec=45
KillSignal=SIGINT
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
ReadWritePaths=$INSTALL_DIR
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6

[Install]
WantedBy=multi-user.target
UNIT
chmod 0644 "$SYSTEMD_UNIT"
CREATED_UNIT=1

systemctl daemon-reload
systemctl enable --now "${SERVICE_NAME}.service"
sleep 2
if ! systemctl is-active --quiet "${SERVICE_NAME}.service"; then
	journalctl -u "${SERVICE_NAME}.service" --no-pager -n 40 >&2 || true
	die "Ultroid service did not remain active. See the log above and fix the displayed Telegram/dependency error."
fi

INSTALL_STARTED=0
ok "Ultroid is installed and enabled as a systemd service."
printf '\n%s\n' "Status:  sudo systemctl status ${SERVICE_NAME}" \
	"Logs:    sudo journalctl -u ${SERVICE_NAME} -f" \
	"Restart: sudo systemctl restart ${SERVICE_NAME}" \
	"Config:  sudoedit ${ENV_FILE}" \
	"Source:  ${INSTALL_DIR}" \
	"No inbound ports were opened; the supplied domain was not configured."
