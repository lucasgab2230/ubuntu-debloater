#!/bin/bash
# scripts/optimize.sh
# Performance optimization by usage profile (work / gaming / daily) for the
# Ubuntu Debloater. Sourced by debloat.sh; must not run anything on its own.
#
# Design rules:
#   - Only safe, well-documented, reversible tweaks. No "magic" settings and
#     nothing that weakens security (firewall, AppArmor and updates are
#     never touched).
#   - Every change is explained in plain language before it is applied.
#   - --dry-run shows the full plan and changes nothing.
#   - Config files are backed up before being changed, everything applied is
#     recorded in the state directory, and --revert-optimize undoes it.
#   - Optional extras (installing GameMode/MangoHud/earlyoom, disabling
#     Bluetooth/printing) always need their own interactive confirmation;
#     --yes does NOT approve them.
#   - The environment is detected (VM, battery, SSD/HDD, RAM, CPU governors)
#     and unsuitable optimizations are skipped with a clear warning.
#
# Environment variables (mainly for tests):
#   UBUNTU_DEBLOATER_ROOT        Prefix for system paths (default: "")
#   UBUNTU_DEBLOATER_RAM_MB      Override detected RAM in MiB
#   UBUNTU_DEBLOATER_IS_VM       1 = virtual machine, 0 = bare metal
#   UBUNTU_DEBLOATER_HAS_BATTERY 1 = laptop battery present, 0 = none
#   UBUNTU_DEBLOATER_HAS_SSD     1 = SSD present, 0 = HDD only

OPT_ROOT="${UBUNTU_DEBLOATER_ROOT:-}"
OPT_SYSCTL_FILE="${OPT_ROOT}/etc/sysctl.d/99-ubuntu-debloater.conf"
OPT_JOURNAL_FILE="${OPT_ROOT}/etc/systemd/journald.conf.d/99-ubuntu-debloater.conf"
OPT_RECORD_NAME="optimize-record.txt"

# Plan being built: parallel arrays of id / kind / plain-language description.
# kind: auto (applied after the main confirmation), optional (own interactive
# confirmation), suggestion (only printed, never applied automatically).
OPT_IDS=()
OPT_KINDS=()
OPT_DESCS=()
OPT_SKIPPED=()

opt_plan_add() {  # id kind description
    OPT_IDS+=("$1")
    OPT_KINDS+=("$2")
    OPT_DESCS+=("$3")
}

opt_plan_skip() {  # description of a skipped optimization and why
    OPT_SKIPPED+=("$1")
}

# --- Environment detection ---------------------------------------------------

opt_ram_mb() {
    if [[ -n "${UBUNTU_DEBLOATER_RAM_MB:-}" ]]; then
        printf '%s' "$UBUNTU_DEBLOATER_RAM_MB"
        return 0
    fi
    local kb
    kb="$(awk '/^MemTotal:/ { print $2 }' "${OPT_ROOT}/proc/meminfo" 2>/dev/null)"
    if [[ "$kb" =~ ^[0-9]+$ ]]; then
        printf '%s' $((kb / 1024))
    else
        printf '0'
    fi
}

opt_is_vm() {
    if [[ -n "${UBUNTU_DEBLOATER_IS_VM:-}" ]]; then
        [[ "$UBUNTU_DEBLOATER_IS_VM" == "1" ]]
        return
    fi
    if command_exists systemd-detect-virt; then
        systemd-detect-virt --quiet 2>/dev/null
        return
    fi
    return 1
}

opt_has_battery() {
    if [[ -n "${UBUNTU_DEBLOATER_HAS_BATTERY:-}" ]]; then
        [[ "$UBUNTU_DEBLOATER_HAS_BATTERY" == "1" ]]
        return
    fi
    local supply
    for supply in "${OPT_ROOT}"/sys/class/power_supply/BAT*; do
        [[ -e "$supply" ]] && return 0
    done
    return 1
}

opt_has_ssd() {
    if [[ -n "${UBUNTU_DEBLOATER_HAS_SSD:-}" ]]; then
        [[ "$UBUNTU_DEBLOATER_HAS_SSD" == "1" ]]
        return
    fi
    local rota
    for rota in "${OPT_ROOT}"/sys/block/*/queue/rotational; do
        [[ -r "$rota" ]] || continue
        if [[ "$(cat "$rota" 2>/dev/null)" == "0" ]]; then
            return 0
        fi
    done
    return 1
}

opt_governor_files() {
    local f
    for f in "${OPT_ROOT}"/sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
        [[ -e "$f" ]] && printf '%s\n' "$f"
    done
}

opt_available_governors() {
    local f="${OPT_ROOT}/sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors"
    [[ -r "$f" ]] && cat "$f"
}

opt_current_governor() {
    local f="${OPT_ROOT}/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
    [[ -r "$f" ]] && cat "$f"
}

opt_current_swappiness() {
    local f="${OPT_ROOT}/proc/sys/vm/swappiness"
    if [[ -r "$f" ]]; then
        cat "$f"
    elif command_exists sysctl; then
        sysctl -n vm.swappiness 2>/dev/null || echo ""
    fi
}

opt_unit_exists() {  # systemd unit name, e.g. bluetooth.service
    command_exists systemctl || return 1
    systemctl list-unit-files --no-legend "$1" 2>/dev/null | grep -q "^$1"
}

opt_unit_enabled() {
    command_exists systemctl || return 1
    [[ "$(systemctl is-enabled "$1" 2>/dev/null)" == "enabled" ]]
}

opt_unit_active() {
    command_exists systemctl || return 1
    [[ "$(systemctl is-active "$1" 2>/dev/null)" == "active" ]]
}

# Pick the best available governor from a preference list; empty if none.
opt_pick_governor() {
    local available wanted
    available=" $(opt_available_governors) "
    for wanted in "$@"; do
        if [[ "$available" == *" ${wanted} "* ]]; then
            printf '%s' "$wanted"
            return 0
        fi
    done
    return 1
}

# --- Profile definitions -----------------------------------------------------

opt_profile_swappiness() {
    case "$1" in
        work)   echo 10 ;;
        gaming) echo 10 ;;
        daily)  echo 30 ;;
    esac
}

opt_profile_label() {
    case "$1" in
        work)   echo "work (continuous work / trabalho contínuo)" ;;
        gaming) echo "gaming (games / jogos)" ;;
        daily)  echo "daily (everyday use / uso do dia a dia)" ;;
    esac
}

# Build the plan for a profile into OPT_IDS/OPT_KINDS/OPT_DESCS/OPT_SKIPPED.
opt_build_plan() {
    local profile="$1"
    OPT_IDS=(); OPT_KINDS=(); OPT_DESCS=(); OPT_SKIPPED=()

    local ram_mb is_vm=0 has_battery=0 has_ssd=0
    ram_mb="$(opt_ram_mb)"
    opt_is_vm && is_vm=1
    opt_has_battery && has_battery=1
    opt_has_ssd && has_ssd=1

    log_info "Detected: RAM ${ram_mb} MiB, VM: $([[ $is_vm -eq 1 ]] && echo yes || echo no), battery: $([[ $has_battery -eq 1 ]] && echo yes || echo no), SSD: $([[ $has_ssd -eq 1 ]] && echo yes || echo no)."

    # -- Common to every profile -------------------------------------------
    if [[ $has_ssd -eq 1 ]]; then
        if opt_unit_exists fstrim.timer; then
            opt_plan_add fstrim auto \
                "Enable the weekly SSD TRIM timer (fstrim.timer): tells the SSD which blocks are free, keeping write speed consistent over time."
        else
            opt_plan_skip "SSD TRIM timer: fstrim.timer not found on this system."
        fi
    else
        opt_plan_skip "SSD TRIM timer: no SSD detected (TRIM only helps SSDs)."
    fi

    opt_plan_add journal auto \
        "Limit the systemd journal to 200 MiB: logs stay useful for diagnostics but stop growing without bound and eating disk space."

    local swappiness
    swappiness="$(opt_profile_swappiness "$profile")"
    opt_plan_add swappiness auto \
        "Set vm.swappiness to ${swappiness}: the kernel will prefer keeping apps in RAM instead of moving them to (much slower) swap, which keeps the desktop responsive."

    if [[ "$ram_mb" -gt 0 && "$ram_mb" -lt 8192 ]]; then
        opt_plan_add zram suggestion \
            "Low RAM detected (${ram_mb} MiB): consider installing zram-tools (compressed swap in RAM). It usually makes low-memory machines feel much faster. Suggestion only; nothing is installed automatically. Install with: sudo apt install zram-tools"
    fi

    # -- CPU governor --------------------------------------------------------
    local governor=""
    if [[ $is_vm -eq 1 ]]; then
        opt_plan_skip "CPU governor: skipped inside a virtual machine (the host controls the CPU)."
    else
        case "$profile" in
            gaming)
                governor="$(opt_pick_governor performance schedutil)" || governor=""
                ;;
            work)
                if [[ $has_battery -eq 1 ]]; then
                    governor="$(opt_pick_governor schedutil performance powersave)" || governor=""
                else
                    governor="$(opt_pick_governor performance schedutil)" || governor=""
                fi
                ;;
            daily)
                governor="$(opt_pick_governor schedutil powersave)" || governor=""
                ;;
        esac
        if [[ -n "$governor" ]]; then
            local why=""
            case "$governor" in
                performance) why="keeps the CPU at high frequency for maximum responsiveness (uses more power/heat)" ;;
                schedutil)   why="balances performance and power, reacting quickly when the system is busy" ;;
                powersave)   why="favours battery life and lower temperatures for everyday tasks" ;;
            esac
            opt_plan_add "governor:${governor}" auto \
                "Set the CPU governor to '${governor}': ${why}."
            if [[ "$profile" == "gaming" && $has_battery -eq 1 ]]; then
                log_warn "Gaming profile on a laptop: 'performance' drains the battery faster; plug in the charger for long sessions."
            fi
        else
            opt_plan_skip "CPU governor: no cpufreq governors available on this machine."
        fi
    fi

    # -- Profile-specific ----------------------------------------------------
    case "$profile" in
        work)
            opt_plan_add dirty auto \
                "Tune dirty-page ratios for sustained work (vm.dirty_background_ratio=5, vm.dirty_ratio=10): large file writes are flushed to disk more gradually, avoiding sudden I/O stalls while you work."
            if ! is_package_installed earlyoom; then
                opt_plan_add install:earlyoom optional \
                    "Install earlyoom: if RAM runs out, it closes the heaviest app early instead of letting the whole system freeze for minutes. Optional; you will be asked separately."
            fi
            opt_add_service_optionals "work"
            ;;
        gaming)
            opt_plan_add network auto \
                "Use the BBR TCP congestion control with the fq queue discipline: usually lower and more stable latency for online games. Fully reversible; if the kernel lacks BBR, the setting is simply ignored."
            local pkg
            for pkg in gamemode mangohud; do
                if ! is_package_installed "$pkg"; then
                    local desc=""
                    if [[ "$pkg" == "gamemode" ]]; then
                        desc="Install GameMode: games that support it (most Steam titles) automatically get CPU/GPU performance tweaks while playing."
                    else
                        desc="Install MangoHud: an in-game overlay showing FPS, CPU/GPU usage and temperatures, so you can see what limits performance."
                    fi
                    opt_plan_add "install:${pkg}" optional "${desc} Optional; you will be asked separately."
                fi
            done
            opt_add_service_optionals "gaming"
            ;;
        daily)
            log_info "Daily profile keeps convenience services (Bluetooth, printing) untouched."
            ;;
    esac
}

# Optional service disables for work/gaming: only services that exist and are
# currently enabled are offered, each with its own confirmation later.
opt_add_service_optionals() {
    local profile="$1" unit label
    for unit in bluetooth.service cups.service; do
        case "$unit" in
            bluetooth.service) label="Bluetooth" ;;
            cups.service)      label="printing (CUPS)" ;;
        esac
        if opt_unit_exists "$unit" && opt_unit_enabled "$unit"; then
            opt_plan_add "disable:${unit}" optional \
                "Disable ${label} (${unit}): frees a little RAM/CPU in the background for the ${profile} profile. Only do this if you do not use ${label}; it can be re-enabled by --revert-optimize. Optional; you will be asked separately."
        fi
    done
}

opt_print_plan() {
    local profile="$1" i
    display_message "Optimization plan for profile: $(opt_profile_label "$profile")"
    for i in "${!OPT_IDS[@]}"; do
        case "${OPT_KINDS[$i]}" in
            auto)       echo "  [apply]    ${OPT_DESCS[$i]}" ;;
            optional)   echo "  [optional] ${OPT_DESCS[$i]}" ;;
            suggestion) echo "  [tip]      ${OPT_DESCS[$i]}" ;;
        esac
    done
    local skipped
    for skipped in "${OPT_SKIPPED[@]}"; do
        echo "  [skipped]  ${skipped}"
    done
    echo ""
    log_info "Security features (firewall, AppArmor, updates) are never touched."
    log_info "Everything applied is recorded and can be undone with --revert-optimize."
}

# --- Applying ----------------------------------------------------------------

OPT_STATE_DIR=""
OPT_RECORD_FILE=""
OPT_LOG_FILE=""

opt_ensure_state() {
    if [[ -z "$OPT_STATE_DIR" ]]; then
        OPT_STATE_DIR="$(resolve_state_dir)"
        OPT_RECORD_FILE="${OPT_STATE_DIR}/${OPT_RECORD_NAME}"
        OPT_LOG_FILE="${OPT_STATE_DIR}/debloat.log"
    fi
}

opt_record() {  # append one "key value..." line to the optimize record
    printf '%s\n' "$*" >> "$OPT_RECORD_FILE"
}

# Back up a config file (or record that we created it) before writing it.
opt_backup_file() {
    local file="$1"
    if [[ -f "$file" ]]; then
        local backup_dir="${OPT_STATE_DIR}/optimize-backups"
        mkdir -p "$backup_dir"
        local backup
        backup="${backup_dir}/$(basename "$file").$(date '+%Y%m%d%H%M%S').bak"
        if sudo cp -a "$file" "$backup" 2>/dev/null || cp -a "$file" "$backup"; then
            opt_record "file_backup ${file} ${backup}"
            log_info "Backed up ${file} to ${backup}"
        else
            log_warn "Could not back up ${file}; continuing anyway."
            opt_record "file_backup_failed ${file}"
        fi
    else
        opt_record "file_created ${file}"
    fi
}

opt_write_file() {  # path content
    local file="$1" content="$2"
    sudo mkdir -p "$(dirname "$file")"
    printf '%s\n' "$content" | sudo tee "$file" >/dev/null
}

# Merge KEY=value lines into our sysctl drop-in, preserving lines written by
# earlier optimizations (e.g. swappiness + dirty ratios + network).
opt_sysctl_set() {  # key value
    local key="$1" value="$2" existing=""
    if [[ -f "$OPT_SYSCTL_FILE" ]]; then
        existing="$(grep -v "^${key}=" "$OPT_SYSCTL_FILE" 2>/dev/null || true)"
    fi
    local content="# Managed by ubuntu-debloater --optimize. Revert with --revert-optimize."
    if [[ -n "$existing" ]]; then
        # Drop our own header if present; it is re-added above.
        existing="$(printf '%s\n' "$existing" | grep -v '^# Managed by ubuntu-debloater' || true)"
        [[ -n "$existing" ]] && content="${content}"$'\n'"${existing}"
    fi
    content="${content}"$'\n'"${key}=${value}"
    opt_write_file "$OPT_SYSCTL_FILE" "$content"
}

opt_apply_sysctl() {
    if command_exists sysctl; then
        sudo sysctl -p "$OPT_SYSCTL_FILE" >/dev/null 2>&1 \
            || log_warn "sysctl could not apply every value now (some may need a reboot or a kernel module); the config file is in place."
    fi
}

opt_apply_one() {  # id profile
    local id="$1" profile="$2"
    case "$id" in
        fstrim)
            local prev="disabled"
            opt_unit_enabled fstrim.timer && prev="enabled"
            opt_record "timer fstrim.timer ${prev}"
            if sudo systemctl enable --now fstrim.timer; then
                log_info "Enabled fstrim.timer (weekly SSD TRIM)."
            else
                log_warn "Could not enable fstrim.timer."
            fi
            ;;
        journal)
            opt_backup_file "$OPT_JOURNAL_FILE"
            opt_write_file "$OPT_JOURNAL_FILE" \
                "# Managed by ubuntu-debloater --optimize. Revert with --revert-optimize.
[Journal]
SystemMaxUse=200M"
            if command_exists systemctl; then
                sudo systemctl restart systemd-journald 2>/dev/null \
                    || log_warn "Journal limit written; it takes full effect after a reboot."
            fi
            log_info "Limited the systemd journal to 200 MiB."
            ;;
        swappiness)
            local value prev
            value="$(opt_profile_swappiness "$profile")"
            prev="$(opt_current_swappiness)"
            opt_record "swappiness ${prev:-unknown}"
            opt_backup_file "$OPT_SYSCTL_FILE"
            opt_sysctl_set "vm.swappiness" "$value"
            opt_apply_sysctl
            log_info "Set vm.swappiness=${value} (was ${prev:-unknown})."
            ;;
        dirty)
            opt_sysctl_set "vm.dirty_background_ratio" "5"
            opt_sysctl_set "vm.dirty_ratio" "10"
            opt_apply_sysctl
            log_info "Tuned dirty-page ratios for sustained work."
            ;;
        network)
            opt_sysctl_set "net.core.default_qdisc" "fq"
            opt_sysctl_set "net.ipv4.tcp_congestion_control" "bbr"
            opt_apply_sysctl
            log_info "Set BBR congestion control with fq (ignored if unsupported)."
            ;;
        governor:*)
            local governor="${id#governor:}" prev file applied=0
            prev="$(opt_current_governor)"
            opt_record "governor ${prev:-unknown}"
            while IFS= read -r file; do
                [[ -n "$file" ]] || continue
                if printf '%s\n' "$governor" | sudo tee "$file" >/dev/null 2>&1; then
                    applied=1
                fi
            done < <(opt_governor_files)
            if [[ $applied -eq 1 ]]; then
                log_info "Set CPU governor to '${governor}' (was ${prev:-unknown}). Note: governor resets on reboot unless a tool like cpupower/TLP persists it."
            else
                log_warn "Could not change the CPU governor (permission or driver limitation)."
            fi
            ;;
        install:*)
            local pkg="${id#install:}"
            log_info "Installing ${pkg}..."
            if sudo apt-get install --assume-yes "$pkg"; then
                opt_record "package_installed ${pkg}"
                log_info "Installed ${pkg}."
            else
                log_warn "Could not install ${pkg}; check the output above."
            fi
            ;;
        disable:*)
            local unit="${id#disable:}" prev_enabled="disabled" prev_active="inactive"
            opt_unit_enabled "$unit" && prev_enabled="enabled"
            opt_unit_active "$unit" && prev_active="active"
            opt_record "service ${unit} ${prev_enabled} ${prev_active}"
            if sudo systemctl disable --now "$unit"; then
                log_info "Disabled ${unit} (re-enable any time with: sudo systemctl enable --now ${unit})."
            else
                log_warn "Could not disable ${unit}."
            fi
            ;;
        *)
            log_warn "Unknown optimization id '${id}'; skipping."
            ;;
    esac
}

# Interactive profile picker for a bare --optimize. Prints the profile name.
opt_ask_profile() {
    local choice=""
    echo "How do you mainly use this computer?" >&2
    echo "  1) Work continuously (trabalho contínuo) - responsiveness for long sessions" >&2
    echo "  2) Gaming (jogos) - maximum performance and low latency" >&2
    echo "  3) Everyday use (dia a dia) - balance of performance and battery" >&2
    read -rp "Choose 1, 2 or 3: " choice || choice=""
    case "$choice" in
        1) echo "work" ;;
        2) echo "gaming" ;;
        3) echo "daily" ;;
        *) return 1 ;;
    esac
}

# Main entry: run_optimize <profile-or-empty> <dry-run 0|1> <assume-yes 0|1>
run_optimize() {
    local profile="$1" dry_run="$2" assume_yes="$3"

    if [[ -z "$profile" ]]; then
        if [[ "$dry_run" -eq 1 ]]; then
            log_error "--optimize needs a profile with --dry-run (work, gaming or daily)."
        fi
        profile="$(opt_ask_profile)" \
            || log_error "No valid profile chosen. Use --optimize work, --optimize gaming or --optimize daily."
    fi

    display_message "Optimize for profile: $(opt_profile_label "$profile")"
    opt_build_plan "$profile"
    opt_print_plan "$profile"

    if [[ "$dry_run" -eq 1 ]]; then
        log_info "Dry run: nothing was changed. Re-run without --dry-run to apply this plan."
        return 0
    fi

    if ! confirm_or_yes "$assume_yes" "Apply the [apply] optimizations above?"; then
        log_info "Optimization cancelled by user. Nothing was changed."
        return 0
    fi

    opt_ensure_state
    {
        echo "# ubuntu-debloater optimize record"
        echo "# date: $(date '+%Y-%m-%dT%H:%M:%S%z')"
        echo "# profile: ${profile}"
    } >> "$OPT_RECORD_FILE"
    log_event "$OPT_LOG_FILE" "optimize started: profile=${profile}"

    local i
    for i in "${!OPT_IDS[@]}"; do
        case "${OPT_KINDS[$i]}" in
            auto)
                opt_apply_one "${OPT_IDS[$i]}" "$profile"
                ;;
            optional)
                if [[ "$assume_yes" -eq 1 ]]; then
                    log_info "Skipping optional step (--yes never approves optional extras): ${OPT_DESCS[$i]}"
                elif confirm_action "Optional: ${OPT_DESCS[$i]} Do it?"; then
                    opt_apply_one "${OPT_IDS[$i]}" "$profile"
                else
                    log_info "Skipped optional step: ${OPT_IDS[$i]}"
                fi
                ;;
            suggestion)
                log_info "Tip: ${OPT_DESCS[$i]}"
                ;;
        esac
    done

    log_event "$OPT_LOG_FILE" "optimize finished: profile=${profile}"
    display_message "Optimization complete for profile: $(opt_profile_label "$profile")"
    log_info "Recorded in ${OPT_RECORD_FILE}"
    log_info "To undo everything, run: sudo ./debloat.sh --revert-optimize"
}

# --- Revert ------------------------------------------------------------------

# Undo a previous --optimize using its record: restore/remove config files,
# restore governor and swappiness, re-enable services/timers. Packages that
# were installed (gamemode, mangohud, earlyoom) are reported, not removed.
# Usage: run_revert_optimize <dry-run 0|1> <assume-yes 0|1>
run_revert_optimize() {
    local dry_run="$1" assume_yes="$2"
    opt_ensure_state

    if [[ ! -f "$OPT_RECORD_FILE" ]]; then
        log_warn "No optimize record found at ${OPT_RECORD_FILE}."
        log_warn "Run --optimize first; without the record there is nothing safe to revert."
        return 1
    fi

    display_message "Revert optimizations recorded in ${OPT_RECORD_FILE}"
    local -a actions=()
    local kind a b c
    while read -r kind a b c; do
        case "$kind" in
            file_created)       actions+=("Remove created config file ${a}") ;;
            file_backup)        actions+=("Restore ${a} from backup ${b}") ;;
            governor)           actions+=("Restore CPU governor to '${a}'") ;;
            swappiness)         actions+=("Restore vm.swappiness to ${a}") ;;
            service)            actions+=("Restore service ${a} (was ${b}/${c})") ;;
            timer)              actions+=("Restore timer ${a} (was ${b})") ;;
            package_installed)  actions+=("Package ${a} was installed; it will be kept (remove manually if wanted)") ;;
        esac
    done < "$OPT_RECORD_FILE"

    if [[ ${#actions[@]} -eq 0 ]]; then
        log_info "The optimize record contains no actions. Nothing to revert."
        return 0
    fi
    local action
    for action in "${actions[@]}"; do
        echo "  - ${action}"
    done

    if [[ "$dry_run" -eq 1 ]]; then
        log_info "Dry run: nothing was reverted."
        return 0
    fi
    if ! confirm_or_yes "$assume_yes" "Revert these optimizations?"; then
        log_info "Revert cancelled by user. Nothing was changed."
        return 0
    fi

    # Apply in reverse order so later changes are undone first.
    local -a lines=()
    mapfile -t lines < "$OPT_RECORD_FILE"
    local idx
    for ((idx = ${#lines[@]} - 1; idx >= 0; idx--)); do
        read -r kind a b c <<< "${lines[$idx]}"
        case "$kind" in
            file_created)
                sudo rm -f "$a" && log_info "Removed ${a}"
                ;;
            file_backup)
                if [[ -f "$b" ]]; then
                    sudo mkdir -p "$(dirname "$a")"
                    sudo cp -a "$b" "$a" && log_info "Restored ${a} from ${b}"
                else
                    log_warn "Backup ${b} not found; ${a} left as is."
                fi
                ;;
            governor)
                if [[ "$a" != "unknown" ]]; then
                    local file
                    while IFS= read -r file; do
                        [[ -n "$file" ]] || continue
                        printf '%s\n' "$a" | sudo tee "$file" >/dev/null 2>&1 || true
                    done < <(opt_governor_files)
                    log_info "Restored CPU governor to '${a}'."
                fi
                ;;
            swappiness)
                if [[ "$a" != "unknown" && -e "${OPT_ROOT}/proc/sys/vm/swappiness" ]]; then
                    printf '%s\n' "$a" | sudo tee "${OPT_ROOT}/proc/sys/vm/swappiness" >/dev/null 2>&1 || true
                    log_info "Restored vm.swappiness to ${a} (config file handling above covers reboots)."
                fi
                ;;
            service)
                if [[ "$b" == "enabled" ]]; then
                    sudo systemctl enable "$a" >/dev/null 2>&1 || true
                fi
                if [[ "$c" == "active" ]]; then
                    sudo systemctl start "$a" >/dev/null 2>&1 || true
                fi
                log_info "Restored service ${a} (enabled=${b}, active=${c})."
                ;;
            timer)
                if [[ "$b" == "disabled" ]]; then
                    sudo systemctl disable --now "$a" >/dev/null 2>&1 || true
                    log_info "Disabled timer ${a} again (it was disabled before)."
                fi
                ;;
            package_installed)
                log_info "Package ${a} kept; remove it manually with: sudo apt remove ${a}"
                ;;
        esac
    done

    if command_exists sysctl && [[ -f "$OPT_SYSCTL_FILE" ]]; then
        sudo sysctl -p "$OPT_SYSCTL_FILE" >/dev/null 2>&1 || true
    fi
    if command_exists systemctl; then
        sudo systemctl restart systemd-journald 2>/dev/null || true
    fi

    local archived="${OPT_RECORD_FILE%.txt}.reverted.txt"
    mv "$OPT_RECORD_FILE" "$archived" 2>/dev/null || true
    log_event "$OPT_LOG_FILE" "optimize reverted"
    display_message "Optimizations reverted."
    log_info "Record archived as ${archived}"
}
