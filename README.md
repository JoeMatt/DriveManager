# Drive Manager

[![Build](https://github.com/JoeMatt/DriveManager/actions/workflows/build.yml/badge.svg)](https://github.com/JoeMatt/DriveManager/actions/workflows/build.yml)
[![Release](https://github.com/JoeMatt/DriveManager/actions/workflows/release.yml/badge.svg)](https://github.com/JoeMatt/DriveManager/actions/workflows/release.yml)
[![Latest release](https://img.shields.io/github/v/release/JoeMatt/DriveManager?label=release)](https://github.com/JoeMatt/DriveManager/releases/latest)
[![Discussions](https://img.shields.io/badge/GitHub-Discussions-57606a?logo=github)](https://github.com/JoeMatt/DriveManager/discussions)

A read-only macOS dashboard for the Mac Studio: which physical drive is on which port and hub, what volumes it holds, how fast and how full it is, and what it's for.

[Project page](https://joemattiello.dev/DriveManager/) · [Download for Mac](https://github.com/JoeMatt/DriveManager/releases/latest)

Drive Manager checks for signed updates automatically. Use **Check for Updates…** from the app
menu to check immediately.

- Three views of the same data: Rack, Wiring, Wall.
- Network: a map of this Mac's interfaces, firewall, tunnels and the networks behind them. Settings can be changed from it, with every change undone unless you keep it (see below).
- "Colour by" lenses: role, speed, free space, filesystem, connection.
- Live: updates when a drive is plugged in or unplugged, and names it by nickname.
- Tags on drives and volumes, a search box, and a "Tag" lens.
- Mount, unmount and eject (never forced: a busy volume refuses).
- Live Finder icons: a volume's icon in Finder can show the drive's photo, free space, tags, connection and speed (see below).
- Speed test: writes a 2 GB temporary file, reads it back, removes it, and stores the result.
- Slow link warning: a USB drive linked slower than its own USB interface supports is flagged, with what to try (see below).
- Copy tab: copy and verify folders between drives (see below).
- SMART health from `usbsmart` and bay, alert and history data from `drobo`, when those apps are installed.
- Nicknames, roles, tags and notes are saved in `~/Library/Application Support/DriveManager/notes.json`; copy logs in `logs/` next to it.

## Network

![The Network tab with a made-up network](docs/images/network.png)

The **Network** tab draws this Mac's network from left to right: the Mac, its firewall, each
connected interface, then the network and router behind it. Tunnels sit on the same trunk, named
by the program that holds them open when that can be seen. Click a card for its settings: addresses,
how it is configured, DNS, routes, and bytes sent and received since the Mac started.

It also says what is worth knowing in plain words. Two links on the same network (Ethernet and
Wi-Fi both joined to one LAN) are called out, because macOS then announces its name on both and
can rename the Mac to "name-2".

Everything is read with tools macOS ships, without an administrator password, and nothing is
changed. Two things an app cannot read without an administrator are left out and said so: the
packet filter's rules, and which program holds a tunnel when a system service runs it.

`DriveManager --network` prints the same reading as text, and `--network --json` as JSON.

### Apps and Log

![Programs listening and connected, with made-up data](docs/images/network-apps.png)

**Apps** lists every program that has a socket open, system services included: the ports it
listens on, its connections, how many sockets it holds, and bytes in and out with the current
rate. A port is orange when another machine can reach it (bound to any network or to one of the
Mac's addresses) and grey when only this Mac can. Click a program to see what it is connected to.

**Log** shows connections and listening ports as they come and go while the tab is open.

Both come from sampling `nettop` every 3 seconds, so a connection that opens and closes between
two samples is not seen. A complete record of every connection needs a Network Extension content
filter, which Drive Manager does not have. `DriveManager --network-apps` prints the list, and
`--network-log 60` prints the log for 60 seconds.

### LAN

![Two Macs on one network, with made-up data](docs/images/network-lan.png)

**LAN** puts this Mac and every paired Mac (Settings, Other Macs) on one map, grouped by the
network they share. Under it, each Mac shows its firewall state, tunnels, and the ports other
machines can reach. It calls out a Mac that is on one network twice, two Macs using the same
address, and a firewall that is off.

A Mac sends its network reading only to a Mac it is paired with, over the same encrypted channel
as its drives, and only when asked. Both Macs need a version of Drive Manager with the Network
tab; an older one shows as needing an update. Two networks with the same numbers are kept apart
when their routers differ.

### Changing settings

![The sheet that changes a service, with made-up data](docs/images/network-change.png)

Click an interface or the firewall on the map, then **Change settings…**. You can turn a service
on or off, put it first in the service order, switch between DHCP and a manual address, set DNS
servers and search domains, and turn the firewall, stealth mode and "block all incoming" on or
off. Extra static routes can be set from the command line. The packet filter (pf), VPN
configurations, Wi-Fi networks and the host name are not changed from here.

Every change works the same way:

1. The sheet shows what will change, the exact commands, and the commands that put it back.
2. macOS asks for an administrator (Touch ID or password).
3. The change is made, and a bar counts down from 60 seconds.
4. **Keep this change** keeps it. Otherwise the old settings come back by themselves.

![The countdown](docs/images/network-change-bar.png)

So a change that cuts you off undoes itself. The countdown runs in a helper, not in the app, and
the way back is written to disk before the change is made: quitting the app, losing the
connection or restarting the Mac does not stop it. A change that fails half way is rolled back at
once. The last kept change can still be undone from the map (click the Mac) or with
`DriveManager --network-revert`.

Changing settings needs root, so it needs a one-time administrator step, like the startup
volume's icon. The sheet offers it, or in Terminal:

```
sudo "/Applications/Drive Manager.app/Contents/MacOS/DriveManager" --network-helper-setup
```

It copies the app to `/Library/PrivilegedHelperTools`, where only root can change it, and runs
that copy as a system job. The helper accepts a fixed list of changes with checked values and
never a command; it answers only the user who installed it, and only with macOS's proof that an
administrator approved. It keeps a log in `/Library/Application Support/DriveManager/Network`.
After updating Drive Manager, run the setup again if the sheet says the helper is from another
version. `--network-helper-remove` undoes all of it. Until the helper is installed the tab only
reads.

From the command line, which is handy over SSH:

```
DriveManager --network-plan dns Ethernet 192.0.2.53      # show what would run, change nothing
DriveManager --network-apply dns Ethernet 192.0.2.53     # change, then type "keep" in time
DriveManager --network-status
DriveManager --network-keep
DriveManager --network-revert
```

`--network-apply` waits for you to type `keep`. If the change broke your SSH session you cannot,
and it is undone. Run `--network-plan` with no words for the list of changes.

#### On a paired Mac

On the **LAN** map, a paired Mac that allows it has a **Change settings…** button. The sheet is
the same, filled in with that Mac's settings. You confirm with Touch ID or your password on your
own Mac, the other Mac makes the change, and the countdown bar appears here.

The other Mac keeps the change only if your "keep" reaches it over the network. If the change
cut it off, nothing arrives, and its helper puts the old settings back on its own. Turning off
its only connected interface is refused outright.

This is off on every Mac until you switch it on at that Mac: Network, Map, click the Mac, **Paired
Macs may change this Mac's network settings** (or `--network-allow-paired on`). Switching it on
needs an administrator. While it is on, a paired Mac's changes need no approval at that Mac,
which is the point for a Mac with no screen, and also the thing to weigh before switching it on.
That Mac checks every change against its own reading of its network, and only the paired Mac
that asked can keep or undo it. Each request is in DriveLink's audit log and the helper's
own log, with the asking Mac's name.

## Closing windows and menu-bar mode

With **Settings → General → Keep Drive Manager in the menu bar** enabled, the first time
you close the last window, Drive Manager asks whether to keep running in the menu bar or quit.
The prompt also lets you hide the Dock icon while no window is open; this is selected by default.
Your answer is remembered across launches.

- **Keep Running in Menu Bar** leaves monitoring running after the last window closes.
- **Hide Dock Icon When Closed** removes the Dock icon and ⌘-Tab entry while no regular window
  is open. Reopening a window restores them. A minimized regular window still counts as open.
- Change these choices in **Settings → General** or the app menu's **When the Last Window Closes**
  submenu. Dock visibility changes apply immediately.
- **Ask Again Next Time** asks on the next last-window close instead of using the saved answer.
- The main window's **Close to Menu Bar** toolbar button keeps the app running for that close,
  even if ordinary closing is set to quit. If you have not answered the prompt yet, this button
  records a keep-running choice using the current Dock preference; otherwise it preserves your
  saved close behavior.
- Use **Open Drive Manager** in the menu-bar panel to reopen the main window.

Turning off the menu-bar item makes closing the last window quit the app, and disables the
close-behavior submenu. These settings govern the last window closing, not an explicit Quit command.
The close handler does not currently check for active copies or benchmarks before allowing the
app to quit; let those operations finish before choosing a close action that quits.

## Live Finder icons

Select a drive and, under a volume, turn on **Live Finder icon**. Drive Manager then draws that
volume's icon in Finder and redraws it when what it shows changes. Each volume has its own choices:

- **Style**: three watch-face looks on black (Modular: the free space in large numerals over a
  bar; Rings: a ring of how full the volume is; Dial: the picture inside an open gauge), or the
  dark card, light card, photo and gauge.
- **Colour**: the colour of the space bar or gauge. Over 90% full it is red whatever is chosen.
- **Choose Photo…**: your own picture of the drive, when the bundled one is wrong or missing.
- **Photo of the hardware**: your own photo or the bundled product shot, otherwise a drawn drive.
- **Free space**: a bar of how full the volume is, and how much is free.
- **Tags**: the drive's and the volume's tags, as pills.
- **Connection type** and **Link speed**: for example USB 10 Gb/s.
- **Measured speed**: the read speed from the last speed test.
- **Health**: a green, amber or red border and light.

The icon is made at every size Finder uses, up to 1024 pixels. The smallest sizes show the picture
and the space bar only, the middle sizes add the free space in large type, and the largest show
everything that is turned on.

### The startup volume

The startup volume (Macintosh HD) can have a live icon too, after a one-time administrator step.
Its root is the sealed system volume, which is never written to. macOS keeps a custom startup
icon in one file on the Data volume, `/System/Volumes/Data/.VolumeIcon.icns`, and creating it
takes an administrator. Turn the setting on and press **Set Up…**, or run this in Terminal on
that Mac (it also works over SSH):

```sh
sudo "/Applications/Drive Manager.app/Contents/MacOS/DriveManager" --startup-icon-setup
```

This creates that file holding the icon the volume shows now, and lets your account rewrite that
one file. It also adds a system job (`/Library/LaunchDaemons/com.joemattiello.drivemanager.startup-icon.plist`)
that every 30 seconds runs `touch /System/Volumes/Data` if the file is newer than that folder,
because macOS only looks at the file again when the folder changes. A new icon therefore shows
within about half a minute in apps that ask for it. A Finder that is already running keeps the
picture it has, so Drive Manager then asks Finder to redraw the startup volume; macOS asks once
whether it may control Finder. If Finder still shows the old icon, it shows the new one the next
time it starts (log out and in, or `killall Finder`). Nothing else changes, and System Integrity
Protection stays as it is. From then on
Drive Manager updates the icon without a password. Turning the setting off puts the earlier icon
back into the file. To remove the file and the job as well, run the same command with `--startup-icon-remove`.

A volume's icon is a small file on the volume itself (`.VolumeIcon.icns`), so this writes to the
volume. It is off until you turn it on, one volume at a time, and:

- An icon the volume already had is kept in `~/Library/Application Support/DriveManager/finder-icons/`
  and put back, byte for byte, when you turn the setting off.
- If something else changes the icon afterwards, Drive Manager leaves it alone and turns its
  setting off for that volume. DroboDriverKit's own volume icons count as something else.
- Nothing is written to a read-only volume, a Time Machine volume, a disk
  image, a file system other than APFS, HFS+, exFAT or FAT, or a drive flagged as failing.
- A new tag, nickname or choice is drawn within seconds. A change of free space or health alone
  is written at most once every ten minutes.

For a volume on a paired Mac the setting is sent to that Mac, which draws and writes the icon
itself, with the photos it has. Both Macs need a version with this feature.

## Copy

Sources are only ever opened read-only and nothing is deleted. Each file is read with the cache bypassed, written by a separate writer to a hidden `.name.dmpart` file, checksummed (SHA-256) while reading, read back from the destination to verify, then renamed into place. Files on the same APFS volume are cloned instantly. Files already there with the same size and date are skipped; files that differ are left alone unless "Replace files that differ" is on. Hard links are copied as separate files.

    DriveManager --copy [--no-verify] [--overwrite] <source>... <destination folder>
    DriveManager --speedtest <folder on the drive>

## Drives on another Mac

Drive Manager can show the drives plugged into another Mac on your network next to this Mac's, such
as a headless Mac in a closet. Drive Manager must be open on both Macs. This is new and has not yet
been run between two Macs.

1. On the Mac with the drives, open Settings → Other Macs, turn on **Allow paired Macs to manage
   Drive Manager on this Mac** and click **Pair a Mac…**.
2. On the Mac you are sitting at, open Settings → Other Macs and click **Pair…** next to the first
   Mac. It shows an 8-digit code; type it here.
3. Back on the first Mac, finish pairing, but only if the second Mac says the code matched.

The other Mac's drives then appear in Rack, Wiring and Wall under its name, and a **Mac** menu in the
toolbar shows all Macs, this Mac or one Mac. On another Mac's drives you can mount, unmount, eject,
run a speed test, start a self-test, and edit nicknames, roles, tags, notes and the drive log. Those
are saved on the Mac the drive is plugged into, which also makes every check itself. The Copy tab and
"Speed test all" work on this Mac's drives only. The menu bar panel shows this Mac's drives.

Remote management is off until you turn it on, and only paired Macs can connect. Pairing is shared
with the other apps that use [DriveLink](https://github.com/JoeMatt/drivelink).

## Network shares

Settings → Mounting keeps a list of SMB, AFP and NFS shares that Drive Manager mounts for you.
Nothing here has been run on a real network yet.

- **Finding them.** "Servers on this network" lists the file servers that announce themselves with
  Bonjour. **Choose Shares…** opens macOS's own sign-in and share list; what you pick is mounted and
  added. Typing `smb://server` with no share does the same. Passwords stay in your keychain.
- **Following the network.** A share marked Automatic is checked every 20 seconds and whenever the
  network changes. When its server has not answered for about a minute the share is unmounted, and
  it is mounted again as soon as the server answers. A lost share with files open stays mounted
  unless you turn on "Even when files on them are open".
- **A Mac that changes its name.** macOS renames a Mac on the network when it sees the name taken
  (`studio.local` becomes `studio-2.local`). A paired Mac tells this one which names it answers to
  now, and its shares that stopped answering move to the new name by themselves. macOS may ask you
  to sign in once under the new name, because the keychain stores passwords per server name. Only
  a paired Mac is followed; for any other server use the pencil button to change the address.
- **Restarting the Mac that has the drives.** When that Mac restarts or shuts down from the Apple
  menu, Drive Manager on it tells the paired Macs connected to it (see above). Each unmounts that
  Mac's shares, waiting while files are open, and answers; the restart goes ahead when all have
  answered or after 20 seconds. This needs Drive Manager's Dock icon showing on that Mac, because
  macOS closes apps without one at once. For any other restart, such as one from Terminal, press
  **Ask Now** in Settings → Mounting first. A server without Drive Manager, such as a NAS, cannot
  send the notice; its shares are still unmounted and remounted by the network check.

## Build and run

    ./build.sh --open

Needs Xcode's Swift toolchain. `DriveManager --dump` prints the scanned inventory as JSON.

Run the unit tests with `swift test`. The close-behavior tests cover the decision rules,
first-close answers, Dock policy, preference persistence, legacy-preference handling and prompt
reset using isolated `UserDefaults` suites, without changing your app preferences. Actual AppKit
alerts, Dock/⌘-Tab transitions, window notifications and the toolbar's one-close override still
need a manual GUI check.

## Slow links

A USB drive says what speed it is linked at and, separately, the fastest speed its USB interface
supports. When the first is lower, the drive's detail pane and the menu bar panel say so and name
what holds it back:

- **The cable**, when the cable in the Mac's USB-C port has a chip (an e-marker) that says it is
  rated no faster than the link. A USB 2 charging cable is caught this way.
- **The cable or the port**, when the cable has no chip. The Mac can't tell these two apart. A
  cable whose chip says it is rated faster is cleared, and the advice moves to the port.
- **A hub**, when a hub on the way is the slowest link.

Thunderbolt and USB4 links are checked too: each link from the Mac to a drive, through any hub or
dock, is compared with what both of its ends say they support.

What it does not claim:

- The interface is the enclosure's bridge chip, not the disk inside. A hard disk on a 5 Gb/s link is
  not flagged, and neither is a drive whose saved speed test is well below what the link carries.
  A flag on an untested SSD says to run a speed test to see whether it matters.
- A drive that does not state its speeds is not flagged. No table of rated speeds by model is used.
- 20 Gb/s (USB 3.2 Gen 2x2) drives report 10 Gb/s per lane and Macs link them at 10 Gb/s, so they
  are not flagged.
- What the Mac's own port can do is not read: the registry value that looked like it is not that.
- A cable's chip gives its USB rating. A Thunderbolt 3 cable can say 10 Gb/s there and carry
  40 Gb/s of Thunderbolt, so the rating is only compared with USB links.

`DriveManager --usb-links` prints the same figures for every USB and Thunderbolt device from the
command line. Drives on a paired Mac are checked the same way once that Mac runs a version with
this feature.

## Releases

Prebuilt downloads are on the Releases page: one universal build for Apple silicon and Intel Macs, macOS 14 or later. Day-to-day use is on Apple silicon. On Intel, CI runs the unit tests and the `--dump` inventory scan on GitHub's Intel runner; the windows have not been used on an Intel Mac. Pushing a tag `vX.Y.Z` (or running the Release workflow with a version) tests, builds, signs with Developer ID, notarizes and publishes a DMG, a ZIP and `SHA256SUMS.txt`. The signing secrets are listed at the top of `.github/workflows/release.yml`; without them the release is signed ad hoc. `VERSION=1.2.3 scripts/package.sh` does the same packaging locally.

## Layout

- `Sources/DriveManager/HardwareScanner.swift`, `VolumeScanner.swift`, `Drobo.swift`: data sources.
- `Smart.swift`, `DiskOps.swift`, `Benchmark.swift`, `CopyEngine.swift`: SMART, mount/eject, speed test, copy.
- `LinkSpeed.swift`: what a USB drive and port support, and the slow link warning.
- `Store.swift`: live state, notes, plug/unplug detection.
- `Remote.swift`: drives on paired Macs, and serving this Mac's to them.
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
| **USBSmart** | SMART health, temperature and wear for SATA drives in USB docks on Apple silicon and Intel Macs. | [Project page](https://joemattiello.dev/usbsmart/) · [Source](https://github.com/JoeMatt/usbsmart) |
| **Drobo DriverKit** | DriverKit driver and dashboard for the Drobo 8D Thunderbolt array on Apple silicon. | [Project page](https://joemattiello.dev/drobo-driverkit/) · [Source](https://github.com/JoeMatt/drobo-driverkit) |
