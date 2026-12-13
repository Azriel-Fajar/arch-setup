#!/usr/bin/env bash
# Windows Hello-style login keyring: its password is a random string sealed in the TPM, so the
# keyring opens on its own after a fingerprint unlock (no "Unlock Login Keyring" popup).
# The seal is bound to this machine's TPM and to this user; pulling the SSD alone does not open it.
#   keyring-tpm.sh setup   once: asks the current keyring password, swaps in the sealed random one,
#                          and prints that random password once as a recovery key
#   keyring-tpm.sh unlock  at login (hyprland.lua): unseal and unlock the login keyring
set -euo pipefail

CRED="${XDG_DATA_HOME:-$HOME/.local/share}/keyring-tpm/login.cred"

# Talk to gnome-keyring over D-Bus. Passwords come in on stdin, NUL-separated, never in argv.
KEYRING_PY=$(cat <<'EOF'
import sys, time, dbus
mode = sys.argv[1]
bus = dbus.SessionBus()
for _ in range(50):  # the daemon may still be starting at login
    try:
        svc = bus.get_object("org.freedesktop.secrets", "/org/freedesktop/secrets"); break
    except dbus.DBusException:
        time.sleep(0.2)
coll = dbus.ObjectPath("/org/freedesktop/secrets/collection/login")
props = dbus.Interface(bus.get_object("org.freedesktop.secrets", coll), "org.freedesktop.DBus.Properties")
locked = bool(props.Get("org.freedesktop.Secret.Collection", "Locked"))
if mode == "locked":
    sys.exit(0 if locked else 1)
_, sess = svc.OpenSession("plain", dbus.String("", variant_level=1), dbus_interface="org.freedesktop.Secret.Service")
def secret(pw):
    return dbus.Struct((sess, dbus.Array([], signature="y"), dbus.Array(pw.encode(), signature="y"), "text/plain"), signature="oayays")
g = dbus.Interface(svc, "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface")
pws = sys.stdin.buffer.read().decode().split("\0")
if mode == "change":
    g.ChangeWithMasterPassword(coll, secret(pws[0]), secret(pws[1]))
elif mode == "unlock" and locked:
    g.UnlockWithMasterPassword(coll, secret(pws[0]))
EOF
)
keyring() { python3 -I -c "$KEYRING_PY" "$1"; }  # change | unlock | locked

unseal() { systemd-creds --user decrypt --name=keyring "$CRED" -; }

case "${1:-}" in
setup)
    [ -e "$CRED" ] && { echo "Already set up ($CRED)." >&2; exit 1; }
    read -rsp "Current login keyring password (usually your login password): " old; echo
    new=$(head -c 32 /dev/urandom | base64 | tr -d '=+/\n')
    mkdir -p "$(dirname "$CRED")"
    # host+tpm2: needs this TPM and this machine's host key; user-scoped, so only this user can unseal.
    # No PCR binding: Secure Boot is off, so PCRs would add nothing but break on firmware updates.
    printf %s "$new" | systemd-creds --user encrypt --with-key=host+tpm2 --tpm2-pcrs= --name=keyring - "$CRED"
    [ "$(unseal)" = "$new" ] || { rm -f "$CRED"; echo "TPM seal check failed; nothing changed." >&2; exit 1; }
    if ! printf '%s\0%s' "$old" "$new" | keyring change; then
        rm -f "$CRED"; echo "Keyring refused the password; nothing changed." >&2; exit 1
    fi
    echo "Done. The login keyring now unlocks from the TPM at login."
    echo
    echo "Recovery key (needed only if the TPM is ever reset; store it in a password manager):"
    echo "  $new"
    ;;
unlock)
    [ -e "$CRED" ] || exit 0
    keyring locked || exit 0
    unseal | keyring unlock
    ;;
*)
    echo "usage: $(basename "$0") setup|unlock" >&2
    exit 2
    ;;
esac
