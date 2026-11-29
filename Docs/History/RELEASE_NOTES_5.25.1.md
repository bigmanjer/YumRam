## YUMRAM 5.25.1 - Updates that finish, a better Security page, speed test, forced uninstall

YUMRAM has a new home: **github.com/bmjsoftware/YumRam**. Copies you already have find this update by themselves.
This release brings everything since 5.22.0.

**Updates and repairs**
- **Program updates finish, or say why**: installers that need administrator rights (OpenOffice) are retried behind one Windows permission prompt, and a program only shows *Updated ✓* after YUMRAM has read the new version back.
- The **update count** stays current on its own - no more pressing Check again.
- **BIOS**: the exact firmware date, and the button opens your model's own BIOS page (ASUS, Dell, Lenovo).

**Security**
- The Security page has **sections**: Protection, Threats & scans, Network, Privacy, Browsers.
- **Privacy**: which apps used your camera, microphone and location, and when.
- **Network**: which programs accept connections from other computers.
- **Check on VirusTotal** for suspicious files (only the file's SHA-256 is sent, when you click).
- ClamAV can **check USB drives** when you plug them in and run a **weekly quick scan** (both optional).
- **Browser extension audit** and a **weekly health check reminder**.

**Your PC**
- **Speed & latency test** (Health check): RAM and CPU cache latency, RAM type, speed and channels, the graphics card's PCIe link - and OCCT for full stress tests.
- **Health check** also covers battery wear, drive health, and services or programs that run for nothing.
- **Forced uninstall**: programs that are not in Windows' installed list (they used to be impossible to find) can be removed, with everything shown first.
- **File types** (Disk cleanup): what kinds of files fill a folder. **Tidy up** finds broken shortcuts and empty folders.
- **Intelligence**: no more Microsoft items stuck in Review, a working *Re-check all*, and Roblox / VoiceMeeter recognised.

YUMRAM is now free software under the **GNU GPL v3 or later**.

### How to check the download
Compare the SHA-256 of `YUMRAM-Setup-5.25.1.exe` with `SHA256SUMS.txt`.
