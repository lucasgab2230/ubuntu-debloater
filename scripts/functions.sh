#!/bin/bash
# scripts/functions.sh
# Common functions for the Ubuntu Debloater scripts.
# This file is sourced by debloat.sh, scripts/cleanup_after_removal.sh and
# scripts/revert_debloat.sh. It must not run anything on its own.
#
# Environment variables (mainly useful for tests and advanced users):
#   UBUNTU_DEBLOATER_OS_RELEASE  Path to os-release file (default: /etc/os-release)
#   UBUNTU_DEBLOATER_STATE_DIR   Directory for the removal record and log
#                                (default: /var/lib/ubuntu-debloater, with a
#                                fallback under ~/.local/state when that
#                                directory is not writable)

# --- Logging and interaction -------------------------------------------------

log_info() {
    echo "[INFO] $1"
}

log_warn() {
    echo "[WARN] $1" >&2
}

# Log an error message and exit. Only call this from the main shell, not from
# a command substitution, otherwise only the subshell exits.
log_error() {
    echo "[ERROR] $1" >&2
    exit 1
}

display_message() {
    echo ""
    echo "----------------------------------------------------"
    echo "$1"
    echo "----------------------------------------------------"
    echo ""
}

# Ask a yes/no question. Returns 0 for yes, 1 for anything else (default: no).
confirm_action() {
    local response=""
    read -rp "$1 (y/N): " response || response=""
    case "$response" in
        [yY][eE][sS]|[yY]) return 0 ;;
        *) return 1 ;;
    esac
}

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

# --- Package helpers ---------------------------------------------------------

# True only if the package is fully installed (not just known to dpkg, and not
# in the "removed, config files remain" state).
is_package_installed() {
    local status
    status="$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" || return 1
    [[ "$status" == *"install ok installed"* ]]
}

# Packages that must never be targeted for removal directly, even if someone
# adds them to a package list: accessibility tools, essential system
# utilities, the package manager itself, init, networking and desktop
# meta-packages. (Apt may still want to remove a desktop meta-package as a
# side effect of removing one of its dependencies; the simulation step shows
# that explicitly and warns about it before asking for confirmation.)
PROTECTED_PACKAGES=(
    # Accessibility
    orca gnome-orca brltty speech-dispatcher
    speech-dispatcher-audio-plugins speech-dispatcher-espeak-ng
    # Essential desktop utilities
    gnome-disk-utility gnome-system-monitor yelp
    # Crash reporting
    apport apport-gtk whoopsie
    # Core system
    apt apt-utils dpkg sudo systemd systemd-sysv snapd
    network-manager network-manager-gnome
    ubuntu-minimal ubuntu-standard ubuntu-desktop-minimal
    xubuntu-core lubuntu-core
)

is_protected_package() {
    local pkg="$1" protected
    case "$pkg" in
        *-desktop|*-desktop-minimal|mint-meta-*) return 0 ;;
    esac
    for protected in "${PROTECTED_PACKAGES[@]}"; do
        if [[ "$pkg" == "$protected" ]]; then
            return 0
        fi
    done
    return 1
}

# True for desktop meta-packages, used to warn when a simulation shows one
# would be removed as a side effect.
is_desktop_metapackage() {
    case "$1" in
        *-desktop|*-desktop-minimal|mint-meta-*|xubuntu-core|lubuntu-core)
            return 0 ;;
        *) return 1 ;;
    esac
}

# Read a package list file and print the valid package names, one per line.
# Full-line comments, inline comments ("package # why"), blank lines and
# surrounding whitespace are handled. Invalid lines are reported on stderr
# and skipped instead of silently becoming bogus package names.
parse_package_list() {
    local file="$1" line pkg
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"                       # strip inline comment
        line="${line#"${line%%[![:space:]]*}"}"  # trim leading whitespace
        line="${line%"${line##*[![:space:]]}"}"  # trim trailing whitespace
        [[ -z "$line" ]] && continue
        pkg="$line"
        # Debian package names: lowercase letters, digits, '+', '-', '.',
        # starting with a letter or digit, optional ':arch' suffix.
        if [[ "$pkg" =~ ^[a-z0-9][a-z0-9+.-]*(:[a-z0-9-]+)?$ ]]; then
            printf '%s\n' "$pkg"
        else
            log_warn "Ignoring invalid line in ${file}: '${line}' (not a valid package name)"
        fi
    done < "$file"
}

# Print the packages apt would remove for a simulated command, one per line.
# Usage: simulate_removal purge pkg...   /   simulate_removal autoremove --purge
# Returns non-zero if the simulation itself fails.
simulate_removal() {
    local output
    output="$(apt-get -s "$@" 2>&1)" || return 1
    # apt simulation lines look like:  Purg package [1.2.3]   /   Remv package [1.2.3]
    printf '%s\n' "$output" | awk '$1 == "Purg" || $1 == "Remv" { print $2 }'
}

# Warn loudly if a removal set contains a desktop meta-package.
warn_if_metapackage() {
    local pkg
    for pkg in "$@"; do
        if is_desktop_metapackage "$pkg"; then
            log_warn "WARNING: '${pkg}' is a desktop meta-package and would also be removed."
            log_warn "That does not uninstall the whole desktop by itself, but it means"
            log_warn "future upgrades may not pull in new desktop components, and the"
            log_warn "autoremove step afterwards needs extra care. The removal record"
            log_warn "lets revert_debloat.sh reinstall it."
        fi
    done
}

# --- Distribution detection --------------------------------------------------

# Read one KEY=value entry from an os-release file without sourcing it.
_os_release_value() {
    local file="$1" key="$2" value
    value="$(grep -E "^${key}=" "$file" 2>/dev/null | head -n 1 | cut -d= -f2-)" || value=""
    value="${value%\"}"
    value="${value#\"}"
    printf '%s' "$value"
}

# Map a desktop environment name (XDG_CURRENT_DESKTOP) to a flavor name.
_flavor_from_desktop() {
    case ":${XDG_CURRENT_DESKTOP:-}:" in
        *:KDE:*)  echo "Kubuntu" ;;
        *:XFCE:*) echo "Xubuntu" ;;
        *:LXQt:*) echo "Lubuntu" ;;
        *:GNOME:*|*:ubuntu:*|*:Unity:*) echo "Ubuntu" ;;
        *) echo "" ;;
    esac
}

# Detect the distribution/flavor and print its display name:
# "Ubuntu", "Kubuntu", "Xubuntu", "Lubuntu" or "Linux Mint".
# Returns non-zero (with an error on stderr) for unsupported systems.
#
# Note: the official Ubuntu flavors report ID=ubuntu in /etc/os-release, so
# the flavor is detected from the installed desktop meta-package
# (kubuntu-desktop, xubuntu-desktop, lubuntu-desktop, ubuntu-desktop),
# falling back to the current desktop environment.
detect_distro() {
    local os_release="${UBUNTU_DEBLOATER_OS_RELEASE:-/etc/os-release}"
    if [[ ! -f "$os_release" ]]; then
        echo "[ERROR] Could not detect distribution. ${os_release} not found." >&2
        return 1
    fi

    local distro_id distro_like
    distro_id="$(_os_release_value "$os_release" ID)"
    distro_like="$(_os_release_value "$os_release" ID_LIKE)"

    case "$distro_id" in
        linuxmint)
            echo "Linux Mint"
            return 0
            ;;
        kubuntu) echo "Kubuntu"; return 0 ;;
        xubuntu) echo "Xubuntu"; return 0 ;;
        lubuntu) echo "Lubuntu"; return 0 ;;
        ubuntu) ;;  # flavor detection below
        *)
            if [[ " $distro_like " != *" ubuntu "* ]]; then
                echo "[ERROR] Unsupported distribution: ${distro_id:-unknown}. This debloater supports Ubuntu and its derivatives." >&2
                return 1
            fi
            ;;
    esac

    # ID=ubuntu (or an Ubuntu derivative): find the flavor by meta-package.
    local -a flavors=()
    is_package_installed kubuntu-desktop && flavors+=("Kubuntu")
    is_package_installed xubuntu-desktop && flavors+=("Xubuntu")
    is_package_installed lubuntu-desktop && flavors+=("Lubuntu")
    is_package_installed ubuntu-desktop && flavors+=("Ubuntu")

    if [[ ${#flavors[@]} -eq 1 ]]; then
        echo "${flavors[0]}"
        return 0
    fi

    if [[ ${#flavors[@]} -gt 1 ]]; then
        # Several desktops installed: prefer the one currently running.
        local current flavor
        current="$(_flavor_from_desktop)"
        for flavor in "${flavors[@]}"; do
            if [[ "$flavor" == "$current" ]]; then
                echo "$flavor"
                return 0
            fi
        done
        echo "${flavors[0]}"
        return 0
    fi

    # No meta-package found (e.g. minimal install): use the desktop
    # environment if we can, otherwise assume standard Ubuntu.
    local from_desktop
    from_desktop="$(_flavor_from_desktop)"
    echo "${from_desktop:-Ubuntu}"
}

# --- Removal record / state --------------------------------------------------

# Print the state directory, creating it if needed. Falls back to a per-user
# directory when the system-wide one is not writable (e.g. debloat.sh was run
# without sudo); the fallback path is printed on stderr so the user knows
# where the record went.
resolve_state_dir() {
    local dir="${UBUNTU_DEBLOATER_STATE_DIR:-/var/lib/ubuntu-debloater}"
    if mkdir -p "$dir" 2>/dev/null && [[ -w "$dir" ]]; then
        printf '%s' "$dir"
        return 0
    fi
    local fallback="${XDG_STATE_HOME:-${HOME}/.local/state}/ubuntu-debloater"
    mkdir -p "$fallback"
    log_warn "State directory ${dir} is not writable; using ${fallback} instead."
    log_warn "If you run revert_debloat.sh with sudo, point it at the record with:"
    log_warn "  sudo UBUNTU_DEBLOATER_STATE_DIR=${fallback} ./scripts/revert_debloat.sh"
    printf '%s' "$fallback"
}

# Where revert_debloat.sh should look for the record: the configured/system
# directory first, then the per-user fallback. Prints the path if found.
find_removal_record() {
    local primary="${UBUNTU_DEBLOATER_STATE_DIR:-/var/lib/ubuntu-debloater}/last-removed.txt"
    if [[ -f "$primary" ]]; then
        printf '%s' "$primary"
        return 0
    fi
    local fallback="${XDG_STATE_HOME:-${HOME}/.local/state}/ubuntu-debloater/last-removed.txt"
    if [[ -z "${UBUNTU_DEBLOATER_STATE_DIR:-}" && -f "$fallback" ]]; then
        printf '%s' "$fallback"
        return 0
    fi
    return 1
}

# Append a timestamped line to the execution log (best effort).
log_event() {
    local log_file="$1"; shift
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >> "$log_file" 2>/dev/null || true
}

# Write the removal record: header comments (date, distro) + one package per
# line, so parse_package_list can read it back.
# Usage: write_removal_record <file> <distro> <package...>
write_removal_record() {
    local file="$1" distro="$2"; shift 2
    {
        echo "# ubuntu-debloater removal record"
        echo "# date: $(date '+%Y-%m-%dT%H:%M:%S%z')"
        echo "# distro: ${distro}"
        printf '%s\n' "$@"
    } > "$file"
}

# Append packages to an existing record (used by the autoremove step).
# Usage: append_removal_record <file> <package...>
append_removal_record() {
    local file="$1"; shift
    [[ $# -eq 0 ]] && return 0
    if [[ ! -f "$file" ]]; then
        write_removal_record "$file" "unknown" "$@"
        return 0
    fi
    printf '%s\n' "$@" >> "$file"
}

# --- Post-removal cleanup ----------------------------------------------------

# Simulate autoremove, show exactly what would be removed, ask for a separate
# confirmation, and only then run it. Afterwards clears the apt cache.
# Usage: run_cleanup [record-file] [log-file]
# Packages removed by autoremove are appended to the record file when given.
run_cleanup() {
    local record_file="${1:-}" log_file="${2:-}"
    display_message "Post-removal cleanup"

    local -a autoremove_pkgs=()
    local simulation
    if ! simulation="$(simulate_removal autoremove --purge)"; then
        log_warn "Could not simulate 'apt-get autoremove --purge'; skipping autoremove."
    elif [[ -n "$simulation" ]]; then
        mapfile -t autoremove_pkgs <<< "$simulation"
    fi

    if [[ ${#autoremove_pkgs[@]} -eq 0 ]]; then
        log_info "Autoremove simulation: nothing to remove. Skipping."
    else
        log_info "Autoremove would remove these ${#autoremove_pkgs[@]} package(s):"
        local pkg
        for pkg in "${autoremove_pkgs[@]}"; do
            echo "- $pkg"
        done
        warn_if_metapackage "${autoremove_pkgs[@]}"
        if confirm_action "Run autoremove to remove the packages listed above?"; then
            if sudo apt-get autoremove --purge --assume-yes; then
                log_info "Autoremove completed."
                if [[ -n "$record_file" ]]; then
                    local -a actually_removed=()
                    for pkg in "${autoremove_pkgs[@]}"; do
                        is_package_installed "$pkg" || actually_removed+=("$pkg")
                    done
                    if [[ ${#actually_removed[@]} -gt 0 ]]; then
                        append_removal_record "$record_file" "${actually_removed[@]}"
                    fi
                fi
                [[ -n "$log_file" ]] && log_event "$log_file" "autoremove removed: ${autoremove_pkgs[*]}"
            else
                log_warn "Autoremove failed. Please check the output above for errors."
                [[ -n "$log_file" ]] && log_event "$log_file" "autoremove FAILED"
            fi
        else
            log_info "Autoremove skipped by user."
            [[ -n "$log_file" ]] && log_event "$log_file" "autoremove skipped by user"
        fi
    fi

    log_info "Running 'sudo apt-get autoclean' to clear the local package cache..."
    if sudo apt-get autoclean; then
        log_info "Autoclean completed."
    else
        log_warn "Autoclean failed. Please check the output above for errors."
    fi
}
