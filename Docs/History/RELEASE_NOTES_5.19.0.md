## YUMRAM 5.19.0 - ClamAV built in, and a new Updates page

### Security: ClamAV is YUMRAM's virus scanner
- **Install ClamAV** (open source, Cisco Talos): YUMRAM downloads the official Windows build from GitHub, checks its SHA-256 and keeps it in its own folder - no installer, no administrator.
- **Quick scan**, **Full scan** and **Scan a folder…** with live progress and a Stop button. **Update virus list** keeps it current.
- Finds go to YUMRAM's **quarantine**: they cannot run from there, and you can put them back or delete them for good.
- Honest note: ClamAV scans when you ask; keep your antivirus on for real-time protection.

### New: Updates page
- **Programs** with a newer version (winget) - update one, or **Update all programs**.
- **Drivers and firmware** from the hardware makers' catalogue that Windows Update uses - install only what you pick (Windows asks for permission).
- Your **BIOS** version and age with the PC maker's support page, your **graphics driver** with the chip maker's page, and Windows' own waiting updates.

### How to check the download
Compare the SHA-256 of `YUMRAM-Setup-5.19.0.exe` with `SHA256SUMS.txt`.
