#!/usr/bin/env bash
# WorkBuddy AI (international, workbuddyai) Linux Fresh Installer
#
# Performs read-only preflight checks, validates the official update API and
# Debian package metadata, configures path normalization (if required),
# Electron chrome-sandbox, CLI wrappers, and desktop integration.
#
# Refuses to overwrite an existing workbuddyai installation (use update-workbuddy)
# and refuses to auto-remove the China package (workbuddy).
#
# Upstream install guide: https://github.com/pahmi-mf/install-workbuddy-ubuntu
# Note: Only downloads from official vendor infrastructure.

set -euo pipefail
IFS=$'\n\t'

# ---------------------------------------------------------------------------
# Configuration (environment variables allow isolated testing without altering
# security invariants such as HTTPS-only and allowed vendor hostnames)
# ---------------------------------------------------------------------------
readonly SCRIPT_NAME="install-workbuddy"
readonly EXPECTED_PKG="workbuddyai"
readonly CHINA_PKG="workbuddy"
readonly EXPECTED_ARCH="amd64"

readonly API_URL="${WORKBUDDY_API_URL:-https://www.workbuddy.ai/v2/update?platform=workbuddy-linux-x64-deb}"
readonly ALLOWED_HOSTS="${WORKBUDDY_ALLOWED_HOSTS:-download.codebuddy.ai,www.workbuddy.ai,workbuddy.ai}"

readonly OPT_ORIG="${WORKBUDDY_OPT_ORIG:-/opt/WorkBuddy AI}"
readonly OPT_NORM="${WORKBUDDY_OPT_NORM:-/opt/WorkBuddyAI}"
readonly WRAPPER_BIN="${WORKBUDDY_WRAPPER_BIN:-/usr/local/bin/workbuddyai}"
readonly WRAPPER_ALIAS="${WORKBUDDY_WRAPPER_ALIAS:-/usr/local/bin/workbuddy}"
readonly DESKTOP_FILE="${WORKBUDDY_DESKTOP_FILE:-/usr/share/applications/workbuddyai.desktop}"
readonly ICON_SRC="${WORKBUDDY_ICON_SRC:-/usr/share/icons/hicolor/256x256/apps/workbuddyai.png}"
readonly ICON_PIXMAP="${WORKBUDDY_ICON_PIXMAP:-/usr/share/pixmaps/workbuddyai.png}"
readonly LOCK_FILE="${WORKBUDDY_LOCK_FILE:-${XDG_RUNTIME_DIR:-/tmp}/install-workbuddy-${UID}.lock}"
readonly OS_RELEASE_FILE="${WORKBUDDY_OS_RELEASE_FILE:-/etc/os-release}"
readonly LOCAL_BIN_DIR="${WORKBUDDY_LOCAL_BIN_DIR:-${HOME}/.local/bin}"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly UPDATER_SOURCE="${WORKBUDDY_UPDATER_SOURCE:-${SCRIPT_DIR}/update-workbuddy.sh}"
readonly UPDATER_RAW_URL="https://raw.githubusercontent.com/otnamhcar/install-workbuddy-ubuntu/docs/initial-guides/scripts/update-workbuddy.sh"

readonly CURL_BIN="${WORKBUDDY_CURL_BIN:-curl}"
readonly DPKG_BIN="${WORKBUDDY_DPKG_BIN:-dpkg}"
readonly DPKG_QUERY_BIN="${WORKBUDDY_DPKG_QUERY_BIN:-dpkg-query}"
readonly DPKG_DEB_BIN="${WORKBUDDY_DPKG_DEB_BIN:-dpkg-deb}"
readonly APT_GET_BIN="${WORKBUDDY_APT_GET_BIN:-/usr/bin/apt-get}"
readonly SUDO_BIN="${WORKBUDDY_SUDO_BIN:-sudo}"
readonly UNSHARE_BIN="${WORKBUDDY_UNSHARE_BIN:-unshare}"
readonly APPARMOR_USERNS_SYSCTL="${WORKBUDDY_APPARMOR_USERNS_SYSCTL:-/proc/sys/kernel/apparmor_restrict_unprivileged_userns}"
readonly ICON_CACHE_DIR="${WORKBUDDY_ICON_CACHE_DIR:-/usr/share/icons/hicolor}"
readonly DESKTOP_CACHE_DIR="${WORKBUDDY_DESKTOP_CACHE_DIR:-/usr/share/applications}"
readonly MIME_CACHE_DIR="${WORKBUDDY_MIME_CACHE_DIR:-/usr/share/mime}"

PYTHON_BIN="${WORKBUDDY_PYTHON_BIN:-}"
if [[ -z "$PYTHON_BIN" ]]; then
    if [[ -x /usr/bin/python3 ]]; then
        PYTHON_BIN="/usr/bin/python3"
    else
        PYTHON_BIN="$(command -v python3 2>/dev/null || true)"
    fi
fi

# Runtime state
DRY_RUN=0
INSTALL_UPDATER=0
SHOW_HELP=0
TEMP_DIR=""
LOCK_FD=""

OS_DESC="unknown"
API_VERSION=""
API_PRODUCT_VERSION=""
API_URL_RAW=""
API_SHA256=""
BASE_VERSION=""

RESOLVED_URL=""
URL_NORMALIZED=0
EXPECTED_CONTENT_LENGTH=""
CDN_MD5=""

DEB_USES_SPACE_PATH=""
DOWNLOADED_DEB=""

# ---------------------------------------------------------------------------
# Logging & Cleanup
# ---------------------------------------------------------------------------
log_info() {
    printf '[INFO] %s\n' "$*"
}

log_warn() {
    printf '[WARN] %s\n' "$*" >&2
}

log_error() {
    printf '[ERROR] %s\n' "$*" >&2
}

cleanup() {
    local rc=$?
    if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then
        rm -rf -- "$TEMP_DIR" || true
    fi
    if [[ -n "$LOCK_FD" ]]; then
        eval "exec ${LOCK_FD}>&-" 2>/dev/null || true
        LOCK_FD=""
    fi
    return "$rc"
}

on_int() {
    log_error "Interrupted by user (SIGINT)."
    exit 130
}

on_term() {
    log_error "Terminated (SIGTERM)."
    exit 143
}

trap cleanup EXIT
trap on_int INT
trap on_term TERM

ensure_temp_dir() {
    if [[ -z "$TEMP_DIR" ]]; then
        TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/install-workbuddy.XXXXXX")"
        chmod 700 "$TEMP_DIR"
    fi
}

# ---------------------------------------------------------------------------
# Help & Argument Parsing
# ---------------------------------------------------------------------------
usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME}.sh [OPTION]...

Perform a safe fresh install of the international WorkBuddy AI Linux package
(${EXPECTED_PKG}, workbuddy.ai) on Ubuntu/Linux Mint (${EXPECTED_ARCH}).

Options:
  --dry-run          Run read-only preflight checks and display planned actions
                     without downloading the .deb package or invoking sudo
  --install-updater  Also install update-workbuddy to ${LOCAL_BIN_DIR}/update-workbuddy
                     after installation (if scripts/update-workbuddy.sh is available
                     locally; otherwise prints the curl command to install it)
  --help, -h         Display this help message and exit

Exit codes:
  0  Success (or dry-run passed)
  1  General error, unsupported OS/arch, lock contention, China package conflict,
     unsafe /opt leftovers, or API/URL/package validation failure
  2  Invalid command-line arguments
  3  ${EXPECTED_PKG} is already installed (use update-workbuddy instead)
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run)
                DRY_RUN=1
                ;;
            --install-updater)
                INSTALL_UPDATER=1
                ;;
            --help|-h)
                SHOW_HELP=1
                ;;
            *)
                log_error "Unknown argument: $1"
                usage >&2
                exit 2
                ;;
        esac
        shift
    done
}

# ---------------------------------------------------------------------------
# Locking & Prerequisites
# ---------------------------------------------------------------------------
acquire_lock() {
    local lock_dir
    lock_dir="$(dirname "$LOCK_FILE")"
    if [[ ! -d "$lock_dir" ]]; then
        mkdir -p "$lock_dir" 2>/dev/null || {
            log_error "Cannot create lock directory: $lock_dir"
            exit 1
        }
    fi

    exec {LOCK_FD}>"$LOCK_FILE" || {
        log_error "Cannot open lock file: $LOCK_FILE"
        exit 1
    }

    if ! flock -n "$LOCK_FD"; then
        log_error "Another ${SCRIPT_NAME} instance is already running (lock: ${LOCK_FILE})."
        eval "exec ${LOCK_FD}>&-" 2>/dev/null || true
        LOCK_FD=""
        exit 1
    fi
}

require_cmd() {
    local cmd="$1"
    if [[ -z "$cmd" ]]; then
        return 1
    fi
    if [[ "$cmd" == */* ]]; then
        [[ -x "$cmd" ]]
    else
        command -v "$cmd" >/dev/null 2>&1
    fi
}

check_os() {
    if [[ ! -r "$OS_RELEASE_FILE" ]]; then
        log_warn "Cannot read ${OS_RELEASE_FILE}; skipping OS family verification."
        return 0
    fi

    local os_id="" os_id_like="" os_ver="" os_pretty="" line key val
    while IFS='=' read -r key val || [[ -n "$key" ]]; do
        [[ -z "$key" || "$key" == \#* ]] && continue
        val="${val#\"}"
        val="${val%\"}"
        case "$key" in
            ID) os_id="${val,,}" ;;
            ID_LIKE) os_id_like="${val,,}" ;;
            VERSION_ID) os_ver="$val" ;;
            PRETTY_NAME) os_pretty="$val" ;;
        esac
    done < "$OS_RELEASE_FILE"

    OS_DESC="${os_pretty:-${os_id} ${os_ver}}"

    if [[ "$os_id" != "ubuntu" && "$os_id" != "linuxmint" && "$os_id" != "debian" \
          && "$os_id_like" != *"ubuntu"* && "$os_id_like" != *"debian"* ]]; then
        log_error "Unsupported OS '${OS_DESC}'. This installer requires an Ubuntu/Debian-based distribution."
        exit 1
    fi

    case "${os_id}:${os_ver}" in
        ubuntu:22.04|ubuntu:24.04|ubuntu:26.04|linuxmint:21*|linuxmint:22*)
            ;;
        *)
            log_warn "OS '${OS_DESC}' is Debian/Ubuntu-based but outside the primary target list (Ubuntu 22.04/24.04/26.04, Linux Mint 21.x/22.x)."
            ;;
    esac
}

check_prerequisites() {
    check_os

    local missing=()
    require_cmd "$CURL_BIN" || missing+=("curl")
    require_cmd "$PYTHON_BIN" || missing+=("python3")
    require_cmd "$DPKG_BIN" || missing+=("dpkg")
    require_cmd "$DPKG_QUERY_BIN" || missing+=("dpkg-query")
    require_cmd "$DPKG_DEB_BIN" || missing+=("dpkg-deb")
    require_cmd "flock" || missing+=("flock")

    if [[ ${#missing[@]} -gt 0 ]]; then
        log_error "Missing required tools: ${missing[*]}"
        exit 1
    fi

    local arch
    arch="$("$DPKG_BIN" --print-architecture)"
    if [[ "$arch" != "$EXPECTED_ARCH" ]]; then
        log_error "Unsupported architecture '${arch}'. Expected '${EXPECTED_ARCH}'."
        exit 1
    fi
}

# ---------------------------------------------------------------------------
# Existing Package & /opt Guards
# ---------------------------------------------------------------------------
query_pkg_version() {
    local pkg="$1"
    local out status version
    if ! out="$("$DPKG_QUERY_BIN" -W -f='${Status}\t${Version}\n' "$pkg" 2>/dev/null)"; then
        return 1
    fi
    IFS=$'\t' read -r status version <<< "$out"
    if [[ "$status" == "install ok installed" && -n "$version" ]]; then
        printf '%s\n' "$version"
        return 0
    fi
    return 1
}

check_existing_install() {
    local existing_ver china_ver
    if existing_ver="$(query_pkg_version "$EXPECTED_PKG")"; then
        log_info "Package '${EXPECTED_PKG}' is already installed (version ${existing_ver})."
        log_info "This script is for fresh installs only. Use 'update-workbuddy' to check or apply updates."
        exit 3
    fi

    if china_ver="$(query_pkg_version "$CHINA_PKG")"; then
        log_error "Conflicting China build '${CHINA_PKG}' (version ${china_ver}) is installed."
        log_error "Accounts for workbuddy.cn do not work with workbuddy.ai. Refusing to auto-remove it."
        log_error "Remove it manually first if intended (e.g., sudo /usr/bin/apt-get remove ${CHINA_PKG}), then retry."
        exit 1
    fi
}

check_clean_opt_paths() {
    local dirty=0
    if [[ -e "$OPT_ORIG" || -L "$OPT_ORIG" ]]; then
        log_error "Unexpected existing path found: '${OPT_ORIG}'"
        dirty=1
    fi
    if [[ -e "$OPT_NORM" || -L "$OPT_NORM" ]]; then
        log_error "Unexpected existing path found: '${OPT_NORM}'"
        dirty=1
    fi

    if [[ "$dirty" -eq 1 ]]; then
        cat >&2 <<EOF
Refusing fresh install because leftover files, directories, or symlinks exist under /opt.
No changes were made. Inspect manually before retrying:
  ls -la "${OPT_ORIG}" "${OPT_NORM}"
EOF
        exit 1
    fi
}

# ---------------------------------------------------------------------------
# URL Validation & API Metadata Parsing
# ---------------------------------------------------------------------------
validate_url() {
    local url="$1"
    local require_deb="${2:-1}"
    "$PYTHON_BIN" - "$url" "$ALLOWED_HOSTS" "$require_deb" <<'PY'
import sys
from urllib.parse import urlsplit, unquote

url = sys.argv[1]
allowed = {h.strip().lower().rstrip(".") for h in sys.argv[2].split(",") if h.strip()}
require_deb = sys.argv[3] == "1"

if not url or any(ord(c) < 33 or ord(c) == 127 for c in url):
    print("URL is empty or contains whitespace/control characters", file=sys.stderr)
    sys.exit(1)

parts = urlsplit(url)
if parts.scheme.lower() != "https":
    print(f"URL must use https:// (got '{parts.scheme}')", file=sys.stderr)
    sys.exit(1)

if parts.username is not None or parts.password is not None:
    print("URL must not contain embedded credentials", file=sys.stderr)
    sys.exit(1)

host = (parts.hostname or "").lower().rstrip(".")
if not host or host not in allowed:
    print(f"Untrusted URL host '{host}'. Allowed: {', '.join(sorted(allowed))}", file=sys.stderr)
    sys.exit(1)

decoded_path = unquote(parts.path or "")
segments = [s for s in decoded_path.split("/") if s]
if any(s in (".", "..") for s in segments) or "\\" in decoded_path:
    print("URL path contains unsafe traversal segments", file=sys.stderr)
    sys.exit(1)

if require_deb and not decoded_path.lower().endswith(".deb"):
    print(f"Download URL path does not end with .deb: {parts.path}", file=sys.stderr)
    sys.exit(1)
PY
}

fetch_release_metadata() {
    if ! validate_url "$API_URL" 0; then
        log_error "Refusing to query unsafe update API URL: ${API_URL}"
        exit 1
    fi

    local raw_json
    if ! raw_json="$("$CURL_BIN" -fsS \
        --proto '=https' \
        --proto-redir '=https' \
        --tlsv1.2 \
        --connect-timeout 15 \
        --max-time 30 \
        --retry 2 \
        --retry-delay 2 \
        "$API_URL")"; then
        log_error "Failed to fetch release metadata from official API."
        exit 1
    fi

    local parsed
    if ! parsed="$("$PYTHON_BIN" - "$raw_json" <<'PY'
import json
import re
import sys

try:
    data = json.loads(sys.argv[1])
except json.JSONDecodeError as exc:
    print(f"Invalid JSON from update API: {exc}", file=sys.stderr)
    sys.exit(1)

if not isinstance(data, dict):
    print("Update API response must be a JSON object", file=sys.stderr)
    sys.exit(1)

version = data.get("version")
url = data.get("url")
product_version = data.get("productVersion", "")
sha256hash = data.get("sha256hash", "")

if not isinstance(version, str) or not version.strip():
    print("Update API response missing non-empty 'version' field", file=sys.stderr)
    sys.exit(1)
version = version.strip()
if not re.match(r"^[0-9][0-9A-Za-z.+:~-]*$", version):
    print(f"Update API 'version' has unexpected format: {version}", file=sys.stderr)
    sys.exit(1)

if not isinstance(url, str) or not url.strip():
    print("Update API response missing non-empty 'url' field", file=sys.stderr)
    sys.exit(1)
url = url.strip()

if product_version is None:
    product_version = ""
if not isinstance(product_version, str):
    print("Update API 'productVersion' must be a string", file=sys.stderr)
    sys.exit(1)
product_version = product_version.strip()

if sha256hash is None:
    sha256hash = ""
if not isinstance(sha256hash, str):
    print("Update API 'sha256hash' must be a string", file=sys.stderr)
    sys.exit(1)
sha256hash = sha256hash.strip().lower()
if sha256hash and not re.match(r"^[0-9a-f]{64}$", sha256hash):
    print(f"Update API 'sha256hash' is not a valid SHA-256 hex digest: {sha256hash}", file=sys.stderr)
    sys.exit(1)

for field_name, value in (("version", version), ("url", url), ("productVersion", product_version), ("sha256hash", sha256hash)):
    if any(ch in value for ch in ("\t", "\n", "\r")):
        print(f"Update API '{field_name}' contains control characters", file=sys.stderr)
        sys.exit(1)

print(version)
print(url)
print(product_version)
print(sha256hash)
PY
)"; then
        log_error "Update API response failed validation."
        exit 1
    fi

    local fields=()
    mapfile -t fields <<< "$parsed"
    API_VERSION="${fields[0]:-}"
    API_URL_RAW="${fields[1]:-}"
    API_PRODUCT_VERSION="${fields[2]:-}"
    API_SHA256="${fields[3]:-}"

    BASE_VERSION="$API_VERSION"
    if [[ "$API_VERSION" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\.[0-9]+$ ]]; then
        BASE_VERSION="${BASH_REMATCH[1]}"
    fi

    if ! validate_url "$API_URL_RAW" 1; then
        log_error "Rejected unsafe download URL from API: ${API_URL_RAW}"
        exit 1
    fi
}

# ---------------------------------------------------------------------------
# CDN URL Probing & Conditional Normalization
# ---------------------------------------------------------------------------
parse_response_headers() {
    local hdr_file="$1"
    "$PYTHON_BIN" - "$hdr_file" <<'PY'
import re
import sys

with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as fh:
    content = fh.read()

blocks = re.split(r"\r?\n\r?\n", content.strip())
last_block = blocks[-1] if blocks else ""

content_length = ""
cos_md5 = ""

for line in last_block.splitlines():
    if ":" not in line:
        continue
    k, v = line.split(":", 1)
    kl = k.strip().lower()
    vs = v.strip()
    if kl == "content-length" and vs.isdigit():
        content_length = vs
    elif kl == "x-cos-meta-md5" and re.match(r"^[0-9a-fA-F]{32}$", vs):
        cos_md5 = vs.lower()

print(f"{content_length}\t{cos_md5}")
PY
}

probe_url_head() {
    local url="$1"
    local hdr_file="$2"
    local meta status effective_url

    if ! meta="$("$CURL_BIN" -sS -I -L \
        --proto '=https' \
        --proto-redir '=https' \
        --tlsv1.2 \
        --connect-timeout 15 \
        --max-time 30 \
        --retry 2 \
        --retry-delay 2 \
        -o "$hdr_file" \
        -w '%{http_code}\t%{url_effective}' \
        "$url")"; then
        log_error "HEAD request failed for: ${url}"
        return 1
    fi

    IFS=$'\t' read -r status effective_url <<< "$meta"

    if ! validate_url "$effective_url" 1; then
        log_error "Redirect destination rejected: ${effective_url}"
        return 2
    fi

    printf '%s\t%s\n' "$status" "$effective_url"
    return 0
}

resolve_download_url() {
    ensure_temp_dir
    local hdr_file="${TEMP_DIR}/head.headers"
    local probe_out status effective_url

    if ! probe_out="$(probe_url_head "$API_URL_RAW" "$hdr_file")"; then
        local prc=$?
        if [[ "$prc" -eq 2 ]]; then
            exit 1
        fi
        status="000"
        effective_url="$API_URL_RAW"
    else
        IFS=$'\t' read -r status effective_url <<< "$probe_out"
    fi

    if [[ "$status" == "200" ]]; then
        RESOLVED_URL="$effective_url"
        URL_NORMALIZED=0
    elif [[ "$API_URL_RAW" == *"/linux-x64-deb/"* || "$API_URL_RAW" == *"WorkBuddy-linux-x64-deb-"* ]]; then
        local normalized
        normalized="${API_URL_RAW//\/linux-x64-deb\//\/linux-x64\/}"
        normalized="${normalized//WorkBuddy-linux-x64-deb-/WorkBuddy-linux-x64-}"

        log_warn "Raw API download URL returned HTTP ${status}; trying normalized CDN URL."
        if ! validate_url "$normalized" 1; then
            log_error "Normalized CDN URL failed validation: ${normalized}"
            exit 1
        fi

        if ! probe_out="$(probe_url_head "$normalized" "$hdr_file")"; then
            log_error "Normalized CDN URL is unreachable: ${normalized}"
            exit 1
        fi
        IFS=$'\t' read -r status effective_url <<< "$probe_out"
        if [[ "$status" != "200" ]]; then
            log_error "Normalized CDN URL returned HTTP ${status}: ${effective_url}"
            exit 1
        fi

        RESOLVED_URL="$effective_url"
        URL_NORMALIZED=1
    else
        log_error "Download URL returned HTTP ${status} and does not match the known normalization pattern: ${API_URL_RAW}"
        exit 1
    fi

    local hdr_meta
    hdr_meta="$(parse_response_headers "$hdr_file")"
    IFS=$'\t' read -r EXPECTED_CONTENT_LENGTH CDN_MD5 <<< "$hdr_meta"
}

# ---------------------------------------------------------------------------
# Download & .deb Package Validation
# ---------------------------------------------------------------------------
download_and_validate_deb() {
    ensure_temp_dir
    local deb_file="${TEMP_DIR}/${EXPECTED_PKG}.deb"
    local effective_url

    log_info "Downloading package from: ${RESOLVED_URL}"
    if ! effective_url="$("$CURL_BIN" -fL \
        --proto '=https' \
        --proto-redir '=https' \
        --tlsv1.2 \
        --connect-timeout 15 \
        --max-time 900 \
        --retry 3 \
        --retry-delay 2 \
        --progress-bar \
        -o "$deb_file" \
        -w '%{url_effective}' \
        "$RESOLVED_URL")"; then
        log_error "Package download failed."
        exit 1
    fi

    if ! validate_url "$effective_url" 1; then
        log_error "Final download URL rejected after redirect: ${effective_url}"
        exit 1
    fi

    if [[ ! -s "$deb_file" ]]; then
        log_error "Downloaded file is empty or missing."
        exit 1
    fi

    local actual_size
    actual_size="$(stat -c%s "$deb_file")"
    if [[ -n "$EXPECTED_CONTENT_LENGTH" && "$EXPECTED_CONTENT_LENGTH" -gt 0 ]]; then
        if [[ "$actual_size" != "$EXPECTED_CONTENT_LENGTH" ]]; then
            log_error "Download size mismatch: expected ${EXPECTED_CONTENT_LENGTH} bytes, got ${actual_size} bytes."
            exit 1
        fi
        log_info "Verified download size: ${actual_size} bytes."
    else
        log_info "Downloaded size: ${actual_size} bytes (server did not report Content-Length)."
    fi

    if [[ -n "$API_SHA256" ]]; then
        local actual_sha256
        actual_sha256="$(sha256sum "$deb_file" | awk '{print $1}')"
        if [[ "${actual_sha256,,}" != "${API_SHA256,,}" ]]; then
            log_error "SHA-256 verification failed! Expected ${API_SHA256}, got ${actual_sha256}."
            exit 1
        fi
        log_info "SHA-256 verified against vendor API metadata."
    else
        log_warn "Vendor API did not provide a sha256hash or GPG signature."
        log_warn "Cryptographic authenticity cannot be verified from API metadata alone."
        if [[ -n "$CDN_MD5" ]]; then
            local actual_md5
            actual_md5="$(md5sum "$deb_file" | awk '{print $1}')"
            if [[ "${actual_md5,,}" != "${CDN_MD5,,}" ]]; then
                log_error "Transport integrity check failed (x-cos-meta-md5 mismatch): expected ${CDN_MD5}, got ${actual_md5}."
                exit 1
            fi
            log_info "Transport MD5 matches CDN x-cos-meta-md5 (corruption check only, NOT cryptographic authenticity)."
        else
            local local_sha256
            local_sha256="$(sha256sum "$deb_file" | awk '{print $1}')"
            log_info "Locally computed SHA-256 (for logging only, NOT vendor-verified): ${local_sha256}"
        fi
    fi

    local pkg_name pkg_arch pkg_ver
    pkg_name="$("$DPKG_DEB_BIN" -f "$deb_file" Package 2>/dev/null || true)"
    pkg_arch="$("$DPKG_DEB_BIN" -f "$deb_file" Architecture 2>/dev/null || true)"
    pkg_ver="$("$DPKG_DEB_BIN" -f "$deb_file" Version 2>/dev/null || true)"

    if [[ "$pkg_name" != "$EXPECTED_PKG" ]]; then
        log_error "Package name mismatch: expected '${EXPECTED_PKG}', got '${pkg_name}'."
        exit 1
    fi

    if [[ "$pkg_arch" != "$EXPECTED_ARCH" ]]; then
        log_error "Package architecture mismatch: expected '${EXPECTED_ARCH}', got '${pkg_arch}'."
        exit 1
    fi

    if [[ "$pkg_ver" != "$API_VERSION" && "$pkg_ver" != "$BASE_VERSION" ]]; then
        log_error "Package version mismatch: got '${pkg_ver}', expected '${API_VERSION}' (or base '${BASE_VERSION}')."
        exit 1
    fi

    log_info "Package metadata validated: ${pkg_name} ${pkg_ver} (${pkg_arch})."

    local contents
    if ! contents="$("$DPKG_DEB_BIN" -c "$deb_file" 2>/dev/null)"; then
        log_error "Failed to inspect .deb archive contents with dpkg-deb -c."
        exit 1
    fi

    if printf '%s\n' "$contents" | grep -qE "(\./|/)opt/WorkBuddy AI/"; then
        DEB_USES_SPACE_PATH=1
        log_info "Package installs under '/opt/WorkBuddy AI/'."
    elif printf '%s\n' "$contents" | grep -qE "(\./|/)opt/WorkBuddyAI/"; then
        DEB_USES_SPACE_PATH=0
        log_info "Package installs directly under '/opt/WorkBuddyAI/' (no path migration required)."
    else
        log_warn "Could not detect '/opt/WorkBuddy AI/' or '/opt/WorkBuddyAI/' in package contents; proceeding cautiously."
        DEB_USES_SPACE_PATH=0
    fi

    DOWNLOADED_DEB="$deb_file"
}

# ---------------------------------------------------------------------------
# Privileged Installation & Post-Install Setup
# ---------------------------------------------------------------------------
needs_suid_sandbox() {
    if [[ -r "$APPARMOR_USERNS_SYSCTL" ]]; then
        local val
        val="$(cat "$APPARMOR_USERNS_SYSCTL" 2>/dev/null || true)"
        if [[ "$val" == "1" ]]; then
            return 0
        fi
    fi

    if ! "$UNSHARE_BIN" --user true >/dev/null 2>&1; then
        return 0
    fi

    return 1
}

print_recovery_guidance() {
    cat >&2 <<EOF

[RECOVERY] Fresh installation did not complete cleanly. No automatic rollback was performed.
Recommended manual recovery steps:
  1. Inspect package and /opt state:
       dpkg -s ${EXPECTED_PKG}
       ls -la "${OPT_ORIG}" "${OPT_NORM}"
  2. If apt/dpkg was interrupted:
       sudo dpkg --configure -a
       sudo ${APT_GET_BIN} install -f
  3. If you want to clean up and start over:
       sudo ${APT_GET_BIN} remove ${EXPECTED_PKG}
       sudo rm -f "${WRAPPER_BIN}" "${WRAPPER_ALIAS}" "${DESKTOP_FILE}"
EOF
}

install_updater_if_requested() {
    if [[ "$INSTALL_UPDATER" != "1" ]]; then
        return 0
    fi

    local target="${LOCAL_BIN_DIR}/update-workbuddy"
    if [[ -e "$target" || -L "$target" ]]; then
        log_warn "'${target}' already exists; skipping updater installation to avoid overwriting it."
        return 0
    fi

    if [[ -f "$UPDATER_SOURCE" ]]; then
        mkdir -p "$LOCAL_BIN_DIR"
        install -m 755 "$UPDATER_SOURCE" "$target"
        log_info "Installed updater to ${target}."
    else
        log_warn "Local scripts/update-workbuddy.sh not found alongside this script."
        log_info "To install the updater separately:"
        printf '  mkdir -p "%s"\n' "$LOCAL_BIN_DIR"
        printf '  curl -fsSL "%s" -o "%s"\n' "$UPDATER_RAW_URL" "$target"
        printf '  chmod 755 "%s"\n' "$target"
    fi
}

perform_install() {
    local deb_file="$1"

    log_info "Installing ${EXPECTED_PKG} via ${APT_GET_BIN} (sudo required)..."
    if ! "$SUDO_BIN" "$APT_GET_BIN" install -y "$deb_file"; then
        log_error "apt-get installation failed."
        print_recovery_guidance
        exit 1
    fi

    if [[ "$DEB_USES_SPACE_PATH" == "1" ]]; then
        if [[ -d "$OPT_ORIG" && ! -L "$OPT_ORIG" && ! -e "$OPT_NORM" && ! -L "$OPT_NORM" ]]; then
            log_info "Normalizing installation directory: '${OPT_ORIG}' -> '${OPT_NORM}'..."
            if ! "$SUDO_BIN" mv -- "$OPT_ORIG" "$OPT_NORM" || ! "$SUDO_BIN" ln -s -- "$OPT_NORM" "$OPT_ORIG"; then
                log_error "Failed to normalize installation directory."
                print_recovery_guidance
                exit 1
            fi
        fi
    fi

    local active_dir=""
    if [[ -d "$OPT_NORM" && ! -L "$OPT_NORM" ]]; then
        active_dir="$OPT_NORM"
    elif [[ -d "$OPT_ORIG" && ! -L "$OPT_ORIG" ]]; then
        active_dir="$OPT_ORIG"
    else
        log_error "Active installation directory not found after install."
        print_recovery_guidance
        exit 1
    fi

    # Electron chrome-sandbox verification (never uses --no-sandbox)
    local sandbox_path="${active_dir}/chrome-sandbox"
    if [[ -L "$sandbox_path" ]]; then
        log_error "Refusing to modify '${sandbox_path}': unexpected symbolic link."
        print_recovery_guidance
        exit 1
    elif [[ -f "$sandbox_path" ]]; then
        if needs_suid_sandbox; then
            log_info "Applying SUID permissions (root:root, 4755) to ${sandbox_path}..."
            if ! "$SUDO_BIN" chown root:root "$sandbox_path" || ! "$SUDO_BIN" chmod 4755 "$sandbox_path"; then
                log_error "Failed to configure chrome-sandbox permissions."
                print_recovery_guidance
                exit 1
            fi
        else
            log_info "Unprivileged user namespaces available; leaving chrome-sandbox permissions as packaged."
        fi
    else
        log_warn "chrome-sandbox not found at '${sandbox_path}'."
    fi

    # CLI wrappers
    log_info "Creating CLI wrapper at ${WRAPPER_BIN}..."
    printf '#!/usr/bin/env bash\nexec "%s/workbuddyai" "$@"\n' "$active_dir" | "$SUDO_BIN" tee "$WRAPPER_BIN" >/dev/null
    "$SUDO_BIN" chmod 755 "$WRAPPER_BIN"
    "$SUDO_BIN" ln -sfn -- "$WRAPPER_BIN" "$WRAPPER_ALIAS"

    # Desktop launcher & icon
    log_info "Configuring desktop entry at ${DESKTOP_FILE}..."
    "$SUDO_BIN" tee "$DESKTOP_FILE" >/dev/null <<EOF
[Desktop Entry]
Name=WorkBuddy AI
Exec=${active_dir}/workbuddyai %U
TryExec=${active_dir}/workbuddyai
Terminal=false
Type=Application
Icon=workbuddyai
StartupWMClass=WorkBuddy AI
Comment=WorkBuddy Desktop - AI Agent Desktop Application
MimeType=x-scheme-handler/workbuddy-ai;
Categories=Development;
EOF

    if [[ -f "$ICON_SRC" ]]; then
        "$SUDO_BIN" cp -- "$ICON_SRC" "$ICON_PIXMAP"
    fi

    if command -v gtk-update-icon-cache >/dev/null 2>&1 && [[ -d "$ICON_CACHE_DIR" ]]; then
        "$SUDO_BIN" gtk-update-icon-cache -f "$ICON_CACHE_DIR" >/dev/null 2>&1 || true
    fi
    if command -v update-desktop-database >/dev/null 2>&1 && [[ -d "$DESKTOP_CACHE_DIR" ]]; then
        "$SUDO_BIN" update-desktop-database "$DESKTOP_CACHE_DIR" >/dev/null 2>&1 || true
    fi
    if command -v update-mime-database >/dev/null 2>&1 && [[ -d "$MIME_CACHE_DIR" ]]; then
        "$SUDO_BIN" update-mime-database "$MIME_CACHE_DIR" >/dev/null 2>&1 || true
    fi

    install_updater_if_requested

    log_info "WorkBuddy AI (${API_VERSION}) installed successfully."
    log_info "Launch from your application menu or run: workbuddyai"
    log_info "Sign in with a https://www.workbuddy.ai/ account (not workbuddy.cn)."
}

# ---------------------------------------------------------------------------
# Summary, Dry-Run & Confirmation
# ---------------------------------------------------------------------------
print_summary() {
    log_info "OS                : ${OS_DESC}"
    log_info "Release version   : ${API_VERSION}"
    log_info "Resolved URL      : ${RESOLVED_URL}"
    if [[ "$URL_NORMALIZED" == "1" ]]; then
        log_info "URL normalized    : yes (rewrote linux-x64-deb -> linux-x64)"
    else
        log_info "URL normalized    : no (used raw API URL)"
    fi
    if [[ -n "$EXPECTED_CONTENT_LENGTH" ]]; then
        log_info "Content-Length    : ${EXPECTED_CONTENT_LENGTH} bytes"
    fi
    if [[ -n "$API_SHA256" ]]; then
        log_info "Vendor SHA-256    : ${API_SHA256}"
    else
        log_warn "Vendor SHA-256    : unavailable (no sha256hash or GPG signature in API response)"
    fi
    log_info "/opt paths        : clean (ready for fresh install)"
}

print_dry_run_plan() {
    printf '\n[DRY-RUN] Planned actions (no download of .deb and no sudo/system changes):\n'
    printf '  1. Download .deb from %s into private temp directory\n' "$RESOLVED_URL"
    printf '  2. Validate size, checksum (if available), and dpkg-deb metadata\n'
    printf '  3. Install via: sudo %s install -y <deb>\n' "$APT_GET_BIN"
    printf '  4. Normalize %s -> %s and symlink back if .deb uses space path\n' "$OPT_ORIG" "$OPT_NORM"
    printf '  5. Verify chrome-sandbox permissions (no --no-sandbox)\n'
    printf '  6. Create CLI wrappers (%s, %s)\n' "$WRAPPER_BIN" "$WRAPPER_ALIAS"
    printf '  7. Write %s (StartupWMClass=WorkBuddy AI), copy icon, refresh caches\n' "$DESKTOP_FILE"
    if [[ "$INSTALL_UPDATER" == "1" ]]; then
        printf '  8. Install update-workbuddy into %s/update-workbuddy (if local script exists)\n' "$LOCAL_BIN_DIR"
    fi
    printf '  - Clean up temporary directory on exit\n'
}

confirm_action() {
    local prompt="$1"
    local reply=""

    read -r -p "$prompt" reply || {
        log_error "No confirmation received (stdin closed). Aborting."
        return 1
    }

    [[ "$reply" == "y" || "$reply" == "Y" || "$reply" == "yes" || "$reply" == "YES" ]]
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    parse_args "$@"

    if [[ "$SHOW_HELP" -eq 1 ]]; then
        usage
        exit 0
    fi

    check_prerequisites
    acquire_lock
    check_existing_install
    check_clean_opt_paths
    fetch_release_metadata
    resolve_download_url
    print_summary

    if [[ "$DRY_RUN" -eq 1 ]]; then
        print_dry_run_plan
        exit 0
    fi

    if ! confirm_action "Proceed to download and install ${EXPECTED_PKG} (${API_VERSION})? [y/N]: "; then
        log_info "Installation cancelled by user."
        exit 0
    fi

    download_and_validate_deb
    perform_install "$DOWNLOADED_DEB"
}

main "$@"
