# rumble-replay

> ⚠️ **HAZARDOUS TOOL — READ THIS WHOLE SECTION FIRST.**
>
> This tool exists to **reproduce a firmware bug**. It writes arbitrary
> HID rumble OUT-reports to a controller as fast as it can. In testing
> on a Flydigi Vader 5 Pro, certain rumble cadences observed in the
> wild have caused the controller's firmware to enter a *stuck-rumble*
> state where the motors continue running after the write stream
> stops, recoverable only by power-cycling the controller.
>
> It is intended for firmware debugging — not for end users, not for
> casual play, not for "fun". You can damage your controller's
> firmware state or wear out the motors if you run this tool
> irresponsibly.
>
> The author accepts no responsibility for any damage. See the
> top-level [README disclaimer](../../README.md#%EF%B8%8F-disclaimer).

Replay captured HID rumble frames to a hidraw device, preserving the
captured inter-frame timing. Useful for narrowing down which exact
cadence of rumble frames provokes a firmware bug, by replaying the
recorded sequence in isolation, in a loop, or with modified magnitude.

## Required input: a padctl rumble dump

This tool **requires** a log file produced by
[padctl](https://github.com/BANANASJIM/padctl)'s `dump export` command.
The log format is padctl-specific. There is no way to produce a
compatible dump from other userspace drivers today.

### Log line format

The script reads one rumble frame per matching log line. The expected
line format is:

```
[<wallclock>] [MONO:<nanos>] debug(rumble): ... HID_WRITE: ... strong=<u16> weak=<u16> ... frame=[<32 hex bytes>]
```

Where:

- `<wallclock>` — ISO-ish wall-clock timestamp, e.g.
  `2026-04-21T21:47:00.123456`. Used for the `--from` / `--to`
  filters.
- `<nanos>` — `CLOCK_MONOTONIC` nanosecond value when the write was
  issued. Used to compute inter-frame pacing during replay.
- `<u16>` — strong / weak motor magnitudes (0–65535).
- `<32 hex bytes>` — the full 32-byte HID OUT-report payload, space-
  separated.

If your log doesn't match this exact shape, `parse_dump` will return
zero frames and the script will exit with `no HID_WRITE rumble frames
parsed; wrong dump format?`.

### Vader 5 Pro rumble frame layout

The 32-byte HID OUT-report is:

| Offset | Bytes | Meaning |
|--------|-------|---------|
| 0 | 4     | header: `5a a5 12 06` |
| 4 | 1     | strong motor magnitude, high byte (u16 >> 8) |
| 5 | 1     | weak motor magnitude, high byte (u16 >> 8) |
| 6–7 | 2   | zero |
| 8 | 1     | checksum: `(sum(header) + strong_byte + weak_byte + 1) & 0xff` |
| 9–31 | 23 | zero |

`build_frame(strong_u16, weak_u16)` reproduces this layout if you
want to synthesise frames programmatically — used by the `--magnitude
fixed=` / `--magnitude scale=` flags.

## Requirements

- Linux with `/dev/hidrawN` exposed for the target controller.
- Python 3.9+ (stdlib only).
- Root, or RW access to the hidraw node.

## Usage

```bash
# Inspect what's in a dump (no writes)
./replay.py --dump rumble.log --stats

# Faithful one-shot replay of the entire dump
./replay.py --dump rumble.log --device /dev/hidraw2 --stop-padctl

# Hammer a window of the dump 50 times
./replay.py --dump rumble.log --device /dev/hidraw2 \
            --from 21:46:50 --to 21:47:21.5 --loop 50 --stop-padctl

# Loop for 10 minutes, collapse any quiet gap > 1 s
./replay.py --dump rumble.log --device /dev/hidraw2 \
            --duration 600 --max-gap-ms 1000 --stop-padctl

# Override magnitude (e.g. constant max amplitude)
./replay.py --dump rumble.log --device /dev/hidraw2 \
            --magnitude fixed=65535
```

### Key flags

| Flag | Effect |
|------|--------|
| `--dump <path>` | Required. The padctl `dump export` log file. |
| `--device /dev/hidrawN` | Required for any write (omit for `--stats` or `--dry-run`). |
| `--from / --to HH:MM:SS[.mmm]` | Wall-clock window to filter frames. |
| `--loop N` / `--duration S` | Repeat the (filtered) sequence N times or for S seconds. Mutually exclusive. |
| `--inter-loop-gap-ms N` | Gap inserted between loop iterations. |
| `--max-gap-ms N` | Clamp inter-frame gaps. Use to skip long quiet periods in the dump. |
| `--magnitude orig\|fixed=N\|scale=X` | Pass-through, or rebuild every frame with constant / scaled magnitude. |
| `--stop-padctl` | `systemctl --user stop padctl` before replay, `start` after. |
| `--force` | Run even if another process holds the hidraw. **Dangerous.** |
| `--stats` | Print a summary of the dump and exit. |
| `--dry-run` | Parse / pace / log frames without writing. |

## Safety mechanisms in the tool

- **hidraw holder check.** Refuses to start if any other process has
  the device open. Override with `--force` (don't).
- **Motor-off on exit.** The tool always writes a zeroed frame on
  exit, including SIGINT, so a Ctrl-C doesn't leave motors running.
  (This is a *best-effort* safety, not a guarantee — if the firmware
  is already in the stuck state, the zero-frame may not bring it out.)

## Caveats

- The padctl-specific bits (`--stop-padctl`, the log format) are
  hardcoded. If you maintain a different userspace driver, you can
  either (a) stop your driver yourself before invoking the script
  with `--force`, or (b) fork and adapt `PadctlGuard` and
  `HID_WRITE_RE` to your driver's log format.
- The frame layout assumed by `build_frame()` is specific to the
  Vader 5 Pro. Other controllers — even other Flydigi models — have
  different rumble OUT-report shapes and will not work without
  changes.
- Replaying long dumps for tens of minutes can wear out vibration
  motors mechanically. Don't.

## Disclaimer

See the top-level [README](../../README.md#%EF%B8%8F-disclaimer) and
the big warning at the top of this file. You run this at your own
risk.
