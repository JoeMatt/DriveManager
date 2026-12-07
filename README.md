# Drive Manager

A read-only macOS dashboard for the Mac Studio: which physical drive is on which port and hub, what volumes it holds, how fast and how full it is, and what it's for.

[Project page](https://joemattiello.dev/DriveManager/) · [Download for Mac](https://github.com/JoeMatt/DriveManager/releases/latest)

- Three views of the same data: Rack, Wiring, Wall.
- "Colour by" lenses: role, speed, free space, filesystem, connection.
- Live: updates when a drive is plugged in or unplugged, and names it by nickname.
- Tags on drives and volumes, a search box, and a "Tag" lens.
- Mount, unmount and eject (never forced: a busy volume refuses).
- Speed test: writes a 2 GB temporary file, reads it back, removes it, and stores the result.
- Copy tab: copy and verify folders between drives (see below).
- SMART health from `usbsmart` and bay, alert and history data from `drobo`, when those apps are installed.
- Nicknames, roles, tags and notes are saved in `~/Library/Application Support/DriveManager/notes.json`; copy logs in `logs/` next to it.

## Copy

Sources are only ever opened read-only and nothing is deleted. Each file is read with the cache bypassed, written by a separate writer to a hidden `.name.dmpart` file, checksummed (SHA-256) while reading, read back from the destination to verify, then renamed into place. Files on the same APFS volume are cloned instantly. Files already there with the same size and date are skipped; files that differ are left alone unless "Replace files that differ" is on. Hard links are copied as separate files.

    DriveManager --copy [--no-verify] [--overwrite] <source>... <destination folder>
    DriveManager --speedtest <folder on the drive>

## Build and run

    ./build.sh --open

Needs Xcode's Swift toolchain. `DriveManager --dump` prints the scanned inventory as JSON.

## Releases

Prebuilt downloads for Apple silicon are on the Releases page. Pushing a tag `vX.Y.Z` (or running the Release workflow with a version) tests, builds, signs with Developer ID, notarizes and publishes a DMG, a ZIP and `SHA256SUMS.txt`. The signing secrets are listed at the top of `.github/workflows/release.yml`; without them the release is signed ad hoc. `VERSION=1.2.3 scripts/package.sh` does the same packaging locally.

## Layout

- `Sources/DriveManager/HardwareScanner.swift`, `VolumeScanner.swift`, `Drobo.swift`: data sources.
- `Smart.swift`, `DiskOps.swift`, `Benchmark.swift`, `CopyEngine.swift`: SMART, mount/eject, speed test, copy.
- `Store.swift`: live state, notes, plug/unplug detection.
- `Lens.swift`, `Views.swift`, `CopyView.swift`, `Components.swift`: the UI.
- `docs/prototypes.html`: the original static mockups.
- `docs/index.html`, `docs/images/`: the project page, served by GitHub Pages.

## Drives tab (drive log)

Every bare SATA drive that sits in a USB dock is logged from SMART (via the USBSmart app): model, firmware,
size, powered-on time, remapped / pending / uncorrectable sectors, cable errors, a GOOD / WATCH / FAILING grade,
and an SMR flag. Add a sticker label, a decision and notes; **Export report…** writes it all as Markdown.
The log lives in `~/Library/Application Support/DriveManager/drives.json`. `DriveManager --drivelog` prints the
report for what is docked now. Short and long self-tests start from a drive's sheet and need `usbsmart` 0.5.0 or later.

## Storage management suite

Three Mac storage tools that work together. Each one works alone. Installed together, Drive Manager shows SMART health from USBSmart and bay, alert and history data from Drobo DriverKit.

| Tool | What it does | Links |
| --- | --- | --- |
| **Drive Manager** | Every drive, the port and hub it is on, its volumes, speed and free space. Verified copies between drives. | [Project page](https://joemattiello.dev/DriveManager/) · [Source](https://github.com/JoeMatt/DriveManager) |
| **USBSmart** | SMART health, temperature and wear for SATA drives in USB docks on Apple silicon. | [Project page](https://joemattiello.dev/usbsmart/) · [Source](https://github.com/JoeMatt/usbsmart) |
| **Drobo DriverKit** | DriverKit driver and dashboard for the Drobo 8D Thunderbolt array on Apple silicon. | [Project page](https://joemattiello.dev/drobo-driverkit/) · [Source](https://github.com/JoeMatt/drobo-driverkit) |
