# Drive Manager

A read-only macOS dashboard for the Mac Studio: which physical drive is on which port and hub, what volumes it holds, how fast and how full it is, and what it's for.

- Three views of the same data: Rack, Wiring, Wall.
- "Colour by" lenses: role, speed, free space, filesystem, connection.
- Live: updates when a drive is plugged in or unplugged, and names it by nickname.
- Never writes to a drive. Nicknames, roles and notes are saved in `~/Library/Application Support/DriveManager/notes.json`.

## Build and run

    ./build.sh --open

Needs Xcode's Swift toolchain. `DriveManager --dump` prints the scanned inventory as JSON.

## Layout

- `Sources/DriveManager/HardwareScanner.swift`, `VolumeScanner.swift`, `Drobo.swift`: data sources.
- `Store.swift`: live state, notes, plug/unplug detection.
- `Lens.swift`, `Views.swift`, `Components.swift`: the UI.
- `docs/prototypes.html`: the original static mockups.
