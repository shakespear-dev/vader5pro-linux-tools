# vader5pro-linux-tools

A small collection of Linux-side helper scripts and tools for the Flydigi
Vader 5 Pro gamepad. Developed and tested against my own controller; other
Flydigi models *may* work but are not guaranteed.

These tools are intentionally standalone — pick the one you need and run it.
They do not install a daemon, patch your kernel, or modify firmware.

## Tools

| Tool | What it does |
|------|--------------|
| [`tools/fw-probe`](tools/fw-probe/) | Probe Flydigi controller firmware version via HID ident command. |
| [`tools/usb-resume-recovery`](tools/usb-resume-recovery/) | Diagnose and recover a Flydigi controller (or its USB hub) after a failed `s2idle` suspend/resume cycle. |
| [`tools/steam-extras`](tools/steam-extras/) | Expose the Vader 5 Pro M1–M4 paddles + C/Z/LM/RM/O macro buttons to Steam Input via an SDL game-controller mapping. |
| [`tools/rumble-replay`](tools/rumble-replay/) | Replay captured HID rumble frames to a hidraw node — useful for reproducing firmware-side rumble bugs. **Requires a log produced by [padctl](https://github.com/BANANASJIM/padctl)**; see the tool's README. |

Each tool has its own README with usage, flags, and caveats. Start there.

## Tested on

| Tool | OS | Kernel | Controller |
|------|----|--------|------------|
| all four | Bazzite (Fedora Atomic), stable | Linux 6.17.x | Flydigi Vader 5 Pro |

If you run any of these on another distro, kernel, or Flydigi model and they
work (or don't), please open an issue or PR to extend this table.

## Quick start

```bash
git clone https://github.com/shakespear-dev/vader5pro-linux-tools.git
cd vader5pro-linux-tools
ls tools/                                  # pick a tool, cd into it, read its README
```

No build step. The scripts are POSIX bash and stdlib Python 3.9+.

## ⚠️ Disclaimer

These tools touch raw USB / HID / PCI / sysfs interfaces. They can:

- Lock up or reset USB controllers, briefly dropping every USB device on the
  bus (`usb-resume-recovery` Plan C).
- Send arbitrary HID OUT reports to firmware (`rumble-replay`), which has
  been observed to wedge controller firmware in a stuck-rumble state on the
  Vader 5 Pro.
- Stop and restart user services if you opt into helper flags.
- Write system-wide files under `/etc/` (`steam-extras`).

**The author provides these tools AS IS, with no warranty of any kind. You
run them at your own risk. The author accepts no responsibility for bricked
controllers, lost data, wedged USB buses, broken Steam setups, or any other
damage — direct or indirect — arising from use of this software.**

See [LICENSE](LICENSE) for the legal version.

If you are not comfortable with that, do not run these tools.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). In short:

- **Bug fixes and doc improvements**: welcome.
- **"Works / doesn't work on my Flydigi `<model>`" reports**: welcome — open
  an issue and we'll add a row to the *Tested on* table.
- **Non-Flydigi device support**: out of scope. Please fork.
- **Large refactors**: open an issue first to discuss.

Questions and general discussion belong in
[Discussions](https://github.com/shakespear-dev/vader5pro-linux-tools/discussions),
not Issues. Issues are reserved for confirmed bugs with a reproduction.

By participating you agree to the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

MIT. See [LICENSE](LICENSE).
