# Drive Manager

A read-only macOS dashboard for the Mac Studio: which physical drive is on which port and hub, what volumes it holds, how fast and how full it is, and what it's for.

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

## Layout

- `Sources/DriveManager/HardwareScanner.swift`, `VolumeScanner.swift`, `Drobo.swift`: data sources.
- `Smart.swift`, `DiskOps.swift`, `Benchmark.swift`, `CopyEngine.swift`: SMART, mount/eject, speed test, copy.
- `Store.swift`: live state, notes, plug/unplug detection.
- `Lens.swift`, `Views.swift`, `CopyView.swift`, `Components.swift`: the UI.
- `docs/prototypes.html`: the original static mockups.
