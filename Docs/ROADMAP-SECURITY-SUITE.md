# YUMRAM security suite - plan (ClamAV built in, stronger scanning, VPN)

Goal: YUMRAM is the one program for PC care *and* protection. ClamAV comes with YUMRAM, YUMRAM makes it stronger,
and YUMRAM connects a VPN by itself.

## Facts the plan is built on
- **ClamAV is only a virus scanner.** It has no VPN, no firewall and no real-time guard on Windows. Its licence is
  GPLv2: YUMRAM may ship it and change it, as long as the changed ClamAV source is published too.
- **ClamAV can load YARA rules** (`.yar` files in its database folder, since 0.99), the format most malware researchers
  publish detections in. Rule sets carry their own licences: check each before shipping it.
- **A VPN needs servers.** Running our own costs money every month and makes us answerable for users' traffic. The
  open-source way: YUMRAM connects with **WireGuard** (the open protocol Proton and Mullvad use) and the user's own
  config. Proton's free plan offers downloadable WireGuard configs.

## Phase 1 - ClamAV comes with YUMRAM
- The Setup installer includes the official ClamAV Windows build (SHA-256 checked when YUMRAM is built, program files
  only). Setup grows from about 0.5 MB to about 45 MB. The zip used by the auto-updater stays small: it fetches the
  engine itself, as it does today.
- The virus list (about 110 MB, then a few MB a day) downloads on first start, with progress shown, instead of the user
  pressing Install ClamAV.
- ClamAV updates are checked with YUMRAM's own updates.

## Phase 2 - "YUMRAM Shield": a stronger ClamAV, built around the engine
- **Fast resident engine (clamd)** while "Check new downloads" is on: signatures load once, so each new download is
  scanned in under a second instead of 30 s. It uses about 1 GB of RAM, so it is opt-in and unloads after 15 idle minutes.
- **More detections:**
  - YARA rule sets whose licences allow redistribution.
  - MalwareBazaar's daily malware hashes (free abuse.ch key).
  - Signature health shown in the panel.
- **Scan where malware arrives:**
  - USB drives as they are plugged in.
  - Right-click > "Scan with YUMRAM" in File Explorer.
  - Browser download folders.
  - A weekly scheduled Quick scan.
- **Better results:** each find gets a plain explanation, a VirusTotal hash lookup (only the hash is sent, only on
  request), and quarantine.

## Phase 3 - our own ClamAV build (only if Phase 2 hits engine limits)
- Build ClamAV from source with YUMRAM defaults (Windows-tuned limits, smaller install), signed with YUMRAM's certificate.
- Publish the changed source in a public `clamav-yumram` repository (required by GPLv2).

## VPN in YUMRAM
- **Connect / disconnect inside YUMRAM** using WireGuard (MIT / GPLv2):
  - YUMRAM installs the official WireGuard for Windows with the user's OK (about 3 MB, administrator once).
  - It imports the user's config (Proton free, Mullvad or any provider) and runs the tunnel as a service.
  - Status, leak check and kill switch all live in Security.
- The open-Wi-Fi warning gets a **Connect VPN now** button.
- The existing check (what websites see, leak detection) confirms the tunnel works.
- Own VPN servers: not planned, because of the cost and the legal responsibility.

## Licence
- Recommended for YUMRAM: **GNU GPLv3** (a desktop program; copyleft, so nobody can make a closed copy). AGPLv3 adds
  rules for programs run as a web service, which YUMRAM is not, though it would do no harm.
- Copyright holder: **BMJ Software**.
- Running ClamAV as a separate program keeps the two licences apart (GPLv2 for ClamAV, GPLv3 for YUMRAM).
