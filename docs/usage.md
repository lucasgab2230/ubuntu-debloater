# Usage Guide for Ubuntu Debloater

This document provides detailed instructions on how to use Ubuntu Debloater. Follow these steps carefully to clean up your Ubuntu or Ubuntu-derived system.

## 1. Prerequisites

Before you begin, ensure you have:

- **A working Ubuntu or Ubuntu-derived system:** This tool is designed for Ubuntu, Kubuntu, Xubuntu, Lubuntu, and Linux Mint.
- **`sudo` privileges:** The script requires root permissions to remove packages.
- **Internet connection:** To download and remove packages using `apt`.
- **Optional but highly recommended:** A recent system backup or a virtual machine snapshot. While the tool is designed to be safe, removing system packages always carries a small risk.

## 2. Getting the Debloater

1.  **Clone this repository:**
    ```bash
    git clone https://github.com/lucasgab2230/ubuntu-debloater.git
    ```
2.  **Navigate into the directory:**
    ```bash
    cd ubuntu-debloater
    ```

## 3. Making the Script Executable

The main script `debloat.sh` needs to be marked as executable.

```bash
chmod +x debloat.sh
```

## 4. Running the Debloater

Now you can run the debloater script. It will guide you through the process.

1.  **Execute the script with `sudo`:**
    ```bash
    sudo ./debloat.sh
    ```
2.  **Follow the prompts:**
    - The script will first detect your Linux distribution/flavor (e.g., Ubuntu, Kubuntu, Linux Mint). Ubuntu flavors are detected by their installed desktop meta-package, since they all report `ID=ubuntu`.
    - It will then read the appropriate package list from the `config/` directory, plus `config/common_bloat.list`, skipping protected essential packages and packages that are not installed.
    - It simulates the removal (`apt-get -s purge`) and displays **everything** that would be removed, including dependencies and any desktop meta-package (with a warning). **Carefully review this list!**
    - You will be asked for confirmation: `Do you want to proceed with removing these packages? (y/N):`
      - Type `y` (or `Y`) and press Enter to proceed with the removal.
      - Type `n` (or `N`) and press Enter, or just press Enter, to cancel the operation. Nothing is removed.
    - If you confirm, the script removes the packages using `apt-get purge` and records exactly what was removed in `/var/lib/ubuntu-debloater/last-removed.txt` (log: `debloat.log` in the same directory; if that directory is not writable, a fallback under `~/.local/state/ubuntu-debloater/` is used and printed).
    - Finally, cleanup: `autoremove` is simulated and its package list is shown for a **separate** confirmation before running, followed by `apt-get autoclean`.

### Command-line options

Running with no options is the interactive flow above. The main options
(`./debloat.sh --help` shows all of them, with examples):

- `--dry-run` — show the detected distro, candidates and the full `apt`
  simulation, then exit without removing anything or asking.
- `--list` — list categories and packages for the distro, marking
  `[installed]`, `[not installed]` and `[protected]`, then exit.
- `--distro <ubuntu|kubuntu|xubuntu|lubuntu|mint>` — force a flavor's list
  instead of detecting it (handy with `--list`/`--dry-run` for previews).
- `--category <list>` — only consider the given comma-separated categories
  (`games`, `office`, `media`, `communication`, `telemetry`, `system`).
- `--profile light` — only the safer categories (games, telemetry, media);
  `--profile full` (default) considers everything. Combined with
  `--category`, the intersection applies.
- `--yes` — skip confirmation prompts (the simulation is still shown).
  Review with `--dry-run` first; there is no last chance to cancel.
- `--snap` — **opt-in** Snap module: without it, Snap is never touched.
  With it, the script lists the relevant installed snaps (App Center/Snap
  Store, Firefox, Thunderbird, firmware updater, desktop integration),
  warns about the consequences, asks for its own confirmation and removes
  them in a safe order, recording them in the removal record (marked as
  snaps, so `revert_debloat.sh` can `snap install` them back while snapd
  exists). With `--dry-run`/`--list` it only previews.
- `--snap --remove-snapd` — additionally remove the base snaps and purge
  `snapd` itself (removing Snap support and Livepatch). Refuses to strand
  snaps it does not manage.
- `--include-telemetry-daemons` — also target `whoopsie`, `apport`,
  `apport-gtk` and `ubuntu-report`. They are protected by default; this
  explicit flag is the only way to include them, and it prints a strong
  warning. `popularity-contest` is in the regular `telemetry` category.

## 5. After Debloating

- **Restart your system:** For the changes to take full effect and to ensure everything is working as expected, it's a good idea to restart your computer after the debloating process is complete.
- **Test your applications:** Open and test the applications you use regularly to ensure no essential functionality was inadvertently removed.

## 6. Customizing Package Lists (Advanced)

The debloater uses `.list` files in the `config/` directory to determine which packages to remove for each distribution.

- **Location:**
  - `config/ubuntu_bloat.list`
  - `config/kubuntu_bloat.list`
  - `config/xubuntu_bloat.list`
  - `config/lubuntu_bloat.list`
  - `config/mint_bloat.list`
  - `config/common_bloat.list` (always merged with the distribution list, de-duplicated)
- **Editing:** You can open these files with any text editor (e.g., `nano`, `gedit`, `kate`, `mousepad`) and add or remove package names.
  - Each package name should be on a new line.
  - Lines starting with `#` are comments and will be ignored; inline comments after a package name (`package-name # why`) are also allowed. Invalid lines are reported and skipped.
  - `# category: <name>` marker lines group the packages below them into a category (`games`, `office`, `media`, `communication`, `telemetry`, `system`) for `--category`/`--profile`/`--list`.
- **Caution:** Only remove packages if you are absolutely certain you don't need them. Removing critical system packages can lead to instability or prevent your system from booting. Refer to `docs/package_lists_guide.md` for more details.

## 7. Reverting Changes

If you find that essential functionality has been lost after debloating, `revert_debloat.sh` reinstalls exactly the packages recorded in `/var/lib/ubuntu-debloater/last-removed.txt` when `debloat.sh` removed them. If there is no removal record, it explains that and installs nothing instead of guessing.

1.  **Navigate to the scripts directory:**
    ```bash
    cd ubuntu-debloater/scripts
    ```
2.  **Make the script executable:**
    ```bash
    chmod +x revert_debloat.sh
    ```
3.  **Run the script with `sudo`:**
    ```bash
    sudo ./revert_debloat.sh
    ```
    This script lists the recorded packages, asks for confirmation, runs `apt-get update` and reinstalls only those packages.

**Remember:** Reverting reinstalls the recorded packages but does not recover purged configuration files, so it is not a full restoration. A system backup is always the safest option.

For further details on package lists and troubleshooting, please check the other documents in the `docs/` directory.

## Optimize by usage profile

`--optimize` applies safe, reversible performance tweaks for how you use the
computer, without removing any packages:

```bash
sudo ./debloat.sh --optimize work     # continuous work (alias: trabalho)
sudo ./debloat.sh --optimize gaming   # games (alias: jogos)
sudo ./debloat.sh --optimize daily    # everyday use (alias: diario)
./debloat.sh --optimize gaming --dry-run   # preview the plan only
sudo ./debloat.sh --revert-optimize   # undo the last optimization
```

Every change is explained before it is applied, optional extras always ask
separately, and everything can be reverted. See
[docs/optimize.md](optimize.md) for what each profile does.
