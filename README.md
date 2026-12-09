# ssd-copy-refresh

**User-space, copy-based data refresh for an SSD whose reads of old data become very slow. It includes the diagnosis, the tool, and field data from about four weeks of use (Nov 3 – Dec 4, 2026).**

*This is the English edition. The Portuguese edition of the same project is at [ssd-refresh-por-copia](https://github.com/grandinoenzo-tech/ssd-refresh-por-copia).*

> ⚠️ **Use at your own risk.** The routine rewrites your files. Make a complete, verified backup first, and read the [guide](docs/guide.md). Never run write benchmarks on an SSD that is already freezing.

## The problem

A DRAM-less consumer NVMe SSD (KLEVV CRAS C910G 1 TB, Realtek RTS5772DL controller, firmware VF201C82), used as a Windows 11 system drive, started freezing the computer. In 30 days it logged 61 controller resets and 353 I/Os longer than 30 s, plus blue screens. Through all of this, SMART reported a healthy drive with 0 errors and 1% wear. There was no firmware update, no warranty channel in the user's country and no reply from vendor support, so the drive had to stay in service.

The cause: **data written more than 5–10 weeks earlier read at 7–40 MB/s**, with a latency tail typical of read-retry, while a fresh copy of the same bytes read at 4.2 GB/s. The drive's garbage collection has to re-read that slow data, so writes collapse until Windows gives up and resets the controller.

## The solution

1. **Rewriting in place did not help. Copying each file to a new file and swapping it for the original did:** the same files, with the same content (identical SHA-256), went from 22–49 MB/s to 2,683–2,764 MB/s.
2. **Safe swap** (`scripts/replace_by_copy.ps1`). Each file is:
   - copied, then re-read from disk without cache and checked against its SHA-256;
   - flushed to disk once per 128 MB;
   - swapped in with `ReplaceFile`, after checking that its FileId, ChangeTime, extended attributes and hard links have not changed;
   - given back its original timestamps.

   The backup copy is deleted only in the next cycle, and an interrupted swap is recovered automatically.
3. **Watchdog** (`scripts/ssd_refresh.ps1 -Mode Watch`, installed by `scripts/install_watch.ps1`):
   - works only while the PC is idle;
   - measures a sample of old files once a day and refreshes only if 5% or more of them read below 300 MB/s;
   - writes in bursts of up to 1.5 GB or 4,000 files, with up to 13 minutes of rest between them;
   - stops by itself if the controller resets.

## Results (Nov 3 – Dec 4, 2026, version 1.0)

| Measure | Before | After |
|---|---|---|
| Reading old files | 22–300 MB/s, 4 KB p99 of 3.2 ms | 2,247–3,241 MB/s, p99 of 0.12–0.24 ms |
| Slow old files in the daily sample | 35% | 10.3% (before the next aging wave) |
| Controller resets | 252 in 96 days (2.6 per day) | 2 in 23 days (0.09 per day) |
| I/Os longer than 30 s | 353 in 29 days | 20 in 23 days |
| Files refreshed | — | ~353 thousand (226 GB, about 4.4% of all writes in the period), none lost |

The tables behind these numbers are in [`data/`](data/README.md). The full case study, with method, limitations and threats to validity, will be added here later.

The defect **persists**: this works around it, it does not fix it. Replacing the drive is still the definitive solution.

## Related tools

Refreshing data is not a new idea:
- the Samsung 840 EVO case (2014–2015), fixed with a periodic firmware refresh;
- per-sector rewriting tools such as DiskFresh and SpinRite 6.1;
- copy-based refresh of files guided by measured read speed, in [ColDataRefresh](https://github.com/infrost/ColDataRefresh) (2024).

What this project adds is a swap that is safe while the system is in use (`ReplaceFile`, SHA-256 re-read from disk without cache, identity guards, deferred backup, recovery from interruptions) and continuous operation that respects idle time and the pace an unstable controller can take.

## Usage

Requirements:
- Windows 10 or 11 with PowerShell 5.1;
- an NTFS volume;
- a complete, verified backup;
- at least 30 GB of free space.

```powershell
# 1) diagnosis, read only: count controller resets and read the NVMe SMART/health log
powershell -ExecutionPolicy Bypass -File .\scripts\diagnostics\count_nvme_resets.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\diagnostics\read_nvme_smart.ps1

# 2) check, read only: measure old and recent files and write ssd_health.csv
powershell -ExecutionPolicy Bypass -File .\scripts\ssd_refresh.ps1 -Mode Check

# 3) simulation: show what would be refreshed, without writing anything
powershell -ExecutionPolicy Bypass -File .\scripts\ssd_refresh.ps1 -Mode Refresh -Simulate

# 4) install the watchdog (PowerShell as administrator)
powershell -ExecutionPolicy Bypass -File .\scripts\install_watch.ps1
```

To follow its progress, open `watch_status.txt` in the repository folder. The [guide](docs/guide.md) has the step-by-step instructions and explains each warning. To uninstall, run `install_watch.ps1 -Remove`.

> The English and Portuguese editions use the same lock (mutex), so the two watchdogs never run at the same time. Install only one of them.

## Versions

- **1.1** (Dec 9, 2026): a full rest after bursts with many files or that took long, bursts of at most 4,000 files, and cleanup of the backups of hidden files.
- **1.0** (Dec 4, 2026): the version used in the case study.

Details in [CHANGELOG.md](CHANGELOG.md).

## Layout

| Folder | Contents |
|---|---|
| `scripts/` | safe swap, watchdog, installer, cleanup of `ReplaceFile` leftovers |
| `scripts/diagnostics/` | read speed by data age, single-file detail, controller resets, SMART (all read only) |
| `docs/` | user guide |
| `data/` | the anonymized data (CSV) from the case study; timestamps reduced to dates |
| `tools/` | data and chart generation (`build_data.ps1`, `make_figures.py`, Python standard library only) |

## About this English edition

- Comments, messages, parameters, modes, file names and documentation are in English.
- Internal function and variable names (for example `FechaBak` and `$fila`) are kept from the original Portuguese code on purpose. That way each English script can be checked token by token against the Portuguese one, with only comments, text and parameter names allowed to differ, so that the two editions are guaranteed to have the same logic.

## Citation

See [CITATION.cff](CITATION.cff). A Zenodo DOI will be added with a future release.

## License

Code: [MIT](LICENSE). Text and data: [CC BY 4.0](LICENSE-docs.md).
