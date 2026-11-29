## YUMRAM 5.23.0 - Hardware health, browser extension audit, tidy up

- **Health check** now checks your **battery** (how much charge it still holds compared with new - from 6 months of history, so a faulty gauge reading cannot fool it, with calibration advice) and your **drives** (Windows' health status).
- **Security** lists every **browser extension** in Chrome, Edge, Brave, Vivaldi, Opera and Firefox, and flags ones that did not come from the official store.
- **Tidy up** (Disk cleanup): finds **broken shortcuts** on the Desktop and Start menu and **empty folders**; the ones you tick go to the Recycle Bin.
- **More app caches**: Slack, Claude desktop, Java, Adobe Reader, GIMP, VLC, Zoom logs and Office logs.
- A gentle **weekly reminder** to run the health check.
- If the **Free RAM shortcut** (Ctrl+Alt+R) is taken by another program, YUMRAM picks a free one and tells you which.

### How to check the download
Compare the SHA-256 of `YUMRAM-Setup-5.23.0.exe` with `SHA256SUMS.txt`.
