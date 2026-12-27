#!/usr/bin/env bash
# Windows-style stacking: every window floats, so the clicked window always comes
# to the front. "Maximized" is a floating window sized to the work area (a real
# Hyprland maximize would stay above the other floats).
#   winctl.sh daemon          event loop: place new windows (remembered state or
#                             cascaded default), remember state per app on close
#   winctl.sh max             maximize <-> restore active window
#   winctl.sh up              maximize active window
#   winctl.sh down            restore if maximized/snapped, else minimize
#   winctl.sh snap l|r|tl|tr|bl|br   snap active window to a half or quarter
#   winctl.sh desk up|down    bring back hidden windows (fails if there are none) / show desktop (3-finger swipes)
#   winctl.sh focus ADDR WS   focus a window, workspace switch without animation (Alt+Tab)
RUN="$XDG_RUNTIME_DIR/hypr-winctl"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/hypr/winstate.json"
RESTORE="$RUN/restore.json"   # address -> geometry before maximize/snap
CACHE="$RUN/clients.json"     # address -> last seen window (closed windows are gone from hyprctl)
# Dialogs/prompts keep their own size and are never remembered
SKIP='^(xdg-desktop-portal.*|polkit-gnome.*|.*polkit.*|pinentry.*|gcr-prompter|hyprland-share-picker)$'
MIN_W=500 MIN_H=350
STEP=32   # cascade offset

mkdir -p "$RUN" "${STATE%/*}"

# Hyprland 0.55+ is driven in Lua: `hyprctl dispatch` takes hl.dsp.* expressions, the old strings fail
dsp() { hyprctl dispatch "$1" > /dev/null; }
lua() { hyprctl eval "$1" > /dev/null; }
[ -s "$STATE" ] || echo '{}' > "$STATE"
[ -s "$RESTORE" ] || echo '{}' > "$RESTORE"
[ -s "$CACHE" ] || echo '{}' > "$CACHE"

# Content box on monitor $1 as "x y w h": the monitor minus reserved space, outer gaps,
# border and the hyprbars title bar. A maximized window fills exactly this box (callers
# pass $2 = max for it; the menu bar stays visible, so it's the same box).
workarea() {
    local out
    # one hyprctl + one jq; the bar height comes last: without hyprbars its reply isn't JSON (28 then)
    out=$(hyprctl --batch -j 'monitors ; getoption general:gaps_out ; getoption general:border_size ; getoption plugin:hyprbars:bar_height' 2>/dev/null |
        jq -nr --argjson id "$1" 'input as $mons | input as $gaps | input as $bs | (try input catch {}) as $bar |
        ($gaps | .css // .custom // (.int | tostring) | split(" ")[0]) as $g | ($bs.int // 2) as $b | ($bar.int // 28) as $t |
        $mons[] | select(.id == $id) | .scale as $s | .reserved as $r |
        (if .transform % 2 == 1 then [.height, .width] else [.width, .height] end | map(. / $s | floor)) as [$w, $h] |
        "\($r[1]) \(.x) \(.y) \($w) \($h) \($r[0]) \($r[2]) \($r[3]) \($g) \($b) \($t)"')
    [ -z "$out" ] && return
    local rt x y w h rl rr rb g b t
    read -r rt x y w h rl rr rb g b t <<< "$out"
    echo "$((x + rl + g + b)) $((y + rt + g + b + t)) $((w - rl - rr - 2 * g - 2 * b)) $((h - rt - rb - 2 * g - 2 * b - t))"
}

# Liquid glass only on floating windows that aren't maximized or fullscreen
glass() {  # addr on|off
    local sign=-
    [ "$2" = on ] && sign=+
    dsp "hl.dsp.window.tag({ tag = '${sign}hyprglass_enabled', window = 'address:$1' })"
}

# Tuck MacShell's Dock on the monitor whose focused window is maximized (menu bar stays)
bar_sync() {
    local j a x y w h mon fs fl name want="" mx my mw mh
    j=$(hyprctl activewindow -j)
    a=$(jq -r '.address // empty' <<< "$j")
    if [ -n "$a" ]; then
        read -r x y w h mon fs fl < <(jq -r '"\(.at[0]) \(.at[1]) \(.size[0]) \(.size[1]) \(.monitor) \(.fullscreen) \(.floating)"' <<< "$j")
        if [ "$fl" = true ] && [ "$fs" = 0 ]; then
            read -r mx my mw mh < <(workarea "$mon" max)
            # maximized, or snapped to a half (full height, flush with the left or right edge): both reach the Dock's strip
            if [ -n "$mx" ] && { is_max "$x" "$y" "$w" "$h" "$mx" "$my" "$mw" "$mh" ||
                { near "$y" "$my" && near "$((y + h))" "$((my + mh))" && { near "$x" "$mx" || near "$((x + w))" "$((mx + mw))"; }; }; }; then
                want=$(hyprctl monitors -j | jq -r --argjson id "$mon" '.[] | select(.id == $id) | .name')
            fi
        fi
    fi
    [ "$want" = "$(cat "$RUN/bar" 2>/dev/null)" ] && return
    echo "$want" > "$RUN/bar"
    local on
    for name in $(hyprctl monitors -j | jq -r '.[].name'); do
        on=$([ "$name" = "$want" ] && echo true || echo false)
        # the Dock tucks away and still pops up at the bottom edge
        qs -c MacShell ipc call dock hide "$name" "$on" > /dev/null 2>&1 &
    done
}

client() { hyprctl clients -j | jq -c --arg a "$1" '.[] | select(.address == $a)'; }

setgeom() {  # addr x y w h [max]
    lua "hl.dispatch(hl.dsp.window.resize({ x = $4, y = $5, window = 'address:$1' }));
         hl.dispatch(hl.dsp.window.move({ x = $2, y = $3, window = 'address:$1' }))"
    glass "$1" "$([ "${6:-}" = max ] && echo off || echo on)"
    snapshot  # a close right after this must see the new geometry
}

near() { local d=$(($1 - $2)); [ "${d#-}" -le "${3:-6}" ]; }

is_max() {  # x y w h  wx wy ww wh
    near "$1" "$5" && near "$2" "$6" && near "$3" "$7" && near "$4" "$8"
}

restore_get() { jq -r --arg a "$1" '.[$a] // empty | "\(.[0]) \(.[1]) \(.[2]) \(.[3])"' "$RESTORE"; }
restore_set() {  # addr x y w h
    jq --arg a "$1" --argjson g "[$2,$3,$4,$5]" '.[$a] = $g' "$RESTORE" > "$RESTORE.tmp" && mv "$RESTORE.tmp" "$RESTORE"
}
restore_del() { jq --arg a "$1" 'del(.[$a])' "$RESTORE" > "$RESTORE.tmp" && mv "$RESTORE.tmp" "$RESTORE"; }

# Active window as shell vars: A X Y W H MON FS FLOAT; work area WX WY WW WH; maximized box MX MY MW MH
load_active() {
    local j
    j=$(hyprctl activewindow -j)
    read -r A X Y W H MON FS FLOAT < <(jq -r 'select(.address) | "\(.address) \(.at[0]) \(.at[1]) \(.size[0]) \(.size[1]) \(.monitor) \(.fullscreen) \(.floating)"' <<< "$j")
    [ -n "$A" ] || exit 0
    if [ "$FS" != 0 ]; then dsp "hl.dsp.window.fullscreen_state({ internal = 0, client = 0, action = 'set' })"; fi
    if [ "$FLOAT" != true ]; then dsp "hl.dsp.window.float({ action = 'set', window = 'address:$A' })"; fi
    read -r WX WY WW WH < <(workarea "$MON")
    MX=$WX MY=$WY MW=$WW MH=$WH  # same box, see workarea
}
active_is_max() { is_max "$X" "$Y" "$W" "$H" "$MX" "$MY" "$MW" "$MH"; }

maximize() {
    active_is_max && return
    [ -n "$(restore_get "$A")" ] || restore_set "$A" "$X" "$Y" "$W" "$H"
    setgeom "$A" "$MX" "$MY" "$MW" "$MH" max
}

restore() {
    local g
    g=$(restore_get "$A")
    if [ -z "$g" ]; then  # never had a normal size: default box, centered
        local w=$((WW * 60 / 100)) h=$((WH * 65 / 100))
        g="$((WX + (WW - w) / 2)) $((WY + (WH - h) / 2)) $w $h"
    fi
    restore_del "$A"
    setgeom "$A" $g
}

# Window geometry "x y w h" for snap zone $1 (l r tl tr bl br max) on monitor $2 ($3 = its work area, if known)
snap_geom() {
    local wx wy ww wh bs gap bar half hh
    [ "$1" = max ] && { workarea "$2" max; return; }
    read -r wx wy ww wh < <([ -n "$3" ] && echo "$3" || workarea "$2")
    read -r bs gap bar < <(hyprctl --batch -j 'getoption general:border_size ; getoption general:gaps_out ; getoption plugin:hyprbars:bar_height' 2>/dev/null |
        jq -nr 'input as $bs | input as $gaps | (try input catch {}) as $bar |
        "\($bs.int // 2) \($gaps | .css // .custom // (.int | tostring) | split(" ")[0]) \($bar.int // 28)"')
    half=$(((ww - 2 * bs - gap) / 2))
    hh=$(((wh - 2 * bs - gap - bar) / 2))  # quarter height: the lower window has its own title bar
    case $1 in
        l)  echo "$wx $wy $half $wh" ;;
        r)  echo "$((wx + ww - half)) $wy $half $wh" ;;
        tl) echo "$wx $wy $half $hh" ;;
        tr) echo "$((wx + ww - half)) $wy $half $hh" ;;
        bl) echo "$wx $((wy + wh - hh)) $half $hh" ;;
        br) echo "$((wx + ww - half)) $((wy + wh - hh)) $half $hh" ;;
    esac
}

snap() {
    active_is_max || [ -n "$(restore_get "$A")" ] || restore_set "$A" "$X" "$Y" "$W" "$H"
    setgeom "$A" $(snap_geom "$1" "$MON" "$WX $WY $WW $WH")
}

# ---- drag snap (Windows Aero Snap) ------------------------------------------
# Hyprland has no drag-end event and eats the button during a drag, so the daemon reads the
# left button from libinput (needs libinput-tools and the user in the `input` group).
# A window dropped with the cursor at a screen edge snaps: side = half, corner = quarter,
# top = maximize, bottom corners = quarter. While dragging, MacShell previews the spot.
cursor() { hyprctl cursorpos -j | jq -r '"\(.x | floor) \(.y | floor)"'; }
mon_boxes() {  # "id x y w h" per monitor, logical size
    hyprctl monitors -j | jq -r '.[] | .scale as $s |
        (if .transform % 2 == 1 then [.height, .width] else [.width, .height] end | map(. / $s | floor)) as [$w, $h] |
        "\(.id) \(.x) \(.y) \($w) \($h)"'
}

# Snap zone under cursor $1 $2 as "zone monitor-id" (nothing away from the edges); $3 = mon_boxes
zone_at() {
    local cx=$1 cy=$2 id mx my mw mh e=12 z=""
    while read -r id mx my mw mh; do
        [ "$cx" -ge "$mx" ] && [ "$cx" -lt $((mx + mw)) ] && [ "$cy" -ge "$my" ] && [ "$cy" -lt $((my + mh)) ] || continue
        local up=0 lo=0 lq=0 rq=0
        [ "$cy" -lt $((my + mh / 4)) ] && up=1
        [ "$cy" -ge $((my + mh - mh / 4)) ] && lo=1
        [ "$cx" -lt $((mx + mw / 4)) ] && lq=1
        [ "$cx" -ge $((mx + mw - mw / 4)) ] && rq=1
        if   [ $((cx - mx)) -le $e ]; then           z=l; [ $up = 1 ] && z=tl; [ $lo = 1 ] && z=bl
        elif [ $((mx + mw - 1 - cx)) -le $e ]; then  z=r; [ $up = 1 ] && z=tr; [ $lo = 1 ] && z=br
        elif [ $((cy - my)) -le $e ]; then           z=max; [ $lq = 1 ] && z=tl; [ $rq = 1 ] && z=tr
        elif [ $((my + mh - 1 - cy)) -le $e ]; then  [ $lq = 1 ] && z=bl; [ $rq = 1 ] && z=br
        fi
        [ -n "$z" ] && echo "$z $id"
        return
    done <<< "$3"
}

press() {
    hyprctl activewindow -j | jq -r '"\(.address) \(.at[0]) \(.at[1]) \(.size[0]) \(.size[1])"' > "$RUN/press"
}

# Runs while the button is held: show the frame the dragged window would snap to
preview_loop() {
    local pa px py mons bs bar cx cy z last="" ax ay x y w h
    read -r pa px py _ _ < "$RUN/press" 2>/dev/null || return
    mons=$(mon_boxes)
    bs=$(hyprctl getoption general:border_size -j | jq '.int // 2')
    bar=$(hyprctl getoption plugin:hyprbars:bar_height -j 2>/dev/null | jq '.int // 28' 2>/dev/null || echo 28)
    while sleep 0.05; do
        read -r cx cy < <(cursor)
        z=$(zone_at "$cx" "$cy" "$mons")
        if [ -n "$z" ] && [ "$z" != "$last" ]; then
            # only for a window that's really being dragged
            read -r ax ay < <(hyprctl activewindow -j | jq -r --arg a "$pa" 'select(.address == $a) | "\(.at[0]) \(.at[1])"')
            { [ -z "$ax" ] || { near "$ax" "$px" 10 && near "$ay" "$py" 10; }; } && continue
            read -r x y w h < <(snap_geom $z)
            touch "$RUN/preview"
            qs -c MacShell ipc call snap place $((x - bs)) $((y - bs - bar)) $((w + 2 * bs)) $((h + 2 * bs + bar)) > /dev/null 2>&1
        elif [ -z "$z" ] && [ -n "$last" ]; then
            qs -c MacShell ipc call snap hide > /dev/null 2>&1
        fi
        last=$z
    done
}

dragend() {
    local pa px py pw ph a x y w h cx cy zone
    read -r pa px py pw ph < "$RUN/press" 2>/dev/null || return 0
    rm -f "$RUN/press"
    read -r a x y w h < <(hyprctl activewindow -j | jq -r '"\(.address) \(.at[0]) \(.at[1]) \(.size[0]) \(.size[1])"')
    # same window, same size (a resize isn't a move), and it actually moved
    [ -n "$a" ] && [ "$a" = "$pa" ] && [ "$w" = "$pw" ] && [ "$h" = "$ph" ] || return 0
    near "$x" "$px" 10 && near "$y" "$py" 10 && return 0
    read -r cx cy < <(cursor)
    read -r zone _ < <(zone_at "$cx" "$cy" "$(mon_boxes)")
    [ -z "$zone" ] && return 0
    load_active
    if [ "$zone" = max ]; then maximize; else snap "$zone"; fi
    bar_sync
}

# ---- daemon -----------------------------------------------------------------

snapshot() {
    hyprctl clients -j | jq -c --slurpfile old "$CACHE" '
        $old[0] + (map({key: .address, value: {c: .initialClass, at, size, floating, fullscreen, monitor}}) | from_entries)' \
        > "$CACHE.tmp" && mv "$CACHE.tmp" "$CACHE"
}

placeable() {  # class floating fullscreen w h
    [ -n "$1" ] && [ "$2" = true ] && [ "$3" = 0 ] && [ "$4" -ge $MIN_W ] && [ "$5" -ge $MIN_H ] && ! [[ $1 =~ $SKIP ]]
}

on_open() {
    local a=$1 j c x y w h mon fs fl ws wx wy ww wh saved i=0
    restore_del "$a"  # Hyprland reuses addresses
    j=$(client "$a")
    [ -z "$j" ] && return
    read -r c x y w h mon fs fl ws < <(jq -r '"\(.initialClass) \(.at[0]) \(.at[1]) \(.size[0]) \(.size[1]) \(.monitor) \(.fullscreen) \(.floating) \(.workspace.id)"' <<< "$j")
    placeable "$c" "$fl" "$fs" "$w" "$h" || { [ "$fl" = true ] && glass "$a" on; return; }
    read -r wx wy ww wh < <(workarea "$mon")
    local mx my mw mh
    read -r mx my mw mh < <(workarea "$mon" max)

    # saved coordinates are relative to the maximized box (doesn't move when the bar hides)
    saved=$(jq -c --arg c "$c" '.[$c] // empty' "$STATE")
    # another window of this app is already open: the remembered spot is taken, open centered (remembered size)
    if [ -n "$saved" ] && hyprctl clients -j | jq -e --arg a "$a" --arg c "$c" 'any(.[]; .address != $a and .initialClass == $c)' > /dev/null; then
        read -r w h < <(jq -r '(if .max then (.r // .g) else .g end) | "\(.[2]) \(.[3])"' <<< "$saved")
        [ "$w" -gt "$ww" ] && w=$ww
        [ "$h" -gt "$wh" ] && h=$wh
        x=$((wx + (ww - w) / 2)) y=$((wy + (wh - h) / 2))
    elif [ -n "$saved" ]; then
        read -r x y w h < <(jq -r '.g | "\(.[0]) \(.[1]) \(.[2]) \(.[3])"' <<< "$saved")
        x=$((x + mx)) y=$((y + my))
        if [ "$(jq -r '.max' <<< "$saved")" = true ]; then
            local r
            r=$(jq -r '.g as $g | (.r // $g) | "\(.[0]) \(.[1]) \(.[2]) \(.[3])"' <<< "$saved")
            read -r x y w h <<< "$r"
            restore_set "$a" $((x + mx)) $((y + my)) "$w" "$h"
            setgeom "$a" "$mx" "$my" "$mw" "$mh" max
            return
        fi
    elif [ $((w * 100 / ww)) -gt 95 ] || [ $((h * 100 / wh)) -gt 95 ] || [ $((w * 100 / ww)) -lt 30 ]; then
        w=$((ww * 60 / 100)) h=$((wh * 65 / 100))
        x=$((wx + (ww - w) / 2)) y=$((wy + (wh - h) / 2))
    else
        x=$((wx + (ww - w) / 2)) y=$((wy + (wh - h) / 2))
    fi

    # clamp into the work area
    [ "$w" -gt "$ww" ] && w=$ww
    [ "$h" -gt "$wh" ] && h=$wh
    [ "$x" -gt $((wx + ww - w)) ] && x=$((wx + ww - w))
    [ "$y" -gt $((wy + wh - h)) ] && y=$((wy + wh - h))
    [ "$x" -lt "$wx" ] && x=$wx
    [ "$y" -lt "$wy" ] && y=$wy

    # cascade: step down-right while another window on this workspace sits at the same spot
    local others
    others=$(hyprctl clients -j | jq -r --arg a "$a" --argjson ws "$ws" \
        '.[] | select(.address != $a and .workspace.id == $ws and .floating) | "\(.at[0]) \(.at[1])"')
    while [ $i -lt 20 ]; do
        local hit=0 ox oy
        while read -r ox oy; do
            [ -z "$ox" ] && continue
            if near "$ox" "$x" 10 && near "$oy" "$y" 10; then hit=1; break; fi
        done <<< "$others"
        [ $hit = 0 ] && break
        x=$((x + STEP)) y=$((y + STEP))
        if [ $((x + w)) -gt $((wx + ww)) ] || [ $((y + h)) -gt $((wy + wh)) ]; then
            x=$((wx + STEP * (i % 4))) y=$wy
        fi
        i=$((i + 1))
    done
    setgeom "$a" "$x" "$y" "$w" "$h"
}

on_close() {
    local a=$1 j c x y w h mon fs fl wx wy ww wh max=false r
    j=$(jq -c --arg a "$a" '.[$a] // empty' "$CACHE")
    [ -z "$j" ] && return
    read -r c x y w h mon fs fl < <(jq -r '"\(.c) \(.at[0]) \(.at[1]) \(.size[0]) \(.size[1]) \(.monitor) \(.fullscreen) \(.floating)"' <<< "$j")
    placeable "$c" "$fl" "$fs" "$w" "$h" || { restore_del "$a"; return; }
    read -r wx wy ww wh < <(workarea "$mon" max)
    [ -z "$wx" ] && return
    is_max "$x" "$y" "$w" "$h" "$wx" "$wy" "$ww" "$wh" && max=true
    r=$(jq -c --arg a "$a" --argjson wx "$wx" --argjson wy "$wy" '.[$a] // null | if . then [.[0]-$wx, .[1]-$wy, .[2], .[3]] else null end' "$RESTORE")
    jq --arg c "$c" --argjson g "[$((x - wx)),$((y - wy)),$w,$h]" --argjson m $max --argjson r "$r" \
        '.[$c] = {g: $g, max: $m, r: $r}' "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
    restore_del "$a"
}

# Once a second: refresh the snapshot and the Dock, but only when a window or monitor really changed.
# Titles and focus order are left out (spinners in a title change all the time).
poll() {
    local now last="" nap
    exec {nap}<> <(:)  # `read -t` on an empty pipe sleeps without starting a process
    while :; do
        read -rt 1 -u "$nap"
        now=$(hyprctl --batch -j 'clients ; activewindow ; monitors' | grep -vE '"(title|initialTitle|focusHistoryID)":')
        [ "$now" = "$last" ] && continue
        last=$now
        snapshot; bar_sync
    done
}

daemon() {
    exec 9> "$RUN/daemon.lock"
    flock -n 9 || exit 0
    local sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock" a mon wx wy ww wh

    # windows that were tiled before this ran: make them maximized floats
    hyprctl clients -j | jq -r '.[] | select(.floating == false and .fullscreen == 0 and (.workspace.name | startswith("special") | not)) | "\(.address) \(.monitor) \(.at[0]) \(.at[1]) \(.size[0]) \(.size[1])"' |
    while read -r a mon _ _ _ _; do
        dsp "hl.dsp.window.float({ action = 'set', window = 'address:$a' })"
        read -r wx wy ww wh < <(workarea "$mon" max)
        setgeom "$a" "$wx" "$wy" "$ww" "$wh" max
    done
    # glass for the floating windows that are already open
    hyprctl clients -j | jq -r '.[] | "\(.address) \(.monitor) \(.at[0]) \(.at[1]) \(.size[0]) \(.size[1]) \(.floating) \(.fullscreen)"' |
    while read -r a mon x y w h fl fs; do
        read -r wx wy ww wh < <(workarea "$mon" max)
        if [ "$fl" = true ] && [ "$fs" = 0 ] && ! is_max "$x" "$y" "$w" "$h" "$wx" "$wy" "$ww" "$wh"; then glass "$a" on; else glass "$a" off; fi
    done

    rm -f "$RUN/bar"
    snapshot; bar_sync
    # the poller also catches a maximized window dragged away (no event for that)
    (exec 9>&-; poll) &
    local poller=$!
    # left button press/release straight from the input devices, for drag snap
    (exec 9>&-; stdbuf -oL libinput debug-events --enable-tap --enable-drag 2>/dev/null |
        while read -r _ ev _ btn _ state _ _ n; do
            [ "$ev" = POINTER_BUTTON ] && [ "$btn" = BTN_LEFT ] || continue
            # seat count: touchpad and its button device both report; act on first press / last release
            case $state$n in
                pressed,1) press; preview_loop & prev=$! ;;
                released,0)
                    [ -n "$prev" ] && { kill "$prev"; wait "$prev"; } 2>/dev/null; prev=""
                    [ -f "$RUN/preview" ] && { rm -f "$RUN/preview"; qs -c MacShell ipc call snap hide > /dev/null 2>&1 & }
                    dragend ;;
            esac
        done) &
    local mouse=$!
    trap 'kill $poller $mouse 2>/dev/null' EXIT
    trap 'exit 0' TERM INT

    # Spotlight/rofi hold exclusive keyboard focus, so a workspace switch while they're open
    # keeps the old window focused, and closing them refocuses it: Hyprland jumps back to
    # its workspace. Detect that jump and switch back.
    local spot=0 moved=0 cur=0 jump=0 w
    socat -U - UNIX-CONNECT:"$sock" | while IFS= read -r line; do
        case $line in
            openlayer\>\>macspot | openlayer\>\>rofi)
                spot=1 moved=0 jump=0 cur=$(hyprctl activeworkspace -j | jq .id) ;;
            closelayer\>\>macspot | closelayer\>\>rofi) spot=0 ;;
            workspacev2\>\>*)
                w=${line#*>>}; w=${w%%,*}
                if [ "$spot" = 1 ]; then
                    if [ "$jump" != 0 ] && [ "$w" != "$jump" ]; then
                        focus "" "$jump" &
                        jump=0
                    else
                        [ "$w" != "$cur" ] && moved=1
                        cur=$w
                    fi
                fi ;;
            activewindowv2\>\>?*)
                if [ "$spot" = 1 ] && [ "$moved" = 1 ]; then
                    a=${line#*>>}
                    w=$(hyprctl clients -j | jq --arg a "0x$a" '.[] | select(.address == $a) | .workspace.id')
                    [ -n "$w" ] && [ "$w" != "$cur" ] && jump=$cur
                fi
                bar_sync ;;
            openwindow\>\>*)  a=${line#*>>}; on_open "0x${a%%,*}"; snapshot; bar_sync ;;
            closewindow\>\>*) a=${line#*>>}; on_close "0x$a"; bar_sync ;;
            activewindowv2\>\>*) bar_sync ;;
            changefloatingmode\>\>*)
                a=${line#*>>}
                glass "0x${a%%,*}" "$([ "${a##*,}" = 1 ] && echo on || echo off)" ;;
        esac
    done
}

# ---- Alt+Tab ----------------------------------------------------------------

# Switch to window $1 on workspace $2 without the workspace slide (MacShell's switcher calls this)
focus() {
    local a=$1 ws=$2 anim cmd=""
    # the configured workspaces animation, as an hl.animation() table to put back afterwards; ".enabled" skips the
    # capture while an overlapping call has it switched off, else the disabled state got saved as the "original"
    anim=$(hyprctl animations -j | jq -r '.[0][] | select(.name == "workspaces" and .overridden and .enabled) |
        "{ leaf = \"workspaces\", enabled = \(.enabled), speed = \(.speed), bezier = \"\(.bezier)\", style = \"\(.style)\" }"')
    [ -n "$anim" ] && cmd="hl.animation({ leaf = 'workspaces', enabled = false }); "
    [ "${ws:-0}" -gt 0 ] && cmd+="hl.dispatch(hl.dsp.focus({ workspace = '$ws' })); "
    [ -n "$a" ] && cmd+="hl.dispatch(hl.dsp.focus({ window = 'address:$a' })); hl.dispatch(hl.dsp.window.alter_zorder({ mode = 'top' }))"
    lua "$cmd"
    [ -n "$anim" ] && { sleep 0.3; lua "hl.animation($anim)"; }
}

# ---- show desktop / overview -----------------------------------------------

desk() {
    local ws flag a
    ws=$(hyprctl activeworkspace -j | jq .id)
    flag="$RUN/desk-$ws"
    case $1 in
        up)  # desktop shown: bring the windows back, then focus the last used one
            rm -f "$flag"
            local back cmd=""
            back=$(hyprctl clients -j | jq -r --arg w "special:desk$ws" '[.[] | select(.workspace.name == $w)] | sort_by(-.focusHistoryID)[].address')
            [ -z "$back" ] && return 1
            for a in $back; do cmd+="hl.dispatch(hl.dsp.window.move({ workspace = '$ws', follow = false, window = 'address:$a' })); "; done
            lua "${cmd}hl.dispatch(hl.dsp.focus({ window = 'address:$a' })); hl.dispatch(hl.dsp.window.alter_zorder({ mode = 'top' }))" ;;
        down)
            if [ -f "$RUN/overview" ]; then
                rm -f "$RUN/overview"; lua "hl.plugin.overview.close()"
            else  # show desktop: park this workspace's windows (the flag may be left over from an earlier time)
                local addrs
                addrs=$(hyprctl clients -j | jq -r --argjson w "$ws" '.[] | select(.workspace.id == $w) | .address')
                [ -z "$addrs" ] && return
                touch "$flag"
                for a in $addrs; do
                    dsp "hl.dsp.window.move({ workspace = 'special:desk$ws', follow = false, window = 'address:$a' })"
                done
            fi ;;
    esac
}

case $1 in
    daemon) daemon ;;
    max)    load_active; if active_is_max; then restore; else maximize; fi; bar_sync ;;
    up)     load_active; maximize; bar_sync ;;
    down)   load_active
            if active_is_max || [ -n "$(restore_get "$A")" ]; then restore
            else ~/.config/hypr/scripts/minimize.sh; fi
            bar_sync ;;
    snap)   load_active; snap "$2"; bar_sync ;;
    desk)   desk "$2" || exit 1; bar_sync ;;
    focus)  focus "$2" "$3"; bar_sync ;;
    *)      sed -n '2,13p' "$0"; exit 1 ;;
esac
