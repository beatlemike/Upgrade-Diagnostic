<img src="macOS%20Upgrade%20Diagnostic%20Icon.png" alt="macOS Upgrade Diagnostic" width="128">

# macOS Upgrade Diagnostic
![platform][platform-Jamf-shield] ![language][language-zshell-shield] ![ui][ui-swiftDialog-shield]

**macOS** script for use in **Jamf** that collects pre-flight info on a Mac computer before a major macOS upgrade, logs it for review and shows the results in swiftDialog.

---

## Script Overview

| Script | Disk Space | MDM & Tokens | Deferrals & DDM | SOFA Deferral Dates | swiftDialog Results |
|--------|------------|--------------|-----------------|---------------------|---------------------|
| [macOS Upgrade Diagnostic.zsh](macOS%20Upgrade%20Diagnostic.zsh) | ✅ | ✅ | ✅ | ✅ | ✅ |

---

## Table of Contents

- [What It Does](#what-it-does)
- [Where It Looks](#where-it-looks)
- [How It Works](#how-it-works)
- [Usage](#usage)
- [Notes for Developers](#notes-for-developers)

---

## What It Does

- Logs the Mac computer's hostname, macOS version, build and architecture
- Checks free space on the boot volume against a minimum threshold
- Reports MDM enrollment, supervision and Bootstrap Token status
- Reports Secure Token status for every local user (UID 500+) and the logged-in user's APFS volume ownership
- Checks for available updates that require a restart and lists the Software Update catalog
- Reports software update deferrals from a Restrictions profile and the DDM update target, deadline and deferral periods
- Lists available full installers, with deferral end dates worked out from the SOFA feed
- Lists the OS updates the Mac computer reports to MDM and when each one's deferral ends
- Shows a swiftDialog progress window while it runs, then a results window with a pass/warning row for each check and a **Show Log** button
- Read-only: makes no changes to the Mac computer

---

## Where It Looks

**Binaries:**
- `/usr/bin/profiles`
- `/usr/sbin/softwareupdate`
- `/usr/libexec/mdmclient`
- `/usr/sbin/sysadminctl`
- `/usr/sbin/diskutil`
- `/usr/bin/dscl`
- `/usr/bin/plutil`
- `/usr/bin/jq`
- `/bin/df`
- `/usr/local/bin/dialog`

**Files:**
- `/Library/Managed Preferences/com.apple.applicationaccess.plist` (Restrictions profile deferrals)
- `/var/db/softwareupdate/SoftwareUpdateDDMStatePersistence.plist` (DDM update state)
- `/var/tmp/dialog_macos_upgrade_diagnostic.log` (swiftDialog command file, removed when done)

**SOFA feed:**
```
https://sofa.macadmins.io/v2/macos_data_feed.json
```

**Log file:**
```
~/Library/Logs/ORG/macOS Upgrade Diagnostic <date>.log
```
Falls back to `/Library/Logs/ORG/` if no user is logged in.

---

## How It Works

1. **Begin Log**
   - Gets the logged-in user and home folder, and notes if nobody is logged in
   - Creates the Logs folder and chowns it to the user if it's in their home
   - Opens the swiftDialog progress window, unless it's running headless

2. **System Info**
   - Logs hostname, macOS version, build and architecture

3. **Disk Space Check**
   - Logs total, used and free space on `/`
   - Warns if free space is below `min_free_space` (default 25GB)

4. **MDM & Tokens**
   - Logs `profiles status -type enrollment`, trimming the MDM server down to its host
   - Treats the Mac computer as supervised if it's enrolled via ADE or user approved
   - Logs Bootstrap Token status and Secure Token status for each local user (UID 500+)
   - Looks up the logged-in user's GUID and checks if they're a volume owner on the Data volume

5. **Software Update**
   - Runs `softwareupdate --list` once, warns if any update shows `Action: restart` and logs the catalog
   - Logs any deferrals from a Restrictions profile
   - Lists full installers, swapping `Deferred: YES` for the date the deferral ends from SOFA
   - Lists `mdmclient AvailableOSUpdates` and the updates reported to MDM, sorted by name then newest version (skipped on macOS 27)
   - Logs the DDM update target, build, deadline and deferral periods
   - Logs the last 20 lines of update history

6. **Results**
   - Closes the progress window and shows a results window with every check, plus a list of any warnings
   - **Show Log** opens the log for the logged-in user

7. **Exit**
   - Logs the log file path
   - Exits with `0` via `exitScript`

---

## Usage

Intended to be deployed as a Jamf policy:

- Must be run as `root`
- Run on a Mac computer before a major macOS upgrade to check readiness
- Self Service (Software Center) to see the results window, or headless for a log only
- No logged-in user required; user-specific checks and swiftDialog are skipped if nobody is logged in

**Parameters:**

| Parameter | Variable | Description | Default |
|-----------|----------|-------------|---------|
| 4 | `min_free_space` | Minimum free space in GB before warning | `25` |
| 5 | `run_headless` | Skip swiftDialog and run silently (`Yes` or `No`) | `No` |

---

## Notes for Developers

- swiftDialog only shows when `run_headless` isn't `Yes`, `dialog` is installed and someone is logged in
- The progress window is 600 wide and the results window is 850 wide, with the results height sized to fit every row (up to 900)
- swiftDialog list items break on commas, so commas are stripped from result text
- The DDM deadline is shown two ways: `Dec 25, 2026 at 12:59 AM` in the log and `12/25/2026 12:59AM` (`ddm_deadline_short`) in the results window
- SOFA deferral dates use the DDM deferral periods, and fall back to the Restrictions profile ones
- Full installer deferral dates from `mdmclient` aren't reliable, so those come from SOFA instead
- macOS 27 dropped `mdmclient AvailableOSUpdates`, so both MDM sections are skipped there and the progress bar jumps ahead to stay in step
- Avoids `profiles show -type enrollment` since macOS 13+ rate limits it to 10 requests per 24 hours on org-owned Mac computers
- `softwareupdate --list` output is stored in `update_list` and reused so it only runs once
- `logOutput` pipes multi-line command output through `logMe` without timestamps

[platform-Jamf-shield]: https://img.shields.io/badge/platform-Jamf-blue
[language-zshell-shield]: https://img.shields.io/badge/language-zshell-green
[ui-swiftDialog-shield]: https://img.shields.io/badge/ui-swiftDialog-yellow
