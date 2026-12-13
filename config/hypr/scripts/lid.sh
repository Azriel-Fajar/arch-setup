#!/usr/bin/env bash
# Mac-like smart & power-efficient lid handler for Hyprland.
#   close: locks screen, turns off eDP-1, pauses mpvpaper, switches to power-saver,
#          keeps Wi-Fi & real background work running (AI prompts, builds, downloads, audio),
#          ignores idle browser/app pings, and auto-suspends once work finishes
#          (2 min idle on battery / 10 min idle on AC, max 30 min cap on battery, or battery <= 15%).
#          If an external monitor is connected, enters clamshell mode (only eDP-1 turns off).
#   open:  cancels the watcher, turns eDP-1 back on, resumes mpvpaper, and restores power profile.

set -u

RUNTIME="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
PIDFILE="$RUNTIME/lid-watch.pid"
PROFILE_FILE="$RUNTIME/lid-prev-profile"
LOGFILE="$RUNTIME/lid.log"
LID_STATE="/proc/acpi/button/lid/LID/state"

INTERVAL=15              # seconds per activity check
NET_SUSTAINED_B=65536    # >= 64 KB / 15s for 2 consecutive ticks -> active (ignores 1-tick idle pings)
NET_BURST_B=262144       # >= 256 KB / 15s in a single tick -> active immediately (download / AI stream)
CPU_PCT_MIN=20           # >= 20% total CPU busy over 15s -> active
IDLE_BAT_TICKS=8         # 8 * 15s = 2 minutes idle on battery -> suspend
IDLE_AC_TICKS=40         # 40 * 15s = 10 minutes idle on AC -> suspend
MAX_BAT_TICKS=120        # 120 * 15s = 30 minutes max stay-awake on battery (safety cap)
BAT_CRIT_PCT=15          # immediate suspend on battery <= 15%

# Foreground/CLI background jobs that should always keep the laptop awake until finished
WORK_PROCS='^(pacman|yay|paru|makepkg|cargo|rustc|gcc|g\+\+|clang|make|cmake|ninja|ffmpeg|rsync|scp|wget|aria2c|yt-dlp)$'

log() {
    printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" >> "$LOGFILE"
}

stop_watcher() {
    if [ -f "$PIDFILE" ]; then
        local pid
        pid=$(cat "$PIDFILE" 2>/dev/null || true)
        if [ -n "${pid:-}" ] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
        fi
        rm -f "$PIDFILE"
    fi
}

has_external_monitor() {
    local count
    count=$(hyprctl monitors 2>/dev/null | grep '^Monitor ' | grep -vc '^Monitor eDP-1 ' || true)
    [ "${count:-0}" -gt 0 ]
}

lid_is_closed() {
    [ -r "$LID_STATE" ] && grep -qi 'closed' "$LID_STATE"
}

read_net_bytes() {
    local total=0 f val
    for f in /sys/class/net/*/statistics/rx_bytes /sys/class/net/*/statistics/tx_bytes; do
        case "$f" in
            */lo/*) continue ;;
        esac
        [ -r "$f" ] || continue
        read -r val < "$f" 2>/dev/null || val=0
        total=$((total + val))
    done
    printf '%s\n' "$total"
}

read_cpu_times() {
    awk '/^cpu / {
        busy = $2 + $3 + $4 + $7 + $8 + $9
        total = busy + $5 + $6
        print busy, total
        exit
    }' /proc/stat
}

audio_is_playing() {
    grep -q 'state: RUNNING' /proc/asound/card*/pcm*/sub*/status 2>/dev/null
}

active_work_proc() {
    pgrep -x "$WORK_PROCS" >/dev/null 2>&1
}

watch_idle() {
    local idle_ticks=0
    local bat_ticks=0
    local net_streak=0
    local prev_net curr_net d_net
    local prev_busy prev_total curr_busy curr_total d_busy d_total cpu_pct
    local ac bat_pct limit active reason

    prev_net=$(read_net_bytes)
    read -r prev_busy prev_total < <(read_cpu_times)

    log "watcher started (pid $$)"

    while true; do
        sleep "$INTERVAL"

        if ! lid_is_closed; then
            log "lid opened externally, stopping watcher"
            rm -f "$PIDFILE"
            exit 0
        fi

        ac=0
        [ -r /sys/class/power_supply/AC/online ] && read -r ac < /sys/class/power_supply/AC/online
        bat_pct=100
        [ -r /sys/class/power_supply/BAT0/capacity ] && read -r bat_pct < /sys/class/power_supply/BAT0/capacity

        if [ "$ac" -eq 0 ]; then
            bat_ticks=$((bat_ticks + 1))
            if [ "$bat_pct" -le "$BAT_CRIT_PCT" ]; then
                log "battery critical (${bat_pct}%), suspending"
                rm -f "$PIDFILE"
                systemctl suspend
                exit 0
            fi
            if [ "$bat_ticks" -ge "$MAX_BAT_TICKS" ]; then
                log "battery stay-awake cap reached (${bat_ticks} ticks, bat=${bat_pct}%), suspending"
                rm -f "$PIDFILE"
                systemctl suspend
                exit 0
            fi
        else
            bat_ticks=0
        fi

        curr_net=$(read_net_bytes)
        d_net=$((curr_net - prev_net))
        [ "$d_net" -lt 0 ] && d_net=0
        prev_net=$curr_net

        read -r curr_busy curr_total < <(read_cpu_times)
        d_busy=$((curr_busy - prev_busy))
        d_total=$((curr_total - prev_total))
        prev_busy=$curr_busy
        prev_total=$curr_total
        if [ "$d_total" -gt 0 ]; then
            cpu_pct=$(( (d_busy * 100) / d_total ))
        else
            cpu_pct=0
        fi

        if [ "$d_net" -ge "$NET_SUSTAINED_B" ]; then
            net_streak=$((net_streak + 1))
        else
            net_streak=0
        fi

        active=0
        reason=""
        if [ "$d_net" -ge "$NET_BURST_B" ]; then
            active=1; reason="net_burst=${d_net}B"
        elif [ "$net_streak" -ge 2 ]; then
            active=1; reason="net_sustained=${d_net}B"
        elif [ "$cpu_pct" -ge "$CPU_PCT_MIN" ]; then
            active=1; reason="cpu=${cpu_pct}%"
        elif active_work_proc; then
            active=1; reason="work_proc"
        elif audio_is_playing; then
            active=1; reason="audio"
        fi

        if [ "$active" -eq 1 ]; then
            if [ "$idle_ticks" -gt 0 ]; then
                log "activity resumed ($reason), reset idle counter"
            fi
            idle_ticks=0
        else
            idle_ticks=$((idle_ticks + 1))
            limit=$IDLE_BAT_TICKS
            [ "$ac" -eq 1 ] && limit=$IDLE_AC_TICKS
            if [ "$idle_ticks" -ge "$limit" ]; then
                log "idle limit reached (${idle_ticks}/${limit}, ac=${ac}, bat=${bat_pct}%), suspending"
                rm -f "$PIDFILE"
                systemctl suspend
                exit 0
            fi
        fi
    done
}

on_close() {
    stop_watcher

    if has_external_monitor; then
        log "lid closed (external monitor active -> clamshell mode)"
        hyprctl dispatch dpms off eDP-1 >/dev/null 2>&1 || true
        exit 0
    fi

    log "lid closed -> lock, dpms off, power-saver, smart stay-awake"

    if ! pidof hyprlock >/dev/null 2>&1; then
        hyprlock >/dev/null 2>&1 &
        sleep 0.4
    fi
    hyprctl dispatch dpms off eDP-1 >/dev/null 2>&1 || true
    pkill -STOP mpvpaper 2>/dev/null || true

    if command -v powerprofilesctl >/dev/null 2>&1; then
        if [ ! -f "$PROFILE_FILE" ]; then
            powerprofilesctl get > "$PROFILE_FILE" 2>/dev/null || true
        fi
        powerprofilesctl set power-saver >/dev/null 2>&1 || true
    fi

    watch_idle >/dev/null 2>&1 &
    echo $! > "$PIDFILE"
}

on_open() {
    stop_watcher
    log "lid opened -> dpms on, restore power profile"

    hyprctl dispatch dpms on eDP-1 >/dev/null 2>&1 || true
    pkill -CONT mpvpaper 2>/dev/null || true

    if [ -f "$PROFILE_FILE" ] && command -v powerprofilesctl >/dev/null 2>&1; then
        local prev
        prev=$(cat "$PROFILE_FILE" 2>/dev/null || true)
        [ -n "${prev:-}" ] && powerprofilesctl set "$prev" >/dev/null 2>&1 || true
        rm -f "$PROFILE_FILE"
    fi
}

case "${1:-}" in
    close) on_close ;;
    open)  on_open ;;
    *)
        echo "Usage: $0 {close|open}" >&2
        exit 1
        ;;
esac
