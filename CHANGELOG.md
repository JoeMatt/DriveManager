# Changelog

## Unreleased

### Added

- Added live Finder icons: a per-volume setting that draws the volume's icon in Finder with
  the hardware photo, free space, tags, connection type, link speed, measured speed and health,
  at every size up to 1024 pixels, and redraws it when those change. Off by default. A volume's
  own icon is kept and restored, an icon changed elsewhere is left alone, and read-only, startup,
  Time Machine and failing volumes are never written to. Works for volumes on a paired Mac.
- Added 18 lifecycle unit tests covering last-window close decisions, first-close answers,
  Dock icon policy, preference persistence, legacy preference handling, prompt reset, and
  preference isolation. Preference tests use unique `UserDefaults` suites rather than app settings.
- Documented menu-bar mode, close behavior controls, reopening the main window, and the
  Close to Menu Bar toolbar override in the README.
- Documented the test command, GUI verification boundaries, and the lack of active-copy or
  benchmark checks before allowing the app to quit.

### Fixed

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
