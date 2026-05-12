# Changelog

All notable changes to this project are documented here. The format is
based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the
project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-05-12

Initial public release. Four standalone tools, extracted from internal
helpers and scrubbed for public use:

### Added

- `tools/fw-probe/` — Flydigi controller firmware version probe via HID
  ident command. Decodes device ID, connection type, battery, and the
  four firmware components (main, dongle, SI, RF). Flags units below SDL
  HIDAPI's minimum firmware threshold.
- `tools/usb-resume-recovery/` — diagnose and recover a Flydigi
  controller (or its parent USB hub) after a failed `s2idle` suspend/
  resume cycle. Three escalation tiers: hub unbind/rebind, root-hub
  re-authorization, xHCI controller PCI reset. Optional udev rule to
  pin `power/control=on` on the offending hub.
- `tools/steam-extras/` — install a system-wide SDL game-controller
  mapping that exposes the Vader 5 Pro M1–M4 paddles and the
  C/Z/LM/RM/O macro buttons to Steam Input. Idempotent install /
  uninstall / status.
- `tools/rumble-replay/` — replay captured HID rumble frames to a
  hidraw node. Requires a log produced by
  [padctl](https://github.com/BANANASJIM/padctl)'s `dump export`.
  Intended for reproducing the Vader 5 Pro stuck-rumble firmware bug.
- MIT license, Contributor Covenant 2.1 code of conduct, narrow
  contribution guidelines.
- GitHub Actions workflows for `shellcheck` + Python `py_compile` lint,
  and stale-issue auto-close (60d label, 90d close).

[Unreleased]: https://github.com/shakespear-dev/vader5pro-linux-tools/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/shakespear-dev/vader5pro-linux-tools/releases/tag/v0.1.0
