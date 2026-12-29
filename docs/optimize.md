# Optimize by usage profile (`--optimize`)

Besides removing bloatware, ubuntu-debloater can apply safe, reversible
performance tweaks based on **how you use the computer**:

```bash
sudo ./debloat.sh --optimize work     # continuous work (alias: trabalho)
sudo ./debloat.sh --optimize gaming   # games (alias: jogos)
sudo ./debloat.sh --optimize daily    # everyday use (alias: diario)
sudo ./debloat.sh --optimize          # asks which profile you want
./debloat.sh --optimize gaming --dry-run   # show the plan, change nothing
sudo ./debloat.sh --revert-optimize   # undo the last optimization
```

`--optimize` is a standalone mode: it never removes packages. Run the normal
debloat separately if you want both. It is intentionally **not** called
`--profile`, because `--profile light|full` already controls how aggressive
the package removal is.

## How it works

1. The machine is detected first: RAM, virtual machine or not, laptop
   battery, SSD or HDD, available CPU governors.
2. A plan is printed in plain language, with each item marked:
   - `[apply]` — applied after you confirm the plan;
   - `[optional]` — extras that ask for their **own** confirmation, one by
     one (installing packages, disabling services). `--yes` never approves
     optional extras;
   - `[tip]` — suggestions only, never applied automatically;
   - `[skipped]` — optimizations that do not fit this machine, with the
     reason (for example, CPU governor inside a VM, TRIM on an HDD).
3. Config files are backed up before being changed, and everything applied
   is recorded in `/var/lib/ubuntu-debloater/optimize-record.txt`
   (backups in `optimize-backups/` next to it).
4. `--revert-optimize` undoes it: restores config backups (or removes files
   that were created), restores the CPU governor and swappiness, and
   re-enables services/timers to their previous state. Packages installed as
   optional extras (GameMode, MangoHud, earlyoom) are **kept** and reported,
   so you can remove them manually if you want.

Security features are never touched: firewall, AppArmor and system updates
stay exactly as they are in every profile.

## What each profile does

### Common to all profiles

| Tweak | Why |
|---|---|
| Enable `fstrim.timer` (SSD only) | Weekly TRIM keeps SSD write speed consistent over time |
| Limit systemd journal to 200 MiB | Logs stay useful but stop growing without bound |
| `vm.swappiness` per profile | Kernel prefers RAM over slow swap, keeping the desktop responsive |
| zram tip when RAM < 8 GiB | Suggests `zram-tools`; suggestion only, nothing installed |

### `work` — continuous work

- CPU governor: `performance` on desktops, `schedutil` on laptops
  (responsiveness without draining the battery).
- `vm.swappiness=10`.
- Dirty-page ratios (`vm.dirty_background_ratio=5`, `vm.dirty_ratio=10`) so
  large writes flush gradually instead of causing sudden I/O stalls.
- Optional: install **earlyoom** (avoids full-system freezes when RAM runs
  out), disable Bluetooth/printing if you do not use them.

### `gaming` — games

- CPU governor: `performance` (plug in the charger on laptops).
- `vm.swappiness=10`.
- BBR TCP congestion control + `fq` queue discipline for lower, more stable
  latency in online games (ignored automatically if the kernel lacks BBR).
- Optional: install **GameMode** (automatic CPU/GPU tweaks in supported
  games) and **MangoHud** (FPS/usage overlay), disable Bluetooth/printing
  to free background resources.

### `daily` — everyday use

- CPU governor: `schedutil` (or `powersave`), balancing performance and
  battery.
- `vm.swappiness=30`.
- Convenience services (Bluetooth, printing) are kept untouched.

## Notes and limits

- The CPU governor change applies immediately but resets on reboot unless a
  tool such as `cpupower`, TLP or GameMode persists it. The sysctl and
  journal settings persist across reboots.
- Inside a virtual machine, governor changes are skipped (the host controls
  the CPU); the other tweaks still apply.
- These are conservative, well-documented settings — no "magic" tweaks, no
  disabling security features, and everything is reversible with
  `--revert-optimize`.
