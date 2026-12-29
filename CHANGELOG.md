# Changelog

All notable changes to Ubuntu Debloater are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `--optimize work|gaming|daily` (aliases `trabalho`, `jogos`, `diario`):
  safe, reversible performance tweaks by usage profile — SSD TRIM timer,
  journal size limit, per-profile swappiness and CPU governor, dirty-page
  tuning for work, BBR/fq latency tuning for gaming, and optional extras
  (GameMode, MangoHud, earlyoom, disabling Bluetooth/printing) that always
  ask separately. Environment detection (VM, battery, SSD/HDD, RAM) skips
  unsuitable tweaks; `--dry-run` shows the plan; `--revert-optimize` undoes
  everything from the recorded backups. See `docs/optimize.md`.

## [2.0.0] - 2026-12-28

The safety, CLI and showcase release: the debloater now shows exactly
what it will remove before removing anything, can be driven entirely
from the command line, and finally presents itself as the standalone
project it is.

### Added

- Full CLI: `--help`, `--version`, `--dry-run`, `--list`, `--yes`,
  `--distro`, `--category`, `--profile light|full`.
- Package categories (`games`, `office`, `media`, `communication`,
  `telemetry`, `system`) via `# category:` markers in the lists, with a
  per-category summary in interactive runs.
- Optional Snap module behind the explicit `--snap` flag (Snap is never
  touched by default), with `--remove-snapd` as a second explicit flag
  to purge Snap support entirely.
- Telemetry as its own category; crash-reporting daemons stay protected
  unless `--include-telemetry-daemons` is passed.
- Removal record (`/var/lib/ubuntu-debloater/last-removed.txt`) and a
  revert script that reinstalls exactly what was recorded.
- Protected packages (accessibility, core system, desktop meta-packages)
  that are never targeted, even if listed.
- New standalone README in English and Brazilian Portuguese
  (`README.pt-BR.md`), `CONTRIBUTING.md`, issue templates and this
  changelog.

### Fixed

- Inline comments in package lists (`package # why`) were treated as
  part of the package name, so 21 listed packages were silently never
  removed. The parser now strips them.
- Kubuntu/Xubuntu/Lubuntu were never detected (they report `ID=ubuntu`),
  so every flavor fell back to the Ubuntu list. Flavors are now detected
  by their installed desktop meta-package.
- `autoremove --purge` ran blindly after removal; it is now simulated,
  listed and confirmed separately.
- The revert script tried to reinstall ~90 packages from every distro at
  once; it now reinstalls only the recorded removals.
- Duplicated helper code: `scripts/functions.sh` is now the single
  shared library, and `config/common_bloat.list` is actually used.
- Test suite rewritten with real mocks (26 tests) and ShellCheck-clean
  scripts.

## [1.1.0] - 2026-12-28

- CLI, categories, profiles and the optional Snap module (later folded
  into the 2.0.0 release notes above).

## [1.0.0] - 2025

- Initial standalone releases: interactive debloating for Ubuntu,
  Kubuntu, Xubuntu, Lubuntu and Linux Mint from per-flavor package
  lists, with `install.sh`/`uninstall.sh` and basic documentation.
