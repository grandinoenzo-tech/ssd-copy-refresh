# SSD watchdog: step-by-step guide

## What it does

Some SSDs read data that was written a few weeks ago much more slowly, because their firmware does not refresh the cells. Copying the file to another place on the SSD fixes it. The watchdog does that on its own, and only while the PC is idle.

- **When it works:** only when there has been no keyboard or mouse input for 20 minutes, no game, video or full-screen app is running, and the disk is quiet.
- **When it refreshes:** once a day it measures a sample of old files, and it refreshes only if it finds slow ones.
- **Pace:** chunks of up to 1.5 GB with 13 minutes of rest between them and no daily cap, which comes to about 7 GB per hour. Adjust `-BurstGB` and `-RestSec` to what your drive can take.
- **If you start using the PC again:** it stops within seconds and continues later.
- **Safety:** it verifies every file before and after the swap. If anything goes wrong (a verification error, an SSD reset, a failed swap), it **stops** and waits for you.

**Before anything else:** make a complete, verified backup. The watchdog rewrites your files.

## 1. Install (once)

1. Open the Start menu and type `PowerShell`.
2. Right-click "Windows PowerShell" and choose "Run as administrator".
3. Run this, replacing `<repository-folder>` with the folder where you downloaded this repository:

   ```powershell
   powershell -ExecutionPolicy Bypass -File "<repository-folder>\scripts\install_watch.ps1"
   ```

4. You should see: `All set: the watch is installed and running.`

The watchdog runs without a window and starts again when you sign in to Windows. If it stops for any reason, Task Scheduler restarts it within an hour. Its control files (log, history, warnings) are kept in the repository folder.

## 2. Follow its progress (whenever you like)

Open `watch_status.txt` in the repository folder. It shows:
- what the watchdog is doing now, or why it is waiting;
- the last check, including what share of old files was slow;
- how much it has written today;
- how many times the SSD has reset.

The full history is in `watch_log.txt` and `ssd_health.csv`.

## 3. If `watch_status.txt` shows a warning

**"SAFETY STOP: see STOP_LOCK.txt and watch_log.txt"**

The watchdog stopped on purpose and will not touch anything until you release it.
1. Open `STOP_LOCK.txt`, which states the reason, and `issues.txt` if it exists.
2. Check the cases listed there. Nothing is deleted in these cases.
3. To release it once you have checked, delete or move `STOP_LOCK.txt`.

**"ATTENTION: For N days the watch has not been able to check the SSD"**

Some program is keeping the PC "busy": a paused video, an open game, or something asking the screen to stay on. The warning names the cause. Close that program before leaving the PC idle.

**"There are cases to review in issues.txt"**

Review the cases listed. Nothing was deleted.

## 4. Update or uninstall

- **Reinstall** (for example, after updating the scripts): repeat step 1. The watchdog finishes the chunk it is working on, stops, and comes back running the new version.
- **Uninstall:** run this in PowerShell as administrator:

  ```powershell
  powershell -ExecutionPolicy Bypass -File "<repository-folder>\scripts\install_watch.ps1" -Remove
  ```

  It finishes the current chunk, completes any pending swaps, and stops. None of your files are deleted.

## Good to know

- Leave the PC on and idle now and then, at night for example. That is when the watchdog works.
- Do not keep `ssd_health.csv` open in Excel. Use `watch_status.txt` instead.
- During a swap, files ending in `.~refresh.tmp` and `.~refresh.bak` briefly appear next to yours. Do not delete them: the watchdog removes them in the next cycle.
- Files larger than 4 GB are not refreshed automatically. They are listed in `large_files.txt`.
- Hard-linked files (for example, Python libraries that `uv` shares between environments), protected files (`WindowsApps`) and files in use are skipped.
- The daily sample also measures the files the watchdog cannot swap. If there are many of them, the share of slow files stays high even after it has refreshed everything it can.
- Known limitations of this version:
  - the backup (`.~refresh.bak`) of a hidden file is not deleted in the next cycle;
  - the rest after bursts of thousands of tiny files is shorter than it should be.
- This **works around** the defect; it does not fix it. Replacing the SSD is still the definitive solution.
