#!/bin/bash
# Probe Flydigi Vader 5 Pro firmware version via HID ident command.
#
# Sends the 5a a5 01 ident command to the controller on USB HID interface 1
# and decodes the 32-byte response: device ID, connection type, battery,
# and the four firmware components (main, dongle, SI, RF). Also flags
# units that fall below SDL HIDAPI's minimum firmware threshold for the
# device.
#
# Decode tables and offsets were cross-checked against SDL's HIDAPI driver
# (src/joystick/hidapi/SDL_hidapi_flydigi.c) and the flydigictl utility.
#
# Usage:
#   sudo bash fw-probe.sh

set -eu

# 1. Find the Flydigi Vader 5 Pro hidraw on interface 1 (the vendor
#    control / ident interface; interface 0 is the standard gamepad HID).
HIDRAW=""
for h in /sys/class/hidraw/hidraw*; do
    [ -r "$h/device/uevent" ] || continue
    grep -q "HID_ID=.*:000037D7:00002401" "$h/device/uevent" || continue
    iface=$(cat "$h/device/../bInterfaceNumber" 2>/dev/null)
    [ "$iface" = "01" ] || continue
    HIDRAW="/dev/$(basename "$h")"; break
done
[ -n "$HIDRAW" ] || { echo "ERR: Vader 5 Pro (37d7:2401) not found on iface 1. Plug it in, press a button to wake it, and retry."; exit 1; }
echo "probing $HIDRAW"

# 2. Best-effort release of padctl (a userspace daemon that may be
#    writing to this hidraw concurrently). No-op if padctl isn't
#    installed or not active. If you use a different daemon to manage
#    the controller, stop it before running this script.
#
#    When this script is launched via sudo, `systemctl --user` would
#    otherwise target root's user manager — which typically has no
#    padctl unit and silently does nothing. Drop back to SUDO_USER so
#    we always talk to the manager that owns the daemon.
user_systemctl() {
    if [ -n "${SUDO_USER:-}" ] && [ "$(id -u)" = "0" ]; then
        local uid
        uid=$(id -u "$SUDO_USER")
        sudo -u "$SUDO_USER" XDG_RUNTIME_DIR="/run/user/$uid" \
            systemctl --user "$@"
    else
        systemctl --user "$@"
    fi
}

padctl_was_running=0
if user_systemctl is-active --quiet padctl.service 2>/dev/null; then
    padctl_was_running=1
    user_systemctl stop padctl.service
fi

# 3. Query firmware ident over HID and decode the 32-byte response.
sudo python3 - "$HIDRAW" <<'PY'
import os, sys, time
fd = os.open(sys.argv[1], os.O_RDWR | os.O_NONBLOCK)
time.sleep(0.15)
try:
    while True: os.read(fd, 256)
except BlockingIOError: pass
os.write(fd, bytes.fromhex("5aa5010203") + b"\x00"*27)
deadline = time.time() + 0.5
resp = None
while time.time() < deadline:
    try: r = os.read(fd, 256)
    except BlockingIOError: time.sleep(0.003); continue
    if len(r) >= 31 and r[0]==0x5a and r[1]==0xa5 and r[2]==0x01:
        resp = r; break
os.close(fd)
if not resp:
    print("ERR: no ident response. Press a button to wake the controller and retry.")
    sys.exit(1)

DEVICE_NAMES = {
    19: "Flydigi Apex 2",
    24: "Flydigi Apex 3", 26: "Flydigi Apex 3", 29: "Flydigi Apex 3",
    84: "Flydigi Apex 4",
    128: "Flydigi Apex 5", 129: "Flydigi Apex 5",
    133: "Flydigi Apex 5", 134: "Flydigi Apex 5",
    20: "Flydigi Vader 2", 21: "Flydigi Vader 2", 23: "Flydigi Vader 2",
    22: "Flydigi Vader 2 Pro",
    28: "Flydigi Vader 3",
    80: "Flydigi Vader 3 Pro", 81: "Flydigi Vader 3 Pro",
    85: "Flydigi Vader 4 Pro", 91: "Flydigi Vader 4 Pro", 105: "Flydigi Vader 4 Pro",
    130: "Flydigi Vader 5 Pro",
}
# SDL enforces these per device. Below-minimum units are refused by SDL's
# HIDAPI driver even though a non-SDL userspace driver may still drive them.
SDL_MIN_FW = {
    130: 0x7141,  # Vader 5 Pro minimum 7.1.4.1
    128: 0x7031, 129: 0x7031, 133: 0x7031, 134: 0x7031,  # Apex 5 minimum 7.0.3.1
}
POWER_STATES = {0: "on battery", 1: "charging", 2: "charged"}

def bcd_ver(b_hi, b_lo):
    # Each byte is two BCD nibbles, X.Y.Z.W across the pair.
    return f"{(b_hi>>4)&0xf}.{b_hi&0xf}.{(b_lo>>4)&0xf}.{b_lo&0xf}"

device_id   = resp[5]
device_name = DEVICE_NAMES.get(device_id, "Unknown Flydigi device")
conn        = {1: "wired", 2: "wireless"}.get(resp[6], f"unknown (0x{resp[6]:02x})")
batt_state  = POWER_STATES.get((resp[11] >> 4) & 0xf, f"unknown (0x{(resp[11]>>4)&0xf:x})")
batt_pct    = min(100, (resp[11] & 0xf) * 20)

main_fw = bcd_ver(resp[15], resp[16])
dongle  = bcd_ver(resp[17], resp[18])
si_fw   = bcd_ver(resp[19], resp[20])
rf_fw   = bcd_ver(resp[27], resp[28])
main_u16 = (resp[15] << 8) | resp[16]

print(f"Device:          {device_name} (ID {device_id})")
print(f"Connection:      {conn}")
print(f"Battery:         {batt_pct}% ({batt_state})")
print(f"Main firmware:   {main_fw}")
print(f"Dongle firmware: {dongle}")
print(f"SI firmware:     {si_fw}")
print(f"RF firmware:     {rf_fw}")

if device_id in SDL_MIN_FW:
    min_u16 = SDL_MIN_FW[device_id]
    min_str = f"{(min_u16>>12)&0xf}.{(min_u16>>8)&0xf}.{(min_u16>>4)&0xf}.{min_u16&0xf}"
    verdict = "OK" if main_u16 >= min_u16 else "BELOW SDL MINIMUM — SDL HIDAPI will refuse this unit"
    print(f"SDL minimum:     Main {main_fw} vs {min_str} ({verdict})")

unknown = " ".join([
    f"b4=0x{resp[4]:02x}", f"b12=0x{resp[12]:02x}", f"b13=0x{resp[13]:02x}",
    f"b14=0x{resp[14]:02x}", f"b29=0x{resp[29]:02x}", f"b30=0x{resp[30]:02x}",
    f"chk=0x{resp[31]:02x}",
])
print(f"Unknowns:        {unknown}")
print(f"Raw ident bytes: {resp.hex()}")
PY

# 4. Restart padctl only if we stopped it.
if [ "$padctl_was_running" = "1" ]; then
    user_systemctl start padctl.service
fi
