# CLAUDE.md

## One shared Health API

Each product operation has one canonical API contract and one server implementation of its business rules. React and iOS use the same operation for the same inputs, including date ranges, sources, aggregation and permissions. Choose the data source, published dbt results and fallback on the server. Extend the canonical operation when adding a screen, client or faster read path. Register HTTP contract changes in the backend OpenAPI generator and verify them with `make contract-check`.

Keep existing client URLs and legacy Go pages working during migration. Compatibility routes and protocol adapters delegate equivalent operations to the canonical implementation. Review every new route against the existing operations and test shared behavior across affected consumers.

## Project

iOS app (iOS 26+, Swift 6, SwiftUI) that syncs Apple Health data to a
`health_processing` server **and** renders a native read-only dashboard
over the same server's JSON API (Today / Sleep / Trends / Metrics /
Settings). See `SPEC.md` for full specification.

Companion server: https://github.com/Dzarlax-AI/health_dashboard  
Local server path: `/Users/dzarlax/Projects/Code/Personal/health_processing`

## Commands

```bash
# Verify the native dashboard and ingestion routes against a backend checkout
python3 contract-tests/client-api/check.py ../health_processing

# Open in Xcode
open health-sync.xcodeproj

# Build from CLI (simulator)
xcodebuild -scheme health-sync -destination 'platform=iOS Simulator,name=iPhone 16' build

# Run tests (iPhone 17 Pro simulator; see "Test plans" for which plan to use)
xcodebuild test -scheme health-sync -testPlan Smoke -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

### Test plans

GitHub CI does not run the iOS tests, so run them locally. The plans are in
`TestPlans/`:

| Plan | When | What |
|---|---|---|
| `Smoke` | every fix, before a commit or PR | all unit tests and a short UI pass over every screen |
| `Full` (default) | before a release, or after a change to navigation, layout or fixtures | all unit tests and every UI check |
| `iPad` | on an iPad simulator | all five tabs, rotation, selections and screenshots |
| `Capture` | when you need new screenshots or the launch time | App Store and Settings screenshots, score previews, `testLaunchPerformance` |

```bash
# Full plan, before a release
xcodebuild test -scheme health-sync -testPlan Full -destination 'platform=iOS Simulator,name=iPhone 17 Pro'

# Screenshots; they are attachments in the result bundle
xcodebuild test -scheme health-sync -testPlan Capture -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -resultBundlePath /tmp/capture.xcresult
xcrun xcresulttool export attachments --path /tmp/capture.xcresult --output-path /tmp/capture

# One suite while working on a screen
xcodebuild test -scheme health-sync -testPlan Full -only-testing:health-syncUITests/SettingsScreenUITests -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

A new UI test joins `Full` by itself; add it to `Smoke.xctestplan` only if it
guards a main path. Keep UI tests fast:

- Use `element.appears(timeout:)`, not `waitForExistence`: the system call
  takes at least one second even when the element is already there.
- Each app launch costs several seconds. Check several things in one launch and
  use `inBothThemes` for light and dark.
- Check texts, translations and state rules in unit tests
  (`UITextLocalizationTests`), not with one launch per language.
- `--ui-test-mode` turns animations off.
- Drag at 400 points a second, as `scrollToElement` does. Above about 500 the
  list coasts and the test waits two more seconds.

Measured on 2026-12-19, with the simulator start: `Smoke` about 6 minutes,
`Full` 14, `Capture` 3.5. Run one UI test session at a time: simulators of two
sessions exhaust the memory and slow each other down.

Two simulators cut `Full` to 8-9 minutes, and all UI checks passed in both runs.
This is off by default because it takes several GB more memory. When nothing
else runs, add:

```bash
-parallel-testing-enabled YES -parallel-testing-worker-count 2
```

## Architecture

```
health-sync/
  Core/
    HealthKitManager.swift   — actor, HKObserverQuery + AnchoredObjectQuery
    SyncEngine.swift         — actor, debounce + batch + retry
    ServerClient.swift       — URLSession async/await
  Models/
    Settings.swift           — SwiftData: server URL, API key (Keychain)
    SyncHistory.swift        — SwiftData: last 50 sync entries
    QueryAnchors.swift       — SwiftData: per-metric HKQueryAnchor
    RetryQueue.swift         — SwiftData: failed payloads
    Workout.swift            — HKWorkout serialization
  Views/
    SettingsView.swift
    StatusView.swift
    MetricsPickerView.swift
  Intents/
    SyncNowIntent.swift      — App Intents for Shortcuts/Siri
```

## Key Design Decisions

- **One request per sync cycle** — no per-metric requests; all changed metrics
  batched into a single `POST /health` payload
- **No vitals/hourly split** — client handles aggregation internally
  (AVG metrics → raw samples, SUM metrics → hourly HKStatisticsCollection)
- **Source filtering at client** — if Apple Watch data exists for a date,
  skip RingConn midnight summaries before sending
- **HKQueryAnchor per metric** — incremental sync, only new samples since
  last successful delivery
- **Keychain for API key** — never stored in SwiftData or UserDefaults

### UI / Theming

All UI colors must go through `Color.ds*` helpers from `DesignSystem.swift`.
They are dynamic (`UIColor(dynamicProvider:)`-backed) and switch automatically
with iOS dark mode — no `@Environment(\.colorScheme)` plumbing needed at call
sites. Never use literal `Color.white` / `Color.black` / `Color.red` etc. in
views — it breaks dark mode silently. `DesignSystem.swift` mirrors
`tokens/ios/DesignSystemColors.swift` from the `dzarlax/design-system` repo;
when tokens change, update both.

### Read-only dashboard

Attach `refreshAfterSync` to each visible dashboard page inside its navigation stack. Keep automatic loads quiet and preserve selection and scroll.
View only uses foreground polling instead of sync events. Today already polls through `TodayInsightsController`.

- **Server is the single source of truth.** No business logic on the
  client: scoring, aggregation, source priority, sleep dedup, metric
  display names, section narratives, "How it works" copy and AI insights
  all come from server JSON (`/api/health-briefing`, `/api/section/{key}`,
  `/api/metrics?lang=…`, `/api/metrics/data`, `/api/readiness-history`,
  `/api/settings`). iOS only renders charts + handles navigation.
- **Two-layer localization** is intentional. UI chrome follows iOS
  locale via `Localizable.xcstrings` (en/ru/sr); content follows the
  server-side `report_lang` from `/api/settings`, which `ServerClient`
  caches and forwards as `?lang=` on content endpoints. Per-app
  language toggle on iOS is independent from `report_lang`. When new
  metrics or copy ship, no app update is needed.
- **`ServerClient` is a `@MainActor final class`, NOT `actor`.** The
  project uses Swift 6 default actor isolation = MainActor, so all
  Decodable conformances become MainActor-isolated. An actor
  `ServerClient` couldn't call them or access MainActor-isolated
  `KeychainStore.apiKey`. URLSession.data() releases the main actor
  while awaiting, so concurrent network overlap is preserved anyway.

### Widget

`health-sync-widget/` is the WidgetKit extension ("Horizon"); `WidgetShared/` is
compiled into both the app and the extension, so unit tests reach the loader,
the content rules and the views.

- **The server decides the content**: `GET /api/screens/widget`. "Edit Widget"
  lets the person choose the main number (`WidgetMetric`, energy by default); the
  others follow in the order of the server, so none appears twice. The client only
  dates values of an earlier day and hides an old conclusion.
- **404**: while the server is being updated the proxy answers 404. The last numbers are
  dropped only for a 404 in JSON, which comes from the server; an answer to a question is
  sent again, because the server's own 404 there looks like the proxy's. The screens of
  the app follow the same rule (`ServerError.isMissingScreen`), and a 404 clears nothing in the Inbox.
- **Access**: the app keeps its own API key item and gives the widget a copy of
  the endpoint and key in the Keychain of the App Group
  `group.com.dzarlax.health-sync` (`WidgetStore`). `SyncEngine.refreshConfiguration`
  keeps the copy in step; signing out or changing the account removes the stored values.
- **Refresh**: every 30 minutes by the widget itself, after a sync that sent data
  (at most every 30 minutes) and on leaving the app. iOS may allow fewer.
- **Questions** (`WidgetQuestion.swift`): an open question with 2–4 answers takes the
  place of the conclusion; the buttons are `AnswerQuestionIntent`, which runs in the
  widget, and answer with the channel `ios_widget`. `WidgetQuestions` is a function of
  the time, and the timeline holds "Answer saved" together with the ordinary view 8
  seconds later, so the way back needs neither the network nor another run. Right after
  a button the timeline is built only from what is stored. No question in view only
  (`WidgetStore.isViewOnly`, written by the app) and until the app has run once. The
  Lock Screen says only that there is a question.
- **The widget does not wake the app; it sends readings itself** (`WidgetUpload`): what is
  new since the last upload, at most the last 12 hours and once in 15 minutes, with the
  app's own reader and uploader (files of `health-sync/` listed as members of the widget
  target in the project). Never sleep or workouts, and it never moves the app's cursor, so
  the app sends everything again and the server drops repeats. `WidgetUploadPlan` is the
  permission the app writes: none in view only or with background sync off. Its header
  `automation-name: widget` tells the server that the app itself is still silent.
- **Silent push** (`sync_wake`, `AppDelegate`): the server sends it after two hours without
  data; the app syncs within about 30 seconds. iOS drops it when the app was force-quit.
- **SwiftData stays in the app's own folder** (`SyncHistoryStore.configuration`): with an
  App Group in the entitlements the default store moves to the shared folder and starts empty.
- **Versions**: `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` of the extension must
  equal those of the app, `WidgetTests` checks it.
- Render every size to PNG with
  `TEST_RUNNER_SCREENSHOT_DIR=/tmp/widgets … -only-testing:health-syncTests/WidgetTests`.

### Apple Watch

`health-sync-watch/` is the watch app, embedded in the iPhone app, and
`health-sync-watch-widget/` its complications. Both compile `WidgetShared/`; the parts
for the iPhone only (upload plan, Home Screen sizes, landscapes) are under `#if os(iOS)`.

- **Content**: the same `GET /api/screens/widget` as the iPhone widget. `WatchPage` says
  which number is on which page and builds the link a complication opens.
- **Load, pulse, HRV and SpO₂** come in the block `widget.tiles` and stay in
  `WidgetContent.tiles`: the iPhone widget lists everything in `values`. `WatchMetric` has
  every number of the watch; `WidgetMetric`, the choice of a widget, has these four only
  on watchOS. Do not rename `WidgetMetric`: placed widgets keep their choice by it.
- **Access**: the watch uses a copy of the iPhone's key. It asks for it with `sendMessage`
  (`PhoneLink` on the watch, `WatchLink` on the iPhone) and keeps it in its own Keychain.
  `applicationContext` carries only signed in or out and a fingerprint: the system stores
  it, so the key must never be there. The rules are in `WatchLinkState`, without
  WatchConnectivity, so unit tests cover them.
- After setup the watch talks to the server itself. A refused key (401, 403) makes it ask
  the iPhone again, once.
- **New readings**: when the watch app is opened, it asks the iPhone (`ask: sync`, at most
  every 5 minutes, `WatchSyncAsk`) to sync. This wakes the iPhone app in the background
  and goes the way of the silent push (`handleSyncWake`); then the watch reads the server
  at once and again after 45 seconds, whatever the result: a sync may send a part and then
  fail. A locked iPhone cannot read HealthKit and keeps the sync for `BackgroundUnlockRetry`; unlocking alone does not
  launch the app. Complications cannot ask. The hidden Diagnostics screen and its copied
  report show the last request and its result.
- **Questions** (`WatchQuestionState`, `WatchQuestions`): the watch reads
  `GET /api/inbox/pending` at every activation and answers with `PromptClient`. The rules
  are in the state, without the network, so unit tests cover them. "View only" of the
  iPhone comes with `applicationContext` (`viewOnly`) and turns the questions off.
- **Versions** of both watch targets must equal those of the app, as for the widget.
- Building the iPhone app needs the watchOS SDK, not the watchOS simulator.
- Screens without a server (Debug): launch the watch app with
  `--watch-fixture normal --watch-page night`; the names are in `WatchFixtures.swift`.

### Answers in notifications

`PromptNotification` has the buttons of the morning questions; the watch takes them from
the iPhone app. A button sends the answer without opening the app, up to three times in
the 30 seconds iOS gives; if that fails, a local notification asks again with the same
buttons. There is no hidden queue. The server keeps the first answer, so a repeat is safe.

The push about waking has no time in it, because neither the relay nor APNs may get health
data. `health-sync-notification/` (a notification service extension) asks the person's own
server and only then sets the category with the answers; without the time the neutral text
and the button that opens the app stay. It compiles only the files of `WidgetShared/`
listed in its membership exceptions. Its versions must equal those of the app.

The words of the buttons are the server's words. Change them in both places.

## Payload Format

Compatible with existing server (`POST /health`):
```json
{
  "data": {
    "metrics": [
      {"name": "heart_rate", "units": "bpm", "data": [
        {"date": "2026-04-20 07:01:00 +0200", "Avg": 62.0, "source": "Alexey's Ultra"}
      ]}
    ]
  }
}
```

## HealthKit Entitlements Required

Add to `health-sync.entitlements`:
- `com.apple.developer.healthkit`
- `com.apple.developer.healthkit.background-delivery`

Add to `Info.plist`:
- `NSHealthShareUsageDescription`
- `NSHealthUpdateUsageDescription` (if writing back)

## Environment

- Xcode 26+
- iOS 26+ deployment target
- Swift 6 strict concurrency (`-strict-concurrency=complete`)
- No third-party dependencies (pure Apple frameworks)
