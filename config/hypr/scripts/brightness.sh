#!/usr/bin/env bash
# Smart backlight control with ultra-dim steps before display turns off.
# Usage: brightness.sh up | down | set <0..1>
set -euo pipefail

# device,class,current,percent,max
IFS=, read -r _ _ CUR _ MAX < <(brightnessctl -m 2>/dev/null) || exit 0
[ "${MAX:-0}" -gt 0 ] || exit 0

# Minimum raw brightness (~0.025% of max, at least 5 on 19393-step Intel backlight) — ultra dim, never black/off
MIN=$(( MAX / 4000 ))
[ "$MIN" -lt 4 ] && MIN=4

# Ordered stops (raw values): ultra-dim zone -> fine low zone -> normal 10% steps
STOPS=(
    "$MIN"
    "$(( MAX / 1000 ))"     # 0.1%
    "$(( MAX / 400 ))"      # 0.25%
    "$(( MAX / 200 ))"      # 0.5%
    "$(( MAX / 100 ))"      # 1%
    "$(( MAX * 2 / 100 ))"  # 2%
    "$(( MAX * 5 / 100 ))"  # 5%
    "$(( MAX * 10 / 100 ))" # 10%
    "$(( MAX * 20 / 100 ))"
    "$(( MAX * 30 / 100 ))"
    "$(( MAX * 40 / 100 ))"
    "$(( MAX * 50 / 100 ))"
    "$(( MAX * 60 / 100 ))"
    "$(( MAX * 70 / 100 ))"
    "$(( MAX * 80 / 100 ))"
    "$(( MAX * 90 / 100 ))"
    "$MAX"
)

case "${1:-}" in
up)
    TARGET=$MAX
    for s in "${STOPS[@]}"; do
        if [ "$s" -gt "$CUR" ]; then
            TARGET=$s
            break
        fi
    done
    brightnessctl -q set "$TARGET"
    ;;
down)
    TARGET=$MIN
    for s in "${STOPS[@]}"; do
        if [ "$s" -lt "$CUR" ]; then
            TARGET=$s
        else
            break
        fi
    done
    brightnessctl -q set "$TARGET"
    ;;
set)
    # Slider value 0..1 with gentle perceptual curve (v^2.2) down to MIN raw
    VAL="${2:-0.5}"
    TARGET=$(awk -v v="$VAL" -v mn="$MIN" -v mx="$MAX" 'BEGIN {
        if (v <= 0) { print mn; exit }
        if (v >= 1) { print mx; exit }
        r = int(mn + (mx - mn) * (v ^ 2.2) + 0.5);
        if (r < mn) r = mn;
        if (r > mx) r = mx;
        print r;
    }')
    brightnessctl -q set "$TARGET"
    ;;
get)
    # Inverse of v^2.2 curve so slider position matches perceived brightness
    awk -v cur="$CUR" -v mn="$MIN" -v mx="$MAX" 'BEGIN {
        if (cur <= mn) { printf "0.000\n"; exit }
        if (cur >= mx) { printf "1.000\n"; exit }
        v = ((cur - mn) / (mx - mn)) ^ (1.0 / 2.2);
        printf "%.4f\n", v;
    }'
    ;;
*)
    echo "usage: $(basename "$0") up|down|set <0..1>|get" >&2
    exit 1
    ;;
esac
