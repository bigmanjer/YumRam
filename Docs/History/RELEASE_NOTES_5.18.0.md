## YUMRAM 5.18.0 - Security, better uninstall, cleaning done by YUMRAM itself

### New: Security (sidebar)
- Shows whether this PC is protected - with **any** antivirus and VPN, not only Microsoft's.
- **Threat check**: YUMRAM looks where malware hides (startup entries, scheduled tasks, services, hidden triggers,
  hosts file, proxy, forced browser extensions) and tells you in plain words. It only reports.
- **App updates**: programs with a newer version, updated with one click.
- Optional **ClamAV** (open source) second-opinion scan, and recommendations for non-Microsoft antivirus and VPNs.

### Uninstall programs
- Fixed: a program you uninstalled could stay in the list, with an empty table under it.
- **Broken entries** (the program is already gone) are marked and cleaned up safely (backup first).
- A **restore point** first when YUMRAM runs as administrator, and an **uninstall history**.

### Disk cleanup - done by YUMRAM, not by Windows
- No Windows cleaning tools any more. YUMRAM empties the Recycle Bin and removes **Windows.old** itself.
- The Recycle Bin size is now correct (Windows counted deleted folders as 0 bytes).

### Windows bloat
- 28 more preinstalled apps and 12 more settings (account nags, feedback pop-ups, background game recording, Edge and
  Chrome running in the background, recent files in Start…), all undoable.

### How to check the download
Compare the SHA-256 of `YUMRAM-Setup-5.18.0.exe` with `SHA256SUMS.txt`. The installer is not code-signed yet, so
SmartScreen may say "Windows protected your PC" - choose More info > Run anyway.