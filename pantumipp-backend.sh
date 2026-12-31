#!/bin/sh
# pantumipp - CUPS backend for Pantum M6700DW (and similar firmware)
#
# Why this exists: the printer's IPP implementation returns 0 bytes and
# wedges in "processing" when a job contains a media-col collection,
# which the stock CUPS ipp backend always sends (even at IPP 1.1).
# It also fails Get-Printer-Attributes with requested-attributes=all /
# media-col-database / printer-description, breaking driverless PPD
# generation. Direct IPP Print-Job with plain keyword attributes
# (media, media-source, print-color-mode, sides) works fine.
#
# This backend receives PWG Raster from the pwgrast.ppd filter chain
# and submits it with ipptool Print-Job, avoiding media-col entirely.
# Note: firmware also rejects media-source/media-type job attributes
# despite advertising them, and ignores the PWG Raster MediaPosition
# header, so manual feed cannot be selected via IPP (verified
# 2026-12-18: manual paper present blocks jobs with "AutoInp.Tray
# Paper unmatched"; copy uses manual fine). The filtered raster on
# stdin must be submitted, NOT the argv[6] spool file (that is the
# original document, e.g. PDF, which the printer happens to render
# itself, always from the auto tray).
#
# Install: cp to /usr/local/libexec/cups/backend/pantumipp (root:wheel,
# mode 755), then:
#   lpadmin -p pantum -E -v pantumipp://192.168.1.201/ipp/print \
#       -m drv:///cupsfilters.drv/pwgrast.ppd

set -u

# Device discovery mode
if [ $# -eq 0 ]; then
    echo 'network pantumipp "Unknown" "Pantum IPP (no media-col)"'
    exit 0
fi

job_id=$1
user=$2
title=$3
copies=$4
options=$5
file=${6:-}

# ipptool location differs: FreeBSD /usr/local/bin, Linux /usr/sbin or /usr/bin
IPPPTOOL=$(command -v ipptool 2>/dev/null || true)
for p in /usr/local/bin/ipptool /usr/sbin/ipptool /usr/bin/ipptool; do
    [ -n "$IPPPTOOL" ] && break
    [ -x "$p" ] && IPPTOOL=$p
done
if [ -z "$IPPPTOOL" ]; then
    echo "ERROR: ipptool not found" >&2
    exit 1
fi

# --- Build printer URI from DEVICE_URI ---
# pantumipp://host[:port][/path] -> ipp://host:port/path
rest=${DEVICE_URI#pantumipp://}
case "$rest" in
    */*) hostport=${rest%%/*}; path=/${rest#*/} ;;
    *)   hostport=$rest;       path=/ipp/print ;;
esac
case "$hostport" in
    *:*) ;;
    *)   hostport="$hostport:631" ;;
esac
printer_uri="ipp://$hostport$path"

# --- Parse options ---
pagesize=A4
duplex=None
inputslot=Main
sides=""
mediasource=""
colormode=monochrome
for opt in $options; do
    case "$opt" in
        PageSize=*)         pagesize=${opt#PageSize=} ;;
        media=*)            pagesize=${opt#media=} ;;
        Duplex=*)           duplex=${opt#Duplex=} ;;
        InputSlot=*)        inputslot=${opt#InputSlot=} ;;
        media-source=*)     mediasource=${opt#media-source=} ;;
        sides=*)            sides=${opt#sides=} ;;
        print-color-mode=*) colormode=${opt#print-color-mode=} ;;
    esac
done

case "$pagesize" in
    A4|iso_a4*)        media=iso_a4_210x297mm ;;
    A5|iso_a5*)        media=iso_a5_148x210mm ;;
    A6|iso_a6*)        media=iso_a6_105x148mm ;;
    Letter|na_letter*) media=na_letter_8.5x11in ;;
    Legal|na_legal*)   media=na_legal_8.5x14in ;;
    EnvDL|iso_dl*)     media=iso_dl_110x220mm ;;
    EnvC6|iso_c6*)     media=iso_c6_114x162mm ;;
    *)                 media=iso_a4_210x297mm ;;
esac

if [ -z "$sides" ]; then
    case "$duplex" in
        DuplexNoTumble) sides=two-sided-long-edge ;;
        DuplexTumble)   sides=two-sided-short-edge ;;
        *)              sides=one-sided ;;
    esac
fi

# Firmware swaps long/short edge (verified on Debian 2026-12-31:
# Flip on Long Edge came out short-edge). The CUPS mapping above is
# standard (DuplexNoTumble = long edge, Tumble = short edge), so
# reverse the IPP sides value sent to the printer to compensate.
# The raster itself is already rendered for the user's choice, so
# only the printer instruction is flipped. Needs re-test on hardware.
case "$sides" in
    two-sided-long-edge)  sides=two-sided-short-edge ;;
    two-sided-short-edge) sides=two-sided-long-edge ;;
esac

if [ -z "$mediasource" ]; then
    case "$inputslot" in
        Manual) mediasource=manual ;;
        Auto)   mediasource=auto ;;
        *)      mediasource=main ;;
    esac
fi

case "$colormode" in
    color) colormode=auto ;;
esac

docformat=${FINAL_CONTENT_TYPE:-${CONTENT_TYPE:-image/pwg-raster}}

# --- Stage document ---
tmpdir=$(mktemp -d /tmp/pantumipp.XXXXXX) || exit 1
trap 'rm -rf "$tmpdir"' EXIT
doc="$tmpdir/document.raster"
# Filtered output arrives on stdin; argv[6] is the original spool
# file. Prefer stdin, fall back to the file for raw jobs.
cat > "$doc" || exit 1
if [ ! -s "$doc" ] && [ -n "$file" ]; then
    cp "$file" "$doc" || exit 1
fi
echo "INFO: Document staged: $(wc -c < "$doc") bytes" >&2

# Sanitise strings for ipptool test file
safe_title=$(printf '%s' "$title" | tr -d '"\\' | cut -c1-120)
safe_user=$(printf '%s' "$user" | tr -d '"\\' | cut -c1-60)
[ -n "$safe_title" ] || safe_title="CUPS job $job_id"
[ -n "$safe_user" ] || safe_user=muse

cat > "$tmpdir/print-job.test" <<EOF
{
    NAME "Print-Job"
    OPERATION Print-Job
    GROUP operation-attributes-tag
    ATTR charset attributes-charset utf-8
    ATTR naturalLanguage attributes-natural-language en
    ATTR uri printer-uri \$uri
    ATTR nameWithoutLanguage requesting-user-name "$safe_user"
    ATTR nameWithoutLanguage job-name "$safe_title"
    ATTR mimeMediaType document-format $docformat
    GROUP job-attributes-tag
    ATTR keyword media $media
    ATTR keyword print-color-mode $colormode
    ATTR keyword sides $sides
    ATTR integer copies $copies
    FILE $doc
    STATUS successful-ok
    DISPLAY job-id
    DISPLAY job-state
}
EOF

echo "INFO: Submitting to $printer_uri (media=$media source=$mediasource sides=$sides copies=$copies format=$docformat)" >&2

out=$(timeout 120 "$IPPPTOOL" -tv "$printer_uri" "$tmpdir/print-job.test" 2>&1)
rc=$?
echo "$out" | grep -E 'status-code|job-id|FAIL|PASS' >&2 || true
remote_job=$(printf '%s\n' "$out" | sed -n 's/.*job-id (integer) = \([0-9]*\).*/\1/p' | head -1)

if [ $rc -ne 0 ] || [ -z "$remote_job" ]; then
    echo "ERROR: Print-Job submission failed" >&2
    exit 1
fi

echo "INFO: Printer job $remote_job created, waiting for completion" >&2

# Cancel remote job if CUPS cancels us
cancel_remote() {
    cat > "$tmpdir/cancel.test" <<EOF
{
    NAME "Cancel-Job"
    OPERATION Cancel-Job
    GROUP operation-attributes-tag
    ATTR charset attributes-charset utf-8
    ATTR naturalLanguage attributes-natural-language en
    ATTR uri printer-uri \$uri
    ATTR integer job-id $remote_job
    ATTR nameWithoutLanguage requesting-user-name "$safe_user"
    STATUS successful-ok
}
EOF
    timeout 15 "$IPPPTOOL" -t "$printer_uri" "$tmpdir/cancel.test" >/dev/null 2>&1
    exit 5
}
trap cancel_remote TERM INT

cat > "$tmpdir/job-state.test" <<EOF
{
    NAME "Get-Job-Attributes"
    OPERATION Get-Job-Attributes
    GROUP operation-attributes-tag
    ATTR charset attributes-charset utf-8
    ATTR naturalLanguage attributes-natural-language en
    ATTR uri printer-uri \$uri
    ATTR integer job-id $remote_job
    ATTR nameWithoutLanguage requesting-user-name "$safe_user"
    ATTR keyword requested-attributes job-state,job-state-reasons,job-impressions-completed
    STATUS successful-ok
    DISPLAY job-state
    DISPLAY job-state-reasons
}
EOF

# Poll up to ~15 minutes (paper-out / paper-unmatched needs user action)
i=0
while [ $i -lt 180 ]; do
    sleep 5
    i=$((i + 1))
    out=$(timeout 15 "$IPPPTOOL" -tv "$printer_uri" "$tmpdir/job-state.test" 2>&1)
    state=$(printf '%s\n' "$out" | sed -n 's/.*job-state (enum) = //p' | head -1)
    case "$state" in
        completed)
            echo "INFO: Printer job $remote_job completed" >&2
            exit 0
            ;;
        canceled|aborted)
            echo "ERROR: Printer job $remote_job $state" >&2
            exit 5
            ;;
        processing|pending|processing-stopped|"")
            ;;
        *)
            echo "DEBUG: job-state=$state" >&2
            ;;
    esac
done

echo "ERROR: Timed out waiting for printer job $remote_job" >&2
exit 1
