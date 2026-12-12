## 📥 Download PowNin

[![Download for macOS](https://img.shields.io/badge/Download_for_macOS-v1.0.0-orange?style=for-the-badge&logo=apple)](https://github.com/Pawankrjb/PowNin/releases/download/v1.0.0/PowNin-1.0.0.dmg)

## 🚀 Installation Guide

1. Download `PowNin-1.0.0.dmg`.
2. Open the DMG file.
3. Drag PowNin into the Applications folder.
4. Launch PowNin.

> [!IMPORTANT]
> ### ⚠️ First-Time Opening on macOS
>
> PowNin is currently an independent project
> without Apple notarization.
>
> macOS may display the following warning:
>
> **"Apple could not verify PowNin.app is free
> of malware."**
>
> If you trust the source and have verified
> your download, follow these steps:
>
> 1. Click **Done**.
> 2. Open **System Settings**.
> 3. Navigate to **Privacy & Security**.
> 4. Scroll down to the **Security** section.
> 5. Find **PowNin.app** and click **Open Anyway**.
> 6. Authenticate using Touch ID or your password.
> 7. Confirm **Open**.
>
> This is normally required only on the first launch.
>
> [Official Apple Installation Guidance](https://support.apple.com/en-in/102445)

## 🔒 Privacy & Security

- Local file scanning and analysis.
- No mandatory account registration.
- No automatic file deletion.
- Recoverable cleanup through Smart Bin.
- Optional GitHub update checks.
- Source code available for inspection.

> [!WARNING]
> Always review selected files before cleaning.
> Permanent deletion cannot be undone.
> Keep a backup of important data.

## 💻 System Requirements

| Requirement | Supported |
|-------------|-----------|
| Operating System | macOS 14 Sonoma or later |
| Processor | Apple Silicon (M1 and newer) |
| Price | Free |
<div align="center">
  <img src="Resources/Logo.png" alt="PowNin penguin" width="112">
  <h1>PowNin</h1>
  <p>A native macOS storage analyzer and cleanup app built with SwiftUI and C.</p>
  <p><strong>Version 1.0.0</strong> · macOS 14+ · Apple Silicon · Development build</p>
</div>

PowNin helps you find what’s taking up space on your Mac, review files before removing them, and restore items to their original folders if you change your mind.

[Build from source](#build-from-source) · [First cleanup](#first-cleanup) · [Smart Bin](#smart-bin) · [Privacy](#privacy)

## Features

| Tool | What you can do |
| --- | --- |
| **Storage Analyzer** | Explore an interactive map of your disk, drill into folders, and inspect the 100 largest files in a location. |
| **Smart Clean** | Search supported caches, review their paths and sizes, and exclude folders you want to keep. |
| **Deep Scan** | Review browser storage, old logs, developer caches, and eligible build folders. |
| **Applications** | Sort apps by size or last recorded use, quit running apps, and move eligible app bundles to Smart Bin. |
| **File Manager** | Find large files, installers, duplicates, broken links, and possible app leftovers. |
| **Developer Tools** | Inspect project directories, Xcode data, and Docker disk images. Docker images show both virtual size and space used on disk. |
| **Status** | Monitor CPU, memory, storage, network activity, battery, and thermal state where available. |

Choose **Default**, **Light**, **Dark**, **Black & White**, or **Mac Glass** in Settings.

## Build from source

Use an Apple Silicon Mac with Swift 6.2 or newer and the macOS 26 SDK or newer. The app targets macOS 14 and later.

1. Download or clone the repository.
2. Open Terminal in the folder containing `build.sh`.
3. Run the build and open the resulting disk image.

```bash
bash build.sh
open PowNin-1.0.0.dmg
```

4. Drag **PowNin** into **Applications**.

The build script compiles for the host architecture, signs the app locally, runs automated checks, and verifies the disk image. Rebuilding replaces the previous DMG.

> [!NOTE]
> This development build uses an ad hoc signature. It has no Developer ID signature or Apple notarization. macOS may block a downloaded copy. Intel Mac compatibility has not been verified.

## First cleanup

1. Open **Storage Analyzer** and choose **Home**, **Whole Disk**, or a specific folder. Click a block to explore it.
2. Add folders you want to keep under **Protection**.
3. Open **Deep Scan** and choose a mode.

| Mode | What it includes |
| --- | --- |
| **Safe Clean** | Supported app and package caches. |
| **Deep Clean** | Everything above, plus eligible logs older than 30 days, offline web storage, and additional caches. |
| **Advanced Clean** | Everything above, plus qualifying build outputs and dependencies such as Rust targets and older Node.js dependencies. |

4. Choose **Recommended** or select individual items. Expand each category to check the paths.
5. Save your work, sync offline changes, and finish builds or package installs. Quit related apps before choosing **Review & Clean** → **Move to Smart Bin**.

**Recommended** selects standard items without a detected running app. PowNin cannot detect every background process. Removing dependencies may require a download or rebuild.

## Smart Bin

Smart Bin stores items separately from macOS Trash. Moving an item there keeps it on disk and allows recovery.

| Action | Result |
| --- | --- |
| **Restore** | Returns one item to its original path. |
| **Restore Selected** | Returns the selected items visible under the current filter. |
| **Restore All** | Attempts to return every item, including those hidden by search. |
| **Delete Permanently** | Removes the selected items after confirmation. |
| **Empty PowNin Trash** | Removes all eligible Smart Bin items, including those hidden by search. Leaves macOS Trash untouched. |

If the original path is occupied, PowNin keeps the item in Smart Bin. Rename or move the conflicting item before trying again. Manual moves are limited to eligible files and subfolders on the same volume.

> [!WARNING]
> Permanent deletion cannot be undone. Advanced Clean also offers **Delete forever** for certain standard app caches after a second confirmation. This bypasses Smart Bin. Keep a separate backup of important files. Moving synced files can affect other devices.

## Privacy

PowNin performs scans locally. It keeps preferences and up to 50 cleanup reports on your Mac. Reports may include file paths.

| Local folder | Contents |
| --- | --- |
| `~/Library/Application Support/in.sunnykishan.PowNin/SmartBin` | Recoverable items and their original locations. Keep this folder intact while you need those items. |
| `~/Library/Caches/in.sunnykishan.PowNin/Analyzer-v1` | Up to eight scan summaries containing paths, sizes, counts, and metadata. |

Use **Clear history** in Settings to remove cleanup reports. The history button beside **Rescan** clears Analyzer snapshots separately.

## Reading scan results

- **Queued** means a folder is waiting to be measured. **≥** indicates a running or incomplete estimate.
- **Cached** means a saved result is visible while PowNin checks for changes. If macOS file history is unavailable, PowNin runs a full background scan. Choose **Rescan** to start fresh.
- **Unknown** under Last Used means no usage date was available. PowNin supplements Spotlight dates with foreground activity observed during the current session.
- **Uninstall** moves only the app bundle. Separate preferences, documents, and support files remain in place. Some apps require their vendor’s uninstaller.

## Development

The default build checks selection, protection rules, Smart Bin recovery, storage mapping, and sparse disk images using temporary fixtures. It also checks the installed app inventory and available system metrics.

For additional local diagnostics, run either command from the project root.

```bash
# Scan supported cleanup locations and report sizes
POWNIN_DEEP=1 bash build.sh

# Measure installed application bundles
POWNIN_MEASURE=1 bash build.sh
```

Both commands rebuild the disk image. Neither diagnostic requests cleanup.

## Update notifications

Settings shows the installed version and build. Automatic checks contact the [PowNin GitHub releases API](https://api.github.com/repos/Pawankrjb/PowNin/releases/latest) at launch and approximately every six hours while the app is running. You can turn these checks off or use **Check for Updates**. GitHub receives the network request and app version. No storage scan or file list is sent.

A newer stable release shows a single orange badge on Home and Settings. Open **Settings → View release**, download the DMG, quit PowNin and replace the app in Applications. Installation is manual. The development builds numbered 15 and earlier require a manual switch to 1.0.0.

### Publishing the next version

1. Increment both version values in Info.plist. For example, use 1.0.1 and build 20. The DMG filename and update tests follow the version automatically.
2. Build and test the app. Sign and notarize it before public distribution.
3. Publish a public stable GitHub Release in Pawankrjb/PowNin using the matching tag, for example v1.0.1. Attach the DMG and mark the release as latest. A commit, tag alone, draft or prerelease does not trigger the badge.
