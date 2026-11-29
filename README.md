# AntigravityLimits

A minimal, zero-dependency macOS menu bar app for tracking Google Antigravity quotas, weekly run-out forecasts, and local API-equivalent token costs. It builds to a 1.0 MB native Swift binary using pure AppKit and CoreGraphics, stays around 20 MB of physical memory while idle, and drops its chart window from memory when closed.

Multi-provider menu bar trackers often bundle dozens of providers, browser cookie readers, WebKit views, and auto-updaters. AntigravityLimits replaces that stack with one narrow tool pinned to Gemini weekly quotas, paired with local SQLite cost accounting and interactive drill-down charts.

![Overview dashboard in Dark mode](docs/screenshots/overview-dark.png)

## Screenshots

### Overview (Light mode)

![Overview dashboard in Light mode](docs/screenshots/overview-light.png)

### Scrollable Daily Costs and Day Inspector

Switch between per-model stacked bars and token cost components (uncached input, cache reads and writes, and output or reasoning). Clicking or stepping through any day updates the model table, 24-hour hourly spend profile, and prompt-cache savings underneath.

![Daily Costs stacked by model in Light mode](docs/screenshots/daily-costs-light.png)

![Daily Costs stacked by cost type in Dark mode](docs/screenshots/daily-costs-cost-type-dark.png)

### Interactive Weekly Trajectory and Intraday Spend

Hovering either detail chart draws a live crosshair and floating HUD readout. The trajectory chart compares your current step curve against prior cycles, overnight dead hours between 23:00 and 06:00, linear pace, and an hour-weighted bootstrap forecast band from `p10` to `p90`.

![Weekly trajectory hover tooltip in Dark mode](docs/screenshots/trajectory-hover-dark.png)

![Today vs usual hover tooltip and hourly rhythm in Light mode](docs/screenshots/today-vs-usual-hover-light.png)

## How It Works

### Menu bar and dropdown card

The status item always tracks the Gemini weekly pool (`74% -8%`). An orange run-out ETA appears beside it only when the central `p50` forecast projects hitting zero before the scheduled reset. On first launch, the app seeds `NSStatusItem Preferred Position Item-0 = 1.0` so macOS places it at the rightmost third-party slot beside Control Center and the Clock. User `⌘`-drags persist; holding `⌥` inside the menu reveals **Move to Far Right** to snap it back.

Clicking the icon draws a 300 pt pure-AppKit summary card and frees the view when the menu closes. The card displays a Gemini weekly bullet bar with an even-pace tick, a trajectory sparkline, the Gemini 5-hour bar, compact Claude and GPT live bars, and today's and this cycle's API-equivalent spend alongside an intraday vs-usual signal.

### Interactive Usage and Forecast window (`⌘U`)

Clicking any chart card in **Overview**, or pressing `⌘1` through `⌘4`, opens a full-window view for **Overview**, **Trajectory**, **Today vs Usual**, or **Daily Costs**. Pressing `Esc` steps back to Overview from an expanded view, or closes the window from Overview.

### Incremental local cost scanner

Every two minutes, the scanner checks `~/.gemini/antigravity/conversations/*.db` with `stat()` keyed on `db mtime`, `db size`, and `wal size`. For modified databases, it reads only new rows using `sqlite3_blob_open` and a seek-skip protobuf parser so large prompt blobs are never copied into memory. Half-hour token buckets are retained for 90 days in `usage_cache.json` (~100 KB), powering daily stacked model bars, prompt-cache savings estimates, and a regression of hourly Gemini spend against weekly quota deltas.

## Footprint

Measured on Apple Silicon (macOS 14+, 425 local conversation databases totaling 2.9 GB on disk).

| Metric | Value |
|---|---|
| Release app bundle | 1.0 MB |
| External Swift packages | 0 (Foundation, AppKit, CoreGraphics, SQLite3, Network, ServiceManagement) |
| Idle physical memory (`top`) | ~20 MB (window freed on close) |
| Idle CPU | 0.0% (coalesced 2-minute poll with 15 s tolerance) |
| Incremental DB refresh | ~5 to 15 ms |

## Build and Install

Requires macOS 14+ and an Xcode / Swift 6 toolchain.

```bash
git clone https://github.com/Anri-Lombard/AntigravityLimits.git
cd AntigravityLimits
./build.sh
open /Applications/AntigravityLimits.app
```

`build.sh` runs `swift test`, compiles an `arm64` release build, and installs the bundle to `/Applications/AntigravityLimits.app`. It signs with your local Apple Development certificate if one exists, or falls back to ad-hoc signing. Pass `BUNDLE_ID` or an alternate install path to customize the bundle.

```bash
BUNDLE_ID=com.example.AntigravityLimits ./build.sh /Applications/AntigravityLimits.app
```

## Authentication and Configuration

Runtime state lives in `~/Library/Application Support/AntigravityLimits/`.

| File | Purpose |
|---|---|
| `oauth_creds.json` (`0600`) | Google OAuth tokens and project ID. For a fresh sign-in, launch with `ANTIGRAVITY_OAUTH_CLIENT_ID` and `ANTIGRAVITY_OAUTH_CLIENT_SECRET` set and click **Sign in with Google...** in the menu; a temporary loopback listener on `127.0.0.1` handles the callback. |
| `pricing.json` | Public API list prices per million tokens and the `usdZar` exchange rate, seeded automatically on first launch. Edit this file to adjust model rates, add prefixes, or set `usdZar` to `1.0`. Unmatched models are excluded from totals (prefixed with `≥`) and listed with raw token counts. |
| `quota_history.json` | 90-day append-only history of Gemini weekly and 5-hour snapshots. |
| `usage_cache.json` | 90-day half-hour token bucket cache and per-database watermarks. |

## Architecture

| Path | Responsibility |
|---|---|
| `Sources/AntigravityCore/Models.swift` | Quota models, pace math, prefix-based `PricingConfig`, and compact formatters |
| `Sources/AntigravityCore/QuotaClient.swift` | `0600` credential store, token refresh, `retrieveUserQuotaSummary` client, and loopback OAuth |
| `Sources/AntigravityCore/QuotaHistoryStore.swift` | Persistent 90-day quota history with early-reset cycle segmentation |
| `Sources/AntigravityCore/LocalUsageScanner.swift` | Read-only SQLite reader (immutable fallback for checkpointed WAL DBs) and seek-skip protobuf parser |
| `Sources/AntigravityCore/AnalyticsEngine.swift` | Deterministic SplitMix64 bootstrap forecaster weighted by hour-of-day usage shares, intraday baseline, and quota value regression |
| `Sources/AntigravityLimits/` | Pure AppKit and CoreGraphics UI (`App.swift`, `QuotaMenuView.swift`, `ForecastWindowController.swift`, `Charts.swift`, `ChartTheme.swift`, `MenuBarIcon.swift`) |

Regenerate Light and Dark Retina previews from your local cache without opening a GUI window.

```bash
/Applications/AntigravityLimits.app/Contents/MacOS/AntigravityLimits --render-preview /tmp/previews
```

## Trade-offs and Limitations

API-equivalent costs multiply local token counts by public list prices rather than reflecting Google subscription charges, and rates in `pricing.json` will drift when vendors reprice models. Antigravity weekly pools also reset early in some cycles; forecasts always project to the advertised `resetsAt` timestamp and surface prior early resets as context rather than guessing an early trigger.

Live Claude and GPT bars appear in the dropdown, while trajectory history and forecasts track only the Gemini weekly pool. Finally, macOS reserves the far right of the menu bar for Control Center and the Clock, so third-party items sit immediately to their left.

## License

[MIT](LICENSE)
