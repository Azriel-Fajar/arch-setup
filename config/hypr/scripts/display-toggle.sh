#!/usr/bin/env bash
# Toggle external display between mirror and extend, or reset to monitors.lua.
# Usage: display-toggle.sh mirror|extend|reset
set -euo pipefail

INTERNAL=eDP-1
# Loaded by hyprland.lua so mirror/extend survive `hyprctl reload` (e.g. wallpaper.sh)
OVERRIDE=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr-display-override.lua

# apply '<hl.monitor spec fields>'
apply() { echo "hl.monitor({ $1 })" > "$OVERRIDE"; hyprctl eval "$(cat "$OVERRIDE")" > /dev/null; }

notify() { command -v notify-send >/dev/null && notify-send -t 2500 "Display" "$1" || echo "$1"; }

external() {
    hyprctl -j monitors all \
        | jq -r --arg int "$INTERNAL" '.[] | select(.name != $int) | .name' \
        | head -1
}

case "${1:-}" in
mirror)
    EXT=$(external)
    [ -z "$EXT" ] && { notify "No external display connected"; exit 0; }
    apply "output = '$EXT', mode = 'preferred', position = '0x0', scale = 1, mirror = '$INTERNAL'"
    # Reload turns the internal panel back on if "external" had disabled it.
    hyprctl reload >/dev/null
    notify "Mirroring $INTERNAL to $EXT"
    ;;
extend)
    EXT=$(external)
    [ -z "$EXT" ] && { notify "No external display connected"; exit 0; }
    # Place external to the right of the internal panel.
    WIDTH=$(hyprctl -j monitors all | jq -r --arg int "$INTERNAL" \
        '.[] | select(.name == $int) | .width')
    # Skip when already extended: no reload, no flicker on the external display.
    MIRRORED=$(hyprctl -j monitors all | jq -r --arg ext "$EXT" '.[] | select(.name == $ext) | .mirrorOf')
    # A display turned off by internal/external also reports mirrorOf "none".
    OFF=$(hyprctl -j monitors all | jq 'any(.[]; .disabled)')
    [ "$MIRRORED" = "none" ] && [ "$OFF" = "false" ] && { notify "Already extended"; exit 0; }
    apply "output = '$EXT', mode = '1920x1080@60', position = '${WIDTH}x0', scale = 1"
    # eval alone doesn't drop an active mirror; reload (override file is kept) does.
    hyprctl reload
    notify "Extending to $EXT (right of $INTERNAL)"
    ;;
internal)
    EXT=$(external)
    if [ -n "$EXT" ]; then
        cat > "$OVERRIDE" <<EOF
hl.monitor({ output = '$INTERNAL', mode = 'preferred', position = '0x0', scale = 1 })
hl.monitor({ output = '$EXT', disabled = true })
EOF
        hyprctl reload >/dev/null
    fi
    notify "PC screen only ($INTERNAL)"
    ;;
external)
    EXT=$(external)
    [ -z "$EXT" ] && { notify "No external display connected"; exit 0; }
    cat > "$OVERRIDE" <<EOF
hl.monitor({ output = '$EXT', mode = 'preferred', position = '0x0', scale = 1 })
hl.monitor({ output = '$INTERNAL', disabled = true })
EOF
    hyprctl reload >/dev/null
    notify "Second screen only ($EXT)"
    ;;
reset)
    rm -f "$OVERRIDE"
    hyprctl reload
    notify "Reloaded monitors.lua"
    ;;
*)
    echo "usage: $(basename "$0") mirror|extend|internal|external|reset" >&2
    exit 1
    ;;
esac
