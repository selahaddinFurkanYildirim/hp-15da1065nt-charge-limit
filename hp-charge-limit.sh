#!/bin/bash
# HP battery charge limiter for the \_SB.WMID.GBCO / \_SB.WMID.SBCO firmware
# interface (tested on HP Laptop 15-da1065nt, board 8533, SSDT7).
#
# Policy (AC power only):
#   capacity >= 80%  -> SBCO 0x0500  (inhibit charge, GBCO mode 0x04)
#   capacity <= 60%  -> SBCO 0x0000  (clear inhibit, normal charging)
# Between the thresholds the current mode is left untouched (hysteresis).
#
# Communication uses the acpi_call kernel module: writing a method call to
# /proc/acpi/call and reading the result back from the same file.
# This is a binary inhibit/resume policy in userspace, NOT a firmware
# charge_control_end_threshold: it only works while Linux is running.

STOP=80
START=60
INTERVAL=10
CALL=/proc/acpi/call

log() { echo "[hp-charge-limit] $*"; }

find_supply() {
    local d
    for d in /sys/class/power_supply/*; do
        if [ "$(cat "$d/type" 2>/dev/null)" = "$1" ]; then
            echo "$d"
            return 0
        fi
    done
    return 1
}

BAT=$(find_supply Battery)
AC=$(find_supply Mains)
if [ -z "$BAT" ] || [ -z "$AC" ]; then
    log "ERROR: battery/mains supply not found (BAT='$BAT' AC='$AC')"
    exit 1
fi

# Read GBCO mode byte: returns the decimal mode (0..6), incl. 4 = inhibited.
read_mode() {
    echo '\_SB.WMID.GBCO' >"$CALL" 2>/dev/null || return 1
    local raw hex
    raw=$(tr -d '\0' <"$CALL" 2>/dev/null)
    hex=$(printf '%s' "$raw" | sed -n 's/.*{ *\(0x[0-9a-fA-F][0-9a-fA-F]*\).*/\1/p')
    [ -n "$hex" ] || return 1
    echo $((hex))
}

# SBCO(1280)=SBCO(0x0500) inhibit; SBCO(0) clear inhibit.
write_mode() {
    local val=$1 result
    echo "\_SB.WMID.SBCO $val" >"$CALL" 2>/dev/null || return 1
    result=$(tr -d '\0' <"$CALL" 2>/dev/null)
    log "SBCO($val) -> $result"
}

log "started BAT=${BAT##*/} AC=${AC##*/} stop>=${STOP}% resume<=${START}% every ${INTERVAL}s"

while true; do
    if [ ! -e "$CALL" ]; then
        log "acpi_call not loaded ($CALL missing), retrying"
        sleep 30
        continue
    fi

    cap=$(cat "$BAT/capacity" 2>/dev/null)
    ac=$(cat "$AC/online" 2>/dev/null)
    mode=$(read_mode)

    if [ -z "$cap" ] || [ -z "$ac" ] || [ -z "$mode" ]; then
        log "read error cap=$cap ac=$ac mode=$mode"
        sleep "$INTERVAL"
        continue
    fi

    if [ "$ac" = "1" ]; then
        if [ "$cap" -ge "$STOP" ] && [ "$mode" != "4" ]; then
            log "AC cap=${cap}% mode=${mode}: inhibiting charge"
            write_mode 1280
        elif [ "$cap" -le "$START" ] && [ "$mode" = "4" ]; then
            log "AC cap=${cap}% mode=${mode}: resuming charge"
            write_mode 0
        fi
    fi

    sleep "$INTERVAL"
done
