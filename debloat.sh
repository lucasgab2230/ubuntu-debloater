#!/bin/bash
# debloat.sh
# Main script to remove bloatware from Ubuntu and its derivatives.
#
# Safety flow:
#   1. Detect the distro/flavor and read the package lists
#      (distro list + config/common_bloat.list, de-duplicated).
#   2. Drop protected packages and packages that are not installed.
#   3. Simulate the removal with 'apt-get -s purge' and show EVERYTHING that
#      would be removed, including dependencies and desktop meta-packages.
#   4. Only remove after the user confirms that exact list.
#   5. Record what was actually removed so scripts/revert_debloat.sh can
#      reinstall exactly those packages.
#   6. Autoremove is simulated and confirmed separately, never run blindly.
#
# Environment variables (mainly for tests/advanced use) are documented in
# scripts/functions.sh. UBUNTU_DEBLOATER_CONFIG_DIR overrides the config
# directory (default: config/ next to this script).

set -euo pipefail

BASE_DIR="$(dirname "$(readlink -f "$0")")"
CONFIG_DIR="${UBUNTU_DEBLOATER_CONFIG_DIR:-${BASE_DIR}/config}"
SCRIPTS_DIR="${BASE_DIR}/scripts"

if [[ ! -f "${SCRIPTS_DIR}/functions.sh" ]]; then
    echo "[ERROR] ${SCRIPTS_DIR}/functions.sh not found." >&2
    echo "[ERROR] debloat.sh needs the full ubuntu-debloater tree (config/ and scripts/)." >&2
    echo "[ERROR] Clone the repository or run install.sh instead of copying debloat.sh alone." >&2
    exit 1
fi
# shellcheck source=scripts/functions.sh
source "${SCRIPTS_DIR}/functions.sh"

command_exists apt-get || log_error "apt-get not found. This script requires APT."
command_exists dpkg-query || log_error "dpkg-query not found. This script requires dpkg."

log_info "Starting Ubuntu Debloater..."

DISTRO="$(detect_distro)" || exit 1
log_info "Detected distribution: ${DISTRO}"

case "$DISTRO" in
    "Ubuntu")     DISTRO_LIST="${CONFIG_DIR}/ubuntu_bloat.list" ;;
    "Kubuntu")    DISTRO_LIST="${CONFIG_DIR}/kubuntu_bloat.list" ;;
    "Xubuntu")    DISTRO_LIST="${CONFIG_DIR}/xubuntu_bloat.list" ;;
    "Lubuntu")    DISTRO_LIST="${CONFIG_DIR}/lubuntu_bloat.list" ;;
    "Linux Mint") DISTRO_LIST="${CONFIG_DIR}/mint_bloat.list" ;;
    *) log_error "No specific package list found for ${DISTRO}. Exiting." ;;
esac
COMMON_LIST="${CONFIG_DIR}/common_bloat.list"

[[ -f "$DISTRO_LIST" ]] || log_error "Package list file not found: ${DISTRO_LIST}. Please ensure it exists."

# --- Build the candidate list: distro list + common list, de-duplicated -----
declare -A SEEN=()
CANDIDATES=()
SKIPPED_PROTECTED=()
NOT_INSTALLED=()

collect_from_list() {
    local list_file="$1" pkg
    while IFS= read -r pkg; do
        [[ -n "${SEEN[$pkg]:-}" ]] && continue
        SEEN["$pkg"]=1
        if is_protected_package "$pkg"; then
            SKIPPED_PROTECTED+=("$pkg")
        elif is_package_installed "$pkg"; then
            CANDIDATES+=("$pkg")
        else
            NOT_INSTALLED+=("$pkg")
        fi
    done < <(parse_package_list "$list_file")
}

collect_from_list "$DISTRO_LIST"
if [[ -f "$COMMON_LIST" ]]; then
    collect_from_list "$COMMON_LIST"
else
    log_warn "Common package list not found (${COMMON_LIST}); using only the ${DISTRO} list."
fi

if [[ ${#SKIPPED_PROTECTED[@]} -gt 0 ]]; then
    log_warn "Skipping protected package(s) that are never removed directly: ${SKIPPED_PROTECTED[*]}"
fi
if [[ ${#NOT_INSTALLED[@]} -gt 0 ]]; then
    log_info "Not installed, skipping: ${NOT_INSTALLED[*]}"
fi

if [[ ${#CANDIDATES[@]} -eq 0 ]]; then
    display_message "No installed packages from the ${DISTRO} list to remove. Nothing to do."
    exit 0
fi

display_message "Packages suggested for removal on ${DISTRO}:"
for pkg in "${CANDIDATES[@]}"; do
    echo "- $pkg"
done

# --- Simulate first: show everything apt would remove -----------------------
log_info "Simulating removal (apt-get -s purge) to show the full impact..."
SIMULATION="$(simulate_removal purge "${CANDIDATES[@]}")" \
    || log_error "Removal simulation failed. Nothing was removed; please check the output above."

REMOVAL_SET=()
if [[ -n "$SIMULATION" ]]; then
    mapfile -t REMOVAL_SET <<< "$SIMULATION"
fi
if [[ ${#REMOVAL_SET[@]} -eq 0 ]]; then
    # Should not happen for installed packages, but never guess: fall back to
    # the candidate list so the user still confirms an explicit set.
    REMOVAL_SET=("${CANDIDATES[@]}")
fi

display_message "Simulation result: apt would remove these ${#REMOVAL_SET[@]} package(s) in total:"
for pkg in "${REMOVAL_SET[@]}"; do
    echo "- $pkg"
done
warn_if_metapackage "${REMOVAL_SET[@]}"

if ! confirm_action "Do you want to proceed with removing these packages?"; then
    log_info "Debloating cancelled by user. Nothing was removed."
    exit 0
fi

# --- Remove, then record what actually went away ----------------------------
STATE_DIR="$(resolve_state_dir)"
RECORD_FILE="${STATE_DIR}/last-removed.txt"
LOG_FILE="${STATE_DIR}/debloat.log"
log_event "$LOG_FILE" "debloat started: distro=${DISTRO} candidates=${CANDIDATES[*]}"

display_message "Removing selected packages..."
PURGE_OK=1
if ! sudo apt-get purge --assume-yes "${CANDIDATES[@]}"; then
    PURGE_OK=0
    log_warn "Package removal reported errors. Please check the output above."
fi

ACTUALLY_REMOVED=()
for pkg in "${REMOVAL_SET[@]}"; do
    is_package_installed "$pkg" || ACTUALLY_REMOVED+=("$pkg")
done

if [[ ${#ACTUALLY_REMOVED[@]} -gt 0 ]]; then
    write_removal_record "$RECORD_FILE" "$DISTRO" "${ACTUALLY_REMOVED[@]}"
    log_info "Recorded ${#ACTUALLY_REMOVED[@]} removed package(s) in ${RECORD_FILE}"
    log_info "To undo, run: sudo ${SCRIPTS_DIR}/revert_debloat.sh"
    log_event "$LOG_FILE" "removed: ${ACTUALLY_REMOVED[*]}"
else
    log_warn "No packages were actually removed."
    log_event "$LOG_FILE" "removed: (none)"
fi

if [[ "$PURGE_OK" -ne 1 ]]; then
    log_error "Removal did not complete cleanly; skipping cleanup. See ${LOG_FILE}."
fi
log_info "Package removal completed successfully."

# --- Cleanup: autoremove is simulated and confirmed separately --------------
run_cleanup "$RECORD_FILE" "$LOG_FILE"

display_message "Debloating process completed!"
log_info "Your system should now be leaner. Consider restarting for full effect."
log_event "$LOG_FILE" "debloat finished"
