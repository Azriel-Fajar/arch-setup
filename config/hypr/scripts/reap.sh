#!/usr/bin/env bash
# Reaper: when an app's last window closes, give it GRACE seconds to save its state, then
# ask it to quit (SIGTERM, so Chrome/Discord/etc. shut down cleanly and save the session).
# This frees the RAM that background/tray mode would otherwise keep.
# Never reaps: apps in KEEP, or apps that still hold an audio stream (music, calls).
# Log: $XDG_RUNTIME_DIR/reap.log.  Pause it with: touch ~/.config/hypr/scripts/reap.off
GRACE=${REAP_GRACE:-8}
# comm names (as in /proc/PID/comm) that must keep running with no window
KEEP='^(Hyprland|qs|quickshell|thunar|Thunar|steam|steamwebhelper|qbittorrent|transmission.*|syncthing|keepassxc|bluetoothd|polkit.*|xdg-.*|dunst|mako|udiskie|wl-paste|wl-copy|fcitx.*|ibus.*)$'
OFF="$(dirname "$0")/reap.off"
LOG="$XDG_RUNTIME_DIR/reap.log"

declare -A PIDOF   # window address -> pid

refresh() {
    PIDOF=()
    local a p
    while read -r a p; do PIDOF[$a]=$p; done < <(hyprctl clients -j | jq -r '.[] | "\(.address) \(.pid)"')
}

descendants() {  # pid and all its children
    local p=$1 c
    echo "$p"
    for c in $(pgrep -P "$p" 2>/dev/null); do descendants "$c"; done
}

plays_audio() {  # does pid or any child own a live audio stream?
    local sinks p
    sinks=$(pactl list sink-inputs 2>/dev/null) || return 1
    for p in $(descendants "$1"); do
        grep -q "application.process.id = \"$p\"" <<< "$sinks" && return 0
    done
    return 1
}

reap() {  # pid
    local pid=$1 comm
    sleep "$GRACE"
    [ -d "/proc/$pid" ] || return
    [ -e "$OFF" ] && return
    comm=$(cat "/proc/$pid/comm" 2>/dev/null)
    [[ "$comm" =~ $KEEP ]] && return
    # app opened a new window meanwhile: leave it alone
    hyprctl clients -j | jq -e --argjson p "$pid" 'any(.[]; .pid == $p)' > /dev/null && return
    if plays_audio "$pid"; then echo "$(date +%T) keep $comm ($pid): audio" >> "$LOG"; return; fi
    echo "$(date +%T) TERM $comm ($pid)" >> "$LOG"
    kill -TERM "$pid" 2>/dev/null
    sleep 20
    [ -d "/proc/$pid" ] && echo "$(date +%T) $comm ($pid) still alive after 20s, left running (saving?)" >> "$LOG"
}

refresh
S="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock"
socat -u "UNIX-CONNECT:$S" - | while IFS= read -r line; do
    case $line in
        openwindow\>\>*) ( sleep 0.5; ) ; refresh ;;
        closewindow\>\>*)
            a="0x${line#*>>}"
            pid=${PIDOF[$a]:-}
            [ -n "$pid" ] && { reap "$pid" & }
            ;;
    esac
done
