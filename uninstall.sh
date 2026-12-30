#!/usr/bin/env bash
# Removes hp-charge-limit and clears the firmware inhibit (SBCO 0),
# so the battery charges normally again. Leaves any acpi_call package
# installed by the distribution package manager.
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

# Remove only a DKMS build created by this installer. Packages installed
# by pacman or apt are intentionally left in place.
if [ -f /var/lib/hp-charge-limit/acpi-call-dkms-version ] && command -v dkms >/dev/null 2>&1; then
    VERSION=$(cat /var/lib/hp-charge-limit/acpi-call-dkms-version)
    dkms remove acpi_call/"$VERSION" --all >/dev/null 2>&1 || true
    rm -rf "/usr/src/acpi_call-$VERSION"
fi
rm -rf /var/lib/hp-charge-limit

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

log "Uninstalled. The acpi_call package was left installed."
if command -v apt-get >/dev/null 2>&1; then
    log "Optional full removal: sudo apt remove acpi-call-dkms"
elif command -v pacman >/dev/null 2>&1; then
    log "Optional full removal: sudo pacman -R acpi_call acpi_call-dkms"
fi
