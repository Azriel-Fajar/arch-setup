#!/usr/bin/env bash
# Toggle Hyprland visual eco-mode (paired with Power Saver):
#   eco-mode.sh on  -> stops mpvpaper (falls back to static wallpaper), disables blur & shadow, enables VFR
#   eco-mode.sh off -> restores blur & shadow, and restarts live wallpaper if it was active before eco-mode
set -euo pipefail

RUNTIME="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
FLAG="$RUNTIME/eco-was-livewall"
ACTIVE="$RUNTIME/eco-mode-active"
LIVEWALL="$HOME/.config/hypr/scripts/livewall.sh"

case "${1:-}" in
on)
    if pgrep -x mpvpaper >/dev/null 2>&1; then
        touch "$FLAG"
        pkill -x mpvpaper 2>/dev/null || true
        : > "${XDG_CACHE_HOME:-$HOME/.cache}/livewall-glass"
    fi
    touch "$ACTIVE"
    hyprctl --batch "keyword decoration:blur:enabled false ; keyword decoration:shadow:enabled false ; keyword misc:vfr true" >/dev/null 2>&1 || true
    ;;
off)
    rm -f "$ACTIVE"
    hyprctl --batch "keyword decoration:blur:enabled true ; keyword decoration:shadow:enabled true" >/dev/null 2>&1 || true
    if [ -f "$FLAG" ]; then
        rm -f "$FLAG"
        [ -x "$LIVEWALL" ] && "$LIVEWALL" --restore >/dev/null 2>&1 &
    fi
    ;;
*)
    echo "usage: $(basename "$0") on|off" >&2
    exit 1
    ;;
esac
