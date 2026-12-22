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
  <img src="Resources/Logo.png" alt="PowNin penguin" width="100">
  <h1>PowNin</h1>
  <p>See what’s taking up space on your Mac. Choose what to remove and restore it if you change your mind.</p>
  <a href="https://github.com/Pawankrjb/PowNin/releases/download/v1.0.0/PowNin-1.0.0.dmg"><img src="https://img.shields.io/badge/Download_for_macOS-v1.0.0-F28B30?style=for-the-badge&amp;logo=apple&amp;logoColor=white&amp;labelColor=252525" alt="Download PowNin v1.0.0 for macOS"></a>
  <p><strong>Apple Silicon (M1 or newer)</strong> &nbsp;·&nbsp; macOS 14 Sonoma or later</p>
  <p><a href="#install">Install</a> &nbsp;·&nbsp; <a href="#first-cleanup">First cleanup</a> &nbsp;·&nbsp; <a href="#smart-bin">Smart Bin</a> &nbsp;·&nbsp; <a href="https://github.com/Pawankrjb/PowNin/releases">All releases</a></p>
</div>

## Install

1. Open [PowNin-1.0.0.dmg](https://github.com/Pawankrjb/PowNin/releases/download/v1.0.0/PowNin-1.0.0.dmg).
2. Drag **PowNin** into **Applications**, then open it from there.

> [!IMPORTANT]
> **Seeing “PowNin.app Not Opened”?** This build is locally signed and hasn’t been notarized by Apple. Only proceed if you trust the source and have verified the download.
>
> After trying to open the app, go to **System Settings → Privacy & Security → Open Anyway**. [Read Apple’s guidance](https://support.apple.com/en-in/102445).

## First cleanup

1. **Find large folders.** Open **Storage Analyzer → Home**. Click a block to explore a folder, or choose **Largest Files** to see what takes up the most space.
2. **Choose what to keep.** Add folders to **Protection** to exclude them from cleanup.
3. **Review before removing.** Open **Deep Scan → Safe Clean**, run the scan and click **Recommended**. Expand each group to check the paths.
4. **Move your selection.** Save your work, close related apps and choose **Review & Clean → Move to Smart Bin**.

| If you want to… | Choose | What you’ll see |
| --- | --- | --- |
| Start with everyday caches | **Safe Clean** | App and package caches |
| Look for more space | **Deep Clean** | Additional caches, offline web data and eligible logs over 30 days old |
| Review developer projects | **Advanced Clean** | Build outputs and dependencies that may need to be downloaded or rebuilt |

## Smart Bin

**Moving items to Smart Bin keeps them on disk.** You can restore them to their original folders before permanently deleting them.

| Action | What happens |
| --- | --- |
| **Restore Selected** | Returns selected items to their original paths. If a name is taken, the item stays in Smart Bin. |
| **Delete Permanently** | Removes only the selected items and can free up space. |
| **Empty PowNin Trash** | Removes all eligible Smart Bin items, including those hidden by search. Your macOS Trash stays untouched. |

> [!WARNING]
> Permanent deletion cannot be undone. **Delete forever** in Advanced Clean bypasses Smart Bin. Back up important files and finish syncing before cleanup.

## More tools

- **Applications** — Sort by size or last use. Choose **Uninstall** to review matching files in your Library. The app alone is selected by default. Select individual items or **Select All** to include caches, logs, preferences and stored app data. Check paths for local documents and unsynced work before moving them. PowNin uses bundle IDs and known product folders, so custom locations may remain. Shared group folders and protected paths are excluded. Restore individual items in Smart Bin or delete them permanently to free space.
- **File Manager** — Find duplicates, large files, old installers and broken links.
- **Developer Tools** — Inspect Xcode builds, project folders and Docker’s actual disk usage.
- **Status** — Check CPU, memory, disk space, network activity and battery health.

## Help and details

<details>
<summary><strong>How do I update PowNin?</strong></summary>

Open **Settings → Check for Updates**. An orange **1** appears when a newer stable release is available. Select **View release**, download the DMG, quit PowNin and replace the app in Applications.

Automatic checks run at launch and about every six hours while PowNin is open. You can turn them off in Settings.

</details>

<details>
<summary><strong>Why do some sizes or dates look incomplete?</strong></summary>

**Queued** means the folder is waiting to be measured. **≥** indicates a partial size. **Cached** shows the previous result while PowNin checks for changes. Choose **Rescan** for a fresh scan.

**Last used · Unknown** means PowNin has no usage date for that app. It may still be in use.

</details>

<details>
<summary><strong>What stays on my Mac?</strong></summary>

Scans run locally. Update checks send the app version to GitHub. Your file list and scan results stay on your Mac.

- **Settings → Clear history** removes cleanup reports.
- The history button beside **Rescan** clears saved Analyzer results.
- Smart Bin keeps recoverable items in `~/Library/Application Support/in.sunnykishan.PowNin/SmartBin`. Keep this folder intact until you’ve restored or permanently removed its contents.

</details>

<details>
<summary><strong>Build from source</strong></summary>

Use Swift 6.2 or newer and the macOS 26 SDK or newer. From the repository root, run

```bash
bash build.sh
open PowNin-1.0.0.dmg
```

The script compiles the SwiftUI and C sources, signs the app locally, runs automated checks and verifies the DMG.

</details>

---

[Report a bug](https://github.com/Pawankrjb/PowNin/issues) · [View releases](https://github.com/Pawankrjb/PowNin/releases)
