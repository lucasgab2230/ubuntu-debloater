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
#   MOCK_SNAP_INSTALLED_FILE  one "installed" snap name per line
#   MOCK_SNAP_LOG_FILE        every mock snap invocation, one per line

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

cat > "${MOCK_BIN}/snap" <<'MOCK'
#!/bin/bash
echo "snap $*" >> "$MOCK_SNAP_LOG_FILE"
case "${1:-}" in
    list)
        echo "Name  Version  Rev  Tracking  Publisher  Notes"
        while IFS= read -r name; do
            [[ -n "$name" ]] && echo "$name  1.0  1  latest/stable  mock  -"
        done < "$MOCK_SNAP_INSTALLED_FILE"
        ;;
    remove)
        # snap remove --purge <name>
        name="${@: -1}"
        tmp="$(mktemp)"
        grep -vx "$name" "$MOCK_SNAP_INSTALLED_FILE" > "$tmp" || true
        mv "$tmp" "$MOCK_SNAP_INSTALLED_FILE"
        ;;
    install)
        name="${@: -1}"
        grep -qx "$name" "$MOCK_SNAP_INSTALLED_FILE" 2>/dev/null || echo "$name" >> "$MOCK_SNAP_INSTALLED_FILE"
        ;;
esac
exit 0
MOCK

cat > "${MOCK_BIN}/systemctl" <<'MOCK'
#!/bin/bash
echo "systemctl $*" >> "$MOCK_SYSTEMCTL_LOG_FILE"
# MOCK_UNITS_FILE lines: "<unit> <enabled|disabled> <active|inactive>"
unit_state() { grep "^$1 " "$MOCK_UNITS_FILE" 2>/dev/null | head -n 1; }
set_unit() {
    local unit="$1" enabled="$2" active="$3" tmp
    tmp="$(mktemp)"
    grep -v "^${unit} " "$MOCK_UNITS_FILE" > "$tmp" || true
    echo "${unit} ${enabled} ${active}" >> "$tmp"
    mv "$tmp" "$MOCK_UNITS_FILE"
}
case "${1:-}" in
    list-unit-files)
        unit="${@: -1}"
        if unit_state "$unit" | grep -q .; then echo "$unit enabled"; fi
        ;;
    is-enabled) unit_state "$2" | awk '{print $2}' ;;
    is-active) unit_state "$2" | awk '{print $3}' ;;
    enable)
        unit="${@: -1}"
        active="$(unit_state "$unit" | awk '{print $3}')"
        [[ "$*" == *"--now"* ]] && active="active"
        set_unit "$unit" enabled "${active:-inactive}"
        ;;
    disable)
        unit="${@: -1}"
        active="$(unit_state "$unit" | awk '{print $3}')"
        [[ "$*" == *"--now"* ]] && active="inactive"
        set_unit "$unit" disabled "${active:-inactive}"
        ;;
    start) set_unit "$2" "$(unit_state "$2" | awk '{print $2}')" active ;;
    stop) set_unit "$2" "$(unit_state "$2" | awk '{print $2}')" inactive ;;
    restart) ;;
esac
exit 0
MOCK

cat > "${MOCK_BIN}/sysctl" <<'MOCK'
#!/bin/bash
echo "sysctl $*" >> "$MOCK_SYSTEMCTL_LOG_FILE"
exit 0
MOCK

chmod +x "${MOCK_BIN}/sudo" "${MOCK_BIN}/dpkg-query" "${MOCK_BIN}/apt-get" "${MOCK_BIN}/snap" "${MOCK_BIN}/systemctl" "${MOCK_BIN}/sysctl"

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
    : > "${SANDBOX}/snaps.txt"
    : > "${SANDBOX}/snap.log"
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
    export MOCK_SNAP_INSTALLED_FILE="${SANDBOX}/snaps.txt"
    export MOCK_SNAP_LOG_FILE="${SANDBOX}/snap.log"
    : > "${SANDBOX}/units.txt"
    : > "${SANDBOX}/systemctl.log"
    export MOCK_UNITS_FILE="${SANDBOX}/units.txt"
    export MOCK_SYSTEMCTL_LOG_FILE="${SANDBOX}/systemctl.log"
    export MOCK_SIM_EXTRA=""
    export MOCK_AUTOREMOVE_PKG=""
    export UBUNTU_DEBLOATER_OS_RELEASE="${SANDBOX}/os-release"
    export UBUNTU_DEBLOATER_CONFIG_DIR="$CONFIG_DIR_TEST"
    export UBUNTU_DEBLOATER_STATE_DIR="$STATE_DIR_TEST"
    export PATH="${MOCK_BIN}:${PATH}"
    unset XDG_CURRENT_DESKTOP || true
    unset UBUNTU_DEBLOATER_ROOT UBUNTU_DEBLOATER_RAM_MB UBUNTU_DEBLOATER_IS_VM \
        UBUNTU_DEBLOATER_HAS_BATTERY UBUNTU_DEBLOATER_HAS_SSD || true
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

# Run debloat.sh with arguments and the given stdin.
run_debloat_args() {
    local stdin_data="$1"; shift
    OUTPUT="$(printf '%s' "$stdin_data" | bash "${REPO_DIR}/debloat.sh" "$@" 2>&1)"
    EXIT_CODE=$?
}

set_snaps() {
    printf '%s\n' "$@" > "$MOCK_SNAP_INSTALLED_FILE"
}

snap_log() { cat "$MOCK_SNAP_LOG_FILE"; }

systemctl_log() { cat "$MOCK_SYSTEMCTL_LOG_FILE"; }

# Fake system root for --optimize tests: cpufreq files, swappiness, meminfo.
# Defaults: desktop, SSD, no battery, 16 GiB RAM, governors available.
setup_optimize_root() {
    ROOT_TEST="${SANDBOX}/root"
    mkdir -p "${ROOT_TEST}/sys/devices/system/cpu/cpu0/cpufreq" \
        "${ROOT_TEST}/sys/devices/system/cpu/cpu1/cpufreq" \
        "${ROOT_TEST}/proc/sys/vm" "${ROOT_TEST}/etc"
    echo "performance schedutil powersave" \
        > "${ROOT_TEST}/sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors"
    echo "schedutil" > "${ROOT_TEST}/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
    echo "schedutil" > "${ROOT_TEST}/sys/devices/system/cpu/cpu1/cpufreq/scaling_governor"
    echo "60" > "${ROOT_TEST}/proc/sys/vm/swappiness"
    export UBUNTU_DEBLOATER_ROOT="$ROOT_TEST"
    export UBUNTU_DEBLOATER_RAM_MB=16384
    export UBUNTU_DEBLOATER_IS_VM=0
    export UBUNTU_DEBLOATER_HAS_BATTERY=0
    export UBUNTU_DEBLOATER_HAS_SSD=1
    cat > "$MOCK_UNITS_FILE" <<'EOF'
fstrim.timer disabled inactive
bluetooth.service enabled active
cups.service enabled active
EOF
    set_installed ubuntu-desktop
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

# 11. --help and --version exit 0 and document the CLI.
begin_test "cli: --help and --version"
run_debloat_args "" --help
HELP_OK=0
[[ $EXIT_CODE -eq 0 ]] && assert_contains "$OUTPUT" "--dry-run" "help documents dry-run" \
    && assert_contains "$OUTPUT" "--snap" "help documents snap" && HELP_OK=1
run_debloat_args "" --version
if [[ "$HELP_OK" -eq 1 && $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "ubuntu-debloater " "version printed"; then
    pass
fi

# 12. Unknown arguments and invalid option values fail with a clear error.
begin_test "cli: invalid arguments are rejected"
run_debloat_args "" --frobnicate
BAD1=$EXIT_CODE
run_debloat_args "" --distro plan9
BAD2=$EXIT_CODE
run_debloat_args "" --category bogus
BAD3=$EXIT_CODE
run_debloat_args "" --profile medium
BAD4=$EXIT_CODE
run_debloat_args "" --remove-snapd
BAD5=$EXIT_CODE
if [[ $BAD1 -ne 0 && $BAD2 -ne 0 && $BAD3 -ne 0 && $BAD4 -ne 0 && $BAD5 -ne 0 ]] \
    && assert_contains "$OUTPUT" "--remove-snapd only makes sense together with --snap" "snapd flag guard" \
    && assert_not_contains "$(apt_log)" "purge" "nothing purged on CLI error"; then
    pass
fi

# 13. --dry-run shows the simulation but never purges or asks.
begin_test "cli: --dry-run removes nothing"
cat > "${CONFIG_DIR_TEST}/ubuntu_bloat.list" <<'EOF'
# category: games
game-pkg
EOF
set_installed game-pkg ubuntu-desktop
run_debloat_args "" --dry-run
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "Simulation result" "simulation shown" \
    && assert_contains "$OUTPUT" "Dry run: nothing was removed" "dry-run notice" \
    && assert_contains "$(apt_log)" "apt-get -s purge game-pkg" "simulation ran" \
    && assert_not_contains "$(apt_log)" "purge --assume-yes" "no real purge" \
    && [[ ! -f "${STATE_DIR_TEST}/last-removed.txt" ]]; then
    pass
fi

# 14. --list shows categories with installed/protected marks, removes nothing.
begin_test "cli: --list shows categories and marks"
cat > "${CONFIG_DIR_TEST}/ubuntu_bloat.list" <<'EOF'
# category: games
game-pkg
missing-game
# category: telemetry
popularity-contest
EOF
set_installed game-pkg popularity-contest whoopsie ubuntu-desktop
run_debloat_args "" --list
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "[games]" "games category" \
    && assert_contains "$OUTPUT" "game-pkg [installed]" "installed mark" \
    && assert_contains "$OUTPUT" "missing-game [not installed]" "not installed mark" \
    && assert_contains "$OUTPUT" "whoopsie [protected]" "telemetry daemon protected by default" \
    && assert_not_contains "$(apt_log)" "purge" "list never purges"; then
    pass
fi

# 15. --distro forces another flavor's list.
begin_test "cli: --distro forces the list"
echo "kde-pkg" > "${CONFIG_DIR_TEST}/kubuntu_bloat.list"
set_installed kde-pkg ubuntu-desktop
run_debloat_args $'y\n' --distro kubuntu
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "Using forced distribution list: Kubuntu" "forced distro" \
    && assert_contains "$(apt_log)" "apt-get purge --assume-yes kde-pkg" "kubuntu list used"; then
    pass
fi

# 16. --category restricts the removal to the chosen categories.
begin_test "cli: --category filters packages"
cat > "${CONFIG_DIR_TEST}/ubuntu_bloat.list" <<'EOF'
# category: games
game-pkg
# category: office
office-pkg
EOF
set_installed game-pkg office-pkg ubuntu-desktop
run_debloat_args $'y\n' --category games
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$(apt_log)" "apt-get purge --assume-yes game-pkg" "only games purged" \
    && assert_not_contains "$(apt_log)" "office-pkg" "office untouched"; then
    pass
fi

# 17. --profile light excludes office/communication/system.
begin_test "cli: --profile light excludes office"
cat > "${CONFIG_DIR_TEST}/ubuntu_bloat.list" <<'EOF'
# category: games
game-pkg
# category: office
office-pkg
# category: media
media-pkg
# category: communication
chat-pkg
EOF
set_installed game-pkg office-pkg media-pkg chat-pkg ubuntu-desktop
run_debloat_args $'y\n' --profile light
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$(apt_log)" "apt-get purge --assume-yes game-pkg media-pkg" "light set purged" \
    && assert_not_contains "$(apt_log)" "office-pkg" "office excluded" \
    && assert_not_contains "$(apt_log)" "chat-pkg" "communication excluded"; then
    pass
fi

# 18. --yes skips every prompt (removal and autoremove) but still simulates.
begin_test "cli: --yes needs no stdin"
echo "some-pkg" > "${CONFIG_DIR_TEST}/ubuntu_bloat.list"
set_installed some-pkg ubuntu-desktop old-lib
export MOCK_AUTOREMOVE_PKG="old-lib"
run_debloat_args "" --yes
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "Simulation result" "simulation still shown" \
    && assert_contains "$(apt_log)" "apt-get purge --assume-yes some-pkg" "purged without prompt" \
    && assert_contains "$(apt_log)" "apt-get autoremove --purge --assume-yes" "autoremove without prompt"; then
    pass
fi

# 19. Interactive summary by category is shown before confirmation.
begin_test "cli: category summary before confirming"
cat > "${CONFIG_DIR_TEST}/ubuntu_bloat.list" <<'EOF'
# category: games
game-a
game-b
# category: office
office-pkg
EOF
set_installed game-a game-b office-pkg ubuntu-desktop
run_debloat_args $'n\n'
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "Summary by category" "summary shown" \
    && assert_contains "$OUTPUT" "games: 2" "games count" \
    && assert_contains "$OUTPUT" "office: 1" "office count"; then
    pass
fi

# 20. Telemetry daemons are only targeted behind the explicit flag.
begin_test "telemetry: daemons protected unless explicitly included"
cat > "${CONFIG_DIR_TEST}/ubuntu_bloat.list" <<'EOF'
# category: telemetry
popularity-contest
EOF
set_installed popularity-contest whoopsie apport ubuntu-desktop
run_debloat_args $'y\n'
DEFAULT_LOG="$(apt_log)"
: > "$MOCK_LOG_FILE"
set_installed popularity-contest whoopsie apport ubuntu-desktop
run_debloat_args $'y\n' --include-telemetry-daemons
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_not_contains "$DEFAULT_LOG" "whoopsie" "daemon untouched by default" \
    && assert_contains "$(apt_log)" "whoopsie" "daemon included with flag" \
    && assert_contains "$OUTPUT" "WARNING: --include-telemetry-daemons" "strong warning"; then
    pass
fi

# 21. Without --snap, Snap is never touched.
begin_test "snap: untouched without --snap"
echo "some-pkg" > "${CONFIG_DIR_TEST}/ubuntu_bloat.list"
set_installed some-pkg ubuntu-desktop
set_snaps firefox thunderbird snap-store core22 snapd
run_debloat_args $'y\n'
if [[ $EXIT_CODE -eq 0 && ! -s "$MOCK_SNAP_LOG_FILE" ]]; then
    pass
else
    fail "snap must not be invoked without --snap; snap log: $(snap_log)"
fi

# 22. --snap removes app snaps in order, records them, keeps snapd.
begin_test "snap: --snap removes apps in order and records them"
echo "some-pkg" > "${CONFIG_DIR_TEST}/ubuntu_bloat.list"
set_installed some-pkg ubuntu-desktop
set_snaps thunderbird firefox ubuntu-app-center core22 snapd some-user-snap
run_debloat_args $'y\ny\n' --snap
EXPECTED_ORDER="snap remove --purge ubuntu-app-center
snap remove --purge firefox
snap remove --purge thunderbird"
ACTUAL_ORDER="$(grep 'snap remove' "$MOCK_SNAP_LOG_FILE")"
if [[ $EXIT_CODE -eq 0 ]] \
    && [[ "$ACTUAL_ORDER" == "$EXPECTED_ORDER" ]] \
    && assert_contains "$(cat "${STATE_DIR_TEST}/last-removed.txt")" "# snap: firefox" "snap recorded" \
    && assert_not_contains "$(apt_log)" "purge --assume-yes snapd" "snapd kept without flag"; then
    pass
else
    fail "snap removal order/record wrong; snap log: $(snap_log)"
fi

# 23. --snap --dry-run only previews.
begin_test "snap: --snap --dry-run removes no snaps"
echo "some-pkg" > "${CONFIG_DIR_TEST}/ubuntu_bloat.list"
set_installed some-pkg ubuntu-desktop
set_snaps firefox snap-store core22 snapd
run_debloat_args "" --snap --dry-run
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "Snap module preview" "snap preview shown" \
    && assert_contains "$OUTPUT" "- firefox" "firefox in preview" \
    && assert_not_contains "$(snap_log)" "remove" "no snap removal in dry-run"; then
    pass
fi

# 24. --snap --remove-snapd removes bases last and purges snapd.
begin_test "snap: --remove-snapd purges snapd after bases"
set_installed ubuntu-desktop
set_snaps firefox gtk-common-themes core22 bare snapd
run_debloat_args $'y\n' --snap --remove-snapd
LAST_SNAP_REMOVE="$(grep 'snap remove' "$MOCK_SNAP_LOG_FILE" | tail -n 1)"
if [[ $EXIT_CODE -eq 0 ]] \
    && [[ "$LAST_SNAP_REMOVE" == "snap remove --purge snapd" ]] \
    && assert_contains "$(apt_log)" "apt-get purge --assume-yes snapd" "snapd package purged" \
    && assert_contains "$(cat "${STATE_DIR_TEST}/last-removed.txt")" "# snap: firefox" "snap recorded"; then
    pass
else
    fail "snapd removal wrong; snap log: $(snap_log) apt log: $(apt_log)"
fi

# 25. --remove-snapd refuses to strand unknown user snaps.
begin_test "snap: unknown snaps block the snapd purge"
set_installed ubuntu-desktop
set_snaps firefox core22 snapd my-own-snap
run_debloat_args $'y\n' --snap --remove-snapd
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "snapd will NOT be purged" "refusal explained" \
    && assert_not_contains "$(apt_log)" "purge --assume-yes snapd" "snapd not purged" \
    && assert_contains "$(snap_log)" "snap remove --purge firefox" "app snaps still removed"; then
    pass
fi

# 26. Revert reinstalls recorded snaps via snap install.
begin_test "revert: recorded snaps reinstalled via snap"
cat > "${STATE_DIR_TEST}/last-removed.txt" <<'EOF'
# ubuntu-debloater removal record
# distro: Ubuntu
pkg-a
# snap: firefox
EOF
set_installed ubuntu-desktop
set_snaps core22 snapd
run_revert $'y\n'
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$(apt_log)" "apt-get install --assume-yes pkg-a" "deb reinstalled" \
    && assert_contains "$(snap_log)" "snap install firefox" "snap reinstalled"; then
    pass
fi


# 27. --optimize gaming --dry-run shows the plan and changes nothing.
begin_test "optimize: gaming dry-run shows plan, changes nothing"
setup_optimize_root
run_debloat_args "" --optimize gaming --dry-run
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "Optimization plan for profile: gaming" "plan shown" \
    && assert_contains "$OUTPUT" "vm.swappiness to 10" "gaming swappiness" \
    && assert_contains "$OUTPUT" "CPU governor to 'performance'" "gaming governor" \
    && assert_contains "$OUTPUT" "[optional]" "optional extras marked" \
    && assert_contains "$OUTPUT" "Dry run: nothing was changed" "dry-run notice" \
    && [[ ! -e "${ROOT_TEST}/etc/sysctl.d/99-ubuntu-debloater.conf" ]] \
    && [[ ! -f "${STATE_DIR_TEST}/optimize-record.txt" ]] \
    && assert_not_contains "$(systemctl_log)" "enable --now" "no service changes in dry-run"; then
    pass
fi

# 28. --optimize work --yes applies auto tweaks, skips optional extras,
#     writes configs and the record.
begin_test "optimize: work --yes applies auto tweaks only"
setup_optimize_root
run_debloat_args "" --optimize work --yes
SYSCTL_CONF="$(cat "${ROOT_TEST}/etc/sysctl.d/99-ubuntu-debloater.conf" 2>/dev/null)"
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$SYSCTL_CONF" "vm.swappiness=10" "swappiness written" \
    && assert_contains "$SYSCTL_CONF" "vm.dirty_ratio=10" "dirty ratios written" \
    && assert_contains "$(cat "${ROOT_TEST}/etc/systemd/journald.conf.d/99-ubuntu-debloater.conf")" "SystemMaxUse=200M" "journal limit written" \
    && [[ "$(cat "${ROOT_TEST}/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor")" == "performance" ]] \
    && assert_contains "$(systemctl_log)" "systemctl enable --now fstrim.timer" "fstrim enabled" \
    && assert_contains "$OUTPUT" "Skipping optional step" "optionals skipped with --yes" \
    && assert_not_contains "$(apt_log)" "earlyoom" "earlyoom not installed with --yes" \
    && assert_not_contains "$(systemctl_log)" "disable" "no service disabled with --yes" \
    && assert_contains "$(cat "${STATE_DIR_TEST}/optimize-record.txt")" "# profile: work" "record written"; then
    pass
fi

# 29. Interactive optional steps ask separately (gaming: gamemode yes,
#     mangohud no, bluetooth disable yes, cups no).
begin_test "optimize: optional steps confirmed one by one"
setup_optimize_root
run_debloat_args $'y\ny\nn\ny\nn\n' --optimize gaming
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$(apt_log)" "apt-get install --assume-yes gamemode" "gamemode installed after yes" \
    && assert_not_contains "$(apt_log)" "mangohud" "mangohud skipped after no" \
    && assert_contains "$(systemctl_log)" "systemctl disable --now bluetooth.service" "bluetooth disabled after yes" \
    && assert_not_contains "$(systemctl_log)" "disable --now cups.service" "cups kept after no" \
    && assert_contains "$(cat "${STATE_DIR_TEST}/optimize-record.txt")" "package_installed gamemode" "install recorded" \
    && assert_contains "$(cat "${STATE_DIR_TEST}/optimize-record.txt")" "service bluetooth.service enabled active" "service state recorded"; then
    pass
fi

# 30. Daily profile: balanced governor, swappiness 30, services untouched.
begin_test "optimize: daily profile balances and keeps services"
setup_optimize_root
export UBUNTU_DEBLOATER_HAS_BATTERY=1
run_debloat_args "" --optimize daily --yes
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$(cat "${ROOT_TEST}/etc/sysctl.d/99-ubuntu-debloater.conf")" "vm.swappiness=30" "daily swappiness" \
    && [[ "$(cat "${ROOT_TEST}/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor")" == "schedutil" ]] \
    && assert_not_contains "$(systemctl_log)" "disable" "daily keeps services" \
    && assert_contains "$OUTPUT" "keeps convenience services" "daily note"; then
    pass
fi

# 31. VM + HDD + low RAM: governor/fstrim skipped with warnings, zram tip.
begin_test "optimize: VM/HDD/low-RAM skips unsuitable tweaks"
setup_optimize_root
export UBUNTU_DEBLOATER_IS_VM=1
export UBUNTU_DEBLOATER_HAS_SSD=0
export UBUNTU_DEBLOATER_RAM_MB=4096
run_debloat_args "" --optimize gaming --dry-run
if [[ $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "[skipped]  CPU governor" "governor skipped in VM" \
    && assert_contains "$OUTPUT" "[skipped]  SSD TRIM" "fstrim skipped on HDD" \
    && assert_contains "$OUTPUT" "zram-tools" "zram suggested for low RAM"; then
    pass
fi

# 32. --revert-optimize restores files, governor, swappiness and services.
begin_test "optimize: revert restores previous state"
setup_optimize_root
mkdir -p "${ROOT_TEST}/etc/sysctl.d"
echo "vm.swappiness=60" > "${ROOT_TEST}/etc/sysctl.d/99-ubuntu-debloater.conf"
run_debloat_args $'y\ny\nn\ny\nn\n' --optimize gaming
APPLIED_OK=0
[[ $EXIT_CODE -eq 0 ]] && APPLIED_OK=1
run_debloat_args "" --revert-optimize --yes
if [[ "$APPLIED_OK" -eq 1 && $EXIT_CODE -eq 0 ]] \
    && [[ "$(cat "${ROOT_TEST}/etc/sysctl.d/99-ubuntu-debloater.conf")" == "vm.swappiness=60" ]] \
    && [[ ! -e "${ROOT_TEST}/etc/systemd/journald.conf.d/99-ubuntu-debloater.conf" ]] \
    && [[ "$(cat "${ROOT_TEST}/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor")" == "schedutil" ]] \
    && assert_contains "$(systemctl_log)" "systemctl enable bluetooth.service" "bluetooth re-enabled" \
    && assert_contains "$(systemctl_log)" "systemctl disable --now fstrim.timer" "fstrim disabled again" \
    && [[ -f "${STATE_DIR_TEST}/optimize-record.reverted.txt" ]]; then
    pass
else
    fail "revert did not restore the previous state"
fi

# 33. Invalid optimize usage is rejected; Portuguese alias works.
begin_test "optimize: invalid profile rejected, alias accepted"
setup_optimize_root
run_debloat_args "" --optimize bogus
BAD1=$EXIT_CODE
run_debloat_args "" --optimize gaming --snap
BAD2=$EXIT_CODE
run_debloat_args "" --optimize jogos --dry-run
if [[ $BAD1 -ne 0 && $BAD2 -ne 0 && $EXIT_CODE -eq 0 ]] \
    && assert_contains "$OUTPUT" "profile: gaming" "jogos alias maps to gaming"; then
    pass
fi


echo ""
echo "${TESTS_RUN} tests, $((TESTS_RUN - TESTS_FAILED)) passed, ${TESTS_FAILED} failed"
[[ $TESTS_FAILED -eq 0 ]]
