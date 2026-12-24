import SwiftUI
import Testing
import UIKit
import WidgetKit
@testable import health_sync

@MainActor
struct WidgetTests {
    private let connection = WidgetConnection(endpoint: URL(string: "https://health.example.test/base")!, key: "test-key")

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Belgrade")!
        return calendar
    }

    private func at(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }

    private func loader(_ answer: Result<(Data, Int), any Error>, stored: WidgetContent? = nil,
                        connection: WidgetStore.Connection? = nil, log: Log = Log()) -> WidgetLoader {
        let state = connection ?? .ready(self.connection)
        return WidgetLoader(connection: { state }, stored: { stored }, save: { _, _ in log.add("save") },
                            clear: { log.add("clear") }, fetch: { _ in try answer.get() })
    }

    nonisolated final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ item: String) { lock.withLock { items.append(item) } }
        var all: [String] { lock.withLock { items } }
    }

    // MARK: Content

    @Test func contentIsTheAnswerOfTheServer() throws {
        let content = try #require(WidgetContent(response: try ScreenFixture.data("v5_widget_composed")))
        #expect(content.date == "2026-12-11")
        #expect(content.values.map(\.id) == ["energy", "recovery", "sleep", "steps", "exercise"])
        #expect(content.values.first { $0.id == "sleep" }?.text == "7 ч 20 мин")
        #expect(content.values.first { $0.id == "sleep" }?.caption == "10 декабря")
        #expect(content.conclusion == "Умеренная нагрузка")
        #expect(content.detail == "Сон почти как обычно.")
        #expect(content.generatedAt != nil)
    }

    @Test func incompleteAnswersAreNotContent() {
        #expect(WidgetContent.reply(Data("{}".utf8)) == .unreadable)
        #expect(WidgetContent.reply(Data("<html>".utf8)) == .unreadable)
        #expect(WidgetContent.reply(Data(#"{"enabled":true,"date":"2026-12-11","blocks":[]}"#.utf8)) == .unreadable)
        #expect(WidgetContent.reply(Data(#"{"enabled":false,"blocks":[]}"#.utf8)) == .off)
    }

    @Test func oldAnswerIsDatedAndLosesItsConclusion() throws {
        let content = try #require(WidgetContent(response: try ScreenFixture.data("v5_widget_composed")))
        let ru = Locale(identifier: "ru_RU")
        #expect(content.shown(on: try at("2026-12-11T22:59:00Z"), calendar: calendar, locale: ru) == content)
        let next = content.shown(on: try at("2026-12-11T23:00:00Z"), calendar: calendar, locale: ru)
        #expect(next.conclusion == nil)
        #expect(next.detail == nil)
        #expect(next.generatedAt == nil)
        #expect(next.values.first { $0.id == "recovery" }?.caption == "11 декабря")
        #expect(next.values.first { $0.id == "sleep" }?.caption == "10 декабря")
        #expect(next.values.map(\.text) == content.values.map(\.text))
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = calendar.timeZone
        #expect(content.shown(on: try at("2026-12-11T10:00:00Z"), calendar: buddhist, locale: ru) == content)
    }

    @Test func theChosenNumberLeadsAndNothingAppearsTwice() throws {
        let content = try #require(WidgetContent(response: try ScreenFixture.data("v5_widget_composed")))
        #expect(Set(content.values.map(\.id)) == Set(WidgetMetric.allCases.map(\.rawValue)))
        let shown = [WidgetMetric.energy: ["energy", "recovery", "sleep"], .recovery: ["recovery", "energy", "sleep"], .sleep: ["sleep", "energy", "recovery"],
                     .steps: ["steps", "energy", "recovery"], .exercise: ["exercise", "energy", "recovery"]]
        for metric in WidgetMetric.allCases {
            let ids = content.leading(with: metric).values.map(\.id)
            #expect(Array(ids.prefix(3)) == shown[metric])
            #expect(Set(ids).count == ids.count)
        }
        // An answer without the chosen value keeps its own order.
        let short = WidgetContent(date: content.date, generatedAt: nil, values: Array(content.values.prefix(3)), conclusion: nil)
        #expect(short.leading(with: .steps) == short)
    }

    /// Only the round widget draws the short value; it survives midnight.
    @Test func manySteps() throws {
        let content = try manyStepsContent()
        #expect(content.values.first?.short == "28к")
        #expect(content.shown(on: try at("2026-12-13T10:00:00Z"), calendar: calendar).values.first?.short == "28к")
        #expect(WidgetHorizonView.inlineText(content).hasSuffix("28 888"))
        let few = try #require(WidgetContent(response: try ScreenFixture.data("v5_widget_composed")))
        #expect(few.values.allSatisfy { $0.short == nil })
    }

    private func manyStepsContent() throws -> WidgetContent {
        try #require(WidgetContent(response: Data(#"""
        {"enabled":true,"date":"2026-12-11","blocks":[{"ring_row":{"items":[
        {"id":"steps","title":"Шаги","value_text":"28 888","value_short_text":"28к","as_of":"2026-12-11"}]}}]}
        """#.utf8)))
    }

    @Test func theLineAboveTheClockNamesTheChosenNumber() throws {
        let content = try #require(WidgetContent(response: try ScreenFixture.data("v5_widget_composed")))
        let energy = try #require(content.values.first { $0.id == "energy" })
        #expect(WidgetHorizonView.inlineText(content) == "\(energy.title) \(energy.text)")
        #expect(WidgetHorizonView.inlineText(content.leading(with: .sleep)).hasSuffix("7 ч 20 мин · 10 декабря"))
    }

    // MARK: Loading

    @Test func requestCarriesTheKeyAndNoLanguage() {
        let request = WidgetLoader.request(connection)
        #expect(request.url?.absoluteString == "https://health.example.test/base/api/screens/widget?catalog=5")
        #expect(request.value(forHTTPHeaderField: "X-API-Key") == "test-key")
    }

    @Test func newAnswerIsShownAndKept() async throws {
        let log = Log(), data = try ScreenFixture.data("v5_widget_composed")
        let result = await loader(.success((data, 200)), log: log).load()
        #expect(result == .init(source: .content(try #require(WidgetContent(response: data))), refreshAfter: WidgetLoader.refresh))
        #expect(log.all == ["save"])
    }

    @Test func failureKeepsTheLastAnswer() async throws {
        let old = try #require(WidgetContent(response: try ScreenFixture.data("v5_widget_composed"))), log = Log()
        for answer: Result<(Data, Int), any Error> in [.failure(URLError(.notConnectedToInternet)), .success((Data(), 503)), .success((Data("<html>".utf8), 200)), .success((Data(), 302))] {
            #expect(await loader(answer, stored: old, log: log).load() == .init(source: .content(old), refreshAfter: WidgetLoader.retry))
        }
        #expect(await loader(.success((Data(), 200)), stored: old, connection: .locked, log: log).load().source == .content(old))
        #expect(log.all.isEmpty)
    }

    @Test func refusedKeyAndDisabledScreenDropTheLastAnswer() async throws {
        let old = try #require(WidgetContent(response: try ScreenFixture.data("v5_widget_composed")))
        for (status, body, source) in [(401, "", WidgetLoader.Result.Source.signedOut), (403, "", .signedOut), (404, "", .empty),
                                       (200, #"{"enabled":false,"blocks":[]}"#, .empty)] {
            let log = Log()
            #expect(await loader(.success((Data(body.utf8), status)), stored: old, log: log).load().source == source)
            #expect(log.all == ["clear"])
        }
    }

    @Test func signedOutWidgetAsksNothing() async {
        let log = Log()
        let loader = WidgetLoader(connection: { .signedOut }, stored: { nil }, save: { _, _ in log.add("save") }, clear: { log.add("clear") },
                                  fetch: { _ in log.add("fetch"); return (Data(), 200) })
        #expect(await loader.load().source == .signedOut)
        #expect(log.all.isEmpty)
    }

    @Test func answerForAnAccountThatChangedMeanwhileIsDropped() async throws {
        let log = Log(), data = try ScreenFixture.data("v5_widget_composed"), first = connection
        let other = WidgetConnection(endpoint: first.endpoint, key: "other")
        let loader = WidgetLoader(connection: { log.all.contains("fetch") ? .ready(other) : .ready(first) }, stored: { nil },
                                  save: { _, _ in log.add("save") }, clear: { log.add("clear") },
                                  fetch: { _ in log.add("fetch"); return (data, 200) })
        #expect(await loader.load().source == .empty)
        #expect(log.all == ["fetch"])
    }

    // MARK: Store

    @Test func anotherAccountRemovesTheStoredValues() throws {
        let store = WidgetStore.shared
        let before = store.connection()
        defer { if case .ready(let old) = before { store.setConnection(old) } else { store.setConnection(nil) } }
        store.setConnection(nil)
        #expect(store.connection() == .signedOut)
        #expect(store.setConnection(connection))
        #expect(!store.setConnection(connection))
        store.saveContent(try ScreenFixture.data("v5_widget_composed"), for: connection)
        #expect(store.content() != nil)
        #expect(store.setConnection(WidgetConnection(endpoint: connection.endpoint, key: "other")))
        #expect(store.content() == nil)
        store.saveContent(try ScreenFixture.data("v5_widget_composed"), for: connection)
        // A late answer for the previous account is never shown to the new one.
        #expect(store.content() == nil)
        #expect(store.setConnection(nil))
        #expect(store.connection() == .signedOut)
        #expect(store.content() == nil)
    }

    // MARK: Watch

    @Test func everyNumberHasOnePageOnTheWatch() throws {
        #expect(WatchPage.allCases.flatMap(\.metrics).sorted { $0.rawValue < $1.rawValue }
            == WidgetMetric.allCases.sorted { $0.rawValue < $1.rawValue })
        #expect(WatchPage(showing: .energy) == .today)
        #expect(WatchPage(showing: .sleep) == .night)
        #expect(WatchPage(showing: .exercise) == .movement)
        let content = try #require(WidgetContent(response: try ScreenFixture.data("v5_widget_composed")))
        #expect(WatchPage.night.values(of: content).map(\.id) == ["recovery", "sleep"])
        let part = WidgetContent(date: content.date, generatedAt: nil, values: content.values.filter { $0.id != "steps" }, conclusion: nil)
        #expect(WatchPage.movement.values(of: part).map(\.id) == ["exercise"])
    }

    @Test func watchMessagesKeepTheKeyOutOfTheAccountState() throws {
        let account = WatchMessage.Account(connection)
        #expect(WatchMessage.Account(account.message) == account)
        #expect(!String(describing: account.message).contains(connection.key))
        #expect(!String(describing: account.message).contains("health.example.test"))
        #expect(PropertyListSerialization.propertyList(account.message, isValidFor: .binary))
        #expect(WatchMessage.Account(nil).message["fingerprint"] == nil)
        #expect(WatchMessage.Account(WatchMessage.Account(nil).message) == WatchMessage.Account(nil))
        #expect(WatchMessage.Account(WidgetConnection(endpoint: connection.endpoint, key: "other")) != account)

        for reply in [WatchMessage.Reply(connection), .signedOut] {
            #expect(PropertyListSerialization.propertyList(reply.message, isValidFor: .binary))
            #expect(WatchMessage.Reply(reply.message) == reply)
        }
        #expect(WatchMessage.isRequest(WatchMessage.request))
    }

    /// An unreadable message must change nothing on the watch, least of all sign it out.
    @Test func unreadableWatchMessagesAreIgnored() {
        let good = WatchMessage.Reply(connection).message
        #expect(WatchMessage.Reply([:]) == nil)
        #expect(WatchMessage.Reply(good.merging(["v": 2]) { $1 }) == nil)
        #expect(WatchMessage.Reply(good.merging(["key": ""]) { $1 }) == nil)
        #expect(WatchMessage.Reply(good.merging(["endpoint": "nowhere"]) { $1 }) == nil)
        #expect(WatchMessage.Account([:]) == nil)
        #expect(WatchMessage.Account(["v": 1, "signedIn": true]) == nil)
        #expect(WatchMessage.Account(["v": 2, "signedIn": false]) == nil)
        #expect(!WatchMessage.isRequest(["v": 1, "ask": "other"]))
    }

    // MARK: App side

    @Test func widgetSendsOnlyWhatTheAppHasNotJustSent() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        func start(app: Double?, sent: Double? = nil, tried: Double? = nil) -> Date? {
            WidgetUploadPlan(groups: ["vitals"], appSentAt: app.map(ago))
                .start(now: now, sentAt: sent.map(ago), triedAt: tried.map(ago))
        }
        #expect(start(app: 0.2) == nil)
        #expect(start(app: 5, tried: 0.1) == nil)
        #expect(start(app: 5) == ago(7))
        #expect(start(app: 5, sent: 1, tried: 1) == ago(3))
        // A long silence, or an app that never sent, is cut: the app sends the rest.
        #expect(start(app: 40) == ago(12))
        #expect(start(app: nil) == ago(12))
        // A clock that was set back must not stop the widget.
        #expect(start(app: -3, tried: -3) == ago(12))
        #expect(WidgetUploadPlan(groups: [], appSentAt: nil).start(now: now, sentAt: nil, triedAt: nil) == nil)
    }

    @Test func widgetSendsOnlyWhatThePersonAllowsAndNeverSleep() throws {
        func plan(groups: Set<MetricGroup> = [.vitals, .sleep, .activity], background: Bool = true, viewer: Bool = false) throws -> WidgetUploadPlan? {
            WidgetRefresh.uploadPlan(SyncConfiguration(
                endpoint: try #require(URL(string: "https://health.example")), apiKey: "k", fingerprint: "f", metricGroups: groups,
                workoutsEnabled: true, backgroundEnabled: background, syncOnLaunch: true, interval: 900,
                workoutHRTimeline: true, viewerOnly: viewer), appSentAt: nil)
        }
        #expect(try plan()?.groups == ["activity", "vitals"])
        #expect(try plan(groups: [.sleep]) == nil)
        #expect(try plan()?.allows([.vitals]) == true)
        #expect(try plan(groups: [.activity])?.allows([.vitals, .activity]) == false)
        #expect(try plan(background: false) == nil)
        #expect(try plan(viewer: true) == nil)
    }

    @Test func onlyTheSilentPushStartsASync() {
        #expect(PushNotificationConstants.isSyncWake(["kind": "sync_wake", "aps": ["content-available": 1]]))
        #expect(!PushNotificationConstants.isSyncWake(["kind": "morning_report"]))
        #expect(!PushNotificationConstants.isSyncWake([:]))
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        #expect(modes?.contains("remote-notification") == true)
    }

    @Test func syncsAskForARefreshAtMostTwiceAnHour() {
        let now = Date(timeIntervalSince1970: 1_000_000), sent = SyncOutcome.accepted(points: 3, workouts: 0)
        #expect(WidgetRefresh.shouldReload(after: sent, last: nil, now: now))
        #expect(!WidgetRefresh.shouldReload(after: sent, last: now.addingTimeInterval(-29 * 60), now: now))
        #expect(WidgetRefresh.shouldReload(after: sent, last: now.addingTimeInterval(-30 * 60), now: now))
        #expect(WidgetRefresh.shouldReload(after: sent, last: now.addingTimeInterval(60), now: now))
        #expect(WidgetRefresh.shouldReload(after: .partial(accepted: 3, failed: SyncFailure(.transport, .network)), last: nil, now: now))
        #expect(!WidgetRefresh.shouldReload(after: .acceptedNoData, last: nil, now: now))
    }

    /// App Store Connect refuses an extension with another version than its app.
    @Test(arguments: ["PlugIns/health-sync-widget.appex", "Watch/health-sync-watch.app",
                      "Watch/health-sync-watch.app/PlugIns/health-sync-watch-widget.appex"])
    func embeddedTargetsHaveTheVersionOfTheApp(path: String) throws {
        let data = try Data(contentsOf: Bundle.main.bundleURL.appending(path: path).appending(path: "Info.plist"))
        let info = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            let version = try #require(info[key] as? String)
            #expect(version == Bundle.main.object(forInfoDictionaryKey: key) as? String)
        }
    }

    @Test func coloursAreThoseOfTheApp() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            for (widget, app) in [(WidgetColor.background, Color.dsHorizonBackground), (WidgetColor.text, .dsHorizonText),
                                  (WidgetColor.secondary, .dsHorizonTextSecondary)] {
                #expect(UIColor(widget).resolvedColor(with: traits) == UIColor(app).resolvedColor(with: traits))
            }
        }
    }

    /// Writes every size to PNG files when `SCREENSHOT_DIR` is set.
    @Test func renderWidgets() throws {
        guard let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !dir.isEmpty else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let content = try #require(WidgetContent(response: try ScreenFixture.data("v5_widget_composed")))
        let sizes: [(String, WidgetFamily, CGSize)] = [("small", .systemSmall, .init(width: 170, height: 170)), ("medium", .systemMedium, .init(width: 364, height: 170)),
                                                       ("small-se", .systemSmall, .init(width: 148, height: 148)), ("medium-se", .systemMedium, .init(width: 321, height: 148)),
                                                       ("large", .systemLarge, .init(width: 364, height: 382)), ("large-se", .systemLarge, .init(width: 321, height: 324)),
                                                       ("rectangular", .accessoryRectangular, .init(width: 172, height: 76)), ("circular", .accessoryCircular, .init(width: 76, height: 76))]
        let old = content.shown(on: try at("2026-12-13T10:00:00Z"), calendar: calendar, locale: Locale(identifier: "ru_RU"))
        let many = try manyStepsContent()
        // The server allows a title of six words and an explanation of 290 characters.
        let long = WidgetContent(date: content.date, generatedAt: content.generatedAt, values: content.values,
                                 conclusion: "Сегодня можно потренироваться",
                                 detail: "Ночью удалось хорошо отдохнуть, пульс во сне вернулся к твоему обычному. Нагрузка за последние дни была небольшой, силы накопились. Обычно после таких ночей тренировка идёт легче. Если чувствуешь силы, сегодня хороший день для тренировки. Если нет, обычный день тоже подойдёт, заставлять себя не надо.")
        let usual = WidgetContent(date: content.date, generatedAt: content.generatedAt, values: content.values, conclusion: "Сегодня можно двигаться",
                                  detail: "Движения сегодня меньше обычного, а сил осталось больше. Если хочется, выйди на короткую прогулку.")
        for (state, value) in WidgetMetric.allCases.map({ ("today-\($0.rawValue)", WidgetState.content(content.leading(with: $0))) })
            + [("old", .content(old)), ("long", .content(long)), ("usual", .content(usual)), ("signed-out", .signedOut),
               ("many-steps", .content(many)), ("many-steps-old", .content(many.shown(on: try at("2026-12-13T10:00:00Z"), calendar: calendar, locale: Locale(identifier: "ru_RU"))))] {
            for (name, family, size) in sizes {
                let lock = family == .accessoryRectangular || family == .accessoryCircular
                for style in lock ? [UIUserInterfaceStyle.dark] : [.light, .dark] {
                    let view = WidgetHorizonView(state: value, family: family).padding(lock ? 0 : 16)
                        .frame(width: size.width, height: size.height)
                        .background { if lock { LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing) } else { WidgetHorizonBackground(family: family) } }
                        .clipShape(.rect(cornerRadius: lock ? 0 : 24))
                    let controller = UIHostingController(rootView: view)
                    controller.safeAreaRegions = []
                    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                    let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
                    window.frame = CGRect(origin: .zero, size: size)
                    window.overrideUserInterfaceStyle = style
                    window.rootViewController = controller
                    window.makeKeyAndVisible()
                    controller.view.layoutIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 3
                    let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    try image.pngData()?.write(to: URL(fileURLWithPath: dir).appending(path: "\(state)-\(name)-\(style == .dark ? "dark" : "light").png"))
                }
            }
        }
    }
}
