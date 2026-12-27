#!/usr/bin/env bash
# Removes hp-charge-limit and clears the firmware inhibit (SBCO 0),
# so the battery charges normally again. Leaves the acpi-call-dkms
# package installed (remove it manually if you want: apt remove acpi-call-dkms).
set -uo pipefail

log() { echo "[hp-charge-limit] $*"; }

if [ "$(id -u)" -ne 0 ]; then
    log "ERROR: run as root, e.g.:  curl -fsSL <uninstall.sh URL> | sudo bash"
    exit 1
fi

# Stop the daemon first, otherwise it may re-inhibit right after we clear.
systemctl disable --now hp-charge-limit.service </dev/null >/dev/null 2>&1 || true
rm -f /etc/systemd/system/hp-charge-limit.service
rm -f /usr/local/sbin/hp-charge-limit.sh
rm -f /etc/modules-load.d/acpi-call.conf
systemctl daemon-reload </dev/null >/dev/null 2>&1 || true

# Clear inhibit-charge so normal charging resumes.
if [ -e /proc/acpi/call ] || modprobe acpi_call </dev/null >/dev/null 2>&1; then
    if [ -e /proc/acpi/call ]; then
        echo '\_SB.WMID.SBCO 0' > /proc/acpi/call 2>/dev/null || true
        log "SBCO(0) sent: inhibit cleared, charging should resume on AC."
    fi
else
    log "WARNING: acpi_call unavailable; could not send SBCO(0)."
    log "The inhibit may persist until reboot/power cycle on some firmware."
fi

log "Uninstalled. The acpi-call-dkms package was left installed."
log "Optional full removal: sudo apt remove acpi-call-dkms"
