#!/usr/bin/env bash
# Let SDDM log in with the fingerprint: press Enter on an empty password field,
# then touch the sensor. Typing a password skips the fingerprint step entirely.
# Needs fprintd and an enrolled finger (fprintd-enroll).
# Usage: sddm/fingerprint.sh   (re-runs itself with sudo)
# Rollback: copy /etc/sddm-pam.bak over /etc/pam.d/sddm
set -euo pipefail
[ "$(id -u)" -eq 0 ] || exec sudo "$0" "$@"

helper=/usr/local/lib/sddm-empty-password
pam=/etc/pam.d/sddm
bak=/etc/sddm-pam.bak   # outside /etc/pam.d so PAM never reads it as a service

# pam_exec hands the typed password over stdin (NUL-terminated); succeed only when it is empty
install -d /usr/local/lib
cat > "$helper" <<'EOF'
#!/bin/sh
[ -z "$(head -c1 | tr -d '\0')" ]
EOF
chmod 755 "$helper"

if grep -q pam_fprintd "$pam"; then
    echo "$pam already uses pam_fprintd; nothing to do"
    exit 0
fi
[ -e "$bak" ] || cp "$pam" "$bak"

# Empty password: try the fingerprint (success ends auth). Otherwise skip it and check the password.
lines='auth        [success=ignore default=1]  pam_exec.so quiet expose_authtok '"$helper"'
auth        sufficient  pam_fprintd.so'
awk -v lines="$lines" '!done && /^auth/ { print lines; done = 1 } { print }' "$pam" > "$pam.new"
mv "$pam.new" "$pam"
chmod 644 "$pam"
echo "Fingerprint login enabled in $pam (previous: $bak)"
