# health-sync

Native iOS app for the self-hosted [health_dashboard](https://github.com/Dzarlax-AI/health_dashboard) server. It uploads selected Apple Health data and displays a read-only dashboard built from the server's JSON API.

[Download Sync for Health Dash on the App Store](https://apps.apple.com/us/app/sync-for-health-dash/id6762629294).

## Dashboard

- **Today:** daily overview, domain score rings, server insights and optional AI insights.
- **Sleep:** sleep duration, stages, sources and 7/30/90-day trends.
- **Trends:** readiness history and detailed Recovery, Activity and Cardio screens.
- **Energy:** current energy, capacity, drain, strain and stress, with 14 days of daily history. Missing values remain unavailable; negative energy values are preserved.
- **Metrics:** server-provided metric catalog and individual history charts.
- **Settings:** server connection, account information, sync controls, recent activity and background diagnostics.

The metric catalogue preserves separate series with matching display names and shows a server-provided variant label, or an identifier fallback for older servers. Known units appear on charts and statistics; missing or mixed units are stated explicitly. Catalogue counts describe records, not raw HealthKit samples. The additive `unit_status` and `variant_label` metadata remains optional for compatibility with older servers.

The Metrics dashboard shows each series’ latest record date. An empty current period can open the latest available 7/30/90-day window using fresh server range metadata, with an explicit return to the current period. Failed refreshes retain the previous chart and its original dates. Missing configuration opens the connection fields in Settings; network errors offer retry. Server insights expand by default when no AI text is visible, while manual disclosure choices persist during polling within the same date and account.

The five main tabs are Today, Sleep, Trends, Metrics and Settings. The Horizon theme combines paired day/night landscape assets, adaptive score rings, rounded system typography and quiet tonal cards. Shared `dsHorizon*` colors are mirrored from the canonical design-system tokens; domain colors retain their meaning across light and dark appearances. One stationary backdrop spans the system inset while scrolling content stays below it. Large domain rings keep their labels outside the value; accessibility text sizes use scalable text summaries. Increased contrast adds card boundaries, and reduced transparency uses opaque surfaces. Trends identify the latest record by date and explain changes relative to the start of the selected range.

**The server owns the health interpretation.** Scores, metric names, section explanations and insight content come from the server. Server Insight and AI Insight remain separate: unavailable, generating or invalid AI content does not replace the server's facts. The app respects the server's insight mode and feature gates.

**Two localization layers are intentional.** Interface controls follow the iOS app language (English, Russian or Serbian). Dashboard content follows the server's `report_lang` setting. These languages may differ.

## Health data sync

- Select metric categories in Settings: vitals, body measurements, sleep, activity and other supported HealthKit data.
- Enable workout uploads separately, including optional routes and heart-rate timelines.
- Metrics are batched into `POST /health`; workouts use `POST /health/workouts`.
- Each channel has its own persisted progress, pending ranges and retry state. A successful metrics upload does not hide a failed workout upload.
- Sync state is scoped to the server/account configuration. Local timestamps and pending ranges drive resumption; the app does not fetch a server checkpoint.
- HealthKit collection includes source filtering, sleep deduplication and an initial sleep-history backfill.
- The API key is stored in Keychain. Temporarily inaccessible credentials are distinguished from missing credentials, allowing pending work to recover after unlock.
- Recent activity distinguishes server acceptance, no new data, partial delivery and failures. Server acceptance is not proof that downstream processing has finished.

### Background behavior

Background sync combines HealthKit observers for **steps, heart rate, active energy and sleep** with scheduled processing tasks. A separate daily task requests a seven-day resync to collect delayed or corrected data. Pending full-resync date ranges survive a delayed unlock or app restart.

Settings controls the sync interval: **1 minute, 15 minutes, 30 minutes, 1 hour, 3 hours or 6 hours**, with a 15-minute default. Foreground checks follow this interval while the app is open. For background processing it specifies the earliest scheduling opportunity, **not a guaranteed execution frequency**. iOS decides when background work can run; neither HealthKit notifications nor scheduled tasks guarantee immediate delivery.

“Sync on launch” is a separate setting. Recovery of previously blocked background work is handled independently of that preference. Optional sync notifications are local notifications.

Settings includes background status and recent diagnostic events to help distinguish scheduling, credential-access and execution problems. These diagnostics do not contain health payloads or API keys. Simulator tests and a successful device installation cannot establish reliable background delivery over time; that requires observing sync on a real iPhone.

## Setup

1. Open `health-sync.xcodeproj` in Xcode and select your signing team.
2. Verify the **HealthKit**, **HealthKit Background Delivery** and **Background Modes** capabilities. The repository includes HealthKit entitlements and the `fetch` / `processing` / `remote-notification` background modes.
3. Build and run on your iPhone.
4. In Settings, enter your server URL (for example, `https://your-health-dashboard.example.com`) and the API key issued for your server account. Check the displayed account information.
5. Grant HealthKit read access, choose the metric categories and workout options you want to upload, then run a manual sync.
6. Check recent activity for delivery results. Enable background sync and choose the interval; enable local notifications only if wanted.

The app reads HealthKit data; it does not write health records. HealthKit permissions and background behavior need real-device validation.

### Privacy and support

Settings includes a built-in privacy policy and setup/support guide, available without a server connection in English, Russian and Serbian. They describe the selected HealthKit reads, configured-server uploads, local storage, sync controls and the distinction between Health access and permission for external AI processing. The server operator controls its own retention, backups and deletion process. These information screens do not implement or certify server-side AI consent.

`health-sync/PrivacyInfo.xcprivacy` declares the app's own-container UserDefaults access (`CA92.1`) and no tracking. This required-reason declaration is separate from App Store Connect's data-collection questionnaire; the server deployment's actual practices must be verified before completing that questionnaire. Public [privacy](https://dzarlax-ai.github.io/health-sync/privacy.html) and [support](https://dzarlax-ai.github.io/health-sync/support.html) pages are hosted on GitHub Pages in English, Russian and Serbian. Their source is in `docs/public/`; the publication-only `codex/app-store-pages` branch contains those files at its root.

Submission preparation is recorded in [the App Store plan](docs/ai-plans/2026-11-10-app-store-submission.html). [The local submission gallery](docs/app-store/index.html) contains synthetic screenshot assets and verification details. The gallery uses isolated test fixtures; the 1.3 store screenshots were taken from the `review` tenant. Review uses the same existing restricted `review` tenant, refreshed with 120 days of artificial records through 19 December 2026. The existing API key is unchanged and remains outside Git. No additional server was provisioned. `scripts/refresh-review-demo.py` defaults to an offline dry run; its guarded apply path checks review identity, synthetic sources and notification settings before ingestion.

The following scheduler identifiers are already declared in [Info.plist](health-sync/Info.plist):

- `com.health-sync.background-sync`
- `com.health-sync.daily-resync`

## Build and test

Use Xcode 26 with an SDK/runtime compatible with the project. The app deployment target is iOS 26.0; test targets require iOS 26.4 or later. The project currently uses Swift 5 language mode with the Swift 6 toolchain and MainActor default isolation for the app. It has no third-party package dependencies.

Choose an installed simulator from `xcodebuild -scheme health-sync -showdestinations`. For example:

```bash
# Build
xcodebuild -scheme health-sync \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# Unit tests
xcodebuild -scheme health-sync \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:health-syncTests test

# Unit tests and a short UI pass over every screen
xcodebuild -scheme health-sync -testPlan Smoke \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test

# Every UI check, before a release
xcodebuild -scheme health-sync -testPlan Full \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

UI tests use `--ui-test-mode` with fixtures such as `--insights-fixture` to exercise dashboard states without real HealthKit access or production network requests. These runs verify rendering and interaction, not delivery of real health data.

## Architecture

```text
HealthKit observers / scheduled tasks / foreground checks / manual sync
                                  |
                              SyncEngine
                                  |
                    account-scoped local sync state
                         /                   \
               selected metrics           workouts
                  POST /health       POST /health/workouts

Server JSON API -> ServerClient -> dashboard models/controllers -> SwiftUI
```

| Source | Responsibility |
| --- | --- |
| [SyncEngine.swift](health-sync/SyncEngine.swift) | Coordinates metrics/workout delivery, retries, resyncs and foreground checks. |
| [SyncStateStore.swift](health-sync/SyncStateStore.swift) | Persists account-scoped channel progress and pending ranges. |
| [HealthKitManager.swift](health-sync/HealthKitManager.swift) | Reads and aggregates selected HealthKit metrics. |
| [HealthSyncTransport.swift](health-sync/HealthSyncTransport.swift) | Uploads payloads and interprets server receipts. |
| [WorkoutSync.swift](health-sync/WorkoutSync.swift) | Collects and serializes workouts. |
| [BackgroundSyncManager.swift](health-sync/BackgroundSyncManager.swift) | Integrates HealthKit observers and background task execution. |
| [BackgroundScheduling.swift](health-sync/BackgroundScheduling.swift) | Applies scheduling preferences and preserves earlier pending requests. |
| [BackgroundUnlockRetry.swift](health-sync/BackgroundUnlockRetry.swift) | Persists work deferred until credentials are accessible. |
| [KeychainStore.swift](health-sync/KeychainStore.swift) | Stores credentials and reports credential-access failures. |
| [ServerClient.swift](health-sync/ServerClient.swift) | Loads dashboard JSON with account and language context. |
| [TodayInsightsController.swift](health-sync/TodayInsightsController.swift) | Loads server/AI insight pairs and handles generation states. |
| [EnergyView.swift](health-sync/EnergyView.swift) | Renders current energy and daily history. |
| [DesignSystem.swift](health-sync/DesignSystem.swift) | Defines shared colors, typography, rings and themed surfaces. |

The dashboard uses `/api/health-briefing`, `/api/today-insights`, `/api/energy-history`, `/api/section/{key}`, `/api/readiness-history`, `/api/metrics`, `/api/metrics/data`, `/api/metrics/range` and `/api/settings`, with additional supporting endpoints in `ServerClient`.

## Related

- [health_dashboard](https://github.com/Dzarlax-AI/health_dashboard) — ingestion, storage, health calculations, web dashboard and insights.
- [Native design review](docs/reviews/2026-09-26-bevel-native/index.html) — appearance review and screenshots.
- [Background and insight follow-up review](docs/reviews/2026-09-26-pr-21-follow-up.md) — fixes, regression checks and verification limits.
