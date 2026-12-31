#!/bin/sh
# setup-pantum.sh - set up a Pantum M6700DW (or similar buggy-IPP
# Pantum) as a CUPS queue on FreeBSD or Linux.
#
# Why not plain IPP Everywhere? The printer firmware returns 0 bytes
# and wedges on bulk IPP attribute queries and on any job carrying a
# media-col collection, which breaks CUPS driverless PPD generation
# and the stock ipp backend. This installs a small custom backend
# (pantumipp, must sit next to this script) that submits PWG raster
# with plain keyword attributes only. See RECORD-zht.md / RECORD-en.md for the full
# investigation.
#
# Usage (as root):
#   sh setup-pantum.sh [printer-ip] [queue-name]
#   sh setup-pantum.sh --dry-run [printer-ip] [queue-name]
# Defaults: printer-ip 192.168.1.201, queue-name pantum
#
# Requirements: CUPS + cups-filters (pwgrast.ppd, rastertopwg or
# gstoraster), ipptool. FreeBSD: pkg install cups cups-filters
# Linux (Debian/Ubuntu): apt install cups cups-filters

set -eu

dry_run=0
if [ "${1:-}" = "--dry-run" ]; then
    dry_run=1
    shift
fi
printer_ip=${1:-192.168.1.201}
queue=${2:-pantum}
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
backend_src="$script_dir/pantumipp-backend.sh"

run() {
    echo "+ $*"
    [ "$dry_run" -eq 1 ] || "$@"
}

# --- Platform paths ---
os=$(uname -s)
case "$os" in
    FreeBSD)
        backend_dir=/usr/local/libexec/cups/backend
        lpadmin=/usr/local/sbin/lpadmin
        [ -x "$lpadmin" ] || lpadmin=$(command -v lpadmin || true)
        root_group=wheel
        ;;
    Linux)
        # Debian/Ubuntu and most distros; some use /usr/libexec/cups
        if [ -d /usr/lib/cups/backend ]; then
            backend_dir=/usr/lib/cups/backend
        else
            backend_dir=/usr/libexec/cups/backend
        fi
        lpadmin=$(command -v lpadmin || true)
        root_group=root
        ;;
    *)
        echo "Unsupported OS: $os (FreeBSD and Linux only)" >&2
        exit 1
        ;;
esac

# --- Checks ---
[ -f "$backend_src" ] || { echo "Missing $backend_src" >&2; exit 1; }
if [ -z "${lpadmin:-}" ] || [ ! -x "$lpadmin" ]; then
    echo "lpadmin not found - install CUPS first" >&2
    [ "$dry_run" -eq 1 ] || exit 1
    lpadmin=lpadmin
fi
if ! command -v ipptool >/dev/null 2>&1 && [ ! -x /usr/sbin/ipptool ]; then
    echo "ipptool not found - install CUPS first" >&2
    [ "$dry_run" -eq 1 ] || exit 1
fi
if [ "$dry_run" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
    echo "Run as root (backend install + lpadmin need it)" >&2
    exit 1
fi

echo "OS=$os backend_dir=$backend_dir printer=$printer_ip queue=$queue"

# --- Install backend ---
run install -o root -g "$root_group" -m 755 \
    "$backend_src" "$backend_dir/pantumipp"

# --- Create queue ---
# Generic IPP Everywhere PPD: generates PWG raster, no printer query.
# If drv:///cupsfilters.drv/pwgrast.ppd is missing on your distro,
# find the equivalent with: lpinfo -m | grep -i pwg
run "$lpadmin" -p "$queue" -E \
    -v "pantumipp://$printer_ip/ipp/print" \
    -m drv:///cupsfilters.drv/pwgrast.ppd \
    -D "Pantum M6700DW" -L "Home"

# --- Defaults: A4, greyscale raster, monochrome (PPD defaults are
# Letter/RGB, which this mono printer dislikes) ---
run "$lpadmin" -p "$queue" \
    -o PageSize=A4 \
    -o PwgRasterDocumentType=SGray_8 \
    -o print-color-mode-default=monochrome

# --- Enable and accept ---
cupsenable=$(command -v cupsenable || echo /usr/sbin/cupsenable)
cupsaccept=$(command -v cupsaccept || echo /usr/sbin/cupsaccept)
run "$cupsenable" "$queue"
run "$cupsaccept" "$queue"

echo
echo "Done. Test with:"
case "$os" in
    FreeBSD) echo "  /usr/local/bin/lp -d $queue /usr/local/share/cups/data/default-testpage.pdf" ;;
    *)       echo "  lp -d $queue /usr/share/cups/data/default-testpage.pdf" ;;
esac
echo "Notes:"
echo "  - Manual feed cannot be selected via IPP on this firmware;"
echo "    a sheet in the manual tray blocks jobs. Use the auto tray."
echo "  - If panel says 'AutoInp.Tray Paper unmatched', check the"
echo "    auto tray length guide has not slipped from A4 to Letter."
