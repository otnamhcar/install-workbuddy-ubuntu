#!/usr/bin/env bash
# Non-destructive automated test suite for scripts/install-workbuddy.sh
# Runs strictly inside an isolated temporary directory with mocked curl,
# dpkg-query, apt-get, sudo, and os-release fixtures. Never invokes real sudo.

set -euo pipefail
IFS=$'\n\t'

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${REPO_ROOT}/scripts/install-workbuddy.sh"

TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/test-install-workbuddy.XXXXXX")"
trap 'rm -rf -- "$TEST_ROOT"' EXIT

PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '[PASS] %s\n' "$1"
}

fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf '[FAIL] %s\n' "$1" >&2
    if [[ -n "${2:-}" ]]; then
        printf '       %s\n' "$2" >&2
    fi
}

skip() {
    SKIP_COUNT=$((SKIP_COUNT + 1))
    printf '[SKIP] %s\n' "$1"
}

build_deb() {
    local out_deb="$1"
    local pkg_name="$2"
    local pkg_ver="$3"
    local pkg_arch="$4"
    local install_dir_name="$5"

    local stage
    stage="$(mktemp -d "${TEST_ROOT}/debstage.XXXXXX")"
    mkdir -p "${stage}/DEBIAN" "${stage}/opt/${install_dir_name}"
    cat > "${stage}/DEBIAN/control" <<EOF
Package: ${pkg_name}
Version: ${pkg_ver}
Architecture: ${pkg_arch}
Maintainer: Test <test@example.invalid>
Description: Mock WorkBuddy AI package for installer tests
EOF
    printf '#!/usr/bin/env bash\nexit 0\n' > "${stage}/opt/${install_dir_name}/workbuddyai"
    chmod 755 "${stage}/opt/${install_dir_name}/workbuddyai"
    printf 'mock-sandbox' > "${stage}/opt/${install_dir_name}/chrome-sandbox"
    chmod 755 "${stage}/opt/${install_dir_name}/chrome-sandbox"
    dpkg-deb --build --root-owner-group "$stage" "$out_deb" >/dev/null
    rm -rf -- "$stage"
}

MOCK_BIN="${TEST_ROOT}/bin"
mkdir -p "$MOCK_BIN"

cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

out_file=""
write_fmt=""
is_head=0
url=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -I|--head) is_head=1 ;;
        -o) out_file="$2"; shift ;;
        -w) write_fmt="$2"; shift ;;
        --proto|--proto-redir|--connect-timeout|--max-time|--retry|--retry-delay) shift ;;
        -*) ;;
        *) url="$1" ;;
    esac
    shift
done

if [[ -n "${MOCK_CURL_FAIL_RC:-}" ]]; then
    exit "$MOCK_CURL_FAIL_RC"
fi

if [[ "$url" == *"/v2/update"* ]]; then
    printf '%s' "${MOCK_API_JSON}"
    exit 0
fi

if [[ "$is_head" -eq 1 ]]; then
    eff="${MOCK_HEAD_EFFECTIVE_URL:-$url}"
    status="${MOCK_HEAD_STATUS:-200}"
    if [[ -n "${MOCK_HEAD_RAW_STATUS:-}" && "$url" == *"/linux-x64-deb/"* ]]; then
        status="$MOCK_HEAD_RAW_STATUS"
    elif [[ -n "${MOCK_HEAD_NORM_STATUS:-}" && "$url" == *"/linux-x64/"* ]]; then
        status="$MOCK_HEAD_NORM_STATUS"
    fi

    cl=""
    md5=""
    if [[ -n "${MOCK_DEB_FILE:-}" && -f "${MOCK_DEB_FILE}" && "$status" == "200" ]]; then
        cl="$(stat -c%s "${MOCK_DEB_FILE}")"
        md5="$(md5sum "${MOCK_DEB_FILE}" | awk '{print $1}')"
    fi
    [[ -n "${MOCK_HEAD_CONTENT_LENGTH:-}" ]] && cl="$MOCK_HEAD_CONTENT_LENGTH"
    [[ -n "${MOCK_HEAD_MD5:-}" ]] && md5="$MOCK_HEAD_MD5"

    {
        printf 'HTTP/2 %s\r\n' "$status"
        printf 'content-type: application/x-debian-package\r\n'
        [[ -n "$cl" ]] && printf 'content-length: %s\r\n' "$cl"
        [[ -n "$md5" ]] && printf 'x-cos-meta-md5: %s\r\n' "$md5"
        printf '\r\n'
    } > "$out_file"

    if [[ -n "$write_fmt" ]]; then
        printf '%s\t%s' "$status" "$eff"
    fi
    exit 0
fi

if [[ -n "$out_file" ]]; then
    eff="${MOCK_DL_EFFECTIVE_URL:-$url}"
    if [[ -n "${MOCK_DEB_FILE:-}" && -f "${MOCK_DEB_FILE}" ]]; then
        cp -- "${MOCK_DEB_FILE}" "$out_file"
    else
        printf 'not-a-deb' > "$out_file"
    fi
    if [[ -n "$write_fmt" ]]; then
        printf '%s' "$eff"
    fi
    exit 0
fi
EOF
chmod 755 "${MOCK_BIN}/curl"

cat > "${MOCK_BIN}/dpkg-query" <<'EOF'
#!/usr/bin/env bash
pkg="${@: -1}"
if [[ "$pkg" == "workbuddyai" && "${MOCK_WORKBUDDYAI_INSTALLED:-0}" == "1" ]]; then
    printf 'install ok installed\t%s\n' "${MOCK_WORKBUDDYAI_VER:-5.5.2}"
    exit 0
fi
if [[ "$pkg" == "workbuddy" && "${MOCK_CHINA_INSTALLED:-0}" == "1" ]]; then
    printf 'install ok installed\t%s\n' "${MOCK_CHINA_VER:-1.0.0}"
    exit 0
fi
exit 1
EOF
chmod 755 "${MOCK_BIN}/dpkg-query"

cat > "${MOCK_BIN}/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${MOCK_SUDO_LOG}"
if [[ "${1:-}" == *"apt-get" ]]; then
    # Simulate dpkg extracting the package into MOCK_EXTRACT_DIR if requested
    if [[ -n "${MOCK_EXTRACT_DIR:-}" ]]; then
        mkdir -p "${MOCK_EXTRACT_DIR}"
        printf 'mock-sandbox' > "${MOCK_EXTRACT_DIR}/chrome-sandbox"
        chmod 755 "${MOCK_EXTRACT_DIR}/chrome-sandbox"
        printf '#!/usr/bin/env bash\nexit 0\n' > "${MOCK_EXTRACT_DIR}/workbuddyai"
        chmod 755 "${MOCK_EXTRACT_DIR}/workbuddyai"
    fi
    exit 0
fi
"$@"
EOF
chmod 755 "${MOCK_BIN}/sudo"

cat > "${MOCK_BIN}/apt-get" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod 755 "${MOCK_BIN}/apt-get"

cat > "${MOCK_BIN}/unshare" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod 755 "${MOCK_BIN}/unshare"

new_fixture() {
    FIX_DIR="$(mktemp -d "${TEST_ROOT}/fix.XXXXXX")"
    FIX_TMP="${FIX_DIR}/tmp"
    FIX_OPT="${FIX_DIR}/opt"
    FIX_USR="${FIX_DIR}/usr"
    FIX_LOCAL_BIN="${FIX_DIR}/local-bin"
    FIX_SUDO_LOG="${FIX_DIR}/sudo.log"
    FIX_OS_RELEASE="${FIX_DIR}/os-release"
    mkdir -p "$FIX_TMP" "$FIX_OPT" "$FIX_LOCAL_BIN" \
             "$FIX_USR/local/bin" "$FIX_USR/share/applications" \
             "$FIX_USR/share/icons/hicolor/256x256/apps" "$FIX_USR/share/pixmaps"
    cat > "$FIX_OS_RELEASE" <<'EOF'
NAME="Ubuntu"
VERSION_ID="24.04"
ID=ubuntu
ID_LIKE=debian
PRETTY_NAME="Ubuntu 24.04 LTS"
EOF
    : > "$FIX_SUDO_LOG"
}

run_installer() {
    local stdin_data="${1:-}"
    shift || true
    set +e
    OUT="$(printf '%s' "$stdin_data" | env \
        TMPDIR="${FIX_TMP}" \
        WORKBUDDY_OPT_ORIG="${FIX_OPT}/WorkBuddy AI" \
        WORKBUDDY_OPT_NORM="${FIX_OPT}/WorkBuddyAI" \
        WORKBUDDY_WRAPPER_BIN="${FIX_USR}/local/bin/workbuddyai" \
        WORKBUDDY_WRAPPER_ALIAS="${FIX_USR}/local/bin/workbuddy" \
        WORKBUDDY_DESKTOP_FILE="${FIX_USR}/share/applications/workbuddyai.desktop" \
        WORKBUDDY_ICON_SRC="${FIX_USR}/share/icons/hicolor/256x256/apps/workbuddyai.png" \
        WORKBUDDY_ICON_PIXMAP="${FIX_USR}/share/pixmaps/workbuddyai.png" \
        WORKBUDDY_LOCK_FILE="${FIX_DIR}/install.lock" \
        WORKBUDDY_OS_RELEASE_FILE="${FIX_OS_RELEASE}" \
        WORKBUDDY_LOCAL_BIN_DIR="${FIX_LOCAL_BIN}" \
        WORKBUDDY_CURL_BIN="${MOCK_BIN}/curl" \
        WORKBUDDY_DPKG_QUERY_BIN="${MOCK_BIN}/dpkg-query" \
        WORKBUDDY_APT_GET_BIN="${MOCK_BIN}/apt-get" \
        WORKBUDDY_SUDO_BIN="${MOCK_BIN}/sudo" \
        WORKBUDDY_UNSHARE_BIN="${MOCK_BIN}/unshare" \
        WORKBUDDY_APPARMOR_USERNS_SYSCTL="${FIX_DIR}/no_sysctl" \
        WORKBUDDY_ICON_CACHE_DIR="${FIX_DIR}/no_icon_cache" \
        WORKBUDDY_DESKTOP_CACHE_DIR="${FIX_DIR}/no_desktop_cache" \
        WORKBUDDY_MIME_CACHE_DIR="${FIX_DIR}/no_mime_cache" \
        MOCK_SUDO_LOG="${FIX_SUDO_LOG}" \
        "$SCRIPT" "$@" 2>&1)"
    RC=$?
    set -e
}

assert_no_temp_left() {
    local label="$1"
    local leftovers
    leftovers="$(find "$FIX_TMP" -maxdepth 1 -name 'install-workbuddy.*' 2>/dev/null || true)"
    if [[ -z "$leftovers" ]]; then
        pass "${label} (temp dir cleaned)"
    else
        fail "${label} (temp dir leaked)" "Leftovers: ${leftovers}"
    fi
}

DEB_552="${TEST_ROOT}/workbuddyai-5.5.2.deb"
DEB_WRONG_PKG="${TEST_ROOT}/wrong-pkg.deb"
DEB_WRONG_ARCH="${TEST_ROOT}/wrong-arch.deb"
DEB_WRONG_VER="${TEST_ROOT}/wrong-ver.deb"
DEB_NORM_PATH="${TEST_ROOT}/workbuddyai-5.5.2-norm.deb"

build_deb "$DEB_552"        "workbuddyai" "5.5.2" "amd64" "WorkBuddy AI"
build_deb "$DEB_WRONG_PKG"  "workbuddy"   "5.5.2" "amd64" "WorkBuddy AI"
build_deb "$DEB_WRONG_ARCH" "workbuddyai" "5.5.2" "arm64" "WorkBuddy AI"
build_deb "$DEB_WRONG_VER"  "workbuddyai" "9.9.9" "amd64" "WorkBuddy AI"
build_deb "$DEB_NORM_PATH"  "workbuddyai" "5.5.2" "amd64" "WorkBuddyAI"

API_JSON_552='{"version":"5.5.2.37849279","url":"https://download.codebuddy.ai/workbuddy/saas/linux-x64-deb/WorkBuddy-linux-x64-deb-5.5.2.37849279-910352f0.deb","productVersion":"5.5.2.37849279","sha256hash":""}'

# 1. Syntax & shellcheck
if bash -n "$SCRIPT" && bash -n "${BASH_SOURCE[0]}"; then
    pass "bash -n syntax check"
else
    fail "bash -n syntax check"
fi

if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck "$SCRIPT"; then pass "shellcheck"; else fail "shellcheck"; fi
else
    skip "shellcheck (not installed)"
fi

# 2. Argument parsing
new_fixture
run_installer "" --help
[[ "$RC" -eq 0 && "$OUT" == *"Usage: install-workbuddy.sh"* ]] && pass "--help prints usage" || fail "--help" "$OUT"

run_installer "" -h
[[ "$RC" -eq 0 && "$OUT" == *"--install-updater"* ]] && pass "-h prints usage" || fail "-h" "$OUT"

run_installer "" --unknown
[[ "$RC" -eq 2 && "$OUT" == *"Unknown argument"* ]] && pass "unknown flag exits 2" || fail "unknown flag" "RC=$RC $OUT"

run_installer "" positional
[[ "$RC" -eq 2 && "$OUT" == *"Unknown argument"* ]] && pass "positional arg exits 2" || fail "positional arg" "RC=$RC $OUT"

# 3. Existing install & China package conflict guards
new_fixture
MOCK_WORKBUDDYAI_INSTALLED=1 MOCK_WORKBUDDYAI_VER="5.5.2" run_installer "" --dry-run
[[ "$RC" -eq 3 && "$OUT" == *"already installed"* && "$OUT" == *"update-workbuddy"* && ! -s "$FIX_SUDO_LOG" ]] \
    && pass "existing workbuddyai exits 3 & points to update-workbuddy" || fail "existing workbuddyai" "RC=$RC $OUT"

MOCK_CHINA_INSTALLED=1 MOCK_CHINA_VER="1.2.3" run_installer "" --dry-run
[[ "$RC" -eq 1 && "$OUT" == *"Conflicting China build"* && ! -s "$FIX_SUDO_LOG" ]] \
    && pass "China package workbuddy conflict exits 1 without auto-remove" || fail "China conflict" "RC=$RC $OUT"

# 4. Non-Debian OS rejected
new_fixture
cat > "$FIX_OS_RELEASE" <<'EOF'
NAME="Arch Linux"
ID=arch
PRETTY_NAME="Arch Linux"
EOF
run_installer "" --dry-run
[[ "$RC" -eq 1 && "$OUT" == *"Unsupported OS"* ]] && pass "non-Debian OS rejected" || fail "non-Debian OS" "RC=$RC $OUT"

# 5. Unsafe /opt leftovers rejected
new_fixture
mkdir -p "${FIX_OPT}/WorkBuddy AI"
run_installer "" --dry-run
[[ "$RC" -eq 1 && "$OUT" == *"Unexpected existing path"* ]] && pass "existing /opt/WorkBuddy AI rejected" || fail "leftover orig" "RC=$RC $OUT"

new_fixture
mkdir -p "${FIX_OPT}/WorkBuddyAI"
run_installer "" --dry-run
[[ "$RC" -eq 1 && "$OUT" == *"Unexpected existing path"* ]] && pass "existing /opt/WorkBuddyAI rejected" || fail "leftover norm" "RC=$RC $OUT"

new_fixture
ln -s "${FIX_OPT}/missing" "${FIX_OPT}/WorkBuddy AI"
run_installer "" --dry-run
[[ "$RC" -eq 1 && "$OUT" == *"Unexpected existing path"* ]] && pass "broken symlink in /opt rejected" || fail "broken symlink" "RC=$RC $OUT"

# 6. API JSON, network, URL & redirect rejections
new_fixture
MOCK_API_JSON='{bad' run_installer "" --dry-run
[[ "$RC" -eq 1 && "$OUT" == *"Invalid JSON"* ]] && pass "malformed JSON rejected" || fail "malformed JSON" "RC=$RC $OUT"

MOCK_CURL_FAIL_RC=6 MOCK_API_JSON="$API_JSON_552" run_installer "" --dry-run
[[ "$RC" -eq 1 && "$OUT" == *"Failed to fetch release metadata"* ]] && pass "network failure handled" || fail "network failure" "RC=$RC $OUT"

MOCK_API_JSON='{"version":"5.5.2","url":"http://download.codebuddy.ai/workbuddy/saas/linux-x64/WorkBuddy-linux-x64-5.5.2.deb"}' run_installer "" --dry-run
[[ "$RC" -eq 1 && "$OUT" == *"https://"* ]] && pass "http:// URL rejected" || fail "http:// URL" "RC=$RC $OUT"

MOCK_API_JSON='{"version":"5.5.2","url":"https://evil.example.com/WorkBuddy-linux-x64-5.5.2.deb"}' run_installer "" --dry-run
[[ "$RC" -eq 1 && "$OUT" == *"Untrusted URL host"* ]] && pass "untrusted domain rejected" || fail "untrusted host" "RC=$RC $OUT"

MOCK_API_JSON='{"version":"5.5.2","url":"https://download.codebuddy.ai/workbuddy/saas/linux-x64/WorkBuddy-linux-x64-5.5.2.deb"}' \
    MOCK_HEAD_STATUS=200 MOCK_HEAD_EFFECTIVE_URL="https://evil.example.com/WorkBuddy-linux-x64-5.5.2.deb" run_installer "" --dry-run
[[ "$RC" -eq 1 && "$OUT" == *"Redirect destination rejected"* ]] && pass "untrusted redirect rejected" || fail "untrusted redirect" "RC=$RC $OUT"

# 7. --dry-run & CDN normalization
new_fixture
MOCK_API_JSON="$API_JSON_552" MOCK_HEAD_RAW_STATUS=404 MOCK_HEAD_NORM_STATUS=200 MOCK_DEB_FILE="$DEB_552" \
    run_installer "" --dry-run --install-updater
[[ "$RC" -eq 0 && "$OUT" == *"[DRY-RUN]"* && "$OUT" == *"URL normalized    : yes"* && "$OUT" == *"Install update-workbuddy"* && ! -s "$FIX_SUDO_LOG" ]] \
    && pass "--dry-run normalizes CDN, shows updater step, zero sudo" || fail "--dry-run" "RC=$RC $OUT"
assert_no_temp_left "--dry-run"

# 8. Real dpkg-deb validation & SHA-256 checks
new_fixture
MOCK_API_JSON="$API_JSON_552" MOCK_HEAD_RAW_STATUS=404 MOCK_HEAD_NORM_STATUS=200 MOCK_DEB_FILE="$DEB_WRONG_PKG" \
    run_installer $'y\n'
[[ "$RC" -eq 1 && "$OUT" == *"Package name mismatch"* && ! -s "$FIX_SUDO_LOG" ]] \
    && pass "wrong package name rejected before sudo" || fail "wrong pkg" "RC=$RC $OUT"

MOCK_API_JSON="$API_JSON_552" MOCK_HEAD_RAW_STATUS=404 MOCK_HEAD_NORM_STATUS=200 MOCK_DEB_FILE="$DEB_WRONG_ARCH" \
    run_installer $'y\n'
[[ "$RC" -eq 1 && "$OUT" == *"Package architecture mismatch"* && ! -s "$FIX_SUDO_LOG" ]] \
    && pass "wrong architecture rejected before sudo" || fail "wrong arch" "RC=$RC $OUT"

MOCK_API_JSON="$API_JSON_552" MOCK_HEAD_RAW_STATUS=404 MOCK_HEAD_NORM_STATUS=200 MOCK_DEB_FILE="$DEB_WRONG_VER" \
    run_installer $'y\n'
[[ "$RC" -eq 1 && "$OUT" == *"Package version mismatch"* && ! -s "$FIX_SUDO_LOG" ]] \
    && pass "wrong version rejected before sudo" || fail "wrong version" "RC=$RC $OUT"

MOCK_API_JSON='{"version":"5.5.2.37849279","url":"https://download.codebuddy.ai/workbuddy/saas/linux-x64/WorkBuddy-linux-x64-5.5.2.deb","sha256hash":"0000000000000000000000000000000000000000000000000000000000000000"}' \
    MOCK_HEAD_STATUS=200 MOCK_DEB_FILE="$DEB_552" run_installer $'y\n'
[[ "$RC" -eq 1 && "$OUT" == *"SHA-256 verification failed"* && ! -s "$FIX_SUDO_LOG" ]] \
    && pass "SHA-256 mismatch rejected before sudo" || fail "sha256 mismatch" "RC=$RC $OUT"

# 9. Full mocked fresh install (space-path .deb -> migrates + symlink + wrapper + .desktop + updater)
new_fixture
VALID_SHA="$(sha256sum "$DEB_552" | awk '{print $1}')"
API_JSON_SHA="{\"version\":\"5.5.2.37849279\",\"url\":\"https://download.codebuddy.ai/workbuddy/saas/linux-x64/WorkBuddy-linux-x64-5.5.2.deb\",\"sha256hash\":\"${VALID_SHA}\"}"
MOCK_EXTRACT_DIR="${FIX_OPT}/WorkBuddy AI" MOCK_API_JSON="$API_JSON_SHA" MOCK_HEAD_STATUS=200 MOCK_DEB_FILE="$DEB_552" \
    run_installer $'y\n' --install-updater
[[ "$RC" -eq 0 \
   && -d "${FIX_OPT}/WorkBuddyAI" \
   && -L "${FIX_OPT}/WorkBuddy AI" \
   && -x "${FIX_USR}/local/bin/workbuddyai" \
   && -L "${FIX_USR}/local/bin/workbuddy" \
   && -f "${FIX_USR}/share/applications/workbuddyai.desktop" \
   && -x "${FIX_LOCAL_BIN}/update-workbuddy" ]] \
    && pass "full mocked install (space-path migration + --install-updater)" || fail "full mocked install" "RC=$RC $OUT"
assert_no_temp_left "full mocked install"

# 10. Normalized-path .deb skips migration and does not overwrite existing updater
new_fixture
printf '#!/usr/bin/env bash\necho custom\n' > "${FIX_LOCAL_BIN}/update-workbuddy"
chmod 755 "${FIX_LOCAL_BIN}/update-workbuddy"
VALID_NORM_SHA="$(sha256sum "$DEB_NORM_PATH" | awk '{print $1}')"
API_JSON_NORM="{\"version\":\"5.5.2.37849279\",\"url\":\"https://download.codebuddy.ai/workbuddy/saas/linux-x64/WorkBuddy-linux-x64-5.5.2.deb\",\"sha256hash\":\"${VALID_NORM_SHA}\"}"
MOCK_EXTRACT_DIR="${FIX_OPT}/WorkBuddyAI" MOCK_API_JSON="$API_JSON_NORM" MOCK_HEAD_STATUS=200 MOCK_DEB_FILE="$DEB_NORM_PATH" \
    run_installer $'y\n' --install-updater
[[ "$RC" -eq 0 \
   && "$OUT" == *"no path migration required"* \
   && "$OUT" == *"skipping updater installation"* \
   && "$(cat "${FIX_LOCAL_BIN}/update-workbuddy")" == *"custom"* ]] \
    && pass "normalized-path .deb skips migration & preserves existing updater" || fail "normalized-path .deb" "RC=$RC $OUT"

# 11. flock concurrency lock
new_fixture
flock -x "${FIX_DIR}/install.lock" sleep 3 &
LOCK_PID=$!
sleep 0.2
run_installer "" --dry-run
kill "$LOCK_PID" 2>/dev/null || true
wait "$LOCK_PID" 2>/dev/null || true
[[ "$RC" -eq 1 && "$OUT" == *"already running"* ]] \
    && pass "concurrent execution blocked by flock" || fail "flock" "RC=$RC $OUT"

printf '\nTests passed: %d | failed: %d | skipped: %d\n' "$PASS_COUNT" "$FAIL_COUNT" "$SKIP_COUNT"
if [[ "$FAIL_COUNT" -gt 0 ]]; then
    exit 1
fi
exit 0
