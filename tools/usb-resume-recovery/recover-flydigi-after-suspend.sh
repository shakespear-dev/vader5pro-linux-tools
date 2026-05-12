#!/bin/bash
# Diagnose and recover a Flydigi controller (or its parent USB hub) after
# a failed suspend/resume cycle.
#
# Background:
#   Some xHCI controllers + USB-hub combinations log an async-resume
#   failure on s2idle wake. The hub (and any device attached to it,
#   including a Flydigi dongle) then disappears from /sys/bus/usb until
#   something forces a re-enumeration. This script walks an escalation
#   ladder of forced re-enumerations from cheapest to most disruptive.
#
# What this script does:
#   1. Diagnose (default): print the kernel suspend/resume trail, find
#      the Flydigi device and its USB ancestry, and flag any hub that
#      the kernel logged a failed resume on.
#   2. Recover (--recover): walk three escalating recovery plans until
#      the dongle is back on the bus:
#        Plan A: unbind/rebind the broken hub, or toggle its authorized
#                bit. Works while the hub is still in sysfs.
#        Plan B: toggle authorized on the hub's root hub (usbN). Works
#                when the external hub has fallen off the bus entirely.
#        Plan C: PCI-level reset of the xHCI controller owning the
#                broken bus. Tries Function-Level Reset first; if the
#                controller comes back degenerate (e.g. zero ports),
#                falls through to a full PCI device remove + rescan.
#                Last resort. Briefly drops every USB device on that
#                controller. Asks for confirmation once unless --force.
#   3. Persist mitigation (--install-udev): drop a udev rule pinning
#      power/control=on for the offending hub so the kernel stops
#      trying to suspend it.
#
# Defaults to read-only diagnosis. Recovery and udev install are
# explicit opt-ins.
#
# Usage:
#   bash recover-flydigi-after-suspend.sh                  # diagnose only
#   bash recover-flydigi-after-suspend.sh --recover        # try soft recovery
#   bash recover-flydigi-after-suspend.sh --recover --force  # skip PCI-reset prompt
#   bash recover-flydigi-after-suspend.sh --install-udev   # persist autosuspend=off rule
#   bash recover-flydigi-after-suspend.sh --all            # diagnose + recover + persist

set -euo pipefail

FLYDIGI_VID=37d7

DO_RECOVER=0
DO_INSTALL_UDEV=0
DO_FORCE=0

for arg in "$@"; do
    case "$arg" in
        --recover)      DO_RECOVER=1 ;;
        --install-udev) DO_INSTALL_UDEV=1 ;;
        --all)          DO_RECOVER=1; DO_INSTALL_UDEV=1 ;;
        --force)        DO_FORCE=1 ;;
        -h|--help)
            sed -n '2,40p' "$0" | sed 's/^# \?//'
            exit 0
            ;;
        *) echo "ERR: unknown arg: $arg" >&2; exit 1 ;;
    esac
done

# --- helpers ---------------------------------------------------------------

c_red()    { printf '\033[31m%s\033[0m' "$*"; }
c_green()  { printf '\033[32m%s\033[0m' "$*"; }
c_yellow() { printf '\033[33m%s\033[0m' "$*"; }
c_dim()    { printf '\033[2m%s\033[0m' "$*"; }

require_root() {
    if [ "$(id -u)" != "0" ]; then
        echo "ERR: this step needs root. Re-run with sudo." >&2
        exit 1
    fi
}

# Pick a writable udev rules dir. Standard on every modern distro.
udev_rules_dir() {
    if [ -d /etc/udev/rules.d ]; then
        echo /etc/udev/rules.d
    else
        echo "ERR: /etc/udev/rules.d not present" >&2; exit 1
    fi
}

# Find every USB device matching VID 37d7. Echoes one line per device:
#   "<sysfs_name> <vid:pid> <product>"
# e.g. "1-1.3 37d7:2401 Flydigi Vader 5 Pro"
find_flydigi_devices() {
    local d v p prod
    for d in /sys/bus/usb/devices/*/idVendor; do
        v=$(cat "$d" 2>/dev/null || true)
        [ "$v" = "$FLYDIGI_VID" ] || continue
        local dir="${d%/idVendor}"
        p=$(cat "$dir/idProduct" 2>/dev/null || echo '????')
        prod=$(cat "$dir/product" 2>/dev/null || echo '<no product>')
        echo "${dir##*/} ${v}:${p} ${prod}"
    done
}

# Walk up from a USB device sysfs name (e.g. "1-1.3") to its parent hub
# (e.g. "1-1"). Returns empty if the device IS a hub direct on the root.
parent_hub_of() {
    local dev="$1"
    case "$dev" in
        *-*[!.]*)
            if [[ "$dev" =~ ^([0-9]+-[0-9]+(\.[0-9]+)*)\.[0-9]+$ ]]; then
                echo "${BASH_REMATCH[1]}"
            else
                echo ""
            fi
            ;;
        *) echo "" ;;
    esac
}

# Print VID:PID for a given sysfs USB name. Empty if unreadable.
vidpid_of() {
    local dev="$1"
    local v p
    v=$(cat "/sys/bus/usb/devices/$dev/idVendor" 2>/dev/null || true)
    p=$(cat "/sys/bus/usb/devices/$dev/idProduct" 2>/dev/null || true)
    if [ -n "$v" ] && [ -n "$p" ]; then echo "${v}:${p}"; fi
}

# Print product string for a given sysfs USB name. Empty if unreadable.
product_of() {
    cat "/sys/bus/usb/devices/$1/product" 2>/dev/null || true
}

# Map a hub designation like "1-1" or "5-3.2" to its root hub "usbN".
root_hub_of() {
    local hub="$1"
    local bus="${hub%%-*}"
    [ -z "$bus" ] && return 1
    echo "usb$bus"
}

# Map a root hub "usbN" to the PCI BDF of the xHCI controller that owns it.
# Returns e.g. "0000:c6:00.4". Empty on failure.
pci_bdf_of_root_hub() {
    local roothub="$1"
    local target
    target=$(readlink -f "/sys/bus/usb/devices/$roothub" 2>/dev/null) || return 1
    # /sys/devices/pci0000:00/0000:00:08.1/0000:c6:00.4/usb1
    # Take the dir component immediately above usbN.
    local parent="${target%/$roothub}"
    local bdf="${parent##*/}"
    case "$bdf" in
        [0-9a-f][0-9a-f][0-9a-f][0-9a-f]:*) echo "$bdf" ;;
        *) return 1 ;;
    esac
}

# Wait up to N seconds for any 37d7 device to appear in sysfs.
wait_for_flydigi() {
    local secs="$1"
    local i=0
    while [ "$i" -lt "$secs" ]; do
        if find_flydigi_devices | grep -q .; then return 0; fi
        sleep 1
        i=$((i + 1))
    done
    return 1
}

# --- step 1: diagnose ------------------------------------------------------

echo
c_yellow "=== Step 1: kernel suspend/resume trail ==="; echo
journalctl -k --since "24h ago" --no-pager 2>/dev/null \
    | grep -E 'PM: suspend (entry|exit)|s2idle|dpm_run_callback|failed to resume async' \
    | tail -40 \
    || true

FAILED_HUBS_RAW=$(journalctl -k --since "24h ago" --no-pager 2>/dev/null \
    | grep -E 'usb [0-9-]+: PM: failed to resume async: error' \
    | sed -E 's/.*usb ([0-9.-]+): PM:.*/\1/' \
    | sort -u || true)

echo
if [ -n "$FAILED_HUBS_RAW" ]; then
    c_red "Failed-resume hubs detected:"; echo " $FAILED_HUBS_RAW"
else
    c_green "No failed USB resume callbacks in the last 24h."; echo
fi

echo
c_yellow "=== Step 2: Flydigi devices currently on the bus ==="; echo
DEVS_FOUND=0
declare -a DONGLE_PATHS=()
while IFS= read -r line; do
    [ -z "$line" ] && continue
    DEVS_FOUND=1
    sysname=$(echo "$line" | awk '{print $1}')
    DONGLE_PATHS+=("$sysname")
    echo "  $line"
    parent=$(parent_hub_of "$sysname")
    if [ -n "$parent" ]; then
        ph_id=$(vidpid_of "$parent" || true)
        ph_prod=$(product_of "$parent")
        echo "    parent hub: $parent ${ph_id:-?} ${ph_prod:-?}"
        if echo "$FAILED_HUBS_RAW" | grep -qx "$parent"; then
            c_red "    !! kernel logged failed resume on this hub"; echo
        fi
    else
        c_dim "    (direct on root hub — no external hub in chain)"; echo
    fi
done < <(find_flydigi_devices)

if [ "$DEVS_FOUND" = "0" ]; then
    c_red "No Flydigi (VID $FLYDIGI_VID) devices found on the bus."; echo
    echo "  → If you expected one, this matches the failure pattern. The"
    echo "    dongle's hidraw nodes may still be present but unreachable."
    echo "    Check /dev/hidraw* + the failed-resume hubs above."
fi

# --- step 3: recover (only if asked) --------------------------------------

if [ "$DO_RECOVER" = "1" ]; then
    echo
    c_yellow "=== Step 3: soft recovery ==="; echo
    require_root

    # Pick which hub(s) to bounce. If we found failed-resume hubs in the
    # journal, use those. Otherwise, bounce each Flydigi device's parent
    # hub on the assumption that's where the breakage is.
    declare -a TARGETS=()
    if [ -n "$FAILED_HUBS_RAW" ]; then
        while IFS= read -r h; do TARGETS+=("$h"); done <<< "$FAILED_HUBS_RAW"
    else
        for d in "${DONGLE_PATHS[@]:-}"; do
            ph=$(parent_hub_of "$d")
            [ -n "$ph" ] && TARGETS+=("$ph")
        done
    fi

    if [ "${#TARGETS[@]}" = "0" ]; then
        echo "  Nothing to bounce: no failed hubs in the journal and no"
        echo "  Flydigi device with a parent hub. If the dongle is on a"
        echo "  root port, only a kernel-level reset (or a physical replug)"
        echo "  will help."
    fi

    for hub in "${TARGETS[@]}"; do
        echo
        echo "  Target hub: $hub ($(vidpid_of "$hub" || echo ??:??) — $(product_of "$hub" || echo "?"))"

        # Approach A: driver unbind/rebind on the hub.
        if [ -e "/sys/bus/usb/drivers/usb/$hub" ]; then
            echo "    [A] driver unbind/rebind via /sys/bus/usb/drivers/usb"
            if echo "$hub" > /sys/bus/usb/drivers/usb/unbind 2>/dev/null; then
                sleep 0.3
                if echo "$hub" > /sys/bus/usb/drivers/usb/bind 2>/dev/null; then
                    c_green "        rebind succeeded"; echo
                    continue
                else
                    echo "        rebind failed; will try authorized toggle"
                fi
            else
                echo "        unbind failed; will try authorized toggle"
            fi
        else
            echo "    [A] driver unbind not available for $hub (not bound)"
        fi

        # Approach B: authorized toggle on the hub.
        if [ -w "/sys/bus/usb/devices/$hub/authorized" ]; then
            echo "    [B] toggling authorized=0 then authorized=1 on $hub"
            echo 0 > "/sys/bus/usb/devices/$hub/authorized" || true
            sleep 0.5
            echo 1 > "/sys/bus/usb/devices/$hub/authorized" || true
            sleep 0.5
            c_green "        authorized toggle done"; echo
        else
            c_red "    [B] /sys/bus/usb/devices/$hub/authorized not writable"; echo
        fi
    done

    # --- Post-Plan-A scan ---
    # USB re-enumeration of the hub's children isn't instantaneous after
    # rebind/authorize-toggle. Give the kernel up to 5 s to bring the
    # dongle back before declaring Plan A a failure and escalating.
    wait_for_flydigi 5 >/dev/null 2>&1 || true
    echo
    echo "  Post-Plan-A scan:"
    POST_FOUND=0
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        POST_FOUND=1
        echo "    $line"
    done < <(find_flydigi_devices)

    if [ "$POST_FOUND" = "1" ]; then
        c_green "  Recovery succeeded at Plan A."; echo
    else
        # --- Plan B: root-hub authorized toggle ---
        # If the broken hub fell off the bus entirely, Plan A had nothing
        # to act on. Re-running the bus from the root usually pulls the
        # external hub (and the dongle) back.
        echo
        c_yellow "  Plan A did not bring the dongle back. Escalating to Plan B."; echo

        declare -a ROOTHUBS=()
        for hub in "${TARGETS[@]:-}"; do
            rh=$(root_hub_of "$hub" || true)
            [ -z "$rh" ] && continue
            local_present=0
            for r in "${ROOTHUBS[@]:-}"; do [ "$r" = "$rh" ] && local_present=1; done
            [ "$local_present" = "0" ] && ROOTHUBS+=("$rh")
        done

        for rh in "${ROOTHUBS[@]:-}"; do
            ah="/sys/bus/usb/devices/$rh/authorized"
            if [ ! -w "$ah" ]; then
                c_red "    [B] $ah not writable — skipping"; echo
                continue
            fi
            echo "    [B] toggling $ah (0→1) to re-run bus enumeration"
            b_ok=1
            if ! { echo 0 > "$ah"; } 2>/dev/null; then
                echo "        deauthorize write failed (bus may be wedged below this level)"
                b_ok=0
            fi
            sleep 0.5
            if ! { echo 1 > "$ah"; } 2>/dev/null; then
                echo "        reauthorize write failed"
                b_ok=0
            fi
            if [ "$b_ok" = "1" ]; then
                echo "        waiting up to 5s for re-enum"
                if wait_for_flydigi 5; then
                    c_green "        device re-enumerated"; echo
                    POST_FOUND=1
                    break
                else
                    echo "        no device yet"
                fi
            fi
        done

        echo
        echo "  Post-Plan-B scan:"
        POST_FOUND=0
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            POST_FOUND=1
            echo "    $line"
        done < <(find_flydigi_devices)

        if [ "$POST_FOUND" = "1" ]; then
            c_green "  Recovery succeeded at Plan B."; echo
        else
            # --- Plan C: PCI-level FLR reset of the xHCI controller ---
            echo
            c_yellow "  Plan B did not bring the dongle back. Plan C is a"; echo
            c_yellow "  PCI-level reset of the xHCI controller — it will briefly"; echo
            c_yellow "  drop EVERY USB device on that controller (siblings on"; echo
            c_yellow "  the same chip, including any USB 3 ports it owns)."; echo

            declare -a PCI_BDFS=()
            for rh in "${ROOTHUBS[@]:-}"; do
                bdf=$(pci_bdf_of_root_hub "$rh" || true)
                [ -z "$bdf" ] && continue
                local_present=0
                for x in "${PCI_BDFS[@]:-}"; do [ "$x" = "$bdf" ] && local_present=1; done
                [ "$local_present" = "0" ] && PCI_BDFS+=("$bdf")
            done

            if [ "${#PCI_BDFS[@]}" = "0" ]; then
                c_red "  Could not resolve a PCI BDF for the broken bus. Aborting."; echo
            else
                echo "  Targets: ${PCI_BDFS[*]}"

                if [ "$DO_FORCE" != "1" ]; then
                    printf "  Proceed with PCI reset of the above? [y/N] "
                    read -r ans
                    case "$ans" in
                        y|Y|yes|YES) ;;
                        *) echo "  Skipping Plan C."; PCI_BDFS=() ;;
                    esac
                fi

                for bdf in "${PCI_BDFS[@]:-}"; do
                    # --- C.1: FLR (Function Level Reset) ---
                    rst="/sys/bus/pci/devices/$bdf/reset"
                    flr_helped=0
                    if [ -w "$rst" ]; then
                        echo "    [C.1] echo 1 > $rst (FLR)"
                        if { echo 1 > "$rst"; } 2>/dev/null; then
                            c_green "        FLR issued"; echo
                            echo "        waiting up to 10s for re-enum"
                            if wait_for_flydigi 10; then
                                c_green "        device re-enumerated"; echo
                                flr_helped=1
                            else
                                echo "        still no device after 10s"
                            fi
                        else
                            c_red "        write to $rst failed"; echo
                        fi
                    else
                        c_red "    [C.1] $rst not writable — skipping FLR"; echo
                    fi

                    [ "$flr_helped" = "1" ] && continue

                    # --- C.2: PCI remove + rescan ---
                    # FLR sometimes leaves an xHCI in a degenerate state
                    # (e.g. lsusb reporting "xhci_hcd/0p" — zero ports).
                    # Removing the PCI device entirely and rescanning the
                    # PCI bus forces the kernel to re-bind xhci_hcd from
                    # scratch and re-discover ports.
                    rm_path="/sys/bus/pci/devices/$bdf/remove"
                    rescan="/sys/bus/pci/rescan"
                    if [ ! -w "$rm_path" ] || [ ! -w "$rescan" ]; then
                        c_red "    [C.2] remove/rescan not writable — skipping"; echo
                        continue
                    fi
                    echo "    [C.2] echo 1 > $rm_path  then  echo 1 > $rescan"
                    if { echo 1 > "$rm_path"; } 2>/dev/null; then
                        c_green "        remove issued"; echo
                        sleep 1
                    else
                        c_red "        remove failed"; echo
                        continue
                    fi
                    if { echo 1 > "$rescan"; } 2>/dev/null; then
                        c_green "        rescan issued"; echo
                        echo "        waiting up to 15s for re-enum"
                        if wait_for_flydigi 15; then
                            c_green "        device re-enumerated"; echo
                        else
                            echo "        still no device after 15s"
                        fi
                    else
                        c_red "        rescan failed"; echo
                    fi
                done
            fi

            echo
            echo "  Post-Plan-C scan:"
            POST_FOUND=0
            while IFS= read -r line; do
                [ -z "$line" ] && continue
                POST_FOUND=1
                echo "    $line"
            done < <(find_flydigi_devices)

            if [ "$POST_FOUND" = "0" ]; then
                c_red "  No Flydigi devices visible after Plan C."; echo
                echo "  Next step: physically replug the dongle, or move it to a"
                echo "  port served by a different xHCI controller, or reboot."
            fi
        fi
    fi
fi

# --- step 4: persist mitigation (only if asked) ---------------------------

if [ "$DO_INSTALL_UDEV" = "1" ]; then
    echo
    c_yellow "=== Step 4: persist mitigation (udev rule) ==="; echo
    require_root

    # Determine which hub VID:PID to pin. Prefer hubs the journal says
    # failed; otherwise pin the parent hub of every Flydigi device on the
    # bus (in practice, just one).
    declare -a PIN_TARGETS=()
    declare -a PIN_VIDPID=()

    pin_one() {
        local hub="$1"
        local id; id=$(vidpid_of "$hub" || true)
        [ -z "$id" ] && return 0
        local present=0
        if [ "${#PIN_VIDPID[@]}" -gt 0 ]; then
            for existing in "${PIN_VIDPID[@]}"; do
                [ "$existing" = "$id" ] && present=1
            done
        fi
        if [ "$present" = "0" ]; then
            PIN_TARGETS+=("$hub")
            PIN_VIDPID+=("$id")
        fi
        return 0
    }

    if [ -n "$FAILED_HUBS_RAW" ]; then
        while IFS= read -r h; do pin_one "$h"; done <<< "$FAILED_HUBS_RAW"
    fi
    for d in "${DONGLE_PATHS[@]:-}"; do
        ph=$(parent_hub_of "$d") || true
        [ -n "$ph" ] && pin_one "$ph"
    done

    if [ "${#PIN_VIDPID[@]}" = "0" ]; then
        c_red "  No external hub identified to pin. Nothing to do."; echo
        echo "  If the dongle is on a root-hub port, autosuspend is not the"
        echo "  failure mode here — investigate the kernel suspend trail above."
    else
        rules_dir="$(udev_rules_dir)"
        rule_file="$rules_dir/71-flydigi-hub-noautosuspend.rules"
        echo "  Writing $rule_file"
        {
            echo "# Auto-generated by recover-flydigi-after-suspend.sh."
            echo "# Pin power/control=on for hubs the kernel has failed to resume."
            for id in "${PIN_VIDPID[@]}"; do
                vid="${id%%:*}"; pid="${id##*:}"
                echo "SUBSYSTEM==\"usb\", ATTR{idVendor}==\"$vid\", ATTR{idProduct}==\"$pid\", ATTR{power/control}=\"on\""
            done
        } > "$rule_file"
        chmod 0644 "$rule_file"
        echo "  Reloading udev"
        udevadm control --reload-rules
        udevadm trigger --action=change --subsystem-match=usb
        c_green "  Done."; echo
        echo "  Verify with:"
        echo "    cat /sys/bus/usb/devices/<hub>/power/control   # should print 'on'"
    fi
fi

echo
c_dim "(done)"; echo
