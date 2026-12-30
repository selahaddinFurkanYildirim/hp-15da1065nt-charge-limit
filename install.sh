#!/usr/bin/env bash
# hp-15da1065nt-charge-limit installer (self-contained).
#
# Installs a small root daemon that uses HP's own firmware methods
# \_SB.WMID.GBCO (read charge mode) and \_SB.WMID.SBCO (set charge mode)
# via the acpi_call kernel module, and applies an 80%/60% policy on AC power:
#   >=80% -> inhibit charge (SBCO 0x0500)
#   <=60% -> resume charge  (SBCO 0x0000)
#
# Tested only on: HP Laptop 15-da1065nt (15-da1xxx, DMI board 8533).
# Other boards are refused unless HP_CHARGE_LIMIT_FORCE=1 is set.
# The installer first probes GBCO read-only and aborts (installing nothing)
# if the firmware interface does not answer sanely.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/selahaddinFurkanYildirim/hp-15da1065nt-charge-limit/main/install.sh | sudo bash
set -euo pipefail
export DEBIAN_FRONTEND="${DEBIAN_FRONTEND:-noninteractive}"

EXPECTED_BOARD="8533"
FORCE="${HP_CHARGE_LIMIT_FORCE:-0}"
CALL=/proc/acpi/call

log() { echo "[hp-charge-limit] $*"; }
die() { echo "[hp-charge-limit] ERROR: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root: curl -fsSL <install.sh URL> | sudo bash"
command -v systemctl >/dev/null 2>&1 || die "systemctl not found; a systemd system is required"

# --- Hardware gates ---------------------------------------------------------
BOARD=$(cat /sys/class/dmi/id/board_name 2>/dev/null || echo unknown)
PRODUCT=$(cat /sys/class/dmi/id/product_name 2>/dev/null || echo unknown)
log "detected: product='$PRODUCT' board='$BOARD'"
if [ "$BOARD" != "$EXPECTED_BOARD" ] && [ "$FORCE" != "1" ]; then
    die "only tested on board $EXPECTED_BOARD (HP 15-da1065nt). Refusing. Override with HP_CHARGE_LIMIT_FORCE=1 at your own risk."
fi

BAT=""
for d in /sys/class/power_supply/*; do
    if [ "$(cat "$d/type" 2>/dev/null)" = "Battery" ]; then BAT=$d; break; fi
done
[ -n "$BAT" ] && [ -e "$BAT/capacity" ] || die "no battery power_supply found"
log "battery: ${BAT##*/} capacity=$(cat "$BAT/capacity" 2>/dev/null)"

# --- acpi_call module -------------------------------------------------------
if command -v pacman >/dev/null 2>&1; then
    log "detected Arch Linux (pacman)"

    if pacman -Q acpi_call-dkms >/dev/null 2>&1 || pacman -Q acpi_call >/dev/null 2>&1; then
        log "acpi_call package already installed"
    elif pacman -Si acpi_call-dkms >/dev/null 2>&1; then
        pacman -S --needed --noconfirm acpi_call-dkms
    elif pacman -Si acpi_call >/dev/null 2>&1; then
        pacman -S --needed --noconfirm acpi_call
    else
        log "no acpi_call package in configured repositories; building acpi_call with DKMS"
        pacman -S --needed --noconfirm dkms base-devel git

        KERNEL=$(uname -r)
        case "$KERNEL" in
            *-zen*) HEADERS=linux-zen-headers ;;
            *-lts*) HEADERS=linux-lts-headers ;;
            *-rt*) HEADERS=linux-rt-headers ;;
            *-hardened*) HEADERS=linux-hardened-headers ;;
            *) HEADERS=linux-headers ;;
        esac
        pacman -S --needed --noconfirm "$HEADERS"

        ACPI_CALL_VERSION=1.2.2
        ACPI_CALL_SRC=/usr/src/acpi_call-$ACPI_CALL_VERSION
        rm -rf "$ACPI_CALL_SRC"
        git clone --depth 1 https://github.com/mkottman/acpi_call.git "$ACPI_CALL_SRC"
        cat > "$ACPI_CALL_SRC/dkms.conf" <<'DKMS'
PACKAGE_NAME="acpi_call"
PACKAGE_VERSION="1.2.2"
BUILT_MODULE_NAME[0]="acpi_call"
DEST_MODULE_LOCATION[0]="/kernel/drivers/acpi"
AUTOINSTALL="yes"
DKMS
        dkms add -m acpi_call -v "$ACPI_CALL_VERSION"
        dkms build -m acpi_call -v "$ACPI_CALL_VERSION"
        dkms install -m acpi_call -v "$ACPI_CALL_VERSION"
        mkdir -p /var/lib/hp-charge-limit
        printf '%s\n' "$ACPI_CALL_VERSION" > /var/lib/hp-charge-limit/acpi-call-dkms-version
    fi
elif command -v apt-get >/dev/null 2>&1; then
    log "detected Debian/Ubuntu (apt)"
    if ! dpkg -s acpi-call-dkms >/dev/null 2>&1; then
        log "installing acpi-call-dkms ..."
        apt-get install -y acpi-call-dkms </dev/null
    fi
else
    die "unsupported package manager: neither pacman nor apt-get found"
fi

modprobe acpi_call </dev/null >/dev/null 2>&1 \
    || die "could not load acpi_call (DKMS build or Secure Boot/MOK problem?). Nothing installed."
[ -e "$CALL" ] || die "$CALL missing after modprobe. Nothing installed."

# --- Read-only firmware probe (GBCO) ---------------------------------------
echo '\_SB.WMID.GBCO' > "$CALL"
RAW=$(tr -d '\0' < "$CALL" || true)
HEX=$(printf '%s' "$RAW" | sed -n 's/.*{ *\(0x[0-9a-fA-F][0-9a-fA-F]*\).*/\1/p' || true)
MODE=""
[ -n "$HEX" ] && MODE=$((HEX))
if [ -z "$MODE" ] || [ "$MODE" -gt 6 ]; then
    die "GBCO probe failed (raw='$RAW'). Firmware interface not usable on this machine. Nothing installed."
fi
log "GBCO probe OK: mode=$MODE (raw: $RAW)"

# --- Install daemon (embedded copy of hp-charge-limit.sh) -------------------
cat > /usr/local/sbin/hp-charge-limit.sh <<'EOS'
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
EOS
chmod 0755 /usr/local/sbin/hp-charge-limit.sh

cat > /etc/systemd/system/hp-charge-limit.service <<'EOS'
[Unit]
Description=HP battery charge limiter (AC: stop >=80%, resume <=60%)
After=systemd-modules-load.service
Wants=systemd-modules-load.service

[Service]
Type=simple
ExecStart=/usr/local/sbin/hp-charge-limit.sh
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOS

# Load acpi_call at boot so the limiter survives reboots.
printf 'acpi_call\n' > /etc/modules-load.d/acpi-call.conf

systemctl daemon-reload </dev/null
systemctl enable hp-charge-limit.service </dev/null >/dev/null 2>&1 \
    || die "service enable failed; check: systemctl status hp-charge-limit"
# restart (not just enable --now) so an already-running old daemon picks up new thresholds
systemctl restart hp-charge-limit.service </dev/null >/dev/null 2>&1 \
    || die "service start failed; check: systemctl status hp-charge-limit"

log "installed and started: $(systemctl is-active hp-charge-limit.service </dev/null)"
log "Policy: on AC, inhibit at >=${STOP:-80}%, resume at <=60% (daemon polls every 10s)."
log "Verify:  cat /sys/class/power_supply/BAT*/status   (expect 'Not charging' when >=80% on AC)"
log "Logs:    journalctl -u hp-charge-limit.service -f"
log "Uninstall: curl -fsSL https://raw.githubusercontent.com/selahaddinFurkanYildirim/hp-15da1065nt-charge-limit/main/uninstall.sh | sudo bash"
log "Note: this only works while Linux is running; it cannot limit charging while powered off."
