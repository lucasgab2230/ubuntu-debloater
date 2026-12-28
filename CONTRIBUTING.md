# Contributing to Ubuntu Debloater

Thanks for helping make Ubuntu Debloater better! Issues and pull requests
are welcome in this repository.

> 🇧🇷 Prefere português? Você pode abrir issues e PRs em português também —
> sem problema.

## Ways to contribute

- **Report a bug** — use the bug report template and include your distro,
  the exact command you ran and the output (especially the simulation).
- **Suggest a package** — if something pre-installed should (or should
  not) be on a list, use the package suggestion template. Tell us which
  distro/flavor ships it and why it is safe to remove.
- **Improve a flavor list** — Kubuntu/Xubuntu/Lubuntu/Mint lists especially
  benefit from people who actually run those flavors.
- **Code** — bug fixes, CLI improvements and tests.

## Package lists

Lists live in `config/` — one package per line, grouped by category
markers:

```text
# category: games
gnome-mahjongg
gnome-mines # inline comments explain why a package is listed
```

Rules of thumb:

- Categories are `games`, `office`, `media`, `communication`,
  `telemetry` and `system`. Put each package under exactly one
  `# category:` marker.
- Only add packages that are **pre-installed by default** on that flavor
  and safe to remove without breaking the desktop.
- Never add accessibility tools, desktop meta-packages or core system
  packages — they are protected in code and will be ignored anyway.
- `config/common_bloat.list` is for packages common to every flavor; it
  is merged into each flavor's list automatically.

## Development

The test suite mocks `sudo`/`apt-get`/`dpkg-query`/`snap`, so it is safe
to run anywhere — it removes nothing:

```bash
bash tests/test_debloat.sh
shellcheck -x --source-path=SCRIPTDIR debloat.sh install.sh uninstall.sh scripts/*.sh tests/*.sh
```

Please make sure both pass before opening a PR, and add a test when you
change behavior. To try the script itself, start with `./debloat.sh
--dry-run` or `--list`, ideally in a VM.

## Pull requests

- Keep PRs focused: one change per PR is easier to review.
- Use simple, descriptive commit messages. Conventional-commit style is
  appreciated (`fix: ...`, `feat: ...`, `docs: ...`) but not required.
- Describe what changed, why, and how you tested it.
- Documentation is in English, with a Brazilian Portuguese README
  (`README.pt-BR.md`) — if you change one, updating the other is a plus,
  but not a blocker.
