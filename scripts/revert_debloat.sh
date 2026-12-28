#!/bin/bash
# scripts/revert_debloat.sh
# Reinstall exactly the packages that debloat.sh recorded as removed
# (last-removed.txt in the state directory, by default
# /var/lib/ubuntu-debloater). It deliberately does NOT guess: with no
# removal record there is nothing safe to reinstall, so it explains that
# and exits without installing anything.
#
# Snaps removed via 'debloat.sh --snap' are recorded in the same file as
# "# snap: <name>" lines; they are reinstalled with 'snap install' when
# snapd is still present, and reported clearly when it is not (snaps cannot
# be reinstalled through apt).
#
# This is a safety net, not a full system restore: configuration files that
# were purged are not recovered. Always keep a real backup/snapshot too.

set -euo pipefail

SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"

if [[ ! -f "${SCRIPT_DIR}/functions.sh" ]]; then
    echo "[ERROR] ${SCRIPT_DIR}/functions.sh not found; this script needs the full ubuntu-debloater tree." >&2
    exit 1
fi
# shellcheck source=functions.sh
source "${SCRIPT_DIR}/functions.sh"

command_exists apt-get || log_error "apt-get not found. This script requires APT."
command_exists dpkg-query || log_error "dpkg-query not found. This script requires dpkg."

display_message "Revert Ubuntu Debloater"

RECORD_FILE=""
if ! RECORD_FILE="$(find_removal_record)"; then
    log_warn "No removal record found (looked in ${UBUNTU_DEBLOATER_STATE_DIR:-/var/lib/ubuntu-debloater} and ~/.local/state/ubuntu-debloater)."
    log_warn "debloat.sh writes last-removed.txt when it removes packages; without that"
    log_warn "record this script cannot know what to reinstall, so it will not guess"
    log_warn "and nothing was installed."
    log_warn "If the record is somewhere else, point to it with:"
    log_warn "  sudo UBUNTU_DEBLOATER_STATE_DIR=/path/to/state ./scripts/revert_debloat.sh"
    exit 1
fi
log_info "Using removal record: ${RECORD_FILE}"

RECORDED=()
while IFS= read -r pkg; do
    RECORDED+=("$pkg")
done < <(parse_package_list "$RECORD_FILE")

RECORDED_SNAPS=()
while IFS= read -r snap; do
    [[ -n "$snap" ]] && RECORDED_SNAPS+=("$snap")
done < <(parse_snap_record "$RECORD_FILE")

if [[ ${#RECORDED[@]} -eq 0 && ${#RECORDED_SNAPS[@]} -eq 0 ]]; then
    log_warn "Removal record ${RECORD_FILE} contains no packages. Nothing to reinstall."
    exit 1
fi

MISSING=()
for pkg in "${RECORDED[@]}"; do
    if is_package_installed "$pkg"; then
        log_info "Package '${pkg}' is already installed, skipping."
    else
        MISSING+=("$pkg")
    fi
done

if [[ ${#MISSING[@]} -eq 0 && ${#RECORDED_SNAPS[@]} -eq 0 ]]; then
    display_message "All recorded packages are already installed. Nothing to do."
    exit 0
fi

if [[ ${#MISSING[@]} -gt 0 ]]; then
    display_message "These ${#MISSING[@]} recorded package(s) will be reinstalled:"
    for pkg in "${MISSING[@]}"; do
        echo "- $pkg"
    done
fi
if [[ ${#RECORDED_SNAPS[@]} -gt 0 ]]; then
    display_message "These ${#RECORDED_SNAPS[@]} recorded snap(s) will be reinstalled with 'snap install':"
    for snap in "${RECORDED_SNAPS[@]}"; do
        echo "- $snap (snap)"
    done
    if ! command_exists snap; then
        log_warn "The 'snap' command was not found (snapd was probably purged too)."
        log_warn "Snaps cannot be reinstalled through apt; reinstall snapd first if"
        log_warn "you want them back. The record will be kept so you can retry."
    fi
fi

if ! confirm_action "Proceed with reinstalling these packages?"; then
    log_info "Reversion cancelled by user. Nothing was installed."
    exit 0
fi

if [[ ${#MISSING[@]} -gt 0 ]]; then
    log_info "Updating package lists (apt-get update)..."
    sudo apt-get update || log_warn "apt-get update reported errors; trying to install anyway."

    log_info "Reinstalling: ${MISSING[*]}"
    if sudo apt-get install --assume-yes "${MISSING[@]}"; then
        log_info "Package reinstallation completed successfully."
    else
        # One unavailable package should not block the rest: retry individually
        # and report exactly which ones could not be reinstalled.
        log_warn "Bulk install failed; retrying package by package..."
        FAILED=()
        for pkg in "${MISSING[@]}"; do
            if ! sudo apt-get install --assume-yes "$pkg"; then
                FAILED+=("$pkg")
            fi
        done
        if [[ ${#FAILED[@]} -gt 0 ]]; then
            log_warn "Could not reinstall: ${FAILED[*]}"
            log_warn "They may no longer exist in your Ubuntu release. The record was kept at ${RECORD_FILE}."
            exit 1
        fi
        log_info "Package reinstallation completed successfully."
    fi

fi

if [[ ${#RECORDED_SNAPS[@]} -gt 0 ]]; then
    if ! command_exists snap; then
        log_warn "Recorded snaps were NOT reinstalled (no snap command): ${RECORDED_SNAPS[*]}"
        log_warn "The record was kept at ${RECORD_FILE} so you can retry after"
        log_warn "reinstalling snapd (already-restored .deb packages are skipped)."
        exit 1
    fi
    FAILED_SNAPS=()
    for snap in "${RECORDED_SNAPS[@]}"; do
        log_info "Reinstalling snap: ${snap}"
        if ! sudo snap install "$snap"; then
            FAILED_SNAPS+=("$snap")
        fi
    done
    if [[ ${#FAILED_SNAPS[@]} -gt 0 ]]; then
        log_warn "Could not reinstall snap(s): ${FAILED_SNAPS[*]}"
        log_warn "The record was kept at ${RECORD_FILE} so you can retry."
        exit 1
    fi
    log_info "Snap reinstallation completed successfully."
fi

# Archive the record so a second run does not reinstall the same set again.
ARCHIVED_RECORD="${RECORD_FILE%.txt}.reverted.txt"
if mv "$RECORD_FILE" "$ARCHIVED_RECORD" 2>/dev/null; then
    log_info "Removal record archived as ${ARCHIVED_RECORD}"
fi
log_info "Consider restarting for full effect."
