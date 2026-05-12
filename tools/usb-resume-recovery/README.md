# usb-resume-recovery

Diagnose and recover a Flydigi controller (or, more often, its parent
USB hub) after a failed `s2idle` suspend/resume cycle.

The script reads from sysfs and the kernel journal only by default;
recovery and the persistent udev mitigation are explicit opt-ins.

## When you need this

After waking from suspend, your Flydigi dongle has vanished from
`lsusb` and nothing brings it back short of unplugging and replugging.
The kernel journal typically shows something like:

```
usb 5-3: PM: failed to resume async: error -110
```

If you see that line, this script is for you.

## Mechanism

The kernel sometimes fails to re-resume a USB hub after wake-from-idle.
The hub (and everything below it, including a Flydigi dongle) falls off
the bus. The fix is to force the kernel to re-enumerate the affected
subtree. The script tries three increasingly disruptive plans:

| Plan | What it does | What it touches |
|------|--------------|-----------------|
| **A** | Driver unbind/rebind on the failed hub; if that fails, toggle the hub's `authorized` bit. | Only the failed hub. |
| **B** | Toggle `authorized` on the **root** hub (`usbN`). Use when the external hub has fallen off the bus entirely and there's nothing to unbind. | Everything below that root hub. |
| **C** | Force-reset the xHCI controller at the PCI level. Tries Function-Level Reset first; if the controller comes back degenerate (e.g. zero ports), falls through to a full `echo 1 > .../remove` then `echo 1 > /sys/bus/pci/rescan`. | **Every USB device on that controller**, including USB 3 ports it owns. |

Plan C asks for confirmation once before proceeding, unless you pass
`--force`.

## Requirements

- Linux kernel 5.x or newer with sysfs USB and PCI bus rescan support
  (every mainstream distro qualifies).
- `journalctl` (systemd).
- `sudo` (the script needs root to write to sysfs).

Developed and tested on Bazzite (Fedora Atomic), but the mechanism uses
only standard kernel interfaces and should work on any modern Linux
distribution.

## Usage

```bash
bash recover-flydigi-after-suspend.sh                  # diagnose only (no sudo needed)
sudo bash recover-flydigi-after-suspend.sh --recover   # try soft recovery (Plan A → B → C, with prompt)
sudo bash recover-flydigi-after-suspend.sh --recover --force  # skip the Plan C confirmation
sudo bash recover-flydigi-after-suspend.sh --install-udev     # persist a udev rule
sudo bash recover-flydigi-after-suspend.sh --all               # diagnose + recover + persist
sudo bash recover-flydigi-after-suspend.sh --help             # show usage
```

### `--install-udev`

Writes `/etc/udev/rules.d/71-flydigi-hub-noautosuspend.rules` pinning
`power/control=on` for whichever hubs the kernel has been logging
failed resumes on. This prevents the kernel from autosuspending the
hub, which sidesteps the resume failure entirely on most affected
systems. The file is plain text and explicit — inspect it before
trusting it.

## Caveats

- **Plan C is disruptive.** Every USB device on the xHCI controller is
  briefly dropped. Save your work; do not run Plan C during a
  background `dd` to a USB SSD on the same controller.
- The script identifies "Flydigi devices" by USB VID `37d7` and walks
  up to the parent hub. If your dongle is on a USB-C dock or a chained
  hub, the script will correctly identify the closest hub in the
  chain, not the dock-to-host connection — usually what you want, but
  inspect the diagnosis output to be sure.
- If the dongle is plugged directly into a root-hub port (no external
  hub between dongle and host), Plan A and the udev mitigation have no
  hub to act on. Only Plan B / Plan C will help, and only a kernel
  patch will *prevent* the failure.

## Disclaimer

See the top-level [README](../../README.md#%EF%B8%8F-disclaimer). This
script can:

- Drop every USB device on a controller (Plan C). Save work first.
- Write a udev rule under `/etc/udev/rules.d/` (`--install-udev`).
  Inspect or remove the file with `sudo rm` to undo.
- Read kernel journal lines (no privacy impact beyond what `journalctl
  -k` already exposes to root).

Run at your own risk.
