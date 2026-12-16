# DockPeek

**Windows-style window preview for macOS Dock.**

Click any Dock icon to see thumbnail previews of all open windows for that app.
Pick the exact window you want — no more cycling through them all.

![macOS](https://img.shields.io/badge/macOS-14.0%2B-blue) ![Swift](https://img.shields.io/badge/Swift-5-orange) ![License](https://img.shields.io/badge/license-Apache%202.0-green)

## Features

- **Window Preview** — Click a Dock icon to see thumbnails of every open window for that app
- **Single Window Activation** — Click a thumbnail to bring just that window to the front (works with full-screen Spaces too)
- **Live Preview on Hover** — Hover over a thumbnail to see where the window is on your screen
- **Close from Preview** — Hit the X button on a thumbnail to close that window directly
- **Keyboard Navigation** — Use arrow keys to select windows, Enter to activate, Esc to dismiss
- **Window Snapping** — Snap windows to left half, right half, or full screen from the preview panel
- **Settings GUI** — Proper settings window with tabs (General, Dock, Update, About), accessible via Cmd+, or menu bar
- **Korean / English** — In-app language switching between English and 한국어
- **Force Primary Display** — New app windows always open on your primary monitor
- **Anchor Dock to Primary Display** — Lock the Dock to your main monitor so it stops following the cursor to other screens (no Accessibility permission needed for this one)
- **In-App Updates** — Check for new versions and upgrade automatically from the Update tab
- **Launch at Login** — Start DockPeek automatically when you log in
- **Safe Permission Handling** — Revoking accessibility permission won't freeze your system
- **Configurable** — Adjust thumbnail size, preview opacity, and accent tint; exclude specific apps by Bundle ID

## Install

### Homebrew (Recommended)

```bash
brew tap zerry-lab/tap
brew install --cask dockpeek
```

> **First launch:** macOS will block the app because it is self-signed (not notarized by Apple).
> Go to **System Settings → Privacy & Security → Security** and click **"Open Anyway"** next to the DockPeek message.

> **Antivirus false positives:** Some third-party antivirus tools may flag or quarantine DockPeek.
> This is a false positive: the release binary is self-signed rather than signed with an Apple
> Developer ID, and DockPeek uses a system-wide `CGEventTap` plus private SkyLight APIs for
> Dock-click interception and window activation — a combination that trips heuristic scanners.
> If this happens, either allow/whitelist the app in your AV tool, or [build from source](#build-from-source)
> yourself — the full source is in this repo and `make setup` produces a binary locally signed
> with your own dev certificate.

### Build from Source

```bash
git clone https://github.com/ongjin/dockpeek.git
cd dockpeek
make setup
```

> Building from source avoids the Gatekeeper warning entirely.
> After the first `make setup`, use `make dev` for fast rebuilds without re-granting permissions.

## Permissions

DockPeek requires two system permissions:

| Permission | Why | Where to grant |
|---|---|---|
| **Accessibility** | Detect Dock clicks and control windows | System Settings → Privacy & Security → Accessibility |
| **Screen Recording** | Capture window thumbnails | System Settings → Privacy & Security → Screen Recording |

## Usage

1. Launch DockPeek — a menubar icon appears
2. Click the menubar icon for a menu (Settings, About, Quit)
3. Click a Dock icon for an app with 2+ windows, or hover for half a second. With Screen Recording access, DockPeek starts preparing thumbnails after 0.2 seconds on the same icon. Leaving before the preview opens discards those images.
4. A preview panel pops up with thumbnails of all windows
5. Click a thumbnail to switch to that window. If the cards are wider than the screen, scroll horizontally or use the arrow keys in a click preview.
6. Hover a thumbnail to see a live preview overlay at the window's actual position
7. Click the X button to close a window right from the panel
8. Use arrow keys (←→) to navigate, Enter to activate, Esc to dismiss
9. Hover over a thumbnail to reveal snap buttons (left half / full / right half)

> Apps with only one window behave normally — DockPeek stays out of the way.

## Settings

Click the menubar icon → **Settings...** (or press **Cmd+,**) to open the settings window.

### General
- **Launch at login** — Start DockPeek automatically on login
- **Language** — Switch between English and 한국어 (instant, no restart needed)
- **Thumbnail size** — Adjust preview size (120–360px)
- **Preview appearance** — Preview opacity (50–90%) and an accent-color tint toggle for the hover highlight
- **Excluded Apps** — Skip specific apps by Bundle ID
- **Permissions** — Accessibility and Screen Recording status, plus a "Copy Diagnostics" button

### Dock
- **Anchor dock to primary display** — Pin the Dock to the main monitor (restarts the Dock once when toggled)
- **Dock position** — Bottom / Left / Right (the edge the Dock anchors to)

### Update
- **Check for updates automatically** — Toggle background update checks
- **Check interval** — Daily / Weekly / Manual
- **Check Now** — Check manually, read the release notes, and install the update in-app

### About
- App icon, name, and version
- **Buy Me a Coffee** — Support development
- **GitHub** link

## How It Works

1. A `CGEventTap` (session-level) intercepts global left-click events
2. A fast geometric check determines if the click is in the Dock area
3. Accessibility API identifies which app icon was clicked
4. DockPeek checks on-screen windows against Accessibility and shows cached thumbnails immediately. ScreenCaptureKit loads thumbnails nearest the Dock icon first. Selecting a card with the mouse or arrow keys moves it to the front of the capture queue without rearranging the cards.
5. A floating preview panel is displayed with keyboard navigation and snap controls
6. Selecting a window activates it via the SkyLight private API (same approach as AltTab)
7. A background watchdog monitors accessibility permission to prevent system freezes if revoked
8. "Anchor dock to primary display" toggles the undocumented `com.apple.dock` key `allow-display-switching` (which gates the Dock's internal display-reassignment path) and restarts the Dock. No event taps, no cursor interference, no menu-bar/full-screen side effects.

## Project Structure

```
DockPeek/
├── App/
│   ├── DockPeekApp.swift          # @main entry point
│   ├── AppDelegate.swift          # Menubar, event handling, orchestration
│   └── AppState.swift             # User settings (ObservableObject)
├── Core/
│   ├── EventTapManager.swift      # CGEventTap for global click interception
│   ├── HoverSampler.swift         # Cursor speed and settling over a Dock icon
│   ├── DockAXInspector.swift      # Accessibility hit-test for Dock icons
│   ├── WindowManager.swift        # Window enumeration, capture scheduling, activation
│   ├── WindowCapture.swift        # Single-window screenshots with ScreenCaptureKit
│   ├── AccessibilityManager.swift # Permission check & prompt
│   └── DockAnchorManager.swift    # Pin Dock to primary via com.apple.dock prefs
├── UI/
│   ├── PreviewPanel.swift         # Floating NSPanel (non-activating)
│   ├── PreviewContentView.swift   # SwiftUI thumbnail grid with close button
│   ├── HighlightOverlay.swift     # Live preview overlay at window position
│   ├── SettingsView.swift         # Settings window with tabs (General/Dock/Update/About)
│   └── OnboardingView.swift       # First-launch permission guide
├── Models/
│   ├── WindowInfo.swift           # Window metadata + thumbnail
│   └── DockApp.swift              # Dock icon → app mapping
└── Utilities/
    ├── L10n.swift                 # Korean/English localization strings
    ├── DebugLog.swift             # Debug-only logging
    ├── DiagnosticChecker.swift    # Permission/environment diagnostics report
    └── UpdateChecker.swift        # GitHub release check + in-app self-update
```

## Development

```bash
make setup      # First time: build → install to /Applications → launch
make dev        # Dev loop: swap binary in-place (permissions preserved)
make kill       # Stop running DockPeek
make dist       # Build release zip for distribution
make test       # Headless checks for pure logic
make e2e        # End-to-end check that drives the real cursor (hands off while it runs)
make clean      # Remove build artifacts
```

## Known Limitations

- macOS has no official Dock click API — DockPeek relies on Accessibility hit-testing, which may change across OS versions
- A window completely outside all displays may have a placeholder thumbnail if ScreenCaptureKit cannot capture it
- Auto-hide Dock can cause timing edge cases where the hit-test misses

## License

[Apache License 2.0](LICENSE)
