#!/bin/bash
# tests/test_debloat.sh
# Test suite for the Ubuntu Debloater.
#
# Everything runs against mocks: sudo, apt-get and dpkg-query are replaced by
# fake commands placed first in PATH, the os-release file and the config/state
# directories point at a temporary sandbox via UBUNTU_DEBLOATER_* variables.
# No real package is touched, no real sudo is used and no network is needed.
#
# Usage: bash tests/test_debloat.sh   (exit code 0 = all tests passed)

set -uo pipefail

REPO_DIR="$(dirname "$(dirname "$(readlink -f "$0")")")"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT

MOCK_BIN="${TEST_ROOT}/bin"
mkdir -p "$MOCK_BIN"

TESTS_RUN=0
TESTS_FAILED=0
CURRENT_TEST=""

# --- Mocks -------------------------------------------------------------------
# State shared with the mocks through environment variables:
#   MOCK_INSTALLED_FILE  one "installed" package name per line
#   MOCK_LOG_FILE        every mock apt-get invocation, one per line
#   MOCK_SIM_EXTRA       extra package the purge simulation reports (optional)
#   MOCK_AUTOREMOVE_PKG  package the autoremove simulation reports (optional)

cat > "${MOCK_BIN}/sudo" <<'MOCK'
#!/bin/bash
# Fake sudo: just run the command (PATH already points at the other mocks).
exec "$@"
MOCK

cat > "${MOCK_BIN}/dpkg-query" <<'MOCK'
#!/bin/bash
pkg="${@: -1}"
if grep -qx "$pkg" "$MOCK_INSTALLED_FILE" 2>/dev/null; then
    echo "install ok installed"
    exit 0
fi
exit 1
MOCK

cat > "${MOCK_BIN}/apt-get" <<'MOCK'
#!/bin/bash
echo "apt-get $*" >> "$MOCK_LOG_FILE"

remove_from_installed() {
    local pkg="$1" tmp
    tmp="$(mktemp)"
    grep -vx "$pkg" "$MOCK_INSTALLED_FILE" > "$tmp" || true
    mv "$tmp" "$MOCK_INSTALLED_FILE"
}

if [[ "${1:-}" == "-s" ]]; then
    # Simulation: report every package argument as "Purg", like real apt.
    shift
    subcommand="${1:-}"; shift || true
    if [[ "$subcommand" == "autoremove" ]]; then
        if [[ -n "${MOCK_AUTOREMOVE_PKG:-}" ]]; then
            echo "Purg ${MOCK_AUTOREMOVE_PKG} [1.0]"
        fi
        exit 0
    fi
    for arg in "$@"; do
        [[ "$arg" == -* ]] && continue
        echo "Purg ${arg} [1.0]"
    done
    if [[ -n "${MOCK_SIM_EXTRA:-}" ]]; then
        echo "Purg ${MOCK_SIM_EXTRA} [1.0]"
    fi
    exit 0
fi

case "${1:-}" in
    purge)
        shift
        for arg in "$@"; do
            [[ "$arg" == -* ]] && continue
            remove_from_installed "$arg"
        done
        if [[ -n "${MOCK_SIM_EXTRA:-}" ]]; then
            remove_from_installed "$MOCK_SIM_EXTRA"
        fi
        ;;
    autoremove)
        if [[ -n "${MOCK_AUTOREMOVE_PKG:-}" ]]; then
            remove_from_installed "$MOCK_AUTOREMOVE_PKG"
        fi
        ;;
    install)
        shift
        for arg in "$@"; do
            [[ "$arg" == -* ]] && continue
            grep -qx "$arg" "$MOCK_INSTALLED_FILE" 2>/dev/null || echo "$arg" >> "$MOCK_INSTALLED_FILE"
        done
        ;;
    update|autoclean)
        ;;
esac
exit 0
MOCK

chmod +x "${MOCK_BIN}/sudo" "${MOCK_BIN}/dpkg-query" "${MOCK_BIN}/apt-get"

# --- Test harness ------------------------------------------------------------

# Per-test sandbox; sets SANDBOX, CONFIG_DIR_TEST, STATE_DIR_TEST and exports
# the environment the scripts under test will see.
setup_sandbox() {
    SANDBOX="$(mktemp -d "${TEST_ROOT}/case.XXXXXX")"
    CONFIG_DIR_TEST="${SANDBOX}/config"
    STATE_DIR_TEST="${SANDBOX}/state"
    mkdir -p "$CONFIG_DIR_TEST" "$STATE_DIR_TEST"
    : > "${SANDBOX}/installed.txt"
    : > "${SANDBOX}/apt.log"
    # Default: empty lists for every distro; tests overwrite what they need.
    local list
    for list in ubuntu kubuntu xubuntu lubuntu mint common; do
        : > "${CONFIG_DIR_TEST}/${list}_bloat.list"
    done
    cat > "${SANDBOX}/os-release" <<'EOF'
PRETTY_NAME="Ubuntu 24.04 LTS"
NAME="Ubuntu"
VERSION_ID="24.04"
ID=ubuntu
ID_LIKE=debian
EOF
    export MOCK_INSTALLED_FILE="${SANDBOX}/installed.txt"
    export MOCK_LOG_FILE="${SANDBOX}/apt.log"
    export MOCK_SIM_EXTRA=""
    export MOCK_AUTOREMOVE_PKG=""
    export UBUNTU_DEBLOATER_OS_RELEASE="${SANDBOX}/os-release"
    export UBUNTU_DEBLOATER_CONFIG_DIR="$CONFIG_DIR_TEST"
    export UBUNTU_DEBLOATER_STATE_DIR="$STATE_DIR_TEST"
    export PATH="${MOCK_BIN}:${PATH}"
    unset XDG_CURRENT_DESKTOP || true
}

set_installed() {
    printf '%s\n' "$@" > "$MOCK_INSTALLED_FILE"
}

# Run debloat.sh with the given stdin; captures combined output in OUTPUT and
# the exit code in EXIT_CODE.
run_debloat() {
    OUTPUT="$(printf '%s' "$1" | bash "${REPO_DIR}/debloat.sh" 2>&1)"
    EXIT_CODE=$?
}

run_revert() {
    OUTPUT="$(printf '%s' "$1" | bash "${REPO_DIR}/scripts/revert_debloat.sh" 2>&1)"
    EXIT_CODE=$?
}

begin_test() {
    CURRENT_TEST="$1"
    TESTS_RUN=$((TESTS_RUN + 1))
    setup_sandbox
}

pass() { echo "ok ${TESTS_RUN} - ${CURRENT_TEST}"; }

fail() {
    TESTS_FAILED=$((TESTS_FAILED + 1))
    echo "FAIL ${TESTS_RUN} - ${CURRENT_TEST}: $1"
    echo "--- output ---"
    echo "${OUTPUT:-<none>}"
    echo "--- apt log ---"
    cat "$MOCK_LOG_FILE" 2>/dev/null
    echo "--------------"
}

assert_contains() {  # haystack needle description
    if [[ "$1" == *"$2"* ]]; then return 0; fi
    fail "expected to find '$2' ($3)"
    return 1
}

assert_not_contains() {
    if [[ "$1" != *"$2"* ]]; then return 0; fi
    fail "did not expect to find '$2' ($3)"
    return 1
}

apt_log() { cat "$MOCK_LOG_FILE"; }

# --- Tests -------------------------------------------------------------------

# 1. Inline comments are stripped, invalid lines warned about, protected
#    packages skipped, common list merged and de-duplicated.
begin_test "parser: inline comments, invalid lines, protected packages, common list"
cat > "${CONFIG_DIR_TEST}/ubuntu_bloat.list" <<'EOF'
# a full-line comment
good-pkg # this inline comment must not become part of the name
  spaced-pkg
Bad_Name
orca
not-installed-pkg
EOF
cat > "${CONFIG_DIR_TEST}/common_bloat.list" <<'EOF'
common-pkg # from the common list
good-pkg
EOF
set_installed good-pkg spaced-pkg common-pkg orca ubuntu-desktop
run_debloat $'y\n'
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$(apt_log)" "apt-get purge --assume-yes good-pkg spaced-pkg common-pkg" "purge set" \
    && assert_not_contains "$(apt_log)" "orca" "protected package never purged" \
    && assert_contains "$OUTPUT" "Ignoring invalid line" "invalid line warning" \
    && assert_contains "$OUTPUT" "Skipping protected package" "protected warning" \
    && assert_contains "$(cat "${STATE_DIR_TEST}/last-removed.txt")" "good-pkg" "removal record" \
    && assert_contains "$(cat "${STATE_DIR_TEST}/last-removed.txt")" "# distro: Ubuntu" "record header"; then
    pass
fi

# 2. Kubuntu reports ID=ubuntu; the flavor must come from kubuntu-desktop.
begin_test "detection: Kubuntu via meta-package despite ID=ubuntu"
cat > "${CONFIG_DIR_TEST}/kubuntu_bloat.list" <<'EOF'
kdeconnect # If you don't use phone integration
kmail # Email client
EOF
set_installed kubuntu-desktop kdeconnect kmail
run_debloat $'y\n'
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "Detected distribution: Kubuntu" "flavor detection" \
    && assert_contains "$(apt_log)" "apt-get purge --assume-yes kdeconnect kmail" "kubuntu list used, inline comments stripped"; then
    pass
fi

# 3. Linux Mint is detected by ID=linuxmint.
begin_test "detection: Linux Mint via ID=linuxmint"
cat > "${SANDBOX}/os-release" <<'EOF'
PRETTY_NAME="Linux Mint 22"
NAME="Linux Mint"
ID=linuxmint
ID_LIKE="ubuntu debian"
EOF
echo "mint-game" > "${CONFIG_DIR_TEST}/mint_bloat.list"
set_installed mint-game
run_debloat $'y\n'
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "Detected distribution: Linux Mint" "mint detection" \
    && assert_contains "$(apt_log)" "apt-get purge --assume-yes mint-game" "mint list used"; then
    pass
fi

# 4. Cancelling at the confirmation removes nothing (simulation is read-only).
begin_test "cancellation: answering no removes nothing"
echo "some-pkg" > "${CONFIG_DIR_TEST}/ubuntu_bloat.list"
set_installed some-pkg ubuntu-desktop
run_debloat $'n\n'
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$(apt_log)" "apt-get -s purge some-pkg" "simulation ran" \
    && assert_not_contains "$(apt_log)" "purge --assume-yes" "no real purge" \
    && assert_not_contains "$(apt_log)" "autoremove --purge --assume-yes" "no autoremove" \
    && [[ ! -f "${STATE_DIR_TEST}/last-removed.txt" ]]; then
    pass
else
    [[ -f "${STATE_DIR_TEST}/last-removed.txt" ]] && fail "removal record should not exist after cancellation"
fi

# 5. The simulation (including a desktop meta-package side effect) is shown
#    with a warning before the confirmation prompt.
begin_test "simulation: full removal set and meta-package warning shown before confirming"
echo "libreoffice-writer" > "${CONFIG_DIR_TEST}/ubuntu_bloat.list"
set_installed libreoffice-writer ubuntu-desktop
export MOCK_SIM_EXTRA="ubuntu-desktop"
run_debloat $'n\n'
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "Simulation result" "simulation shown" \
    && assert_contains "$OUTPUT" "- ubuntu-desktop" "meta-package in removal set" \
    && assert_contains "$OUTPUT" "WARNING: 'ubuntu-desktop' is a desktop meta-package" "meta-package warning" \
    && assert_not_contains "$(apt_log)" "purge --assume-yes" "nothing removed after no"; then
    pass
fi

# 6. Autoremove is simulated, listed and confirmed separately; declining it
#    must not run it.
begin_test "autoremove: separate confirmation, declining skips it"
echo "some-pkg" > "${CONFIG_DIR_TEST}/ubuntu_bloat.list"
set_installed some-pkg ubuntu-desktop old-lib
export MOCK_AUTOREMOVE_PKG="old-lib"
run_debloat $'y\nn\n'
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "Autoremove would remove" "autoremove simulation shown" \
    && assert_contains "$OUTPUT" "- old-lib" "autoremove candidate listed" \
    && assert_not_contains "$(apt_log)" "autoremove --purge --assume-yes" "autoremove not run"; then
    pass
fi

# 7. Accepting autoremove runs it and appends to the removal record.
begin_test "autoremove: accepting runs it and extends the record"
echo "some-pkg" > "${CONFIG_DIR_TEST}/ubuntu_bloat.list"
set_installed some-pkg ubuntu-desktop old-lib
export MOCK_AUTOREMOVE_PKG="old-lib"
run_debloat $'y\ny\n'
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$(apt_log)" "apt-get autoremove --purge --assume-yes" "autoremove run" \
    && assert_contains "$(cat "${STATE_DIR_TEST}/last-removed.txt")" "old-lib" "record extended"; then
    pass
fi

# 8. Revert without a removal record installs nothing and explains why.
begin_test "revert: no record, nothing installed"
set_installed ubuntu-desktop
run_revert $'y\n'
if [[ $EXIT_CODE -ne 0 ]] \
    && assert_contains "$OUTPUT" "No removal record found" "explanation" \
    && assert_not_contains "$(apt_log)" "install" "nothing installed"; then
    pass
fi

# 9. Revert reinstalls exactly the recorded packages (apt-get update first).
begin_test "revert: reinstalls only the recorded packages"
cat > "${STATE_DIR_TEST}/last-removed.txt" <<'EOF'
# ubuntu-debloater removal record
# date: 2026-12-28T16:00:00-0300
# distro: Ubuntu
pkg-a
pkg-b
already-there
EOF
set_installed already-there
run_revert $'y\n'
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$(apt_log)" "apt-get update" "update before install" \
    && assert_contains "$(apt_log)" "apt-get install --assume-yes pkg-a pkg-b" "only recorded missing packages" \
    && assert_not_contains "$(apt_log)" "already-there" "installed package skipped" \
    && [[ -f "${STATE_DIR_TEST}/last-removed.reverted.txt" ]]; then
    pass
else
    [[ -f "${STATE_DIR_TEST}/last-removed.reverted.txt" ]] || fail "record should be archived after a successful revert"
fi

# 10. The real config lists parse cleanly: no invalid lines, and the packages
#     that used to be lost to inline comments are present.
begin_test "real config lists parse without invalid lines"
OUTPUT=""
PARSE_OK=1
for list in "${REPO_DIR}"/config/*.list; do
    # shellcheck source=/dev/null
    PARSED="$(bash -c 'source "$1"; parse_package_list "$2"' _ "${REPO_DIR}/scripts/functions.sh" "$list" 2>"${SANDBOX}/parse.err")"
    if [[ -s "${SANDBOX}/parse.err" ]]; then
        PARSE_OK=0
        OUTPUT="${OUTPUT} ${list}: $(cat "${SANDBOX}/parse.err")"
    fi
    case "$(basename "$list")" in
        kubuntu_bloat.list) assert_contains "$PARSED" "kdeconnect" "kdeconnect survives inline comment" || PARSE_OK=0 ;;
        ubuntu_bloat.list) assert_contains "$PARSED" "popularity-contest" "popularity-contest survives inline comment" || PARSE_OK=0 ;;
    esac
done
[[ $PARSE_OK -eq 1 ]] && pass

echo ""
echo "${TESTS_RUN} tests, $((TESTS_RUN - TESTS_FAILED)) passed, ${TESTS_FAILED} failed"
[[ $TESTS_FAILED -eq 0 ]]
