# Pantum M6700DW printing via CUPS: investigation record

Date: 2026-12-18 (updated 2026-12-31: successful Debian install, duplex long/short edge swapped)
Environment: FreeBSD 15.2 (dell-fbsd), CUPS 2.4.20; also installed and printing successfully on Debian on 2026-12-31. Printer 192.168.1.201 (IPP `ipp://192.168.1.201:631/ipp/print`)
Result: **Success.** The `pantum` queue prints normally through the custom `pantumipp` backend (auto tray, A4, greyscale, about 13 seconds a page). Manual feed cannot be selected via IPP (see below).

## The problem

The printer claims Mopria support, but CUPS setup always errored and printing never worked.

## Root cause: buggy IPP implementation in the firmware

All of the following are measured results:

1. **Bulk attribute queries kill the connection.** Small `Get-Printer-Attributes` requests (an explicit attribute list) work: model Pantum M6700DW Series, formats `image/urf`, `image/pwg-raster`, `application/octet-stream`, IPP 2.0/1.1/1.0, monochrome, 300/600 dpi, duplex supported. But `requested-attributes=all`, `media-col-database` or `printer-description` return 0 bytes and the connection dies. CUPS IPP Everywhere (`-m everywhere`) and cups-filters `driverless` rely on those queries to generate a PPD, hence `Unable to create PPD: No IPP attributes` in the log.
2. **A job carrying `media-col` kills the connection.** Any `Create-Job`/`Print-Job` containing a `media-col` collection (even a single `{media-source=manual}` member) returns 0 bytes and leaves the printer stuck in `processing` for about 60 seconds. The stock CUPS ipp backend always sends `media-col`, so its jobs are always rejected (`server-error-internal-error`, backend exit 4, queue stopped). IPP 1.1 makes no difference; the backend still sends `media-col`.
3. **`media-source`/`media-type` job attributes are rejected.** The printer claims `media-source=auto,manual,main` support, but every value tried (manual, main, auto, tray-1, manual-feed, bypass-tray) returns `client-error-attributes-or-values-not-supported`; `media-source-default` simply reports unsupported.
4. **Validate-Job lies.** All of the above combinations pass Validate-Job and only die on a real Print-Job. Do not trust Validate.

Also: mDNS/Avahi does not find the printer, but direct IP works. The print language is GDI (host-based), with no PCL/PostScript, so sending PCL over a socket is not an option.

## What was tried (success / failure)

| Approach | Result |
|---|---|
| CUPS IPP Everywhere (`-m everywhere`) auto-generated PPD | ❌ Attribute queries die, PPD generation fails |
| Add queue manually with the Generic IPP Everywhere PPD (`drv:///cupsfilters.drv/pwgrast.ppd`) | ✅ Queue created, bypasses auto-generation |
| Stock ipp backend test page | ❌ `media-col` kills Create-Job, queue stops |
| IPP `?version=1.1` | ❌ Backend still sends `media-col`, same failure |
| Direct IPP Print-Job with only `media`, `print-color-mode`, `sides` (PWG raster, SGray_8, 600 dpi, A4) | ✅ **Printed.** This was the breakthrough |
| Custom `pantumipp` backend (ipptool Print-Job, no `media-col`) | ✅ Prints through the CUPS queue, job completes normally |
| Queue defaults set to A4/SGray_8/monochrome (PPD defaults are Letter/RGB) | ✅ Necessary; this is a monochrome printer |
| `media-source=manual` and all other paper-source values | ❌ All rejected |
| `media-col {media-source=manual}` | ❌ Print-Job dies and wedges for 60 seconds (Validate falsely passes) |
| PWG raster header `MediaPosition=4` (`InputSlot=Manual`) / patching `ManualFeed=1` | ❌ Ignored by the printer (manual feed happened once after a jam and re-feed, not reproducible) |
| PJL (`MANUALFEED=ON`) + raster over socket 9100 | ❌ No reaction at all; PJL is not recognised |
| Copying from the manual tray | ✅ Works, proving the manual-feed hardware is fine |
| IPP printing with a sheet in the manual tray | ❌ Shows `AutoInp.Tray Paper unmatched`; pressing OK does not print; removing the manual sheet lets it print |
| Manual tray only, auto tray empty | ❌ Same Paper unmatched prompt; OK does not print |
| Same scripts installed on Debian | ✅ Prints successfully (2026-12-31) |
| Duplex with Flip on Long Edge selected | ❌ Comes out Flip on Short Edge; long/short swapped (2026-12-31, Debian) |

## Three traps found along the way

1. **Backend sent the wrong file (our own bug).** The argv[6] CUPS passes to a backend is the original spool file (e.g. the PDF); the filter-generated raster arrives on stdin. The first backend version preferred argv[6], so it sent the PDF itself to the printer. The printer turns out to render PDF itself, so it still printed, but always from the auto tray and ignoring InputSlot, which sent the manual-feed investigation down a dead end. Fix: prefer stdin, fall back to the spool file only if stdin is empty.
2. **Loose auto-tray length guide.** The guide had slipped to the Letter position, so the printer believed the auto tray held Letter paper; an A4 job then showed `AutoInp.Tray Paper unmatched` (the IPP `media-default` reporting Letter had the same cause). Moving it back to A4 made the prompt disappear. If that message returns, check the guide first.
3. **Duplex long/short edge swapped (2026-12-31, Debian).** Flip on Long Edge was selected and Flip on Short Edge came out. The CUPS side mapping is standard (`DuplexNoTumble` = long edge, `DuplexTumble` = short edge, raster header `Tumble=0/1` likewise) and the backend originally sent the standard `sides=two-sided-long-edge`, so the firmware interprets long/short in reverse. Fix: the backend swaps long/short in the IPP `sides` value before sending, to compensate; the raster itself is already rendered for the user's choice and needs no change. **This fix is not yet verified on hardware** (the FreeBSD machine was off that day); print a duplex test page next time it is on to confirm. If swapping still does not produce the right result, the next step is patching the raster header `Tumble` field.

## Final solution

1. Use the Generic IPP Everywhere PPD for the queue, not driverless auto-generation:
   `lpadmin -p pantum -E -v pantumipp://192.168.1.201/ipp/print -m drv:///cupsfilters.drv/pwgrast.ppd`
2. Install the custom `pantumipp` backend (see `pantumipp-backend.sh`) into the CUPS backend directory. It:
   - Reads the PWG raster from stdin (not the argv[6] spool file)
   - Sends an IPP Print-Job via ipptool carrying only `media`, `print-color-mode`, `sides` and `copies`, **never `media-col`/`media-source`**
   - Polls the job to completion; a CUPS cancel also cancels the printer job
   - Maps PageSize to IPP media keywords, Duplex to sides, color to auto
3. Queue defaults: `PageSize=A4`, `PwgRasterDocumentType=SGray_8`, `print-color-mode-default=monochrome`, then `cupsenable` + `cupsaccept`.
4. One-step redo: `sh setup-pantum.sh [printer-ip] [queue-name]` (run as root, works on FreeBSD/Linux, `--dry-run` to preview).

## Usage and notes

- On FreeBSD print with `/usr/local/bin/lp -d pantum file`. `/usr/bin/lp` is the base-system lpr and does not know CUPS queues.
- **Manual feed cannot be used via IPP**; that is a firmware limitation, not a settings problem. A sheet in the manual tray blocks IPP jobs, so remove it before printing. Manual feed only works for copying or with Pantum's own driver.
- Duplex, copies and paper sizes (A4/A5/A6/Letter/Legal/envelopes) are handled by the backend. Duplex long/short edge is swapped by the backend to compensate for the firmware reversal, pending hardware verification (see above).
- If the printer's IP changes, update the queue URI: `lpadmin -p pantum -v pantumipp://new-ip/ipp/print`.
- Not done: scanning (eSCL/SANE), setting it as the system default printer (`lpadmin -d pantum`).

## Files

- `pantumipp-backend.sh` — custom backend source (FreeBSD/Linux, finds ipptool automatically)
- `setup-pantum.sh` — one-step install script (root, FreeBSD/Linux)
- `RECORD-zht.md` — this record (Chinese)
- `RECORD-en.md` — this record (English translation, same content and structure)
