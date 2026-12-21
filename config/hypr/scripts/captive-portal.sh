#!/usr/bin/env bash
# Open the Wi-Fi login page (hotel, cafe, campus) in the browser, like Windows does.
# NetworkManager's connectivity check reports "portal" when the network intercepts HTTP.
#   captive-portal.sh          watch NetworkManager and open the page once per portal
#   captive-portal.sh --open   open the login page now
CHECK_URL="http://ping.archlinux.org/nm-check.txt"
FALLBACK_URL="http://neverssl.com"

open_portal() {
    # Follow the portal's redirect so the browser lands on its login page; plain HTTP
    # is needed because portals cannot intercept HTTPS.
    url=$(curl -s -m 5 -o /dev/null -w '%{redirect_url}' "$CHECK_URL")
    [ -n "$url" ] || url=$FALLBACK_URL
    notify-send -i network-wireless "Wi-Fi login" "This network needs you to sign in" 2>/dev/null
    xdg-open "$url" >/dev/null 2>&1 &
}

if [ "$1" = "--open" ]; then
    open_portal
    exit 0
fi

# One watcher per session
exec 9>"$XDG_RUNTIME_DIR/captive-portal.lock"
flock -n 9 || exit 0

opened=""
check() {
    state=$(nmcli -t -f CONNECTIVITY general 2>/dev/null)
    if [ "$state" = "portal" ]; then
        [ -n "$opened" ] && return
        opened=1
        open_portal
    else
        opened=""
    fi
}

check
while IFS= read -r _; do
    check
done < <(nmcli monitor 2>/dev/null)
