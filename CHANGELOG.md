# Changelog

## 1.1 (Dec 9, 2026)

Fixes to the watchdog (`scripts/ssd_refresh.ps1`) for two problems seen in real use. If you already run 1.0, repeat the installation (step 1 of the [guide](docs/guide.md)) so the watchdog loads the new version.

- **Rest after bursts of small files.** In 1.0 the rest was proportional only to the GB written: 13 min for 1.5 GB, none below 0.1 GB. A burst of thousands of small files writes little but wears the controller out. In the case study, a burst of 12,000 files (1.1 GB, 28 min at 1 MB/s) got only 9.5 min of rest and was followed by a controller reset. Now a burst that replaced 2,000 files or more, or that took 5 min or more, gets the full rest (`-RestSec`).
- **Smaller bursts.** `-BurstFiles` went from 12,000 to 4,000.
- **Backup of a hidden file.** The `.~refresh.bak` of a hidden file inherits the hidden attribute, and 1.0 could not read its streams (`Get-Item -Stream` without `-Force`). The `.bak` stayed next to the file forever, waiting, even though the file had already been swapped and was intact. Now it is checked and deleted in the next cycle, like the others.

The case-study results were measured with version 1.0.

## 1.0 (Dec 4, 2026)

The version used in the case study (Nov 3 – Dec 4, 2026): safe swap by copy, watchdog, installer, leftover cleanup and diagnostic scripts.
