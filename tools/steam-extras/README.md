# steam-extras

Expose the Flydigi Vader 5 Pro's extra buttons — the M1–M4 paddles on
the back, and the C / Z / LM / RM / O macro buttons on the face — to
Steam Input, so you can bind them per-game from the Steam Input editor.

## How it works

Steam Input reads the SDL game-controller database to learn how a
controller's HID reports map to gamepad slots. By dropping a custom
mapping string into a file and pointing `SDL_GAMECONTROLLERCONFIG_FILE`
at it, Steam overlays our mapping on top of its built-in one for the
same GUID.

The Vader 5 Pro masquerades as a Microsoft Xbox One Elite 2 Controller
(VID `045e`, PID `0b00`) for several Linux-side drivers. The mapping
binds the extra physical buttons to the SDL slots that Steam Input
exposes in its UI as "Paddle 1–4" and "Macro 1–5":

| Physical | SDL slot | Steam Input label |
|----------|----------|-------------------|
| M1 | `paddle1` | Paddle 1 |
| M2 | `paddle2` | Paddle 2 |
| M3 | `paddle3` | Paddle 3 |
| M4 | `paddle4` | Paddle 4 |
| C  | `misc2`   | Macro 1 |
| Z  | `misc3`   | Macro 2 |
| LM | `misc4`   | Macro 3 |
| RM | `misc5`   | Macro 4 |
| O  | `misc6`   | Macro 5 |

> **A note on localization.** The labels "Paddle N" and "Macro N" are
> rendered by the Steam client itself, using its localized strings. On
> Russian Steam you'll see "Макро 1–5", on German Steam "Makro 1–5", and
> so on. The SDL slot names (`misc2..misc6`) are not localized. If you
> share a Steam Input binding file with someone on a different locale,
> the underlying slots are the same; only the labels differ.

`misc1` is intentionally **not** mapped. Steam reserves that slot for
the Share / Capture button and emits presses but never surfaces them in
the binding UI.

## Files written

| Path | Purpose |
|------|---------|
| `/etc/padctl/sdl-gamecontrollerdb.txt` | The SDL mapping string. One line per GUID. |
| `/etc/environment.d/90-padctl-steam.conf` | Sets `SDL_GAMECONTROLLERCONFIG_FILE` system-wide via systemd's user-generator. |

Both files are root-owned and version-controlled by the script: edits
will be overwritten on re-install. The path `/etc/padctl/...` is a
historical artifact; this tool is **not** dependent on padctl.

## Requirements

- Linux with systemd.
- Steam (for the extras to actually appear in any binding UI).
- `sudo` (writes under `/etc/`).

## Usage

```bash
sudo bash vader5-steam-extras.sh install     # write both files
sudo bash vader5-steam-extras.sh status      # show current state
sudo bash vader5-steam-extras.sh uninstall   # remove both files
```

After `install`, log out and back in (so systemd's user-generator picks
up the new `/etc/environment.d/` file), then restart Steam:

```bash
steam -shutdown && steam &
```

Open the Steam Input editor for the Vader 5 Pro and the four paddles
and five macro slots should be bindable.

## Caveats

- Some Linux-side drivers expose the Vader 5 Pro under a different USB
  VID/PID than Elite 2 (`045e:0b00`). If yours does not, this mapping
  won't apply and the extra buttons won't appear. Run
  `cat /proc/bus/input/devices | grep -A6 "Vader\|Flydigi\|Elite"` to
  check what your system sees.
- Games launched outside Steam Input (e.g. native SDL builds that read
  `SDL_GAMECONTROLLERCONFIG` directly) need the same env var set in
  their launch environment. The `/etc/environment.d/` file handles this
  for systemd user services; for a plain shell, you may need to
  `export` it manually.
- Re-running `install` is idempotent: it writes only if the file
  content differs.

## Disclaimer

See the top-level [README](../../README.md#%EF%B8%8F-disclaimer). This
script writes two text files under `/etc/`. To undo any change, run
`uninstall` (or `sudo rm` the two files listed above).
