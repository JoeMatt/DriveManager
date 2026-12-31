# Changelog

## Unreleased

### Fixed

- Licence keys: the Open button was missing for a Steinberg eLicenser when its app is installed as
  "License Control Center". Drive Manager now knows that app's real bundle id and both of its names,
  and the real bundle id of iLok License Manager.
- A saved network share could not be removed while Drive Manager was trying to mount it, which is
  most of the time when its server no longer answers. Remove now always works, and a pencil button
  edits the address.
- A share on a paired Mac follows that Mac when macOS changes its network name.
- Live Finder icons: an updated icon could stay unseen in Finder until the volume was mounted
  again. The volume's root folder is now touched after each update, which is what macOS goes by.
- Live Finder icons: the connection type was missing at the sizes Finder shows on the desktop,
  though the preview showed it. The settings now preview the desktop and list sizes too.
- The Mac's built-in drive showed a Mac Studio on every Mac. It now shows that Mac.

- Live Finder icon on the startup volume: macOS kept showing the old icon after an update. The
  system job from the one-time setup now checks every 30 seconds instead of watching the file,
  which never triggered, and Finder is asked to redraw. Run the setup again to get the new job.

### Added

- Network tab: a map of this Mac's network, read-only. It shows the firewall, each connected
  interface with its address, link speed and settings, the network and router behind it, tunnels
  and the program holding each, configured VPNs, and what is not connected. Click a card for its
  addresses, DNS, routes and traffic counts. Two links on the same network are called out, which
  is what makes a Mac's name flip to "name-2". `DriveManager --network` prints the same reading.
- Network tab: settings can now be changed. Turn a service on or off, reorder it, switch between
  DHCP and a manual address, set DNS and search domains, and switch the firewall. Each change
  shows the exact commands first, needs an administrator's approval, and is undone after 60
  seconds unless you keep it, so a change that cuts you off puts itself back. This needs a
  one-time setup that installs a small root helper: `sudo DriveManager --network-helper-setup`.
  `--network-plan`, `--network-apply`, `--network-keep` and `--network-revert` do the same from
  Terminal.
- Network tab, LAN: change a paired Mac's network settings, with the same sheet and countdown.
  That Mac keeps the change only if "keep" reaches it over the network, so a change that cuts it
  off is undone there. Off on every Mac until switched on at that Mac (Network, Map, click the
  Mac), which needs an administrator.
- Network tab, Apps: every program with a socket open, system services included. For each one the
  ports it listens on and who can reach them (any network, one address, this Mac only), its
  connections and socket count, and bytes in and out, with the current rate. Click a program for
  its connections.
- Network tab, Log: connections and listening ports as they come and go while the tab is open.
  It is sampled every 3 seconds, so a shorter connection can be missed. `DriveManager
  --network-apps` and `--network-log [seconds]` print the same from the command line.
- Network tab, LAN: this Mac's network and each paired Mac's on one map, grouped by the network
  they share, with each Mac's firewall state, tunnels and the ports others can reach. It calls
  out a Mac that is on one network twice, two Macs with the same address, and a firewall that is
  off. A paired Mac sends its reading over the same encrypted channel as its drives, and only to
  a Mac it is paired with. Both Macs need this version.

- Live Finder icons: three watch-face styles (Modular, Rings, Dial) with one large value, a ring
  or bar gauge and corner readouts on black.
- Choose Photo: pick your own picture of a drive from the icon settings.

- Slow link warning: reads the rating from a USB-C cable's e-marker chip, so a slow cable is named
  as the cause and a fast one is cleared. Thunderbolt and USB4 links are now checked against what
  both ends support.
- Live Finder icons: four styles (dark card, light card, photo, gauge) and a choice of colour
  per volume.
- Live Finder icons on the startup volume, after a one-time administrator step
  (`--startup-icon-setup`, or the Set Up button). The icon file lives on the Data volume, with a small system job that makes macOS show each update within half a minute; the
  sealed system volume and System Integrity Protection are not touched.
- Added live Finder icons: a per-volume setting that draws the volume's icon in Finder with
  the hardware photo, free space, tags, connection type, link speed, measured speed and health,
  at every size up to 1024 pixels, and redraws it when those change. Off by default. A volume's
  own icon is kept and restored, an icon changed elsewhere is left alone, and read-only, startup,
  Time Machine and failing volumes are never written to. Works for volumes on a paired Mac.
- Mounting settings list the SMB, AFP and NFS servers found on the network with Bonjour. Choosing
  one opens macOS's sign-in and share list, and the shares picked are mounted and added.
- Automatic network shares follow their server: unmounted after it has not answered for about a
  minute, mounted again when it answers. Forced unmounting of a lost share with open files is opt-in.
- A Mac that restarts or shuts down asks the paired Macs connected to it to unmount its shares
  first, and waits for their answers up to a time limit. "Ask Now" does the same by hand.
- Slow link warning: a USB drive linked slower than its USB interface supports is flagged in the
  detail pane and the menu bar panel, naming the cable or port, the port, or a hub. Also shown for
  drives on a paired Mac. `DriveManager --usb-links` prints the figures.
- Added 18 lifecycle unit tests covering last-window close decisions, first-close answers,
  Dock icon policy, preference persistence, legacy preference handling, prompt reset, and
  preference isolation. Preference tests use unique `UserDefaults` suites rather than app settings.
- Documented menu-bar mode, close behavior controls, reopening the main window, and the
  Close to Menu Bar toolbar override in the README.
- Documented the test command, GUI verification boundaries, and the lack of active-copy or
  benchmark checks before allowing the app to quit.

### Fixed

- Slow link warning: the Mac port speed it read was wrong (a Mac Studio port linked at 10 Gb/s read
  as 5 Gb/s), so a port could be blamed falsely. That reading is removed.
- Fixed nightly releases failing at the publish step since 0.1.3, which left the update feed on
  0.1.2. The nightly run now also rebuilds a tag whose release never published.
- Fixed the Swift 6 actor-isolation compatibility warning in `MenuBarMode` by marking the
  termination callback `@Sendable` while retaining main-actor execution.

### Validation

- `swift build` succeeded on `main`.
- `swift test` passed all 32 tests with zero failures.
- `git diff --check` passed.
- AppKit alerts, Dock/⌘-Tab transitions, window notifications, and the toolbar's one-close
  override still require manual GUI verification.
