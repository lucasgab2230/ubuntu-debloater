# Ubuntu Debloater

**Remove bloatware from Ubuntu and its flavors — safely, with a full simulation shown before anything is removed.**

[🇧🇷 Leia em português](README.pt-BR.md)

[![License: MIT](https://img.shields.io/github/license/lucasgab2230/ubuntu-debloater)](LICENSE)
[![Stars](https://img.shields.io/github/stars/lucasgab2230/ubuntu-debloater)](https://github.com/lucasgab2230/ubuntu-debloater/stargazers)
[![Forks](https://img.shields.io/github/forks/lucasgab2230/ubuntu-debloater)](https://github.com/lucasgab2230/ubuntu-debloater/network/members)
[![Last commit](https://img.shields.io/github/last-commit/lucasgab2230/ubuntu-debloater)](https://github.com/lucasgab2230/ubuntu-debloater/commits/main)
[![Top language](https://img.shields.io/github/languages/top/lucasgab2230/ubuntu-debloater)](https://github.com/lucasgab2230/ubuntu-debloater)

Ubuntu, Kubuntu, Xubuntu, Lubuntu and Linux Mint ship with games, office
suites, media apps and telemetry packages that many people never open.
Ubuntu Debloater removes the ones you don't want — but unlike a copy-pasted
`apt purge` list from a blog post, it **simulates the removal first** and
shows you everything `apt` would take with it (dependencies and desktop
meta-packages included) before you confirm. It records exactly what was
removed, so you can put it back.

## Features

- **Flavor detection that actually works** — Kubuntu, Xubuntu and Lubuntu
  all report `ID=ubuntu` in `/etc/os-release`, so the script detects the
  flavor by its installed desktop meta-package and picks the right list.
- **Simulation before removal** — runs `apt-get -s purge` and displays the
  complete removal set, with a highlighted warning if a desktop
  meta-package (e.g. `ubuntu-desktop`) would be removed along the way.
- **Categories & profiles** — packages are grouped into `games`, `office`,
  `media`, `communication`, `telemetry` and `system`. Remove only what you
  want with `--category games,media`, or use `--profile light` for just the
  safer categories (games, telemetry, media).
- **`--dry-run` and `--list`** — preview everything, or list categories and
  packages with installed / not installed / protected marks, removing
  nothing.
- **Protected packages** — accessibility tools, `apt`/`dpkg`/`systemd`,
  desktop meta-packages and other essentials are never targeted, even if
  someone adds them to a list.
- **Removal record & revert** — exactly what was removed is written to
  `/var/lib/ubuntu-debloater/last-removed.txt`;
  `scripts/revert_debloat.sh` reinstalls precisely that, and refuses to
  guess when there is no record.
- **Safe cleanup** — `autoremove` is simulated, listed and confirmed
  separately. Never blind.
- **Optional Snap module** — Snap is never touched by default. Only with
  the explicit `--snap` flag does it offer to remove bloatware snaps
  (App Center/Snap Store, Firefox, Thunderbird, ...), with its own warning
  and confirmation; removing Snap support entirely needs a second flag,
  `--remove-snapd`.
- **Telemetry as its own category** — `popularity-contest` and friends are
  grouped separately; crash-reporting daemons (`whoopsie`, `apport`,
  `ubuntu-report`) stay protected unless you explicitly pass
  `--include-telemetry-daemons`.
- **Plain, editable lists** — one package per line in `config/*.list`, with
  inline comments explaining why each package is there.

## Supported distributions

| Distribution | Package list |
| --- | --- |
| Ubuntu (GNOME) | `config/ubuntu_bloat.list` |
| Kubuntu | `config/kubuntu_bloat.list` |
| Xubuntu | `config/xubuntu_bloat.list` |
| Lubuntu | `config/lubuntu_bloat.list` |
| Linux Mint | `config/mint_bloat.list` |

`config/common_bloat.list` is added on top of every flavor's list
(duplicates are removed automatically).

## Installation

### Option 1: install as a command

```bash
git clone https://github.com/lucasgab2230/ubuntu-debloater.git
cd ubuntu-debloater
sudo ./install.sh
```

This installs to `/opt/ubuntu-debloater` and creates the
`ubuntu-debloater` command:

```bash
ubuntu-debloater --dry-run   # preview, removes nothing
sudo ubuntu-debloater        # interactive run
```

To uninstall: `sudo /opt/ubuntu-debloater/uninstall.sh`.

### Option 2: run it directly from the clone

```bash
git clone https://github.com/lucasgab2230/ubuntu-debloater.git
cd ubuntu-debloater
chmod +x debloat.sh
./debloat.sh --dry-run   # preview first!
sudo ./debloat.sh
```

## Usage

With no options, the run is interactive: detect the distro, show a summary
by category, simulate the removal, ask for confirmation, remove, record
what was removed, then offer a separately confirmed `autoremove` cleanup.

```bash
sudo ./debloat.sh                          # interactive run
./debloat.sh --dry-run                     # preview only, remove nothing
./debloat.sh --list                        # categories/packages for your distro
./debloat.sh --list --distro kubuntu       # preview another flavor's list
sudo ./debloat.sh --category games         # only remove games
sudo ./debloat.sh --category games,media   # games and media
sudo ./debloat.sh --profile light          # only games, telemetry and media
sudo ./debloat.sh --snap                   # also offer to remove bloatware snaps
sudo ./debloat.sh --snap --remove-snapd    # ...and Snap support entirely
./debloat.sh --help                        # all options, documented
```

> **About `--snap`:** on Ubuntu 24.04+, Firefox and Thunderbird are Snap
> packages, and so is the App Center. Removing those snaps means losing
> those apps (and, with `--remove-snapd`, Snap support and Livepatch
> entirely). That's why Snap is opt-in only, with its own warning and
> confirmation. Read the warning before confirming.

### What it looks like

Real output of `--list --distro ubuntu` (excerpt):

```text
$ ./debloat.sh --list --distro ubuntu
[INFO] Starting Ubuntu Debloater 2.0.0...
[INFO] Using forced distribution list: Ubuntu (--distro ubuntu)

----------------------------------------------------
Packages by category for Ubuntu (profile: full):
----------------------------------------------------

[games]
  - gnome-mahjongg [not installed]
  - gnome-mines [not installed]
  - gnome-sudoku [not installed]
  - aisleriot [not installed]
  - quadrapassel [not installed]
  - hitori [not installed]
  - lightsoff [not installed]
  - swell-foop [not installed]
[office]
  - libreoffice-common [installed]
  - libreoffice-calc [not installed]
  - libreoffice-draw [not installed]
  - libreoffice-impress [not installed]
  - libreoffice-math [not installed]
  - libreoffice-writer [not installed]
[media]
  - rhythmbox [not installed]
  - cheese [not installed]
  ...
[telemetry]
  - popularity-contest [not installed]
  - whoopsie [protected]
  - apport [protected]
  - apport-gtk [protected]
  - ubuntu-report [protected]
```

## Safety

Removing system packages always carries some risk, so the tool is built
around showing you exactly what will happen first:

- **Always start with `--dry-run`.** It shows the candidates and the full
  `apt` simulation without removing anything.
- **Review the simulation.** If a desktop meta-package would be removed,
  the script highlights it. That is your cue to stop and think.
- **Back up first.** A system backup or VM snapshot before debloating is
  strongly recommended.
- **"Bloatware" is subjective.** The lists reflect common choices; if you
  use LibreOffice or Thunderbird daily, don't remove the `office` or
  `communication` categories. Edit the lists to match your system.
- **`--yes` skips every prompt.** The simulation is still shown, but there
  is no last chance to cancel. Review with `--dry-run` first, especially
  in scripts.

## Reverting

Everything removed is recorded in
`/var/lib/ubuntu-debloater/last-removed.txt` (snaps included, marked as
snaps). To reinstall exactly what was recorded:

```bash
sudo ./scripts/revert_debloat.sh
```

If there is no record, the revert script explains that and installs
nothing — it never guesses.

## Customizing the package lists

Each list in `config/` has one package per line, grouped by category
markers:

```text
# category: games
gnome-mahjongg
gnome-mines # inline comments are fine
# aisleriot   <- commented out = kept
```

Comment out (or delete) any package you want to keep, or add your own
under the right `# category:` marker (`games`, `office`, `media`,
`communication`, `telemetry`, `system`). See
[docs/package_lists_guide.md](docs/package_lists_guide.md) for details,
[docs/usage.md](docs/usage.md) for the full usage guide and
[docs/troubleshooting.md](docs/troubleshooting.md) if something goes
wrong.

## Tests

The test suite mocks `sudo`/`apt-get`/`dpkg-query`/`snap`, so it touches
nothing on your system:

```bash
bash tests/test_debloat.sh
shellcheck -x --source-path=SCRIPTDIR debloat.sh install.sh uninstall.sh scripts/*.sh tests/*.sh
```

## Contributing

Issues and pull requests are welcome in **this** repository:
<https://github.com/lucasgab2230/ubuntu-debloater>. Package suggestions,
new flavor lists and bug reports all help — see
[CONTRIBUTING.md](CONTRIBUTING.md) for how to get started.

If Ubuntu Debloater cleaned up your system, consider giving it a ⭐ — it
helps other people find it.

## License

[MIT](LICENSE) © Lucas Witchemichen
