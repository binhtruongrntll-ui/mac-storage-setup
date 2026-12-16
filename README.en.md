# mac-storage-setup

[中文](README.md) | **English**

One command to move big folders, AI models and developer caches from your Mac to an external SSD. Every original path keeps working, so apps, scripts and project settings need no changes.

Made for Macs with a 256GB / 512GB internal disk and an external SSD. Works on Intel and Apple silicon Macs and installs nothing.

## Run it

Open Terminal, paste this line and press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/binhtruongrntll-ui/mac-storage-setup/main/mac-storage-setup.sh -o ~/mac-storage-setup.sh && bash ~/mac-storage-setup.sh
```

The script scans first and shows a checklist; nothing changes until you confirm. To only see the plan:

```bash
bash ~/mac-storage-setup.sh --dry-run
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

- **Copy, then verify**: the original is only touched if the file counts match exactly
- **Nothing is deleted**: originals go to `~/mac-storage-setup-originals-<time>` until you run `--cleanup`
- **Only rebuildable caches are deleted directly** (DerivedData, DeviceSupport), and only if ticked
- **Full undo**: every step is recorded in `.mac-storage-setup/manifest.tsv` on the drive; `--undo` copies data back, removes the variables and restores Unity settings
- Environment variables apply only while the drive is mounted, so nothing gets written to the wrong place
- Checks for running apps first; a full log is kept on the drive

## Other commands

```bash
bash ~/mac-storage-setup.sh --undo      # copy everything back to the internal disk
bash ~/mac-storage-setup.sh --cleanup   # once all is well, delete the stashed originals to free space
```

## Requirements

- The drive is formatted **APFS** (Disk Utility → Show All Devices → select the physical disk → Erase → APFS, GUID Partition Map)
- Plug 40Gbps enclosures into a **Thunderbolt port**; the script warns if the drive fell back to USB mode
- Keep the drive connected afterwards and **don't rename it**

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
