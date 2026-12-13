#!/usr/bin/env bash
# Boot straight into Hyprland and let hyprlock (started first in hyprland.lua) ask for the
# fingerprint or the password at the same time, with no Enter needed.
# Also lets the hyprlock password unlock the GNOME keyring, which autologin leaves locked.
# Usage: sddm/autologin.sh   (re-runs itself with sudo)
# Rollback: rm /etc/sddm.conf.d/autologin.conf; copy /etc/hyprlock-pam.bak over /etc/pam.d/hyprlock
set -euo pipefail
[ "$(id -u)" -eq 0 ] || exec sudo "$0" "$@"

user=${SUDO_USER:?run this from your user account, not a root shell}

install -d /etc/sddm.conf.d
cat > /etc/sddm.conf.d/autologin.conf <<EOF
[Autologin]
User=$user
Session=hyprland-uwsm
Relogin=false
EOF
echo "SDDM autologin: $user -> hyprland-uwsm"

pam=/etc/pam.d/hyprlock
bak=/etc/hyprlock-pam.bak   # outside /etc/pam.d so PAM never reads it as a service
if ! grep -q pam_gnome_keyring "$pam"; then
    [ -e "$bak" ] || cp "$pam" "$bak"
    printf -- '-auth       optional    pam_gnome_keyring.so\n' >> "$pam"
    echo "hyprlock password now unlocks the GNOME keyring (previous: $bak)"
fi

# Left over from the earlier SDDM fingerprint attempt
rm -f /usr/local/lib/sddm-empty-password
