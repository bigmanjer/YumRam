# YUMRAM 5.27.1 — Stability and reliability fixes

This is a maintenance release focused on correctness and safer packaging.

## Fixes

- **Stability test on low-memory systems:** When Windows cannot allocate the memory block for the RAM portion, YUMRAM marks that portion as **Not tested**. It no longer reports a misleading zero-error pass or implies that RAM hardware is faulty. CPU or RAM calculation errors already detected remain visible when the test is cancelled or when RAM allocation fails.
- **Duplicate-file retention:** YUMRAM refreshes file metadata and orders identical copies by UTC creation time, then by full path. This makes the retained oldest copy deterministic on filesystems with coarse timestamp precision.
- **Release archive integrity:** The ZIP builder derives entry names from normalized full paths and rejects any file outside its staging directory. Release tests verify the executable and application script are included and that user configuration, statistics, and intelligence data are not packaged.

## Compatibility

- Existing user settings and data are preserved by the updater.
- No new permissions or background services are introduced.

## Verify the download

Compare the SHA-256 values for `YUMRAM-Setup-5.27.1.exe` and `YUMRAM-5.27.1.zip` with their entries in `SHA256SUMS.txt`.
