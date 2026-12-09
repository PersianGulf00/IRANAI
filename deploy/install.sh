#!/usr/bin/env bash
# =============================================================================
#  Open WebUI 0.14.0 — Universal VPS installer
#
#  Works on: Ubuntu / Debian / CentOS / Rocky / AlmaLinux / Fedora
#            amd64 + arm64  (Oracle Cloud ARM, Hetzner, Contabo, Vultr, ...)
#  Modes:    docker (default) | native (systemd + Python venv) | baota (BT Panel)
#
#  Usage:
#    bash install.sh                     # interactive install (docker)
#    bash install.sh --domain ai.example.com --email me@example.com
#    bash install.sh --mode baota
#    bash install.sh --with-ollama --ollama-model llama3.2:3b
#    bash install.sh --mode native --domain ai.example.com --email me@example.com
#    bash install.sh upgrade | backup | status | logs | uninstall --purge
#
#  Repo: https://github.com/PersianGulf00/IRANAI
# =============================================================================
set -Eeuo pipefail

# ---------------------------------------------------------------- constants --
APP_TITLE="Open WebUI"
OWUI_VERSION="${OWUI_VERSION:-v0.14.0}"          # docker image tag / pip version
SUPPORTED_PY_MIN="3.11"

INSTALL_DIR="${OWUI_INSTALL_DIR:-/opt/open-webui}"
DATA_DIR="${OWUI_DATA_DIR:-/var/lib/open-webui}"
NATIVE_ENV="/etc/open-webui/open-webui.env"
SYSTEMD_UNIT="/etc/systemd/system/open-webui.service"
BACKUP_DIR="${OWUI_BACKUP_DIR:-/var/backups/open-webui}"
NGINX_SITE="/etc/nginx/conf.d/open-webui.conf"
BAOTA_PANEL_DIR="/www/server/panel"
BAOTA_VHOST="$BAOTA_PANEL_DIR/vhost/nginx/open-webui.conf"

ENV_FILE=""
COMPOSE_FILE=""
DRY_ROOT=""
TAG=""
WHAT_COMPOSE=""

# ------------------------------------------------------------------ defaults --
MODE="auto"
DOMAIN=""
EMAIL=""
TLS="auto"
PORT="8080"
BIND="auto"
WITH_OLLAMA=0
OLLAMA_MODEL=""
OLLAMA_DIR=""
WITH_PG=0
WITH_REDIS=0
GPU=0
REGISTRY_MIRRORS=""
PIP_INDEX=""
HF_MIRROR=0
SOURCE_DIR=""
TIMEZONE=""
LOCK_SIGNUP=0
SWAP_SIZE="2G"
NO_SWAP=0
ASSUME_YES=0
DRY_RUN=0
PURGE=0
FORCE=0
BACKUP_FILE=""
COMMAND="install"
BAOTA=0
USE_PROXY=0
OS_ID=""
OS_VER=""
PKG=""
ARCH=""
USER_IMAGE=""

# ------------------------------------------------------------------- output --
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
	C_R=$(printf '\033[0m'); C_B=$(printf '\033[1m'); C_G=$(printf '\033[32m')
	C_Y=$(printf '\033[33m'); C_RD=$(printf '\033[31m'); C_C=$(printf '\033[36m')
else
	C_R=""; C_B=""; C_G=""; C_Y=""; C_RD=""; C_C=""
fi

say()  { printf '%s\n' "$*"; }
info() { printf '%s[..]%s %s\n' "$C_C" "$C_R" "$*"; }
ok()   { printf '%s[ok]%s %s\n' "$C_G" "$C_R" "$*"; }
warn() { printf '%s[!!]%s %s\n' "$C_Y" "$C_R" "$*" >&2; }
die()  { printf '%s[xx]%s %s\n' "$C_RD" "$C_R" "$*" >&2; exit 1; }
step() { printf '\n%s==> %s%s\n' "$C_B" "$*" "$C_R"; }
hr()   { printf '%s\n' "------------------------------------------------------------"; }

confirm() {
	local a=""
	[ "$ASSUME_YES" = 1 ] && return 0
	[ "$DRY_RUN" = 1 ] && return 0
	if [ ! -t 0 ]; then info "Non-interactive shell — proceeding."; return 0; fi
	printf '%sProceed? [y/N]%s ' "$C_B" "$C_R"
	read -r a || true
	case "$a" in y|Y|yes|YES) return 0 ;; *) die "Cancelled." ;; esac
}

have() { command -v "$1" >/dev/null 2>&1; }

# Execute, or just print in dry-run mode.
run() {
	if [ "$DRY_RUN" = 1 ]; then
		printf '     [dry-run] %s\n' "$*"
		return 0
	fi
	"$@"
}

# Map an absolute path into the dry-run sandbox.
target() {
	if [ "$DRY_RUN" = 1 ]; then
		printf '%s%s' "$DRY_ROOT" "$1"
	else
		printf '%s' "$1"
	fi
}

mdir() {
	local p
	p="$(target "$1")"
	if [ "$DRY_RUN" = 1 ]; then
		mkdir -p "$p" 2>/dev/null || true
		printf '     [dry-run] mkdir -p %s\n' "${p#"$DRY_ROOT"}"
		return 0
	fi
	mkdir -p "$p"
}

# Write stdin to a file (dry-run: under $DRY_ROOT).
wfile() {
	local p
	p="$(target "$1")"
	mkdir -p "$(dirname "$p")" 2>/dev/null || true
	cat >"$p"
	if [ "$DRY_RUN" = 1 ]; then
		printf '     [dry-run] wrote %s\n' "${p#"$DRY_ROOT"}"
	fi
}

# --------------------------------------------------------------------- usage --
usage() {
	cat <<'USAGE'
Open WebUI — universal VPS installer

COMMANDS
  install            Install (default)
  upgrade            Pull the newest image / package and restart
  backup             Compressed backup of data + database
  restore FILE       Restore a backup created by "backup"
  status             Service, port, disk and health information
  doctor             Diagnose OS, RAM/swap, Docker, ports, DNS — read-only
  logs               Follow the application log
  lock-signup        Disable public sign-up after your admin account exists
  uninstall          Remove services and configs (--purge removes data too)
  help               This text

MAIN OPTIONS
  --mode MODE        auto | docker | native | baota        (default: auto)
  --domain FQDN      Public domain; enables HTTPS via Let's Encrypt
  --email ADDR       Email for Let's Encrypt (needed with --domain)
  --tls yes|no|auto  auto = on when --domain is set        (default: auto)
  --port N           Host port to bind                     (default: 8080)
  --bind ADDR        Bind address, e.g. 127.0.0.1          (auto)
  --data-dir PATH    DB + uploads location                 (default: /var/lib/open-webui)
  --install-dir PATH Config + compose + venv               (default: /opt/open-webui)
  --tag TAG          Image tag / package version           (default: v0.14.0)

FEATURES
  --with-ollama      Run Ollama next to Open WebUI
  --ollama-model M   Pull this model after install (e.g. llama3.2:3b)
  --ollama-dir PATH  Ollama model storage                  (default: <data-dir>/ollama)
  --with-postgres    PostgreSQL + pgvector instead of SQLite
  --with-redis       Add Redis (recommended for many users)
  --gpu              NVIDIA GPU support (CUDA image + passthrough)
  --from-source DIR  native mode: install from a local checkout
  --timezone TZ      Timezone (default: host timezone)
  --swap SIZE        Swapfile size when RAM is low       (default: 2G)
  --no-swap          Never create a swapfile

NETWORK / IRAN-FRIENDLY
  --registry-mirror URL[,URL]  Docker Hub mirrors (daemon.json)
  --pip-mirror URL             Python index URL for native mode
  --hf-mirror                  Use hf-mirror.com for model downloads
  --image IMAGE                Custom image reference

MISC
  -y, --yes          Never prompt
  --lock-signup      Disable public sign-up from the first boot
  --dry-run          Print actions; write configs under /tmp only
  --force            Continue despite warnings
  -h, --help         This text
USAGE
}

# ----------------------------------------------------------------- arg parse --
parse_args() {
	while [ $# -gt 0 ]; do
		case "$1" in
			install|upgrade|backup|restore|status|doctor|logs|uninstall|lock-signup|help) COMMAND="$1" ;;
			--mode) MODE="${2:?--mode needs a value}"; shift ;;
			--domain) DOMAIN="${2:?--domain needs a value}"; shift ;;
			--email) EMAIL="${2:?--email needs a value}"; shift ;;
			--tls) TLS="${2:?--tls needs a value}"; shift ;;
			--port) PORT="${2:?--port needs a value}"; shift ;;
			--bind) BIND="${2:?--bind needs a value}"; shift ;;
			--data-dir) DATA_DIR="${2:?--data-dir needs a value}"; shift ;;
			--install-dir) INSTALL_DIR="${2:?--install-dir needs a value}"; shift ;;
			--tag) OWUI_VERSION="${2:?--tag needs a value}"; shift ;;
			--with-ollama) WITH_OLLAMA=1 ;;
			--ollama-model) OLLAMA_MODEL="${2:?--ollama-model needs a value}"; WITH_OLLAMA=1; shift ;;
			--ollama-dir) OLLAMA_DIR="${2:?--ollama-dir needs a value}"; shift ;;
			--with-postgres) WITH_PG=1 ;;
			--with-redis) WITH_REDIS=1 ;;
			--gpu) GPU=1 ;;
			--from-source) SOURCE_DIR="${2:?--from-source needs a value}"; shift ;;
			--timezone) TIMEZONE="${2:?--timezone needs a value}"; shift ;;
			--registry-mirror) REGISTRY_MIRRORS="${2:?--registry-mirror needs a value}"; shift ;;
			--pip-mirror) PIP_INDEX="${2:?--pip-mirror needs a value}"; shift ;;
			--hf-mirror) HF_MIRROR=1 ;;
			--image) USER_IMAGE="${2:?--image needs a value}"; shift ;;
			-y|--yes) ASSUME_YES=1 ;;
			--swap) SWAP_SIZE="${2:?--swap needs a value}"; shift ;;
			--no-swap) NO_SWAP=1 ;;
			--lock-signup) LOCK_SIGNUP=1 ;;
			--dry-run) DRY_RUN=1 ;;
			--purge) PURGE=1 ;;
			--force) FORCE=1 ;;
			-h|--help) usage; exit 0 ;;
			-*) die "Unknown option: $1 (see --help)" ;;
			*)
				if [ "$COMMAND" = "restore" ] && [ -z "$BACKUP_FILE" ]; then
					BACKUP_FILE="$1"
				else
					die "Unknown argument: $1"
				fi
				;;
		esac
		shift
	done

	case "$MODE" in auto|docker|native|baota) ;; *) die "--mode must be auto|docker|native|baota" ;; esac
	case "$TLS" in auto|yes|no) ;; *) die "--tls must be auto|yes|no" ;; esac
	[[ "$PORT" =~ ^[0-9]+$ ]] || die "--port must be numeric"

	if [ "$DRY_RUN" = 1 ]; then
		DRY_ROOT="${TMPDIR:-/tmp}/open-webui-dryrun"
		rm -rf "$DRY_ROOT"
		mkdir -p "$DRY_ROOT"
	fi
}

# --------------------------------------------------------------- preflight ---
require_root() {
	[ "$(id -u)" = 0 ] && return 0
	if [ "$DRY_RUN" = 1 ]; then
		warn "Not root — dry-run continues without privileges."
		return 0
	fi
	if have sudo; then
		info "Re-running with sudo ..."
		exec sudo -E bash "$0" "$@"
	fi
	die "Run as root:  sudo bash $0 ..."
}

detect_os() {
	if [ -r /etc/os-release ]; then
		# shellcheck disable=SC1091
		. /etc/os-release
		OS_ID="${ID:-unknown}"; OS_VER="${VERSION_ID:-}"
		OS_LIKE="${ID_LIKE:-}"
	else
		OS_ID="unknown"; OS_VER=""; OS_LIKE=""
	fi
	case "$OS_ID $OS_LIKE" in
		*debian*|*ubuntu*) PKG="apt" ;;
		*centos*|*rhel*|*rocky*|*almalinux*|*fedora*) PKG="dnf"; have dnf || PKG="yum" ;;
		*suse*) PKG="zypper" ;;
		*arch*) PKG="pacman" ;;
		*) PKG="" ;;
	esac
	ARCH="$(uname -m)"
	info "OS: ${OS_ID} ${OS_VER} (${ARCH}) · packages: ${PKG:-unknown}"
	case "$ARCH" in
		x86_64|aarch64) ;;
		*) warn "Untested architecture: $ARCH (official images exist for amd64/arm64)." ;;
	esac
}

check_resources() {
	local mem_mb disk_mb
	mem_mb=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)
	disk_mb=$(df -Pm / | awk 'NR==2 {print $4}')
	info "RAM: ${mem_mb} MB · free disk: ${disk_mb} MB"
	if [ "$mem_mb" -lt 1900 ]; then
		if [ "$FORCE" = 1 ]; then warn "Less than 2 GB RAM — continuing because of --force."
		else warn "Less than 2 GB RAM. Docker builds/embeddings may fail; consider --mode native or --force."; fi
	fi
	if [ "$disk_mb" -lt 4000 ]; then
		warn "Less than 4 GB free disk — images and models need more."
	fi
	if [ "$GPU" = 1 ] && ! have nvidia-smi; then
		warn "GPU mode requested, but nvidia-smi is missing (install the NVIDIA driver + container toolkit)."
	fi
}

port_busy() {
	(exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null
}

# ------------------------------------------------------------- package mgmt --
pkg_install() {
	[ $# -gt 0 ] || return 0
	[ -n "$PKG" ] || die "No supported package manager; install manually: $*"
	case "$PKG" in
		apt)
			run env DEBIAN_FRONTEND=noninteractive apt-get update -y
			run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
			;;
		dnf) run dnf install -y "$@" ;;
		yum) run yum install -y "$@" ;;
		zypper) run zypper --non-interactive install "$@" ;;
		pacman) run pacman -Sy --noconfirm "$@" ;;
		*) die "Unsupported package manager: $PKG" ;;
	esac
}

ensure_base_tools() {
	step "Base tools"
	local need=() b
	for b in curl tar gzip openssl; do have "$b" || need+=("$b"); done
	if [ ${#need[@]} -gt 0 ]; then
		info "Installing: ${need[*]}"
		pkg_install "${need[@]}"
	fi
	ok "curl/tar/gzip/openssl ready"
}

ensure_swap() {
	[ "$NO_SWAP" = 1 ] && return 0
	local mem_mb sw_mb
	mem_mb=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)
	sw_mb=$(awk '/SwapTotal/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)
	if [ "$mem_mb" -ge 2600 ] || [ "$sw_mb" -ge 1024 ]; then
		[ "$sw_mb" -ge 1024 ] && info "swap: ${sw_mb} MB already present"
		return 0
	fi
	step "Swap"
	info "RAM ${mem_mb} MB with ${sw_mb} MB swap — adding a ${SWAP_SIZE} swapfile (--no-swap to skip)"
	if [ ! -f /swapfile ]; then
		if ! run fallocate -l "$SWAP_SIZE" /swapfile; then
			run dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
		fi
	fi
	run chmod 600 /swapfile
	run mkswap /swapfile || true
	run swapon /swapfile || true
	if [ "$DRY_RUN" != 1 ]; then
		grep -q '^/swapfile' /etc/fstab || printf '/swapfile none swap sw 0 0\n' >>/etc/fstab
	fi
	ok "swapfile ${SWAP_SIZE} active"
}

# --------------------------------------------------------------- docker ------
docker_daemon_ok() { docker info >/dev/null 2>&1; }

systemd_running() { [ -d /run/systemd/system ] && have systemctl; }

virt_type() {
	if have systemd-detect-virt; then
		local v
		v="$(systemd-detect-virt 2>/dev/null || true)"
		printf '%s' "${v:-none}"
		return
	fi
	printf 'unknown'
}

snap_docker() { have snap && snap list docker >/dev/null 2>&1; }

start_docker_daemon() {
	info "Docker daemon is not answering — trying to start it"
	if snap_docker; then run snap start docker || true; fi
	if systemd_running; then
		run systemctl enable docker || true
		run systemctl start docker || true
	fi
	if have service; then run service docker start || true; fi
	if [ "$DRY_RUN" = 1 ]; then return 0; fi

	sleep 3
	if docker_daemon_ok; then
		ok "daemon: running"
		return 0
	fi

	if have dockerd; then
		info "Trying dockerd directly (log: /var/log/dockerd.log)"
		nohup dockerd >/var/log/dockerd.log 2>&1 &
		sleep 6
		if docker_daemon_ok; then
			ok "daemon: running (started dockerd manually)"
			return 0
		fi
		warn "dockerd did not start: $(tail -n 2 /var/log/dockerd.log 2>/dev/null | tr '\n' ' ')"
	fi
	return 1
}

docker_failure_help() {
	warn "Docker daemon could not be started on this host."
	cat <<TXT

  Details
    virtualisation : $(virt_type)
    systemd        : $(systemd_running && printf yes || printf no)
    dockerd        : $(have dockerd && command -v dockerd || printf 'missing (CLI only)')
    snap docker    : $(snap_docker && printf yes || printf no)
    dockerd log    : $(tail -n 1 /var/log/dockerd.log 2>/dev/null || printf '-')

  What to do
TXT
	if ! have dockerd; then
		cat <<TXT
    1. Only the Docker CLI is installed — the engine is missing. Install it, then re-run:
         sudo curl -fsSL https://get.docker.com | sh
         # or:  sudo apt install docker.io containerd
TXT
	else
		cat <<TXT
    1. Start Docker once by hand, then re-run this installer:
         sudo systemctl start docker     # or: sudo snap start docker
TXT
	fi
	cat <<TXT
    2. If this is an LXC/OpenVZ container without privileged Docker, use native mode:
         sudo bash install.sh --mode native
    3. Need more detail?
         sudo bash install.sh doctor

TXT
}

install_docker_engine() {
	info "Installing the Docker engine (daemon + compose plugin)"
	if [ "$DRY_RUN" = 1 ]; then
		printf '     [dry-run] curl -fsSL https://get.docker.com | sh\n'
		return 0
	fi
	if bash -c 'curl -fsSL https://get.docker.com | sh'; then
		ok "engine installed via get.docker.com"
		return 0
	fi
	warn "get.docker.com failed — trying distro packages"
	case "$PKG" in
		apt)
			run env DEBIAN_FRONTEND=noninteractive apt-get update -y || true
			local aptopts=(-y --no-install-recommends --allow-downgrades -o Dpkg::Options::=--force-overwrite)
			run env DEBIAN_FRONTEND=noninteractive apt-get install "${aptopts[@]}" docker.io containerd docker-compose-v2 \
				|| run env DEBIAN_FRONTEND=noninteractive apt-get install "${aptopts[@]}" docker.io containerd docker-compose \
				|| run env DEBIAN_FRONTEND=noninteractive apt-get install "${aptopts[@]}" docker.io containerd \
				|| true
			;;
		dnf|yum) pkg_install docker-ce containerd.io || pkg_install docker containerd || true ;;
		*) warn "Install Docker manually: https://docs.docker.com/engine/install/" ; return 1 ;;
	esac
	have dockerd
}

ensure_docker() {
	step "Docker engine"
	if have docker; then
		ok "docker: $(docker --version)"
		if ! have dockerd; then
			warn "Docker CLI found, but the engine (dockerd) is missing — installing it."
			install_docker_engine || true
		fi
	else
		install_docker_engine || true
	fi

	if docker_daemon_ok; then
		ok "daemon: running"
	elif start_docker_daemon && docker_daemon_ok; then
		:
	else
		docker_failure_help
		return 1
	fi

	configure_registry_mirrors
	WHAT_COMPOSE="$(detect_compose)"
	case "$WHAT_COMPOSE" in
		"docker compose") ok "compose: docker compose (v2)" ;;
		docker-compose) ok "compose: legacy docker-compose" ;;
		*) die "Neither 'docker compose' nor 'docker-compose' is available. Install the compose plugin: apt install docker-compose-v2" ;;
	esac
	return 0
}

detect_compose() {
	if [ "$DRY_RUN" = 1 ] && ! have docker; then printf 'docker compose'; return; fi
	if docker compose version >/dev/null 2>&1; then printf 'docker compose'; return; fi
	if have docker-compose; then printf 'docker-compose'; return; fi
	printf 'none'
}

compose() {
	local cmd="${WHAT_COMPOSE}"
	[ -n "$cmd" ] && [ "$cmd" != "none" ] || cmd="$(detect_compose)"
	[ "$cmd" != "none" ] || die "Docker Compose is not available"
	if [ "$DRY_RUN" = 1 ]; then
		printf '     [dry-run] %s -f %s %s\n' "$cmd" "$COMPOSE_FILE" "$*"
		return 0
	fi
	# shellcheck disable=SC2086
	$cmd -f "$COMPOSE_FILE" "$@"
}

configure_registry_mirrors() {
	[ -n "$REGISTRY_MIRRORS" ] || return 0
	step "Docker registry mirrors"
	local daemon="/etc/docker/daemon.json" mirrors_json
	mirrors_json=$(printf '%s' "$REGISTRY_MIRRORS" | awk -F, '{for(i=1;i<=NF;i++){gsub(/^[ \t]+|[ \t]+$/,"",$i); printf "%s\"%s\"", (i>1?", ":""), $i}}')
	mdir /etc/docker
	if [ -f "$(target "$daemon")" ] && [ "$FORCE" != 1 ] && [ "$DRY_RUN" != 1 ]; then
		warn "$daemon already exists — left untouched (use --force to overwrite)."
		return 0
	fi
	cat <<JSON | wfile "$daemon"
{
  "registry-mirrors": [${mirrors_json}],
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}
JSON
	run systemctl daemon-reload || true
	run systemctl restart docker || true
	ok "Mirrors: $REGISTRY_MIRRORS"
}

# ------------------------------------------------------- secrets and configs --
gen_secret() { openssl rand -hex 32; }

resolve_tag() {
	case "$OWUI_VERSION" in
		v*) TAG="$OWUI_VERSION" ;;
		*) TAG="v$OWUI_VERSION" ;;
	esac
}

host_timezone() {
	if [ -n "$TIMEZONE" ]; then printf '%s' "$TIMEZONE"; return; fi
	if [ -r /etc/timezone ]; then tr -d '\n' </etc/timezone; return; fi
	if have timedatectl; then timedatectl show -p Timezone --value 2>/dev/null && return; fi
	printf 'UTC'
}

tls_on() {
	case "$TLS" in
		yes) printf '1' ;;
		no)  printf '0' ;;
		auto) [ -n "$DOMAIN" ] && printf '1' || printf '0' ;;
	esac
}

public_url() {
	if [ -n "$DOMAIN" ]; then
		if [ "$(tls_on)" = 1 ]; then printf 'https://%s' "$DOMAIN"; else printf 'http://%s' "$DOMAIN"; fi
		return
	fi
	local ip=""
	ip="$(curl -fsS --max-time 4 https://api.ipify.org 2>/dev/null || true)"
	[ -n "$ip" ] || ip="<server-ip>"
	printf 'http://%s:%s' "$ip" "$PORT"
}

compose_image() {
	if [ -n "$USER_IMAGE" ]; then printf '%s' "$USER_IMAGE"; return; fi
	if [ "$GPU" = 1 ]; then printf 'ghcr.io/open-webui/open-webui:cuda'
	else printf 'ghcr.io/open-webui/open-webui:%s' "$TAG"; fi
}

alternate_image() {
	if [ "$GPU" = 1 ]; then printf 'openwebui/open-webui:cuda'
	else printf 'openwebui/open-webui:%s' "$TAG"; fi
}

# Prints ONLY the resolved image reference on stdout; logs go to stderr.
pull_image() {
	local primary alt img rolling tried=""
	primary="$(compose_image)"
	alt="$(alternate_image)"
	step "Container image" >&2
	for img in "$primary" "$alt"; do
		if [ "$img" != "$primary" ]; then info "Fallback registry: $img" >&2; fi
		info "Pulling $img" >&2
		if [ "$DRY_RUN" = 1 ]; then
			printf '     [dry-run] docker pull %s\n' "$img" >&2
			printf '%s' "$img"
			return 0
		fi
		if docker pull "$img" >/dev/null 2>&1; then
			ok "pulled $img" >&2
			printf '%s' "$img"
			return 0
		fi
		tried="$tried $img"
	done

	if [ "$DRY_RUN" != 1 ]; then
		if [ "$GPU" = 1 ]; then rolling="ghcr.io/open-webui/open-webui:cuda"
		else rolling="ghcr.io/open-webui/open-webui:main"; fi
		warn "Pinned tag unavailable ($tried) — trying rolling tag $rolling" >&2
		if docker pull "$rolling" >/dev/null 2>&1; then
			ok "pulled $rolling (rolling tag)" >&2
			printf '%s' "$rolling"
			return 0
		fi
		rolling="openwebui/open-webui:latest"
		if docker pull "$rolling" >/dev/null 2>&1; then
			ok "pulled $rolling (rolling tag)" >&2
			printf '%s' "$rolling"
			return 0
		fi
	fi
	die "Could not pull any image. In restricted networks try: --registry-mirror https://docker.arvancloud.ir --image openwebui/open-webui:main"
}

write_runtime_envs() {
	local f="$1" pg_pass="$2" tz
	tz="$(host_timezone)"
	{
		printf '# Generated by deploy/install.sh on %s\n' "$(date -u +%FT%TZ)"
		printf 'WEBUI_SECRET_KEY=%s\n' "$(gen_secret)"
		printf 'WEBUI_URL=%s\n' "$(public_url)"
		printf 'TZ=%s\n' "$tz"
		if [ "$LOCK_SIGNUP" = 1 ]; then printf 'ENABLE_SIGNUP=false\n'; else printf 'ENABLE_SIGNUP=true\n'; fi
		printf 'DEFAULT_USER_ROLE=user\n'
		printf 'ENABLE_VERSION_UPDATE_CHECK=False\n'
		printf 'ANONYMIZED_TELEMETRY=False\n'
		printf 'DO_NOT_TRACK=True\n'
		printf 'SCARF_NO_ANALYTICS=True\n'
		printf 'ENABLE_OPENAI_API=True\n'
		if [ "$WITH_OLLAMA" = 1 ] && [ "$MODE" = "docker" ]; then
			printf 'OLLAMA_BASE_URL=http://ollama:11434\n'
		elif [ "$MODE" = "docker" ]; then
			printf 'OLLAMA_BASE_URL=http://host.docker.internal:11434\n'
		else
			printf 'OLLAMA_BASE_URL=http://127.0.0.1:11434\n'
		fi
		if [ "$WITH_PG" = 1 ]; then
			printf 'DATABASE_URL=postgresql://openwebui:%s@postgres:5432/openwebui\n' "$pg_pass"
			printf 'VECTOR_DB=pgvector\n'
			printf 'PGVECTOR_DB_URL=postgresql://openwebui:%s@postgres:5432/openwebui\n' "$pg_pass"
		fi
		if [ "$WITH_REDIS" = 1 ]; then
			printf 'REDIS_URL=redis://redis:6379/0\n'
			printf 'WEBSOCKET_MANAGER=redis\n'
			printf 'WEBSOCKET_REDIS_URL=redis://redis:6379/0\n'
			printf 'ENABLE_WEBSOCKET_SUPPORT=True\n'
		fi
		if [ "$HF_MIRROR" = 1 ]; then
			printf 'HF_ENDPOINT=https://hf-mirror.com\n'
			printf 'HF_HUB_ENDPOINT=https://hf-mirror.com\n'
		fi
	} | wfile "$f"
}

gpu_block() {
	cat <<'YAML'
    deploy:
      resources:
        reservations:
          devices:
            - driver: nvidia
              count: all
              capabilities: [gpu]
YAML
}

ollama_block() {
	cat <<YAML
  ollama:
    image: ollama/ollama:latest
    container_name: ollama
    restart: unless-stopped
    volumes:
      - "${OLLAMA_DIR}:/root/.ollama"
    environment:
      - OLLAMA_HOST=0.0.0.0:11434
      - OLLAMA_KEEP_ALIVE=24h
YAML
	if [ "$GPU" = 1 ]; then gpu_block; fi
}

postgres_block() {
	cat <<'YAML'
  postgres:
    image: pgvector/pgvector:pg16
    container_name: openwebui-postgres
    restart: unless-stopped
    environment:
      POSTGRES_USER: openwebui
      POSTGRES_DB: openwebui
      POSTGRES_PASSWORD: __PG_PASSWORD__
    volumes:
      - "__PG_DIR__:/var/lib/postgresql/data"
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U openwebui -d openwebui"]
      interval: 10s
      timeout: 5s
      retries: 12
YAML
}

redis_block() {
	cat <<'YAML'
  redis:
    image: redis:7-alpine
    container_name: openwebui-redis
    restart: unless-stopped
    command: ["redis-server", "--appendonly", "yes"]
    volumes:
      - "__REDIS_DIR__:/data"
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
      interval: 10s
      timeout: 3s
      retries: 10
YAML
}

write_compose_file() {
	local f="$1" img="$2" bind="$3" pg_pass="$4" tmp
	tmp="$(mktemp -d)"
	cat >"$tmp/base" <<'YAML'
name: open-webui

services:
  open-webui:
    image: __IMAGE__
    container_name: open-webui
    restart: unless-stopped
    ports:
      - "__BIND__:__PORT__:8080"
    env_file:
      - .env
    volumes:
      - "__DATA_DIR__:/app/backend/data"
    extra_hosts:
      - "host.docker.internal:host-gateway"
    healthcheck:
      test: ["CMD-SHELL", "python -c \"import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/health', timeout=5)\""]
      interval: 30s
      timeout: 10s
      retries: 5
      start_period: 90s
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
__GPU_BLOCK__
YAML
	if [ "$GPU" = 1 ]; then gpu_block >"$tmp/gpu"; else : >"$tmp/gpu"; fi
	sed -e "/^__GPU_BLOCK__\$/r $tmp/gpu" -e "/^__GPU_BLOCK__\$/d" "$tmp/base" >"$tmp/main"

	if [ "$WITH_OLLAMA" = 1 ]; then ollama_block >"$tmp/ollama"; else : >"$tmp/ollama"; fi
	if [ "$WITH_PG" = 1 ]; then postgres_block >"$tmp/pg"; else : >"$tmp/pg"; fi
	if [ "$WITH_REDIS" = 1 ]; then redis_block >"$tmp/redis"; else : >"$tmp/redis"; fi

	cat "$tmp/main" "$tmp/ollama" "$tmp/pg" "$tmp/redis" >"$tmp/compose"

	sed \
		-e "s|__IMAGE__|$img|g" \
		-e "s|__BIND__|$bind|g" \
		-e "s|__PORT__|$PORT|g" \
		-e "s|__DATA_DIR__|$DATA_DIR|g" \
		-e "s|__PG_PASSWORD__|$pg_pass|g" \
		-e "s|__OLLAMA_DIR__|$OLLAMA_DIR|g" \
		-e "s|__PG_DIR__|$DATA_DIR/postgres|g" \
		-e "s|__REDIS_DIR__|$DATA_DIR/redis|g" \
		"$tmp/compose" | wfile "$f"
	rm -rf "$tmp"
}

# ------------------------------------------------------------------- nginx ---
nginx_site_conf() {
	cat <<'NGINX'
# Open WebUI — reverse proxy (generated by deploy/install.sh)
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 80;
    listen [::]:80;
    server_name __SERVER_NAME__;

    client_max_body_size 512m;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
    send_timeout 3600s;

    location / {
        proxy_pass http://127.0.0.1:__PORT__;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_buffering off;
        proxy_cache off;
        proxy_request_buffering off;
    }
}
NGINX
}

baota_site_conf() {
	cat <<'NGINX'
# Open WebUI — BT Panel (Baota) vhost
# After saving: Nginx -> Reload, then enable SSL for this site in the panel.
server {
    listen 80;
    server_name __SERVER_NAME__;

    # knowledge-base and image uploads
    client_max_body_size 512m;

    # Socket.IO + streaming answers
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;

    location / {
        proxy_pass http://127.0.0.1:__PORT__;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_buffering off;
        proxy_cache off;
        proxy_request_buffering off;
    }
}
NGINX
}

is_placeholder_domain() {
	case "$DOMAIN" in
		example.com|example.org|example.net|*.example.com|*.example.org|*.example.net) return 0 ;;
	esac
	return 1
}

domain_ip() { getent ahostsv4 "$DOMAIN" 2>/dev/null | awk 'NR==1{print $1}'; }

server_ip() { curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true; }

setup_nginx() {
	step "Nginx reverse proxy"
	if ! have nginx; then pkg_install nginx; fi
	local server_name="__"
	[ -n "$DOMAIN" ] && server_name="$DOMAIN"
	nginx_site_conf | sed -e "s|__SERVER_NAME__|$server_name|" -e "s|__PORT__|$PORT|g" | wfile "$NGINX_SITE"

	if have nginx && [ "$DRY_RUN" != 1 ]; then
		nginx -t
		systemctl enable --now nginx || true
		systemctl reload nginx || true
	else
		printf '     [dry-run] nginx -t && systemctl reload nginx\n'
	fi
	ok "Nginx site: $NGINX_SITE"

	if [ -n "$DOMAIN" ] && [ "$(tls_on)" = 1 ]; then
		step "HTTPS (Let's Encrypt)"
		[ -n "$EMAIL" ] || die "--email is required to issue a Let's Encrypt certificate"
		if is_placeholder_domain; then
			warn "$DOMAIN is a placeholder — skipping TLS. Re-run with your real domain."
			return 0
		fi
		local sip dip
		sip="$(server_ip)"; dip="$(domain_ip)"
		if [ -z "$dip" ]; then
			warn "DNS: $DOMAIN does not resolve yet — skipping TLS."
			warn "Point an A record to $sip, then run: bash $INSTALL_DIR/install.sh --domain $DOMAIN --email $EMAIL"
			return 0
		fi
		if [ -n "$sip" ] && [ "$sip" != "$dip" ]; then
			warn "DNS: $DOMAIN -> $dip, but this server is $sip — skipping TLS."
			warn "Fix the A record, then run: bash $INSTALL_DIR/install.sh --domain $DOMAIN --email $EMAIL"
			return 0
		fi
		have certbot || pkg_install certbot python3-certbot-nginx
		run certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos -m "$EMAIL" --redirect
		ok "TLS configured for $DOMAIN"
	fi
}

setup_baota() {
	step "BT Panel (Baota) integration"
	local server_name="${DOMAIN:-_}"
	baota_site_conf | sed -e "s|__SERVER_NAME__|$server_name|" -e "s|__PORT__|$PORT|g" | wfile "$BAOTA_VHOST"
	if [ "$DRY_RUN" != 1 ]; then
		chown root:root "$BAOTA_VHOST" 2>/dev/null || true
		chmod 644 "$BAOTA_VHOST" 2>/dev/null || true
		if [ -d "$BAOTA_PANEL_DIR" ]; then
			systemctl reload nginx 2>/dev/null || /etc/init.d/nginx reload 2>/dev/null || true
		fi
	fi
	ok "Baota vhost: $BAOTA_VHOST"
	cat <<EOF

  BT Panel notes
  --------------
  1. The container listens on 127.0.0.1:${PORT} only — it is not public.
  2. Site -> Settings -> Reverse proxy: target http://127.0.0.1:${PORT}
     (the vhost file above already does this if you keep it).
  3. Panel -> SSL -> Let's Encrypt for your domain, then force HTTPS.
  4. Panel -> Security: allow 80/443 only; keep ${PORT} closed.
  5. If you use the panel's UI proxy instead of the file, paste the timeout
     and buffering lines from this vhost — panel defaults break streaming.

EOF
}

firewall_open() {
	step "Firewall"
	local ports=(80 443) p
	if [ "$USE_PROXY" != 1 ]; then ports+=("$PORT"); fi
	if have ufw && ufw status 2>/dev/null | grep -q "Status: active"; then
		for p in "${ports[@]}"; do run ufw allow "${p}/tcp"; done
		ok "ufw: ${ports[*]}"
	elif have firewall-cmd && firewall-cmd --state >/dev/null 2>&1; then
		for p in "${ports[@]}"; do run firewall-cmd --permanent --add-port="${p}/tcp"; done
		run firewall-cmd --reload
		ok "firewalld: ${ports[*]}"
	else
		info "No active ufw/firewalld — open ${ports[*]} in your provider's firewall/security group."
	fi
}

# ------------------------------------------------------------------ install --
resolve_mode() {
	case "$MODE" in
		baota) MODE="docker"; BAOTA=1 ;;
		docker) BAOTA=0 ;;
		native) BAOTA=0 ;;
		auto)
			if [ -d "$BAOTA_PANEL_DIR" ]; then
				MODE="docker"; BAOTA=1
			elif have docker || [ -n "$PKG" ]; then
				MODE="docker"; BAOTA=0
			else
				MODE="native"; BAOTA=0
			fi
			;;
	esac
	info "Mode: $MODE$([ "$BAOTA" = 1 ] && printf ' (BT Panel detected)')"
}

pick_bind() {
	if [ -n "$BIND" ] && [ "$BIND" != "auto" ]; then printf '%s' "$BIND"; return; fi
	if [ "$BAOTA" = 1 ]; then printf '127.0.0.1'; return; fi
	if [ -n "$DOMAIN" ] || [ "$(tls_on)" = 1 ]; then printf '127.0.0.1'; return; fi
	printf '0.0.0.0'
}

cmd_install() {
	require_root "$@"
	detect_os
	ensure_base_tools
	check_resources
	resolve_mode
	resolve_tag

	if [ "$TLS" = yes ] && [ -z "$DOMAIN" ]; then die "--tls yes requires --domain"; fi
	if [ "$MODE" = "native" ] && { [ "$WITH_PG" = 1 ] || [ "$WITH_REDIS" = 1 ] || [ "$WITH_OLLAMA" = 1 ]; }; then
		warn "Postgres/Redis/Ollama flags are docker-only in this installer — ignoring them for native mode."
		WITH_PG=0; WITH_REDIS=0; WITH_OLLAMA=0
	fi

	USE_PROXY=0
	if [ "$BAOTA" = 1 ] || { [ -n "$DOMAIN" ] && [ "$(tls_on)" = 1 ]; }; then USE_PROXY=1; fi

	ENV_FILE="$INSTALL_DIR/.env"
	COMPOSE_FILE="$INSTALL_DIR/compose.yaml"
	if port_busy; then
		if [ -f "$COMPOSE_FILE" ]; then
			info "Port $PORT is already used by the existing stack — re-installing over it."
		elif [ "$FORCE" = 1 ]; then
			warn "Port $PORT is in use — continuing because of --force."
		else
			die "Port $PORT is already in use (pick --port, or --force)."
		fi
	fi

	info "Plan: mode=$MODE · port=$PORT · domain=${DOMAIN:-none} · data=$DATA_DIR · postgres=$WITH_PG · redis=$WITH_REDIS · ollama=$WITH_OLLAMA · gpu=$GPU"
	if is_placeholder_domain; then
		warn "$DOMAIN looks like a placeholder — HTTPS will be skipped. Pass your real domain or drop --domain."
	fi
	confirm

	mdir "$INSTALL_DIR"
	mdir "$DATA_DIR"
	[ -n "$OLLAMA_DIR" ] || OLLAMA_DIR="$DATA_DIR/ollama"
	ensure_swap

	if [ "$DRY_RUN" != 1 ] && [ -f "$0" ] && [ "$(basename "$0")" != "bash" ]; then
		install -m 700 "$0" "$INSTALL_DIR/install.sh" 2>/dev/null || true
	fi

	case "$MODE" in
		docker) install_docker_mode ;;
		native) install_native_mode ;;
		*) die "Unsupported mode: $MODE" ;;
	esac

	firewall_open
	print_summary
}

install_docker_mode() {
	if ! ensure_docker; then
		die "Docker is not usable on this host — see the options above, or use --mode native."
	fi
	local pg_pass bind img
	pg_pass="$(gen_secret | cut -c1-24)"
	bind="$(pick_bind)"

	if [ -n "$USER_IMAGE" ]; then
		img="$USER_IMAGE"
		info "Using custom image: $img"
	else
		img="$(pull_image "$(compose_image)")"
	fi

	step "Configuration files"
	write_runtime_envs "$ENV_FILE" "$pg_pass"
	write_compose_file "$COMPOSE_FILE" "$img" "$bind" "$pg_pass"
	ok "env:     $ENV_FILE"
	ok "compose: $COMPOSE_FILE"

	step "Starting stack"
	compose up -d
	if [ "$WITH_OLLAMA" = 1 ] && [ -n "$OLLAMA_MODEL" ]; then pull_ollama_model; fi
	wait_health || warn "Not healthy within the timeout — check: bash $0 logs"

	if [ "$BAOTA" = 1 ]; then
		setup_baota
	elif [ -n "$DOMAIN" ]; then
		setup_nginx
	fi
}

pull_ollama_model() {
	step "Pulling Ollama model: $OLLAMA_MODEL"
	local i
	for i in $(seq 1 60); do
		if compose exec -T ollama ollama list >/dev/null 2>&1; then break; fi
		sleep 3
	done
	compose exec -T ollama ollama pull "$OLLAMA_MODEL" || warn "Model pull failed — retry: docker exec -it ollama ollama pull $OLLAMA_MODEL"
	ok "Model ready"
}

python_version_ok() {
	local py="$1" v
	v="$("$py" -c 'import sys;print("%d.%d"%sys.version_info[:2])' 2>/dev/null || echo 0.0)"
	awk -v a="$v" -v b="$SUPPORTED_PY_MIN" 'BEGIN{split(a,x,".");split(b,y,".");exit !((x[1]>y[1])||(x[1]==y[1]&&x[2]>=y[2]))}'
}

install_native_mode() {
	step "Native install (systemd + venv)"
	local py="" c
	for c in python3.13 python3.12 python3.11 python3; do
		if have "$c" && python_version_ok "$c"; then py="$c"; break; fi
	done
	[ -n "$py" ] || die "Python >= ${SUPPORTED_PY_MIN} not found. Use --mode docker, or install a newer Python (Ubuntu 22.04: deadsnakes PPA)."
	info "python: $py ($("$py" -V 2>&1))"

	case "$PKG" in
		apt) pkg_install python3-venv python3-pip ;;
		dnf|yum) pkg_install python3-pip ;;
	esac

	if ! id open-webui >/dev/null 2>&1; then
		run useradd --system --home-dir "$DATA_DIR" --shell /usr/sbin/nologin open-webui
	fi
	mdir "$INSTALL_DIR"
	mdir "$DATA_DIR"
	mdir /etc/open-webui

	run "$py" -m venv "$INSTALL_DIR/venv"
	local pip="$INSTALL_DIR/venv/bin/pip"
	local idx=()
	[ -n "$PIP_INDEX" ] && idx=(--index-url "$PIP_INDEX")
	run "$pip" install --upgrade pip wheel
	if [ -n "$SOURCE_DIR" ]; then
		info "Installing from source: $SOURCE_DIR"
		run "$pip" install "${idx[@]}" -e "$SOURCE_DIR"
	else
		local ver="${OWUI_VERSION#v}"
		run "$pip" install "${idx[@]}" "open-webui==$ver"
	fi

	local bind pg_pass
	bind="$(pick_bind)"
	pg_pass="$(gen_secret | cut -c1-24)"
	write_runtime_envs "$NATIVE_ENV" "$pg_pass"
	{
		printf 'DATA_DIR=%s\n' "$DATA_DIR"
		printf 'HOST=%s\n' "$bind"
		printf 'PORT=%s\n' "$PORT"
	} | wfile /etc/open-webui/native.env

	cat <<UNIT | wfile "$SYSTEMD_UNIT"
[Unit]
Description=Open WebUI
Documentation=https://docs.openwebui.com
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=open-webui
Group=open-webui
WorkingDirectory=$INSTALL_DIR
EnvironmentFile=$NATIVE_ENV
EnvironmentFile=-/etc/open-webui/native.env
ExecStart=$INSTALL_DIR/venv/bin/open-webui serve --host $bind --port $PORT
Restart=always
RestartSec=5
TimeoutStopSec=30
LimitNOFILE=65535
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ReadWritePaths=$DATA_DIR

[Install]
WantedBy=multi-user.target
UNIT

	if [ "$DRY_RUN" != 1 ]; then
		chown root:open-webui "$NATIVE_ENV" 2>/dev/null || true
		chmod 640 "$NATIVE_ENV" 2>/dev/null || true
		chown -R open-webui:open-webui "$DATA_DIR" 2>/dev/null || true
	fi
	run systemctl daemon-reload
	run systemctl enable --now open-webui
	wait_health || warn "Not healthy yet — check: journalctl -u open-webui -n 100"
	if [ -n "$DOMAIN" ]; then setup_nginx; fi
}

wait_health() {
	step "Health check"
	local url="http://127.0.0.1:${PORT}/health" i
	if [ "$DRY_RUN" = 1 ]; then
		printf '     [dry-run] curl -fsS %s\n' "$url"
		return 0
	fi
	for i in $(seq 1 60); do
		if curl -fsS --max-time 4 "$url" >/dev/null 2>&1; then
			ok "healthy after ~$((i * 3))s"
			return 0
		fi
		sleep 3
	done
	return 1
}

print_summary() {
	hr
	printf '%s%s is installed.%s\n' "$C_B" "$APP_TITLE" "$C_R"
	hr
	printf '  URL       : %s\n' "$(public_url)"
	if [ "$USE_PROXY" = 1 ]; then
		printf '  Backend   : http://127.0.0.1:%s (behind %s)\n' "$PORT" "$([ "$BAOTA" = 1 ] && printf 'BT Panel' || printf 'nginx')"
	else
		printf '  Backend   : http://0.0.0.0:%s\n' "$PORT"
	fi
	printf '  Mode      : %s\n' "$MODE"
	printf '  Data      : %s\n' "$DATA_DIR"
	printf '  Config    : %s\n' "${ENV_FILE:-$NATIVE_ENV}"
	if [ "$MODE" = "docker" ]; then
		printf '  Database  : %s\n' "$([ "$WITH_PG" = 1 ] && printf 'PostgreSQL + pgvector' || printf 'SQLite')"
		printf '  Redis     : %s\n' "$([ "$WITH_REDIS" = 1 ] && printf 'yes' || printf 'no')"
		printf '  Ollama    : %s\n' "$([ "$WITH_OLLAMA" = 1 ] && printf 'yes' || printf 'no')"
	fi
	hr
	cat <<EOF

Next steps
  1. Open $(public_url) and create the FIRST account — it becomes the administrator.
  2. Lock public sign-up once you are in:
       bash ${INSTALL_DIR}/install.sh lock-signup
  3. Attach a model provider (Admin -> Settings -> Connections):
       Ollama       : $([ "$WITH_OLLAMA" = 1 ] && printf 'http://ollama:11434 (bundled)' || printf 'http://host.docker.internal:11434')
       OpenAI-style : any base URL + API key (OpenRouter, Groq, local vLLM, ...)
  4. Day-2 commands:
       bash ${INSTALL_DIR}/install.sh status | logs | backup | upgrade
  5. TLS, if you did not pass --domain:
       bash ${INSTALL_DIR}/install.sh --domain ai.example.com --email you@example.com

EOF
}

# --------------------------------------------------------------- lifecycle ---
load_paths() {
	ENV_FILE="$INSTALL_DIR/.env"
	COMPOSE_FILE="$INSTALL_DIR/compose.yaml"
	resolve_tag
	if [ -f "${ENV_FILE}.installed" ] || [ -f "$ENV_FILE" ]; then :; fi
	if [ -r "$ENV_FILE" ]; then
		local p
		p="$(grep -E '^PORT=' "$ENV_FILE" | cut -d= -f2 || true)"
		[ -n "$p" ] && PORT="$p"
	fi
	if [ -r "$NATIVE_ENV" ]; then
		local p
		p="$(grep -E '^PORT=' "$NATIVE_ENV" | cut -d= -f2 || true)"
		[ -n "$p" ] && PORT="$p"
	fi
}

cmd_upgrade() {
	require_root "$@"
	load_paths
	detect_os
	[ -f "$COMPOSE_FILE" ] || die "No compose file at $COMPOSE_FILE — install first."
	info "Backup before upgrade"
	cmd_backup
	step "Upgrading"
	local target
	if [ -n "$USER_IMAGE" ]; then target="$USER_IMAGE"; else target="$(compose_image)"; fi
	if [ -f "$COMPOSE_FILE" ]; then
		sed -i "0,/^    image: .*/s|^    image: .*|    image: $target|" "$COMPOSE_FILE"
		ok "compose image -> $target"
	fi
	docker pull "$target" >/dev/null 2>&1 || warn "Pull failed for $target; keeping the current image."
	compose pull
	compose up -d
	wait_health && ok "Upgrade finished"
}

cmd_backup() {
	require_root "$@"
	load_paths
	if [ "$DRY_RUN" = 1 ]; then
		info "[dry-run] would back up $DATA_DIR into $BACKUP_DIR"
		return 0
	fi
	local ts tmp out
	ts="$(date +%Y%m%d-%H%M%S)"
	tmp="$(mktemp -d)"
	out="$BACKUP_DIR/open-webui-$ts.tar.gz"
	step "Backup -> $out"

	if [ -f "$COMPOSE_FILE" ] && compose ps 2>/dev/null | grep -qi postgres; then
		compose exec -T postgres pg_dump -U openwebui openwebui | gzip >"$tmp/db.sql.gz"
		ok "PostgreSQL dump: $(du -h "$tmp/db.sql.gz" | cut -f1)"
	elif [ -f "$DATA_DIR/webui.db" ]; then
		python3 - "$DATA_DIR/webui.db" "$tmp/webui.db" <<'PY'
import sqlite3, sys
src = sqlite3.connect(sys.argv[1]); dst = sqlite3.connect(sys.argv[2])
with dst: src.backup(dst)
dst.close(); src.close()
PY
		ok "SQLite snapshot: $(du -h "$tmp/webui.db" | cut -f1)"
	else
		warn "No database found yet — backing up files only."
	fi

	local d
	for d in uploads vector_db cache; do
		[ -d "$DATA_DIR/$d" ] && cp -a "$DATA_DIR/$d" "$tmp/" || true
	done
	mkdir -p "$BACKUP_DIR"
	tar -czf "$out" -C "$tmp" .
	rm -rf "$tmp"
	chmod 600 "$out"
	find "$BACKUP_DIR" -name 'open-webui-*.tar.gz' -mtime +7 -delete 2>/dev/null || true
	ok "Backup written: $out"
}

cmd_restore() {
	require_root "$@"
	load_paths
	[ -n "$BACKUP_FILE" ] || die "Usage: bash $0 restore /path/to/open-webui-YYYY.tar.gz"
	[ -f "$BACKUP_FILE" ] || die "Backup not found: $BACKUP_FILE"
	if [ "$DRY_RUN" = 1 ]; then
		info "[dry-run] would restore $BACKUP_FILE into $DATA_DIR"
		return 0
	fi
	local tmp f
	tmp="$(mktemp -d)"
	tar -xzf "$BACKUP_FILE" -C "$tmp"

	step "Stopping services"
	if [ -f "$COMPOSE_FILE" ]; then compose down; else run systemctl stop open-webui; fi

	step "Restoring data"
	f="$(find "$tmp" -maxdepth 1 -name 'webui.db' -print -quit)"
	if [ -n "$f" ]; then
		cp "$f" "$DATA_DIR/webui.db"
		rm -f "$DATA_DIR/webui.db-wal" "$DATA_DIR/webui.db-shm"
	fi
	[ -d "$tmp/uploads" ] && cp -a "$tmp/uploads" "$DATA_DIR/"
	[ -d "$tmp/vector_db" ] && cp -a "$tmp/vector_db" "$DATA_DIR/"

	step "Starting services"
	if [ -f "$COMPOSE_FILE" ]; then compose up -d; else run systemctl start open-webui; fi
	if [ -f "$tmp/db.sql.gz" ] && [ -f "$COMPOSE_FILE" ]; then
		compose exec -T postgres psql -U openwebui -c 'DROP SCHEMA public CASCADE; CREATE SCHEMA public;'
		gunzip -c "$tmp/db.sql.gz" | compose exec -T postgres psql -U openwebui openwebui
	fi
	rm -rf "$tmp"
	wait_health && ok "Restore finished"
}

cmd_status() {
	load_paths
	hr
	printf '%s%s — status%s\n' "$C_B" "$APP_TITLE" "$C_R"
	hr
	printf '  Install dir : %s\n' "$INSTALL_DIR"
	printf '  Data dir    : %s (%s)\n' "$DATA_DIR" "$(du -sh "$DATA_DIR" 2>/dev/null | cut -f1 || printf '-')"
	printf '  Disk free   : %s\n' "$(df -Ph / | awk 'NR==2 {print $4}')"
	if [ -f "$COMPOSE_FILE" ]; then
		printf '  Compose     : %s\n' "$COMPOSE_FILE"
		compose ps 2>/dev/null || warn "docker compose unavailable"
	elif have systemctl; then
		systemctl --no-pager --lines=0 status open-webui 2>/dev/null | head -8 || true
	fi
	printf '  Health      : '
	if curl -fsS --max-time 4 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
		printf 'ok (http://127.0.0.1:%s)\n' "$PORT"
	else
		printf 'unreachable (port %s)\n' "$PORT"
	fi
	hr
}

cmd_doctor() {
	detect_os
	load_paths
	hr
	printf '%sDiagnostics%s\n' "$C_B" "$C_R"
	hr
	local mem sw disk busy="" p
	mem=$(awk '/MemTotal/{printf "%d MB",$2/1024}' /proc/meminfo 2>/dev/null)
	sw=$(awk '/SwapTotal/{printf "%d MB",$2/1024}' /proc/meminfo 2>/dev/null)
	disk=$(df -Ph / | awk 'NR==2{print $4" free of "$2}')
	for p in 80 443 8080; do
		(exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null && busy="$busy $p"
	done
	row() { printf '  %-14s %s\n' "$1" "$2"; }
	row os "$OS_ID $OS_VER ($ARCH)"
	row virt "$(virt_type)"
	row ram "$mem"
	row swap "$sw"
	row disk "$disk"
	row python "$( (have python3 && python3 -V 2>&1) || printf missing)"
	if have docker; then
		row docker "$(docker --version 2>&1)"
		row daemon "$(docker_daemon_ok && printf running || printf 'not running')"
		row engine "$(have dockerd && printf present || printf 'MISSING (docker CLI only)')"
		row compose "$(detect_compose)"
		row snap "$(snap_docker && printf 'docker via snap' || printf no)"
	else
		row docker missing
	fi
	row nginx "$(have nginx && printf installed || printf missing)"
	row listening "127.0.0.1:${busy:- nothing on 80/443/8080}"
	if [ -f "$COMPOSE_FILE" ]; then
		row stack "$(compose ps --format '{{.Name}}={{.State}}' 2>/dev/null | tr '\n' ' ' || printf '-')"
	fi
	row health "$(curl -fsS --max-time 3 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1 && printf ok || printf unreachable)"
	row public-ip "$(server_ip)"
	if [ -n "${DOMAIN:-}" ]; then row "dns $DOMAIN" "$(domain_ip)"; fi
	hr
}

cmd_logs() {
	load_paths
	if [ -f "$COMPOSE_FILE" ]; then compose logs -f --tail=200; else journalctl -u open-webui -f -n 200; fi
}

cmd_lock_signup() {
	require_root "$@"
	load_paths
	local f="$ENV_FILE"
	if [ ! -f "$f" ]; then f="$NATIVE_ENV"; fi
	[ -f "$f" ] || die "Env file not found ($ENV_FILE / $NATIVE_ENV)"
	if grep -q '^ENABLE_SIGNUP=' "$f"; then
		sed -i 's/^ENABLE_SIGNUP=.*/ENABLE_SIGNUP=false/' "$f"
	else
		printf 'ENABLE_SIGNUP=false\n' >>"$f"
	fi
	ok "Sign-up disabled in $f"
	if [ -f "$COMPOSE_FILE" ]; then compose up -d; else run systemctl restart open-webui; fi
	ok "Restarted"
}

cmd_uninstall() {
	require_root "$@"
	load_paths
	step "Removing services"
	if [ -f "$COMPOSE_FILE" ]; then compose down --remove-orphans || true; fi
	if [ -f "$SYSTEMD_UNIT" ]; then
		run systemctl disable --now open-webui || true
		run rm -f "$SYSTEMD_UNIT"
		run systemctl daemon-reload || true
	fi
	run rm -f "$NGINX_SITE" "$BAOTA_VHOST"
	run systemctl reload nginx || true
	run rm -rf "$INSTALL_DIR"
	if [ "$PURGE" = 1 ]; then
		warn "Purging data in $DATA_DIR"
		run rm -rf "$DATA_DIR"
		if id open-webui >/dev/null 2>&1; then run userdel open-webui || true; fi
	fi
	ok "Uninstalled. Backups kept in $BACKUP_DIR"
}

# -------------------------------------------------------------------- main ---
main() {
	parse_args "$@"
	case "$COMMAND" in
		help) usage ;;
		install) cmd_install "$@" ;;
		upgrade) cmd_upgrade "$@" ;;
		backup) cmd_backup "$@" ;;
		restore) cmd_restore "$@" ;;
		status) cmd_status ;;
		doctor) cmd_doctor ;;
		logs) cmd_logs ;;
		lock-signup) cmd_lock_signup "$@" ;;
		uninstall) cmd_uninstall "$@" ;;
		*) die "Unknown command: $COMMAND" ;;
	esac
}

main "$@"
