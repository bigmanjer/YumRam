## YUMRAM 5.27.2 - YUMRAM's own threat database, Scan with YUMRAM

- **YUMRAM threat database**: YUMRAM now builds its own malware rule set every day - malware-family rules from open rule sets plus YUMRAM's own rules (the first one catches hidden crypto-miners in cracked games). Every rule is tested against 12,000 clean Windows programs and dropped if it raises a false alarm. It downloads with the virus list, is SHA-256 checked, and can be switched off in Security > ClamAV. Scans are not slower with it.
- **Scan with YUMRAM**: right-click a file, folder or USB drive (Windows 11: *Show more options*) and YUMRAM checks it straight away. Opt-in in Security > ClamAV; for your account only, no administrator needed.
- Includes everything from 5.27.1 (stability-test, duplicate and packaging fixes).

### How to check the download
Compare the SHA-256 of `YUMRAM-Setup-5.27.2.exe` and `YUMRAM-5.27.2.zip` with `SHA256SUMS.txt`.