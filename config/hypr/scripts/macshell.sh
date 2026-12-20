#!/bin/sh
# Runs MacShell (Quickshell) and restarts it when it exits OR stops answering IPC.
# A hung qs main thread freezes the bar, notifications and every Super/Spotlight bind,
# but never exits, so a plain restart-on-exit loop doesn't catch it.
log="${XDG_RUNTIME_DIR:-/tmp}/macshell-exits.log"
while :; do
    qs -c MacShell &
    pid=$!
    fails=0
    while sleep 10 && kill -0 "$pid" 2>/dev/null; do
        if timeout 5 qs -c MacShell ipc show >/dev/null 2>&1; then
            fails=0
        else
            fails=$((fails + 1))
            if [ "$fails" -ge 3 ]; then
                echo "$(date +%T) qs $pid stopped answering IPC, killing it" >> "$log"
                kill -9 "$pid"
                pkill -f 'qs -c MacShell ipc call'
                break
            fi
        fi
    done
    wait "$pid"
    echo "$(date +%T) qs exited with $?" >> "$log"
    sleep 1
done
