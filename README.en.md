# mac-storage-setup

[中文](README.md) | **English**

[![CI](https://github.com/binhtruongrntll-ui/mac-storage-setup/actions/workflows/ci.yml/badge.svg)](https://github.com/binhtruongrntll-ui/mac-storage-setup/actions/workflows/ci.yml)

One command to move big folders, AI models and developer caches from your Mac to an external SSD. Every original path keeps working, so apps, scripts and project settings need no changes.

Made for Macs with a 256GB / 512GB internal disk and an external SSD. Works on Intel and Apple silicon Macs and installs nothing.

## Run it

Open Terminal, paste this line and press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/binhtruongrntll-ui/mac-storage-setup/v1.0.0/mac-storage-setup.sh -o ~/mac-storage-setup.sh && bash ~/mac-storage-setup.sh
```

The script scans first and shows a checklist; nothing changes until you confirm. To only see the plan:

```bash
bash ~/mac-storage-setup.sh --dry-run
```

The checklist looks roughly like this (numbers are only an example):

```text
== What can be done ([x] = recommended) ==
  [ ]  1. Folder ~/Downloads  18.4 GB
  [x]  2. Folder ~/Projects  96.2 GB
  [x]  3. Hugging Face models & datasets  41.7 GB
  [x]  4. Ollama models  23.5 GB
  [x]  5. iPhone / iPad backups  58.0 GB
  [x]  6. Clear Xcode DerivedData (rebuilt automatically)  12.6 GB
  [x]  7. Turn off disk sleep so the drive doesn't drop after sleep (admin password)
Type numbers to toggle (e.g. 2 5), a = all, n = none, Return to continue:
```

The interface follows your macOS language (Chinese or English). Force one with `MSS_LANG=en` or `MSS_LANG=zh`.

## What it does

| Category | What | How |
|---|---|---|
| Big folders in your home folder | Folders of 1GB or more; drag any other folder into the window to add it | Moved, with a link left behind |
| AI models | Hugging Face, Ollama, LM Studio, PyTorch, Whisper | Moved + linked, environment variables where useful |
| Developer caches | uv, pip, npm, Yarn, Bun, Playwright, Gradle, Maven, Cargo, Go, Android SDK | Same |
| iPhone / iPad backups | Device backups made in Finder | Moved + linked |
| Xcode | Archives moved; optionally clears DerivedData and iOS DeviceSupport; deletes unavailable simulators | Xcode itself stays on the startup disk, as Apple requires |
| Unity | Points Unity Hub's install location to the drive and moves installed editors | Hub setting |
| System | Turns off disk sleep (avoids drives dropping after sleep) and mounts the drive at boot | Asks for your password once |

Only items that exist on your Mac are listed. Downloads, Movies and Music are unticked by default; Documents, Desktop and the Photos library are never handled automatically (see below).

## Safety

- **Copy, then verify**: the original is only touched if file counts and total size match and nothing changed during the copy; otherwise the incomplete copy is removed and the original stays put
- **Automatic rollback**: any failed step is undone; if a run is interrupted (power loss, closed window), the next run tidies up
- **Cloud-sync folders are left alone**: Dropbox, OneDrive, Google Drive, Nutstore and similar folders would break if replaced by links, so they are skipped and refused if dragged in
- **Nothing is deleted**: originals go to `~/mac-storage-setup-originals-<time>` until you run `--cleanup`
- **Only rebuildable caches are deleted directly** (DerivedData, DeviceSupport), and only if ticked
- **Full undo**: every step is recorded in `.mac-storage-setup/manifest.tsv` on the drive; `--undo` copies data back, removes the variables and restores Unity settings
- Environment variables apply only while the drive is mounted, so nothing gets written to the wrong place
- Checks for running apps first; a full log is kept on the drive
- **Tested on real macOS**: every commit runs set up, rename + relink, undo, cleanup and interrupted-run recovery on GitHub Actions macOS, with a disk image as the external drive

## Other commands

```bash
bash ~/mac-storage-setup.sh --status    # what was moved, and whether any link is broken
bash ~/mac-storage-setup.sh --relink    # fix every link after renaming the drive
bash ~/mac-storage-setup.sh --undo      # copy everything back to the internal disk
bash ~/mac-storage-setup.sh --cleanup   # once all is well, delete the stashed originals to free space
```

With several external drives, pick one with `MSS_VOLUME="/Volumes/Name" bash ~/mac-storage-setup.sh`.

## Requirements

- The drive is formatted **APFS** (Disk Utility → Show All Devices → select the physical disk → Erase → APFS, GUID Partition Map)
- Plug 40Gbps enclosures into a **Thunderbolt port**; the script warns if the drive fell back to USB mode
- Keep the drive connected afterwards and try not to rename it; if you do, run `--relink` once

## Things you set by hand

At the end the script lists the ones that apply to your Mac, such as:

- **Photos**: links don't work for the Photos library; hold Option while opening Photos, choose the library on the drive, and set it as the System Photo Library
- **App Store** (macOS 15.1+): turn on installing large apps to a separate disk
- **Photoshop** scratch disk, **Docker Desktop** disk image location, **Xcode** simulator runtimes
- **WeChat** and other sandboxed apps: links don't work for them; try [AppPorts](https://github.com/wzh4869/AppPorts)
- **Time Machine** skips external drives by default; remove the drive from its exclusion list

## Why not Documents and Desktop?

With iCloud "Desktop & Documents" sync on, replacing them with links makes iCloud delete the cloud copy. Drag individual subfolders into the window instead; the script warns you again.

## FAQ

**macOS asks whether Terminal may access a folder or removable volume?** Click OK.

**iPhone backups not found?** System Settings → Privacy & Security → Full Disk Access, add Terminal, run again.

**Do Python virtual environments need rebuilding?** No. The old path still exists as a link, so paths stored inside keep working.

## Disclaimer

This script moves your files. Back up first and preview with `--dry-run`. Provided under the MIT License, without warranty.

## License

[MIT](LICENSE)
