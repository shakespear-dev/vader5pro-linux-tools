#!/usr/bin/env python3
"""rumble-replay — replay captured HID rumble frames to a hidraw device.

Reads a log file containing HID_WRITE rumble frames (produced by padctl's
`dump export` subcommand) and replays the captured byte sequence to
/dev/hidrawN, preserving the CLOCK_MONOTONIC nanosecond inter-frame
deltas. Useful for reproducing firmware-side rumble bugs by hammering a
known-bad rumble cadence at the device in a tight loop.

WARNING: nothing else may be writing to the same hidraw concurrently. By
default this script refuses to run if another process has the device
open. Use --stop-padctl to stop/restart the padctl user service
automatically, or --force to override.

This tool is intended for firmware debugging, not for end-user use. It
can wedge controller firmware into a stuck-rumble state — see the
README and the top-level disclaimer.

Examples
--------
  # Inspect what's in a dump (no writes)
  ./replay.py --dump rumble.log --stats

  # Faithful one-shot replay of the entire dump
  ./replay.py --dump rumble.log --device /dev/hidraw2 --stop-padctl

  # Hammer a window of the dump 50 times
  ./replay.py --dump rumble.log --device /dev/hidraw2 \\
              --from 21:46:50 --to 21:47:21.5 --loop 50 --stop-padctl

  # Loop for 10 minutes, collapse any quiet gap > 1 s
  ./replay.py --dump rumble.log --device /dev/hidraw2 \\
              --duration 600 --max-gap-ms 1000 --stop-padctl

  # Override magnitude (e.g. constant max amplitude)
  ./replay.py --dump rumble.log --device /dev/hidraw2 \\
              --magnitude fixed=65535

Dependencies: Python 3.9+ stdlib only. Run as root, or as a user with
RW access to the hidraw node (padctl's udev rule grants this).
"""

from __future__ import annotations

import argparse
import dataclasses
import os
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

# Vader 5 Pro rumble OUT-report header + total length.
# See README for the byte-level frame decode.
HID_HEADER = bytes([0x5A, 0xA5, 0x12, 0x06])
FRAME_LEN = 32

# Log line format produced by `padctl dump export`. See README for a
# documented sample line; in short, each rumble write is logged as one
# single-line record with a wall-clock timestamp, a CLOCK_MONOTONIC
# nanosecond value, the strong/weak motor magnitudes, and the full 32-byte
# frame as space-separated hex.
HID_WRITE_RE = re.compile(
    r"^\[(?P<wall>[0-9T:.\-]+)\]\s+"
    r"\[MONO:(?P<mono>\d+)\]\s+"
    r"debug\(rumble\):.*HID_WRITE:.*"
    r"strong=(?P<strong>\d+)\s+weak=(?P<weak>\d+).*"
    r"frame=\[(?P<frame>[0-9a-fA-F ]+)\]"
)


@dataclasses.dataclass(frozen=True)
class Frame:
    mono_ns: int
    wall: str
    strong_u16: int
    weak_u16: int
    raw: bytes


def parse_dump(path: Path) -> list[Frame]:
    out: list[Frame] = []
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            m = HID_WRITE_RE.search(line)
            if not m:
                continue
            try:
                hex_bytes = bytes(int(b, 16) for b in m["frame"].split())
            except ValueError:
                continue
            if len(hex_bytes) != FRAME_LEN or hex_bytes[:4] != HID_HEADER:
                continue
            out.append(Frame(
                mono_ns=int(m["mono"]),
                wall=m["wall"],
                strong_u16=int(m["strong"]),
                weak_u16=int(m["weak"]),
                raw=hex_bytes,
            ))
    return out


def checksum(s_byte: int, w_byte: int) -> int:
    return (sum(HID_HEADER) + s_byte + w_byte + 1) & 0xFF


def build_frame(strong_u16: int, weak_u16: int) -> bytes:
    s = (strong_u16 // 256) & 0xFF
    w = (weak_u16 // 256) & 0xFF
    buf = bytearray(FRAME_LEN)
    buf[0:4] = HID_HEADER
    buf[4] = s
    buf[5] = w
    buf[8] = checksum(s, w)
    return bytes(buf)


def parse_hms(s: str) -> float:
    parts = s.split(":")
    if len(parts) != 3:
        raise ValueError(f"expected HH:MM:SS[.mmm], got: {s!r}")
    return int(parts[0]) * 3600 + int(parts[1]) * 60 + float(parts[2])


def wall_seconds_of_day(wall: str) -> float:
    t = wall.split("T", 1)[1] if "T" in wall else wall
    return parse_hms(t)


def filter_window(frames: list[Frame],
                  t_from: str | None,
                  t_to: str | None) -> list[Frame]:
    if t_from is None and t_to is None:
        return frames
    lo = parse_hms(t_from) if t_from else float("-inf")
    hi = parse_hms(t_to) if t_to else float("inf")
    out = [f for f in frames if lo <= wall_seconds_of_day(f.wall) <= hi]
    if not out:
        sys.exit(f"no frames matched window [{t_from} .. {t_to}]")
    return out


def transform_magnitude(frames: list[Frame], spec: str) -> list[Frame]:
    if spec == "orig":
        return frames
    if spec.startswith("fixed="):
        mag = int(spec.split("=", 1)[1])
        raw = build_frame(mag, mag)
        return [dataclasses.replace(f, strong_u16=mag, weak_u16=mag, raw=raw)
                for f in frames]
    if spec.startswith("scale="):
        scale = float(spec.split("=", 1)[1])
        out = []
        for f in frames:
            s = max(0, min(65535, int(f.strong_u16 * scale)))
            w = max(0, min(65535, int(f.weak_u16 * scale)))
            out.append(dataclasses.replace(
                f, strong_u16=s, weak_u16=w, raw=build_frame(s, w)))
        return out
    sys.exit(f"--magnitude must be orig|fixed=N|scale=X, got: {spec!r}")


def clamp_max_gap(frames: list[Frame], max_gap_ns: int) -> list[Frame]:
    """Rewrite mono_ns so no inter-frame gap exceeds max_gap_ns."""
    if not frames:
        return frames
    out = [frames[0]]
    cur = frames[0].mono_ns
    for prev, nxt in zip(frames, frames[1:]):
        gap = min(nxt.mono_ns - prev.mono_ns, max_gap_ns)
        cur += gap
        out.append(dataclasses.replace(nxt, mono_ns=cur))
    return out


def find_hidraw_holders(device: Path) -> list[tuple[int, str]]:
    try:
        target = device.resolve()
    except OSError:
        return []
    holders: list[tuple[int, str]] = []
    self_pid = os.getpid()
    for proc in Path("/proc").iterdir():
        if not proc.name.isdigit():
            continue
        pid = int(proc.name)
        if pid == self_pid:
            continue
        try:
            fds = list((proc / "fd").iterdir())
        except (OSError, PermissionError):
            continue
        for fd in fds:
            try:
                if fd.resolve() == target:
                    try:
                        comm = (proc / "comm").read_text().strip()
                    except OSError:
                        comm = "?"
                    holders.append((pid, comm))
                    break
            except (OSError, PermissionError):
                continue
    return holders


class PadctlGuard:
    """Optionally stop padctl (user service) before replay, restart on exit."""

    def __init__(self, enabled: bool):
        self.enabled = enabled
        self.was_running = False

    def _systemctl(self, *args: str) -> subprocess.CompletedProcess:
        """Run `systemctl --user <args>` against the invoking user's manager.

        When the script is launched via `sudo`, the Python process runs as
        root and `systemctl --user` would otherwise target root's user
        manager — which typically has no padctl unit. Drop back to
        SUDO_USER so we always talk to the manager that actually owns the
        daemon.
        """
        cmd = ["systemctl", "--user", *args]
        sudo_user = os.environ.get("SUDO_USER")
        if sudo_user and os.geteuid() == 0:
            try:
                import pwd
                uid = pwd.getpwnam(sudo_user).pw_uid
                cmd = [
                    "sudo", "-u", sudo_user,
                    f"XDG_RUNTIME_DIR=/run/user/{uid}",
                    *cmd,
                ]
            except (KeyError, ImportError):
                pass  # fall back to bare systemctl --user
        return subprocess.run(cmd, capture_output=True, text=True)

    def __enter__(self) -> "PadctlGuard":
        if not self.enabled:
            return self
        r = self._systemctl("is-active", "padctl")
        self.was_running = (r.stdout.strip() == "active")
        if self.was_running:
            print("[guard] stopping padctl.service (user)…", file=sys.stderr)
            self._systemctl("stop", "padctl")
            # systemctl stop is synchronous, but the daemon may need a
            # moment more to fully close its hidraw fd. Caller polls
            # find_hidraw_holders below to confirm release.
            time.sleep(0.3)
        else:
            print("[guard] padctl.service not active, nothing to stop",
                  file=sys.stderr)
        return self

    def __exit__(self, *exc) -> None:
        if self.enabled and self.was_running:
            print("[guard] restarting padctl.service (user)…", file=sys.stderr)
            self._systemctl("start", "padctl")


def wait_for(target_mono_ns: int) -> None:
    """Sleep, then busy-wait for the last 200 µs for tighter pacing."""
    while True:
        remaining = target_mono_ns - time.monotonic_ns()
        if remaining <= 0:
            return
        if remaining > 200_000:
            time.sleep(min(remaining - 200_000, 5_000_000) / 1e9)
        # else: tight loop (sub-ms)


def replay_once(fd: int,
                frames: list[Frame],
                start_mono_ns: int,
                offset_ns: int,
                dry_run: bool,
                verbose: bool) -> None:
    base = frames[0].mono_ns
    for f in frames:
        wait_for(start_mono_ns + offset_ns + (f.mono_ns - base))
        if dry_run:
            if verbose:
                print(f"[dry] {f.wall}  s={f.strong_u16:5d} w={f.weak_u16:5d}  "
                      f"{f.raw.hex(' ')}")
        else:
            os.write(fd, f.raw)
            if verbose:
                print(f"      {f.wall}  s={f.strong_u16:5d} w={f.weak_u16:5d}")


def show_stats(frames: list[Frame]) -> None:
    if not frames:
        print("no rumble frames found in dump")
        return
    duration_s = (frames[-1].mono_ns - frames[0].mono_ns) / 1e9
    gaps_ms = sorted((b.mono_ns - a.mono_ns) / 1e6
                     for a, b in zip(frames, frames[1:]))
    nonzero = sum(1 for f in frames if f.strong_u16 or f.weak_u16)
    stops = len(frames) - nonzero
    mags = sorted({f.strong_u16 for f in frames if f.strong_u16})
    print(f"frames:       {len(frames)} ({nonzero} non-zero, {stops} stops)")
    print(f"wall span:    {frames[0].wall}  ->  {frames[-1].wall}")
    print(f"duration:     {duration_s:.3f} s")
    print(f"unique strong magnitudes (non-zero): {len(mags)}")
    if mags:
        print(f"  min={mags[0]}  max={mags[-1]}  median={mags[len(mags) // 2]}")
    if gaps_ms:
        print("inter-frame gap ms:")
        print(f"  min={gaps_ms[0]:.1f}  median={gaps_ms[len(gaps_ms) // 2]:.1f}  "
              f"p99={gaps_ms[int(len(gaps_ms) * 0.99)]:.1f}  max={gaps_ms[-1]:.1f}")
        big = [g for g in gaps_ms if g > 1000]
        if big:
            print(f"  gaps > 1 s:  {len(big)}  (max {big[-1] / 1000:.2f} s)")


def main() -> None:
    p = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    p.add_argument("--dump", required=True, type=Path,
                   help="padctl dump export log file")
    p.add_argument("--device", type=Path,
                   help="hidraw device to write to, e.g. /dev/hidraw2 "
                        "(required unless --stats or --dry-run)")
    p.add_argument("--from", dest="t_from",
                   help="window start HH:MM:SS[.mmm] (wall-clock filter)")
    p.add_argument("--to", dest="t_to",
                   help="window end HH:MM:SS[.mmm]")
    g = p.add_mutually_exclusive_group()
    g.add_argument("--loop", type=int, default=1,
                   help="replay the (filtered) sequence this many times "
                        "(default 1, mutually exclusive with --duration)")
    g.add_argument("--duration", type=float,
                   help="loop until at least this many seconds elapsed")
    p.add_argument("--inter-loop-gap-ms", type=int, default=0,
                   help="gap between consecutive loop iterations (default 0)")
    p.add_argument("--max-gap-ms", type=int,
                   help="clamp any inter-frame gap to at most this many ms "
                        "(default: faithful, gaps preserved as captured)")
    p.add_argument("--magnitude", default="orig",
                   help="orig | fixed=N | scale=X  (default: orig). "
                        "fixed/scale rebuilds frames with corrected sum8.")
    p.add_argument("--stop-padctl", action="store_true",
                   help="systemctl --user stop padctl before, start after")
    p.add_argument("--force", action="store_true",
                   help="ignore existing hidraw holders (DANGEROUS — frames "
                        "will interleave with the holder's writes)")
    p.add_argument("--stats", action="store_true",
                   help="print summary of the dump and exit")
    p.add_argument("--dry-run", action="store_true",
                   help="parse, filter, and pace, but do not write to hidraw")
    p.add_argument("--verbose", "-v", action="store_true",
                   help="log every frame as it's sent")
    args = p.parse_args()

    if not args.dump.is_file():
        sys.exit(f"dump not found: {args.dump}")

    frames = parse_dump(args.dump)
    if not frames:
        sys.exit("no HID_WRITE rumble frames parsed; wrong dump format?")
    frames = filter_window(frames, args.t_from, args.t_to)
    frames = transform_magnitude(frames, args.magnitude)
    if args.max_gap_ms is not None:
        frames = clamp_max_gap(frames, args.max_gap_ms * 1_000_000)

    if args.stats:
        show_stats(frames)
        return

    if not args.device and not args.dry_run:
        sys.exit("--device is required (or pass --dry-run / --stats)")

    base_duration_ns = frames[-1].mono_ns - frames[0].mono_ns
    inter_gap_ns = args.inter_loop_gap_ms * 1_000_000

    print(f"[plan] {len(frames)} frames per loop, "
          f"{base_duration_ns / 1e9:.2f} s per loop", file=sys.stderr)

    fd = -1
    try:
        with PadctlGuard(args.stop_padctl):
            if args.device:
                # After --stop-padctl, the daemon may need a brief moment
                # more to actually close its hidraw fd. Poll up to 3 s.
                deadline = time.monotonic() + (3.0 if args.stop_padctl else 0.0)
                while True:
                    holders = find_hidraw_holders(args.device)
                    if not holders or time.monotonic() >= deadline:
                        break
                    time.sleep(0.1)
                if holders and not args.force:
                    msg = ", ".join(f"pid={pid}({c})" for pid, c in holders)
                    sys.exit(
                        f"refusing to write: {args.device} held by {msg}.\n"
                        "use --stop-padctl, kill the holder, or pass --force.")
                if not args.dry_run:
                    fd = os.open(str(args.device), os.O_WRONLY)

            start = time.monotonic_ns()
            offset = 0
            i = 0
            if args.duration:
                deadline = start + int(args.duration * 1e9)
                while time.monotonic_ns() < deadline:
                    i += 1
                    print(f"[loop {i}]  t+{(time.monotonic_ns() - start) / 1e9:.1f}s",
                          file=sys.stderr)
                    replay_once(fd, frames, start, offset,
                                args.dry_run, args.verbose)
                    offset += base_duration_ns + inter_gap_ns
            else:
                for i in range(args.loop):
                    print(f"[loop {i + 1}/{args.loop}]", file=sys.stderr)
                    replay_once(fd, frames, start, offset,
                                args.dry_run, args.verbose)
                    offset += base_duration_ns + inter_gap_ns
            print(f"[done] {i if args.duration else args.loop} loop(s) in "
                  f"{(time.monotonic_ns() - start) / 1e9:.2f}s", file=sys.stderr)
    finally:
        if fd >= 0:
            # Always end with motor-off, even on Ctrl-C, so we never leave the
            # controller buzzing because of an aborted experiment.
            try:
                os.write(fd, build_frame(0, 0))
            except OSError:
                pass
            os.close(fd)


def install_sigint_handler() -> None:
    def handler(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGINT, handler)


if __name__ == "__main__":
    install_sigint_handler()
    try:
        main()
    except KeyboardInterrupt:
        print("\n[interrupted]", file=sys.stderr)
        sys.exit(130)
