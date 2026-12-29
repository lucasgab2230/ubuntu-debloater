#!/bin/bash
# debloat.sh
# Main script to remove bloatware from Ubuntu and its derivatives.
#
# Safety flow:
#   1. Detect the distro/flavor (or use --distro) and read the package lists
#      (distro list + config/common_bloat.list, de-duplicated), grouped by
#      category (see the "# category:" markers in config/*.list).
#   2. Drop protected packages and packages that are not installed.
#   3. Simulate the removal with 'apt-get -s purge' and show EVERYTHING that
#      would be removed, including dependencies and desktop meta-packages.
#   4. Only remove after the user confirms that exact list (unless --yes).
#   5. Record what was actually removed so scripts/revert_debloat.sh can
#      reinstall exactly those packages.
#   6. Autoremove is simulated and confirmed separately, never run blindly.
#
# Snap packages are never touched unless --snap is given explicitly; see
# --help. Environment variables (mainly for tests/advanced use) are
# documented in scripts/functions.sh. UBUNTU_DEBLOATER_CONFIG_DIR overrides
# the config directory (default: config/ next to this script).

set -euo pipefail

VERSION="2.1.0"

usage() {
    cat <<EOF
Ubuntu Debloater ${VERSION}
Remove bloatware packages from Ubuntu, Kubuntu, Xubuntu, Lubuntu and
Linux Mint, with a simulation shown before anything is removed.

Usage:
  sudo ./debloat.sh [options]

With no options it runs interactively: detect the distro, show a summary by
category, simulate the removal, ask for confirmation, remove, record what
was removed, then offer a separately confirmed autoremove cleanup.

Options:
  -h, --help            Show this help and exit.
      --version         Show the version and exit.
      --dry-run         Show the detected distro, the candidate packages and
                        the full apt simulation, then exit without removing
                        anything (and without asking for confirmation).
      --list            List categories and their packages for the distro,
                        marking installed / not installed / protected, then
                        exit without removing anything.
  -y, --yes             Skip the confirmation prompts (removal, autoremove
                        and, with --snap, the Snap confirmation). The
                        simulation is still shown first. WARNING: with
                        --yes everything listed in the simulation is
                        removed without a last chance to cancel; review it
                        with --dry-run first, especially in scripts.
      --distro <name>   Force the package list instead of detecting it:
                        ubuntu, kubuntu, xubuntu, lubuntu or mint.
                        Useful for previewing another flavor's list.
      --category <list> Only consider these categories (comma-separated):
                        games, office, media, communication, telemetry,
                        system. Can be combined with --profile (the result
                        is the intersection).
      --profile <name>  light: only the safer categories (games, telemetry,
                        media). full: every category (the default).
      --snap            Also handle Snap packages (OPTIONAL, off by
                        default; without this flag Snap is never touched).
                        Lists the relevant installed snaps (App Center /
                        Snap Store, Firefox, Thunderbird, firmware
                        updater, desktop integration), warns about the
                        consequences, asks for its own confirmation and
                        removes them in a safe order. With --dry-run or
                        --list it only shows them.
      --remove-snapd    With --snap only: after removing the snap apps,
                        also remove the base snaps and purge snapd itself.
                        This removes Snap support entirely (including
                        Livepatch) and needs this explicit second flag.
      --optimize [profile]
                        Optimize performance for a usage profile instead of
                        removing packages: work (continuous work), gaming
                        (games) or daily (everyday use). Portuguese aliases
                        trabalho, jogos and diario are accepted too. With
                        no profile it asks interactively. Every change is
                        explained first; --dry-run only shows the plan.
                        Optional extras (installing GameMode/MangoHud/
                        earlyoom, disabling Bluetooth/printing) always ask
                        separately and are never approved by --yes.
                        See docs/optimize.md.
      --revert-optimize Undo a previous --optimize using its record
                        (restores config backups, governor, swappiness and
                        services). Supports --dry-run and --yes.
      --include-telemetry-daemons
                        Also target the crash-reporting/telemetry daemons
                        (whoopsie, apport, apport-gtk, ubuntu-report).
                        They are protected by default; this flag is the
                        only way to include them, in the telemetry
                        category. WARNING: removing them disables crash
                        reporting and may affect support/diagnostics.

Examples:
  sudo ./debloat.sh                          Interactive run
  ./debloat.sh --dry-run                     Preview only, remove nothing
  ./debloat.sh --list --distro kubuntu       Show Kubuntu categories/packages
  sudo ./debloat.sh --profile light          Only games, telemetry and media
  sudo ./debloat.sh --category games,media   Only games and media packages
  sudo ./debloat.sh --snap                   Also remove bloatware snaps
  sudo ./debloat.sh --snap --remove-snapd    ...and Snap support entirely
  sudo ./debloat.sh --optimize gaming        Optimize for games
  ./debloat.sh --optimize work --dry-run     Preview the work profile plan
  sudo ./debloat.sh --revert-optimize        Undo the last optimization

Removed packages are recorded in /var/lib/ubuntu-debloater/last-removed.txt
(snaps are recorded there too, marked as snaps); run
scripts/revert_debloat.sh to reinstall exactly what was recorded.
EOF
}

# --- Command line ------------------------------------------------------------
DRY_RUN=0
LIST_ONLY=0
ASSUME_YES=0
DISTRO_OVERRIDE=""
CATEGORY_FILTER=""
PROFILE="full"
HANDLE_SNAP=0
OPTIMIZE_PROFILE=""
OPTIMIZE_REQUESTED=0
REVERT_OPTIMIZE=0
REMOVE_SNAPD=0
INCLUDE_TELEMETRY_DAEMONS=0

cli_error() {
    echo "[ERROR] $1" >&2
    echo "Try './debloat.sh --help' for usage." >&2
    exit 2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --version)
            echo "ubuntu-debloater ${VERSION}"
            exit 0
            ;;
        --dry-run) DRY_RUN=1; shift ;;
        --list) LIST_ONLY=1; shift ;;
        -y|--yes) ASSUME_YES=1; shift ;;
        --snap) HANDLE_SNAP=1; shift ;;
        --revert-optimize) REVERT_OPTIMIZE=1; shift ;;
        --optimize)
            OPTIMIZE_REQUESTED=1
            case "${2:-}" in
                work|gaming|daily|trabalho|jogos|diario)
                    OPTIMIZE_PROFILE="$2"; shift 2 ;;
                ""|-*) shift ;;
                *) cli_error "Invalid --optimize profile '$2'. Valid profiles: work, gaming, daily." ;;
            esac ;;
        --optimize=*)
            OPTIMIZE_REQUESTED=1
            OPTIMIZE_PROFILE="${1#--optimize=}"
            case "$OPTIMIZE_PROFILE" in
                work|gaming|daily|trabalho|jogos|diario) ;;
                *) cli_error "Invalid --optimize profile '${OPTIMIZE_PROFILE}'. Valid profiles: work, gaming, daily." ;;
            esac
            shift ;;
        --remove-snapd) REMOVE_SNAPD=1; shift ;;
        --include-telemetry-daemons) INCLUDE_TELEMETRY_DAEMONS=1; shift ;;
        --distro)
            [[ $# -ge 2 ]] || cli_error "--distro needs a value (ubuntu, kubuntu, xubuntu, lubuntu or mint)."
            DISTRO_OVERRIDE="$2"; shift 2 ;;
        --distro=*) DISTRO_OVERRIDE="${1#--distro=}"; shift ;;
        --category)
            [[ $# -ge 2 ]] || cli_error "--category needs a value (e.g. --category games,media)."
            CATEGORY_FILTER="$2"; shift 2 ;;
        --category=*) CATEGORY_FILTER="${1#--category=}"; shift ;;
        --profile)
            [[ $# -ge 2 ]] || cli_error "--profile needs a value (light or full)."
            PROFILE="$2"; shift 2 ;;
        --profile=*) PROFILE="${1#--profile=}"; shift ;;
        *)
            cli_error "Unknown argument: $1" ;;
    esac
done

# Portuguese aliases for the optimize profiles.
case "$OPTIMIZE_PROFILE" in
    trabalho) OPTIMIZE_PROFILE="work" ;;
    jogos)    OPTIMIZE_PROFILE="gaming" ;;
    diario)   OPTIMIZE_PROFILE="daily" ;;
esac
if [[ "$OPTIMIZE_REQUESTED" -eq 1 && "$REVERT_OPTIMIZE" -eq 1 ]]; then
    cli_error "--optimize and --revert-optimize cannot be combined."
fi
if [[ "$REMOVE_SNAPD" -eq 1 && "$HANDLE_SNAP" -ne 1 ]]; then
    cli_error "--remove-snapd only makes sense together with --snap."
fi
case "$PROFILE" in
    light|full) ;;
    *) cli_error "Invalid --profile '${PROFILE}'. Valid profiles: light, full." ;;
esac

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
# shellcheck source=scripts/optimize.sh
source "${SCRIPTS_DIR}/optimize.sh"

# Optimization modes are standalone: they never remove packages.
if [[ "$REVERT_OPTIMIZE" -eq 1 ]]; then
    run_revert_optimize "$DRY_RUN" "$ASSUME_YES"
    exit $?
fi
if [[ "$OPTIMIZE_REQUESTED" -eq 1 ]]; then
    if [[ "$HANDLE_SNAP" -eq 1 || -n "$CATEGORY_FILTER" || "$LIST_ONLY" -eq 1 ]]; then
        cli_error "--optimize is a standalone mode; do not combine it with --snap, --category or --list."
    fi
    run_optimize "$OPTIMIZE_PROFILE" "$DRY_RUN" "$ASSUME_YES"
    exit $?
fi

# Validate --category now that the known categories are available.
declare -A CATEGORY_WANTED=()
if [[ -n "$CATEGORY_FILTER" ]]; then
    IFS=',' read -ra _requested_categories <<< "$CATEGORY_FILTER"
    for _cat in "${_requested_categories[@]}"; do
        is_known_category "$_cat" \
            || cli_error "Invalid --category '${_cat}'. Valid categories: ${KNOWN_CATEGORIES[*]}."
        CATEGORY_WANTED["$_cat"]=1
    done
fi

# A category is selected when the profile includes it and, if --category was
# given, it was explicitly requested (intersection of both filters).
category_selected() {
    local cat="$1"
    if [[ "$PROFILE" == "light" ]]; then
        case "$cat" in
            games|telemetry|media) ;;
            *) return 1 ;;
        esac
    fi
    if [[ -n "$CATEGORY_FILTER" && -z "${CATEGORY_WANTED[$cat]:-}" ]]; then
        return 1
    fi
    return 0
}

# At least one category must survive the filters.
_any_category=0
for _cat in "${KNOWN_CATEGORIES[@]}"; do
    category_selected "$_cat" && _any_category=1
done
[[ "$_any_category" -eq 1 ]] \
    || cli_error "No category matches --profile ${PROFILE} with --category ${CATEGORY_FILTER}."

command_exists apt-get || log_error "apt-get not found. This script requires APT."
command_exists dpkg-query || log_error "dpkg-query not found. This script requires dpkg."

log_info "Starting Ubuntu Debloater ${VERSION}..."

# --- Distro: detected, or forced with --distro -------------------------------
if [[ -n "$DISTRO_OVERRIDE" ]]; then
    case "$DISTRO_OVERRIDE" in
        ubuntu)  DISTRO="Ubuntu" ;;
        kubuntu) DISTRO="Kubuntu" ;;
        xubuntu) DISTRO="Xubuntu" ;;
        lubuntu) DISTRO="Lubuntu" ;;
        mint)    DISTRO="Linux Mint" ;;
        *) cli_error "Invalid --distro '${DISTRO_OVERRIDE}'. Valid values: ubuntu, kubuntu, xubuntu, lubuntu, mint." ;;
    esac
    log_info "Using forced distribution list: ${DISTRO} (--distro ${DISTRO_OVERRIDE})"
else
    DISTRO="$(detect_distro)" || exit 1
    log_info "Detected distribution: ${DISTRO}"
fi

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

# --- Collect entries: distro list + common list, de-duplicated ---------------
# ENTRY_* keep every listed package (for --list); CANDIDATES is the filtered,
# installed, unprotected subset that would actually be removed.
declare -A SEEN=()
ENTRY_PKG=()
ENTRY_CAT=()
CANDIDATES=()
SKIPPED_PROTECTED=()
NOT_INSTALLED=()

collect_from_list() {
    local list_file="$1" cat pkg
    while read -r cat pkg; do
        [[ -n "${SEEN[$pkg]:-}" ]] && continue
        SEEN["$pkg"]=1
        ENTRY_PKG+=("$pkg")
        ENTRY_CAT+=("$cat")
        category_selected "$cat" || continue
        if is_protected_package "$pkg" \
            && ! { [[ "$INCLUDE_TELEMETRY_DAEMONS" -eq 1 ]] && is_telemetry_daemon "$pkg"; }; then
            SKIPPED_PROTECTED+=("$pkg")
        elif is_package_installed "$pkg"; then
            CANDIDATES+=("$pkg")
        else
            NOT_INSTALLED+=("$pkg")
        fi
    done < <(parse_package_list_with_categories "$list_file")
}

collect_from_list "$DISTRO_LIST"
if [[ -f "$COMMON_LIST" ]]; then
    collect_from_list "$COMMON_LIST"
else
    log_warn "Common package list not found (${COMMON_LIST}); using only the ${DISTRO} list."
fi

# Telemetry daemons are not in the lists (they are protected by default).
# They only become candidates behind --include-telemetry-daemons, and are
# shown as protected/informative in --list either way.
if category_selected telemetry; then
    for pkg in "${TELEMETRY_DAEMONS[@]}"; do
        [[ -n "${SEEN[$pkg]:-}" ]] && continue
        SEEN["$pkg"]=1
        ENTRY_PKG+=("$pkg")
        ENTRY_CAT+=("telemetry")
        if [[ "$INCLUDE_TELEMETRY_DAEMONS" -eq 1 ]]; then
            if is_package_installed "$pkg"; then
                CANDIDATES+=("$pkg")
            else
                NOT_INSTALLED+=("$pkg")
            fi
        fi
    done
    if [[ "$INCLUDE_TELEMETRY_DAEMONS" -eq 1 ]]; then
        log_warn "WARNING: --include-telemetry-daemons given: crash-reporting daemons"
        log_warn "(${TELEMETRY_DAEMONS[*]}) are NOT protected in this run. Removing them"
        log_warn "disables crash reporting and may affect support/diagnostics."
    fi
fi

# --- --list: show categories/packages and exit --------------------------------
print_package_list() {
    local cat i pkg status shown
    display_message "Packages by category for ${DISTRO} (profile: ${PROFILE}${CATEGORY_FILTER:+, categories: ${CATEGORY_FILTER}}):"
    for cat in "${KNOWN_CATEGORIES[@]}"; do
        category_selected "$cat" || continue
        shown=0
        for i in "${!ENTRY_PKG[@]}"; do
            [[ "${ENTRY_CAT[$i]}" == "$cat" ]] || continue
            if [[ "$shown" -eq 0 ]]; then
                echo "[${cat}]"
                shown=1
            fi
            pkg="${ENTRY_PKG[$i]}"
            if is_protected_package "$pkg" \
                && ! { [[ "$INCLUDE_TELEMETRY_DAEMONS" -eq 1 ]] && is_telemetry_daemon "$pkg"; }; then
                status="protected"
            elif is_package_installed "$pkg"; then
                status="installed"
            else
                status="not installed"
            fi
            echo "  - ${pkg} [${status}]"
        done
        [[ "$shown" -eq 0 ]] && echo "[${cat}] (no packages in the ${DISTRO} lists)"
    done
    if [[ "$INCLUDE_TELEMETRY_DAEMONS" -ne 1 ]]; then
        log_info "Telemetry daemons (${TELEMETRY_DAEMONS[*]}) are protected by default;"
        log_info "use --include-telemetry-daemons to target them explicitly."
    fi
}

if [[ "$LIST_ONLY" -eq 1 ]]; then
    print_package_list
    if [[ "$HANDLE_SNAP" -eq 1 ]]; then
        print_snap_preview "$REMOVE_SNAPD"
    fi
    exit 0
fi

if [[ ${#SKIPPED_PROTECTED[@]} -gt 0 ]]; then
    log_warn "Skipping protected package(s) that are never removed directly: ${SKIPPED_PROTECTED[*]}"
fi
if [[ ${#NOT_INSTALLED[@]} -gt 0 ]]; then
    log_info "Not installed, skipping: ${NOT_INSTALLED[*]}"
fi

# --- Summary by category (installed candidates) --------------------------------
print_category_summary() {
    local cat i count
    log_info "Summary by category (installed packages that would be removed):"
    for cat in "${KNOWN_CATEGORIES[@]}"; do
        category_selected "$cat" || continue
        count=0
        for i in "${!ENTRY_PKG[@]}"; do
            [[ "${ENTRY_CAT[$i]}" == "$cat" ]] || continue
            local pkg="${ENTRY_PKG[$i]}" cand
            for cand in "${CANDIDATES[@]}"; do
                [[ "$cand" == "$pkg" ]] && count=$((count + 1))
            done
        done
        echo "  ${cat}: ${count}"
    done
}

STATE_DIR=""
RECORD_FILE=""
LOG_FILE=""
ensure_state() {
    if [[ -z "$STATE_DIR" ]]; then
        STATE_DIR="$(resolve_state_dir)"
        RECORD_FILE="${STATE_DIR}/last-removed.txt"
        LOG_FILE="${STATE_DIR}/debloat.log"
    fi
}

# --- APT removal ---------------------------------------------------------------
REMOVED_SOMETHING=0
if [[ ${#CANDIDATES[@]} -eq 0 ]]; then
    display_message "No installed packages from the ${DISTRO} list to remove."
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "Dry run: nothing would be removed via APT."
        [[ "$HANDLE_SNAP" -eq 1 ]] && print_snap_preview "$REMOVE_SNAPD"
        exit 0
    fi
    if [[ "$HANDLE_SNAP" -ne 1 ]]; then
        log_info "Nothing to do."
        exit 0
    fi
    log_info "Continuing with the Snap module only (--snap was given)."
else
    print_category_summary
    display_message "Packages suggested for removal on ${DISTRO}:"
    for pkg in "${CANDIDATES[@]}"; do
        echo "- $pkg"
    done

    # Simulate first: show everything apt would remove.
    log_info "Simulating removal (apt-get -s purge) to show the full impact..."
    SIMULATION="$(simulate_removal purge "${CANDIDATES[@]}")" \
        || log_error "Removal simulation failed. Nothing was removed; please check the output above."

    REMOVAL_SET=()
    if [[ -n "$SIMULATION" ]]; then
        mapfile -t REMOVAL_SET <<< "$SIMULATION"
    fi
    if [[ ${#REMOVAL_SET[@]} -eq 0 ]]; then
        # Should not happen for installed packages, but never guess: fall back
        # to the candidate list so the user still confirms an explicit set.
        REMOVAL_SET=("${CANDIDATES[@]}")
    fi

    display_message "Simulation result: apt would remove these ${#REMOVAL_SET[@]} package(s) in total:"
    for pkg in "${REMOVAL_SET[@]}"; do
        echo "- $pkg"
    done
    warn_if_metapackage "${REMOVAL_SET[@]}"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_info "Dry run: nothing was removed. Re-run without --dry-run to remove the packages above."
        [[ "$HANDLE_SNAP" -eq 1 ]] && print_snap_preview "$REMOVE_SNAPD"
        exit 0
    fi

    if ! confirm_or_yes "$ASSUME_YES" "Do you want to proceed with removing these packages?"; then
        log_info "Debloating cancelled by user. Nothing was removed."
        exit 0
    fi

    ensure_state
    log_event "$LOG_FILE" "debloat started: distro=${DISTRO} profile=${PROFILE} categories=${CATEGORY_FILTER:-all} candidates=${CANDIDATES[*]}"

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
        REMOVED_SOMETHING=1
        log_info "Recorded ${#ACTUALLY_REMOVED[@]} removed package(s) in ${RECORD_FILE}"
        log_info "To undo, run: sudo ${SCRIPTS_DIR}/revert_debloat.sh"
        log_event "$LOG_FILE" "removed: ${ACTUALLY_REMOVED[*]}"
    else
        log_warn "No packages were actually removed."
        log_event "$LOG_FILE" "removed: (none)"
    fi

    if [[ "$PURGE_OK" -ne 1 ]]; then
        log_error "Removal did not complete cleanly; skipping Snap module and cleanup. See ${LOG_FILE}."
    fi
    log_info "Package removal completed successfully."
fi

# --- Optional Snap module (only with --snap) -----------------------------------
SNAPD_REMOVED=0
if [[ "$HANDLE_SNAP" -eq 1 ]]; then
    ensure_state
    if [[ ! -f "$RECORD_FILE" ]]; then
        write_removal_record "$RECORD_FILE" "$DISTRO"
    fi
    run_snap_module "$ASSUME_YES" "$REMOVE_SNAPD" "$RECORD_FILE" "$LOG_FILE"
    # run_snap_module sets SNAPD_REMOVED=1 when snapd itself was purged.
fi

# --- Cleanup: autoremove is simulated and confirmed separately -----------------
if [[ "$REMOVED_SOMETHING" -eq 1 || "$SNAPD_REMOVED" -eq 1 ]]; then
    run_cleanup "$RECORD_FILE" "$LOG_FILE" "$ASSUME_YES"
fi

display_message "Debloating process completed!"
log_info "Your system should now be leaner. Consider restarting for full effect."
if [[ -n "$LOG_FILE" ]]; then
    log_event "$LOG_FILE" "debloat finished"
fi
