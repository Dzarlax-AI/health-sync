import SwiftUI
import UserNotifications

enum TabSelection: Hashable {
    case today, sleep, trends, metrics, settings
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var connectionRequest: UUID?
    @State private var selection: TabSelection = .today
    @State private var pushOfferFingerprint: String?
    @State private var showsPushOffer = false
    @AppStorage("health-sync.config-revision") private var configRevision = 0
    @AppStorage(PushNotificationOptIn.answeredDefaultsKey) private var answeredPushOffer = false
    @AppStorage(PushNotificationConstants.enabledDefaultsKey) private var pushEnabled = false
    private let pushRouter = PushNavigationRouter.shared

    var body: some View {
        TabView(selection: $selection) {
            // The tabs start over when the connection changes, so they never show
            // data of the previous account. The tabs themselves are replaced, not
            // the pages in them: on iPad a page replaced inside a tab that was
            // already opened loses the inset of the top bar and slides under it.
            ForEach([configRevision], id: \.self) { _ in
                Tab("Today", systemImage: "sun.max", value: TabSelection.today) {
                    #if DEBUG
                    if SyncRuntime.isTestMode, ProcessInfo.processInfo.arguments.contains("--score-preview"),
                       let payload = ProcessInfo.processInfo.environment["TEST_SCORE_PREVIEW"],
                       let score = try? JSONDecoder().decode(ScreenResponse.self, from: Data(payload.utf8)) {
                        let appearance = DomainAppearance(key: score.params?["section"] ?? score.key)
                        let model = ServerScreenContainerModel(key: score.key, params: score.params ?? [:]) { key, params in
                            let cache = ScreenCache(baseURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                                                    writeFile: { _, _ in })
                            return ServerScreenHost(key: key, params: params, cache: cache, fetch: { request in
                                ScreenPayload(response: score, data: Data(payload.utf8), account: "preview", requestParams: request)
                            }, accountKey: { "preview" }, defaults: UserDefaults(suiteName: "score-preview") ?? .standard)
                        }
                        NavigationStack {
                            ScrollView {
                                ServerScreenContainer(key: score.key, model: model, appearance: appearance,
                                                      fallbackTitle: score.title ?? "") { EmptyView() }
                                    .foregroundStyle(Color.dsHorizonText)
                                    .padding(.dsSpacing)
                                    .dsTabBarPadding()
                            }
                            .domainScrollViewport(appearance)
                            .background { DomainBackdrop(appearance: appearance) }
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbarBackground(.hidden, for: .navigationBar)
                        }
                    } else {
                        TodayView(selection: $selection)
                    }
                    #else
                    TodayView(selection: $selection)
                    #endif
                }
                Tab("Sleep", systemImage: "moon.zzz", value: TabSelection.sleep) {
                    SleepView()
                        .environment(\.dashboardTabSelected, selection == .sleep)
                }
                Tab("Trends", systemImage: "chart.xyaxis.line", value: TabSelection.trends) {
                    TrendsView()
                        .environment(\.dashboardTabSelected, selection == .trends)
                }
                Tab("Metrics", systemImage: "list.bullet", value: TabSelection.metrics) {
                    MetricsView()
                        .environment(\.dashboardTabSelected, selection == .metrics)
                }
            }
            Tab("Settings", systemImage: "gearshape", value: TabSelection.settings) {
                SettingsView(connectionRequest: connectionRequest)
                    .id(connectionRequest)
            }
        }
        .tint(.dsHorizonAccent)
        .environment(\.selectTab, SelectTabAction { selection = $0 })
        // Every tab's not-configured and settings-error blocks open the
        // connection fields the same way.
        .environment(\.openServerSettings, OpenServerSettingsAction {
            connectionRequest = UUID()
            selection = .settings
        })
        // The widget with a question: the question is on "Today" too.
        .onOpenURL {
            guard $0 == WidgetHorizonView.questionLink else { return }
            selection = .today
            pushRouter.openToday()
        }
        .onChange(of: pushRouter.pendingDestination) { _, destination in
            if destination != nil {
                selection = .today
            }
        }
        .task {
            if pushRouter.pendingDestination != nil {
                selection = .today
            }
        }
        .task(id: scenePhase == .active ? configRevision : nil) {
            await offerPushNotifications()
        }
        .onChange(of: configRevision) {
            showsPushOffer = false
            pushOfferFingerprint = nil
        }
        .alert("Enable push notifications?", isPresented: $showsPushOffer, presenting: pushOfferFingerprint) { fingerprint in
            Button("Enable notifications") {
                guard isCurrentPushOffer(fingerprint) else { return }
                answeredPushOffer = true
                Task {
                    await PushRegistrationManager.enablePushNotifications {
                        isCurrentPushOffer(fingerprint)
                    }
                }
            }
            Button("Later", role: .cancel) { answeredPushOffer = true }
        } message: { _ in
            Text("Get notified about reports, updates, and check-ins. Tap a notification to open the report or check-in right away. You can turn off notifications in Settings.")
        }
    }

    private func isCurrentPushOffer(_ fingerprint: String) -> Bool {
        (try? UserDefaultsSyncConfiguration.shared.snapshot())?.fingerprint == fingerprint
    }

    private func offerPushNotifications() async {
        guard !SyncRuntime.isTestMode, !ViewerMode.isOn, scenePhase == .active, !answeredPushOffer, !pushEnabled,
              !showsPushOffer, pushRouter.pendingDestination == nil,
              let configuration = try? UserDefaultsSyncConfiguration.shared.snapshot()
        else { return }

        let authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        guard !Task.isCancelled, PushNotificationOptIn.canAsk(authorization),
              let preferences = try? await ServerClient.shared.notificationPreferences(
                  endpoint: configuration.endpoint, apiKey: configuration.apiKey)
        else { return }

        guard !Task.isCancelled, !ViewerMode.isOn, scenePhase == .active, !answeredPushOffer, !pushEnabled,
              !showsPushOffer, pushRouter.pendingDestination == nil,
              isCurrentPushOffer(configuration.fingerprint),
              PushNotificationOptIn.supportsPush(preferences, relaySupported: AppleAppAttestProvider().isSupported)
        else { return }
        pushOfferFingerprint = configuration.fingerprint
        showsPushOffer = true
    }
}

#Preview {
    ContentView()
}
