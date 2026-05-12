# fw-probe

Probe Flydigi Vader 5 Pro firmware version (and a handful of related
fields: device ID, connection type, battery state, dongle / SI / RF
firmware) by sending the standard `5a a5 01` HID ident command on USB
interface 1 and decoding the 32-byte response.

The decode tables (device IDs, SDL minimum firmware thresholds, BCD
version format) are cross-checked against SDL's HIDAPI driver and the
`flydigictl` utility.

## Requirements

- Linux with `hidraw` available (every mainstream kernel has this).
- `python3` ≥ 3.6 (only the stdlib is used).
- `sudo` (the script writes to `/dev/hidrawN`, which is root-owned by
  default).

## Usage

```bash
sudo bash fw-probe.sh
```

The script:

1. Finds the Vader 5 Pro hidraw node on USB interface 1.
2. Best-effort stops a userspace daemon called `padctl.service` (user
   unit), if it happens to be running, to release the hidraw. **No-op
   on systems that don't have padctl.** If you use a different daemon
   that holds the hidraw open, stop it manually first.
3. Sends the ident command and decodes the response.
4. Restarts `padctl.service` if it stopped it in step 2.

## Example output

```
probing /dev/hidraw3
Device:          Flydigi Vader 5 Pro (ID 130)
Connection:      wireless
Battery:         80% (on battery)
Main firmware:   7.1.4.2
Dongle firmware: 4.0.1.0
SI firmware:     1.2.0.0
RF firmware:     1.0.0.3
SDL minimum:     Main 7.1.4.2 vs 7.1.4.1 (OK)
Unknowns:        b4=0x05 b12=0x00 b13=0x00 b14=0x00 b29=0x00 b30=0x00 chk=0x6a
Raw ident bytes: 5aa5010205820203...
```

## Caveats

- Tested on Vader 5 Pro. Other Flydigi models (Apex / Vader 2/3/4) use
  the same ident protocol and the script *should* identify them, but
  this has not been verified on actual hardware.
- The "SDL minimum" line only appears for device IDs that SDL HIDAPI
  enforces a minimum firmware on. Units below the threshold are refused
  by SDL's driver — non-SDL userspace drivers may still work.
- The probe fails silently if the controller is asleep. Press any
  button to wake it and retry.

## Disclaimer

See the top-level [README](../../README.md#%EF%B8%8F-disclaimer). This
script reads from a hidraw node and starts/stops a user service — it
does not write to firmware or flash memory.
