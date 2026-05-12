#!/bin/bash
# Expose the Flydigi Vader 5 Pro extra buttons (M1-M4 paddles + C/Z/LM/RM/O
# macro buttons) to Steam Input by injecting an extended SDL mapping string
# for the "Xbox One Elite 2" GUID (045e:0b00) — the controller identity
# that several Linux-side Vader 5 Pro drivers masquerade as.
#
# Mechanism (not a udev rule):
#   1. /etc/padctl/sdl-gamecontrollerdb.txt        the SDL mapping string
#   2. /etc/environment.d/90-padctl-steam.conf     SDL_GAMECONTROLLERCONFIG_FILE
#      systemd's user-generator reads (2) at session startup; Steam (and any
#      SDL2 game) reads (1) on launch and overlays the extra slots onto the
#      Xbox Elite 2 base mapping in the Steam Input editor.
#
# Idempotent. Safe to re-run. Exits 0 if already in the requested state.
#
# Usage:
#   bash vader5-steam-extras.sh install     # write both files (uses sudo)
#   bash vader5-steam-extras.sh uninstall   # remove both files (uses sudo)
#   bash vader5-steam-extras.sh status      # show what's active

set -euo pipefail

# --- Files we manage. Both are root-owned, system-wide. ---
MAPPING_FILE="/etc/padctl/sdl-gamecontrollerdb.txt"
ENV_FILE="/etc/environment.d/90-padctl-steam.conf"

# --- The SDL mapping string. Don't reformat — Steam parses by exact
# --- token order and any drift can silently lose a slot.
#
# Physical button -> SDL slot -> Steam Input label (English Steam):
#   M1 = b15 -> paddle1                        M3 = b16 -> paddle3
#   M2 = b17 -> paddle2                        M4 = b18 -> paddle4
#   C  = b11 -> misc2  -> Macro 1              Z  = b12 -> misc3 -> Macro 2
#   LM = b13 -> misc4  -> Macro 3              RM = b14 -> misc5 -> Macro 4
#   O  = b19 -> misc6  -> Macro 5
#
# Localized Steam clients render "Macro N" with their localized strings
# (e.g. Russian Steam shows "Макро N"). This is a Steam-side rendering
# choice — the SDL slot name is misc{2..6} regardless.
#
# misc1 is intentionally omitted: Steam reserves it for Share/Capture and
# emits presses but never surfaces them in the binding UI.
MAPPING_GUID="0600bf015e040000000b000000000000"
MAPPING_LINE="${MAPPING_GUID},Xbox One Elite 2 Controller,a:b0,b:b1,x:b2,y:b3,back:b6,guide:b8,start:b7,leftstick:b9,rightstick:b10,leftshoulder:b4,rightshoulder:b5,dpup:h0.1,dpdown:h0.4,dpleft:h0.8,dpright:h0.2,paddle1:b15,paddle2:b17,paddle3:b16,paddle4:b18,misc2:b11,misc3:b12,misc4:b13,misc5:b14,misc6:b19,leftx:a0,lefty:a1,rightx:a3,righty:a4,lefttrigger:a2,righttrigger:a5,platform:Linux,"

# --- Heredoc-ready file bodies. Comments make the file self-documenting
# --- so anyone opening either file sees what wrote it.
read -r -d '' MAPPING_BODY <<EOF || true
# Vader 5 Pro Steam Input extras. Managed by vader5-steam-extras.sh.
# DO NOT EDIT — re-run the script to regenerate, or 'uninstall' to remove.
#
# Flydigi Vader 5 Pro via Xbox Elite 2 masquerade (VID 045e PID 0b00)
#   M1 -> Paddle 1    M2 -> Paddle 2    M3 -> Paddle 3    M4 -> Paddle 4
#   C  -> Macro 1     Z  -> Macro 2     LM -> Macro 3     RM -> Macro 4    O -> Macro 5
${MAPPING_LINE}
EOF

read -r -d '' ENV_BODY <<EOF || true
# Vader 5 Pro Steam Input SDL mapping injector. Managed by
# vader5-steam-extras.sh. systemd user-generator reads this at session
# startup, so the var lands in every user-mode service (incl. Steam).
# Remove this file or run the uninstall subcommand to disable.
SDL_GAMECONTROLLERCONFIG_FILE=${MAPPING_FILE}
EOF

usage() {
    cat <<EOF
usage: $0 <install|uninstall|status>

  install     write ${MAPPING_FILE} + ${ENV_FILE} (root, sudo).
  uninstall   remove both files.
  status      report what's currently active.
EOF
}

# --- Parse args. Single subcommand only. ---
CMD=""
for arg in "$@"; do
    case "$arg" in
        install|uninstall|status)
            if [ -n "$CMD" ]; then
                echo "ERR: more than one subcommand: $CMD, $arg" >&2
                exit 1
            fi
            CMD="$arg"
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERR: unknown arg: $arg" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [ -z "$CMD" ]; then
    usage >&2
    exit 1
fi

# --- Helpers --------------------------------------------------------------

# Write $1 to $2 atomically as root, only if content actually differs.
# Returns 0 if a write happened, 1 if it was already up-to-date.
write_if_changed() {
    local body="$1" target="$2"
    if [ -f "$target" ] && [ "$(sudo cat "$target")" = "$body" ]; then
        return 1
    fi
    local tmp
    tmp=$(mktemp)
    printf '%s\n' "$body" > "$tmp"
    sudo install -D -m 0644 -o root -g root "$tmp" "$target"
    rm -f "$tmp"
    return 0
}

# True iff the running user-manager environment carries the var pointing at
# our mapping. This indicates the *current* login session has it; the file
# alone only takes effect on the *next* session.
env_var_active() {
    local val
    val=$(systemctl --user show-environment 2>/dev/null \
        | sed -n 's/^SDL_GAMECONTROLLERCONFIG_FILE=//p')
    [ "$val" = "$MAPPING_FILE" ]
}

# --- Subcommands ---------------------------------------------------------

cmd_install() {
    local wrote_mapping=0 wrote_env=0
    if write_if_changed "$MAPPING_BODY" "$MAPPING_FILE"; then
        wrote_mapping=1
        echo "wrote $MAPPING_FILE"
    else
        echo "$MAPPING_FILE already up-to-date"
    fi
    if write_if_changed "$ENV_BODY" "$ENV_FILE"; then
        wrote_env=1
        echo "wrote $ENV_FILE"
    else
        echo "$ENV_FILE already up-to-date"
    fi

    if [ $wrote_mapping = 0 ] && [ $wrote_env = 0 ]; then
        echo "Already installed. Nothing to do."
    fi

    if env_var_active; then
        echo "SDL_GAMECONTROLLERCONFIG_FILE is already live in this session."
        echo "Restart Steam (steam -shutdown && steam &) to pick up mapping changes."
    else
        echo
        echo "NEXT STEPS:"
        echo "  1. Log out and back in (systemd reads /etc/environment.d/ at login)"
        echo "     OR run: systemctl --user import-environment"
        echo "             after exporting SDL_GAMECONTROLLERCONFIG_FILE in your shell."
        echo "  2. Restart Steam: steam -shutdown && steam &"
        echo "  3. Open Steam Input editor — paddles + 5 macro slots should appear."
    fi
}

cmd_uninstall() {
    local removed=0
    if [ -f "$MAPPING_FILE" ]; then
        sudo rm -f "$MAPPING_FILE"
        echo "removed $MAPPING_FILE"
        removed=1
    fi
    if [ -f "$ENV_FILE" ]; then
        sudo rm -f "$ENV_FILE"
        echo "removed $ENV_FILE"
        removed=1
    fi
    if [ $removed = 0 ]; then
        echo "Already uninstalled. Nothing to do."
        return 0
    fi
    echo
    echo "NEXT STEPS:"
    echo "  1. Log out and back in to drop the env var from the user manager,"
    echo "     OR run: systemctl --user unset-environment SDL_GAMECONTROLLERCONFIG_FILE"
    echo "  2. Restart Steam to fall back to the stock Xbox Elite 2 mapping."
}

cmd_status() {
    echo "=== Vader 5 Pro Steam extras status ==="

    if [ -f "$MAPPING_FILE" ]; then
        if [ "$(sudo cat "$MAPPING_FILE")" = "$MAPPING_BODY" ]; then
            echo "  mapping file:   $MAPPING_FILE  [installed, matches]"
        else
            echo "  mapping file:   $MAPPING_FILE  [present, DIVERGED — re-run install to sync]"
        fi
    else
        echo "  mapping file:   $MAPPING_FILE  [missing]"
    fi

    if [ -f "$ENV_FILE" ]; then
        if [ "$(sudo cat "$ENV_FILE")" = "$ENV_BODY" ]; then
            echo "  env injector:   $ENV_FILE  [installed, matches]"
        else
            echo "  env injector:   $ENV_FILE  [present, DIVERGED — re-run install to sync]"
        fi
    else
        echo "  env injector:   $ENV_FILE  [missing]"
    fi

    if env_var_active; then
        echo "  user-manager:   SDL_GAMECONTROLLERCONFIG_FILE points at our mapping [LIVE]"
    else
        echo "  user-manager:   SDL_GAMECONTROLLERCONFIG_FILE not set to our mapping"
        echo "                  (log out/in, or systemctl --user import-environment)"
    fi

    if pgrep -x steam >/dev/null 2>&1; then
        echo "  steam:          running — restart it to pick up mapping changes"
    else
        echo "  steam:          not running"
    fi
}

case "$CMD" in
    install)   cmd_install ;;
    uninstall) cmd_uninstall ;;
    status)    cmd_status ;;
esac
