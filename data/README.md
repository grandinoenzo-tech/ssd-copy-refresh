# Case-study data

CSV tables (`;` separator, UTF-8) covering Nov 3 – Dec 4, 2026, with version 1.0 of the tool. They are anonymized: no file names, paths, serial number or time of day (dates only; for the write tests, "morning" or "afternoon").

## Watchdog and Windows logs

Built by `tools/build_data.ps1` from the watchdog's control files and the event log.

| File | Contents |
|---|---|
| `events_per_day.csv` | controller resets (stornvme, event 129) and I/Os longer than 30 s on the system volume, per day; a day without a row = zero events |
| `watch_health.csv` | each check: mode, sample size, share of slow old files, median read speeds and volume refreshed |
| `watch_bursts.csv` | each watchdog burst: files replaced, files queued, GB replaced and written, end reason |
| `watch_refreshed_per_day.csv` | bursts, files and GB refreshed per day |
| `watch_slow_samples.csv` | slow files in each sample: speed, date written, category and extension |
| `watch_skips.csv` | files the watchdog skipped, by kind of skip and category |
| `refreshes_per_day_history.csv` | files recorded per day in the refresh history |

## Manual diagnosis

The `report_*.csv` tables, transcribed from the diagnosis report, which is not published because it contains personal data. The first line of each one gives its source section and date.

| File | Contents |
|---|---|
| `report_read_by_age.csv` | uncached reads of 181 large files, by the month the data was written |
| `report_before_after_phase2.csv` | the same files before and after the copy-based swap |
| `report_refresh_phases.csv` | the phases of the manual refresh, before the watchdog |
| `report_final_measurement_nov13.csv` | control measurement after the manual refresh |
| `report_durability_nov19.csv` | reads of the refreshed files one week later |
| `report_write_diagnosis.csv` | write tests from the start of the diagnosis |
| `report_smart.csv` | NVMe SMART/health log readings |

The charts come from `tools/make_figures.py` (Python standard library only), which writes the SVGs to `docs/figures/`.
