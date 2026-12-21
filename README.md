# Family Dispatch

A native **Mac Catalyst** (SwiftUI) status board for a wall-mounted kitchen display —
built to replace a DAKboard-in-a-browser setup with first-party Apple frameworks and to
run full-screen 24×7.

![board layout: clock banner, weather strip, calendar agenda beside a photo slideshow]

## What it shows

| Tile | Powered by |
|---|---|
| Photo slideshow (Ken Burns) | **PhotoKit** — any album you pick |
| Clock, date, day counter | Foundation |
| Weather now + forecast | **WeatherKit** + CoreLocation |
| Calendar agenda | **EventKit** (Apple Calendar, and Google via Internet Accounts) |
| Sensor values and gauges | **Home Assistant** (REST + live WebSocket) |
| Camera grid, refreshed every 10s | **HomeKit** (`HMCameraProfile` snapshots) |

## Architecture

Everything is built on a small extension-point core, so new services are additive:

```
Integration ──vends──▶ WidgetDescriptor ──registered in──▶ WidgetRegistry
                                                              │
                        BoardLayout (24×24 grid, Codable) ─────┴──▶ DashboardRootView
```

- **`Integration`** — identity, connection `status`, `start()` lifecycle, and its own
  SwiftUI settings screen.
- **`WidgetDescriptor`** — a widget kind, refresh policy, and a view factory taking a
  per-tile `WidgetConfig`.
- **`BoardLayout`** — Codable grid of tiles (position, size, config), persisted to
  Application Support. The future drag/resize editor just mutates this model.

Adding an integration = one new folder under `Sources/Integrations/` + one line in
`Sources/Core/AppComposition.swift`. See
`Sources/Integrations/DateTime/DateTimeIntegration.swift` as the reference implementation.

Secrets (Home Assistant token, OAuth tokens) go to the **Keychain** via `KeychainStore`;
only non-secret preferences live in `settings.json`.

## First launch

A fresh install opens on a neutral starter board: a clock banner, a weather strip, and a
calendar agenda beside a photo slideshow. Those four are the only tiles that render
something sensible before anything is configured — the clock needs no permission at all,
and the other three prompt once and then fill in. Home Assistant, HomeKit and IP camera
tiles are added from **Edit Layout** after their integration is set up, because a tile
pointing at a server or device that does not exist yet is just a broken rectangle.

Settings is in the app menu (<kbd>⌘</kbd><kbd>,</kbd>); double-tapping the board also opens
it, which is how you get in on a touch panel with no keyboard.

## Getting started

See **[BUILD.md](BUILD.md)** for prerequisites, Apple Developer setup (HomeKit +
WeatherKit capabilities), `xcodegen generate`, and kiosk configuration. Submitting to the
Mac App Store is section 6 of the same document.

```bash
brew install xcodegen
xcodegen generate && open DayBoard.xcodeproj
```

## Roadmap

- **Phase 0–1 ✅** — core platform + the working board (photos, clock, weather, calendar,
  Home Assistant, HomeKit cameras)
- **Phase 2** — drag/resize layout editor, onboarding flow
- **Phase 3** — direct Google Calendar API integration (in-app OAuth), merged agenda
- **Phase 4** — StoreKit 2 subscriptions, optional account + CloudKit settings sync,
  Mac App Store submission
- **Phase 5** — kiosk hardening: `SMAppService` auto-launch, programmatic full-screen,
  overnight dimming, crash relaunch

## License

Proprietary — all rights reserved.
