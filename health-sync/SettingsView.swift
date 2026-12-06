import SwiftUI
import UserNotifications

struct SettingsView: View {
    var connectionRequest: UUID? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("serverURL") private var serverURL = ""
    @AppStorage("health-sync.config-revision") private var configRevision = 0
    @AppStorage("backgroundSync") private var backgroundSync = true
    @AppStorage("syncOnLaunch") private var syncOnLaunch = true
    @AppStorage("notifyOnSync") private var notifyOnSync = false
    @AppStorage(PushNotificationConstants.enabledDefaultsKey) private var morningPushEnabled = false
    @AppStorage("syncIntervalMinutes") private var syncIntervalMinutes = 15
    @AppStorage("syncVitals") private var syncVitals = true
    @AppStorage("syncActivity") private var syncActivity = true
    @AppStorage("syncSleep") private var syncSleep = true
    @AppStorage("syncOther") private var syncOther = true
    @AppStorage("syncWorkouts") private var syncWorkouts = true
    @AppStorage("workoutHRTimeline") private var workoutHRTimeline = true
    @AppStorage("workoutGPS") private var workoutGPS = false

    @State private var apiKey = KeychainStore.apiKey ?? ""
    @State private var connectionState: ConnectionState = .idle
    @State private var account: UserSettings?
    @State private var showServerDetails = false
    @State private var connectionProbeID = UUID()
    @State private var appliedServerEndpoint: String?
    @State private var diagnosticsTaps = DiagnosticsTapCounter()
    @State private var showDiagnostics = false
    @State private var diagnosticsOpenCount = 0

    private let engine = SyncEngine.shared

    private var visibleSyncState: SyncUIState {
        SyncUIFixtures.state ?? engine.uiState
    }

    enum ConnectionState {
        case idle, testing, ok, failed(String)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: .dsSpacingLg) {
                    serverSection
                    informationSection
                    syncStatusSection
                    accountSection
                    syncSection
                    BackgroundDiagnosticsView()
                    metricsSection
                    workoutsSection
                    versionFooter
                }
                .padding(.dsSpacing)
                .padding(.bottom, .dsTabBarClearance)
            }
            .scrollDismissesKeyboard(.immediately)
            .scrollEdgeEffectStyle(.hard, for: .top)
            .background(Color.dsHorizonBackground)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .task {
                appliedServerEndpoint = normalizedServerURL?.absoluteString
                applyBackgroundSyncSetting()
                await loadAccount()
            }
            .onChange(of: connectionRequest, initial: true) { _, request in
                if request != nil { showServerDetails = true }
            }
            .onChange(of: serverURL) { _, _ in
                resetConnectionState()
            }
            .onChange(of: backgroundSync) { applyBackgroundSyncSetting() }
            .onChange(of: syncOnLaunch) { engine.refreshConfiguration() }
            .onChange(of: syncIntervalMinutes) { applyBackgroundSyncSetting() }
            .onChange(of: syncVitals) { engine.refreshConfiguration() }
            .onChange(of: syncActivity) { engine.refreshConfiguration() }
            .onChange(of: syncSleep) { engine.refreshConfiguration() }
            .onChange(of: syncOther) { engine.refreshConfiguration() }
            .onChange(of: syncWorkouts) { engine.refreshConfiguration() }
            .onChange(of: workoutHRTimeline) { engine.refreshConfiguration() }
            .sheet(isPresented: $showDiagnostics) {
                NavigationStack { DiagnosticsView() }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: diagnosticsOpenCount)
        }
    }

    // MARK: - Version

    /// Tapping the version five times within three seconds opens the hidden
    /// diagnostics screen.
    private var versionFooter: some View {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return Text("Version \(version) (\(build))")
            .font(.dsCaption)
            .foregroundStyle(Color.dsHorizonTextSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, .dsSpacingSm)
            .contentShape(Rectangle())
            .onTapGesture {
                guard diagnosticsTaps.register(at: Date()) else { return }
                diagnosticsOpenCount += 1
                showDiagnostics = true
            }
            .accessibilityIdentifier("settings-version")
    }

    // MARK: - Account

    private var informationSection: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "Privacy & support")
            VStack(spacing: 0) {
                NavigationLink(destination: HealthPrivacyView()) {
                    informationRow("Privacy policy", systemImage: "hand.raised")
                }
                .accessibilityIdentifier("settings-privacy-policy")
                Divider()
                NavigationLink(destination: HealthSupportView()) {
                    informationRow("Setup & support", systemImage: "questionmark.circle")
                }
                .accessibilityIdentifier("settings-support")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, .dsSpacing)
            Text("For general wellness and personal tracking. Not a substitute for professional medical advice.")
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, .dsSpacing)
                .padding(.bottom, .dsSpacing)
        }
        .dsCard()
    }

    private func informationRow(_ title: LocalizedStringKey, systemImage: String) -> some View {
        HStack(spacing: .dsSpacing) {
            // The leading glyph is dropped at accessibility sizes so the
            // title keeps the row width instead of breaking per syllable.
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    Text(title)
                } else {
                    Label(title, systemImage: systemImage)
                }
            }
            .font(.dsBody)
            .foregroundStyle(Color.dsHorizonText)
            Spacer(minLength: .dsSpacingSm)
            Image(systemName: "chevron.right")
                .font(.dsCaption.weight(.semibold))
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, .dsSpacingSm)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    /// Compact identity block — confirms which user / tenant the API key
    /// resolves to on the server, so a wrong key doesn't silently route
    /// to someone else's data. Read-only; everything is managed on the web.
    @ViewBuilder
    private var accountSection: some View {
        if let account {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: "Account")
                VStack(alignment: .leading, spacing: 0) {
                    if let username = account.username, !username.isEmpty {
                        accountRow(label: "Logged in as", value: username,
                                   trailing: account.isAdmin == true ? "admin" : nil)
                    }
                    if let tenant = account.tenant, !tenant.isEmpty,
                       tenant != account.username {
                        Divider().padding(.leading, .dsSpacing)
                        accountRow(label: "Tenant", value: tenant, trailing: nil)
                    }
                    if let timezone = account.timezone, !timezone.isEmpty {
                        Divider().padding(.leading, .dsSpacing)
                        accountRow(label: "Time zone", value: timezone, trailing: nil)
                    }
                    if let reportLang = account.reportLang, !reportLang.isEmpty {
                        Divider().padding(.leading, .dsSpacing)
                        accountRow(label: "Report language", value: Self.languageName(reportLang), trailing: nil)
                    }
                }
            }
            .dsCard()
        }
    }

    /// Shows "Russian" rather than the raw `ru` code, in the device language.
    /// Unknown codes fall back to the code itself.
    static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code)?.localizedCapitalized ?? code
    }

    private func accountRow(label: LocalizedStringKey, value: String, trailing: String?) -> some View {
        let visibleTrailing = trailing == value ? nil : trailing
        return DSAdaptiveRow {
            Text(label)
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
        } trailing: {
            HStack(spacing: .dsSpacing) {
                Text(value)
                    .font(.dsMono)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                if let trailing = visibleTrailing {
                    Text(trailing)
                        .font(.dsCaption.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.dsAccent.opacity(0.10))
                        .foregroundStyle(Color.dsAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
            }
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private func loadAccount(expectedProbeID: UUID? = nil) async {
        let requestURL = serverURL
        let requestKey = apiKey
        let loaded = try? await ServerClient.shared.userSettings()
        // Do not apply an answer for a previous endpoint/key to the current
        // settings screen after the user switches accounts.
        guard requestURL == serverURL, requestKey == apiKey,
              expectedProbeID == nil || expectedProbeID == connectionProbeID else { return }
        account = loaded
    }

    // MARK: - Sync status

    private var syncStatusSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "HealthKit upload")

            VStack(alignment: .leading, spacing: .dsSpacing) {
                DSAdaptiveRow(alignment: .top) {
                    Text("Upload status")
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                } trailing: {
                    syncStatusBadge
                }
                .accessibilityElement(children: .combine)

                syncExplanation

                channelReceiptRow(title: "Metrics", channel: visibleSyncState.metrics, isWorkout: false)
                channelReceiptRow(title: "Workouts", channel: visibleSyncState.workouts, isWorkout: true)

                syncAction

                if let error = engine.lastError, syncSummary.cause == nil {
                    HStack(alignment: .top, spacing: .dsSpacingSm) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.dsDanger)
                            .accessibilityHidden(true)
                        Text(verbatim: SyncFailurePresentation.historyMessage(error))
                            .font(.dsBodySm)
                            .foregroundStyle(Color.dsDangerText)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, .dsSpacing)
            .padding(.top, .dsSpacingSm)
            .padding(.bottom, .dsSpacing)

            // Recent activity row: full-width tappable list-style row with
            // a divider above so it reads as an action, not floating text.
            Divider()
            NavigationLink(destination: SyncStatusView(onConfigure: openServerDetailsFromStatus)) {
                HStack(spacing: .dsSpacing) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .frame(minWidth: 20)
                        .accessibilityHidden(true)
                    Text("Recent activity & re-sync")
                        .font(.dsBody)
                        .foregroundStyle(Color.dsHorizonText)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .font(.dsCaption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, .dsSpacing)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sync-status-details")
        }
        .dsCard()
    }

    private var syncSummary: SyncStatusSummary { SyncStatusSummary(state: visibleSyncState) }

    /// Plain-language reason and next attempt, so "Will retry" never stands
    /// alone without saying why and when.
    @ViewBuilder
    private var syncExplanation: some View {
        let summary = syncSummary
        if summary.cause != nil || summary.retryAt != nil {
            VStack(alignment: .leading, spacing: .dsSpacingXs) {
                Text(verbatim: summary.headline)
                    .font(.dsBodySm.weight(.medium))
                    .foregroundStyle(Color.dsHorizonText)
                Text(verbatim: summary.explanation)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let retryAt = summary.retryAt {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text("Next attempt: \(SyncStatusSummary.nextAttemptText(retryAt, now: context.date))")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                    }
                }
                Text(verbatim: summary.whatToDo)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings-sync-explanation")
        }
    }

    @ViewBuilder
    private var syncStatusBadge: some View {
        DSStatusBadge(text: settingsStatusBadge(visibleSyncState.status),
                      status: settingsBadgeStatus(visibleSyncState.status))
    }

    private func channelReceiptRow(title: LocalizedStringKey,
                                   channel: SyncChannelSnapshot,
                                   isWorkout: Bool) -> some View {
        DSAdaptiveRow(alignment: .top, spacing: .dsSpacingSm) {
            VStack(alignment: .leading, spacing: .dsSpacingXs) {
                Text(title)
                    .font(.dsBodySm.weight(.medium))
                    .foregroundStyle(Color.dsHorizonText)
                if let acceptedAt = channel.lastAcceptedAt {
                    Text("Last accepted")
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                    RelativeTimeText(date: acceptedAt)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                } else {
                    Text("Never accepted")
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
        } trailing: {
            if channel.acceptedCount > 0 {
                Text(uploadCount(channel.acceptedCount, isWorkout: isWorkout))
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
        }
        .padding(.vertical, .dsSpacingXs)
    }

    private func uploadCount(_ count: Int, isWorkout: Bool) -> String {
        isWorkout ? String(localized: "\(count) workouts") : String(localized: "\(count) samples")
    }

    @ViewBuilder
    private var syncAction: some View {
        Group {
            switch visibleSyncState.primaryAction {
            case .configure:
                Button("Connect server", systemImage: "server.rack") {
                    showServerDetails = true
                }
            case .sync:
                Button(engine.isSyncing ? "Syncing…" : "Sync now",
                       systemImage: "arrow.trianglehead.2.clockwise") {
                    Task { _ = await engine.syncNow() }
                }
                .disabled(engine.isSyncing || !visibleSyncState.canSync)
            case .retry:
                Button(engine.isSyncing ? "Retrying…" : "Try again now",
                       systemImage: "arrow.clockwise") {
                    Task { _ = await engine.retryNow() }
                }
                .disabled(engine.isSyncing || !visibleSyncState.canSync)
            }
        }
        .frame(maxWidth: .infinity)
        .buttonStyle(DSPrimaryButtonStyle())
    }

    private func settingsStatusBadge(_ status: SyncStatus) -> LocalizedStringKey {
        switch status {
        case .notConfigured: return "Not configured"
        case .noData: return "No data"
        case .sending: return "Sending"
        case .accepted: return "Accepted"
        case .partial: return "Partly sent"
        case .retryPending: return "Will retry"
        case .error: return "Error"
        case .disabled: return "Disabled"
        }
    }

    private func settingsBadgeStatus(_ status: SyncStatus) -> DSStatusBadge.Status {
        switch status {
        case .accepted: return .good
        case .sending, .partial, .retryPending: return .warn
        case .error: return .danger
        case .notConfigured, .noData, .disabled: return .neutral
        }
    }

    // MARK: - Sections

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Server connection")

            VStack(alignment: .leading, spacing: .dsSpacing) {
                // At accessibility sizes the badge moves below the summary,
                // so the title and host are not squeezed into a narrow column.
                DSAdaptiveRow(alignment: .top) {
                    HStack(alignment: .top, spacing: .dsSpacing) {
                        Image(systemName: "server.rack")
                            .foregroundStyle(Color.dsAccent)
                            .frame(minWidth: 22)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(serverSummaryTitle)
                                .font(.dsBody)
                                .foregroundStyle(Color.dsHorizonText)
                                .accessibilityIdentifier("settings-server-summary")
                            Text(serverSummarySubtitle)
                                .font(.dsCaption)
                                .foregroundStyle(Color.dsHorizonTextSecondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        }
                    }
                } trailing: {
                    connectionBadge
                        .accessibilityIdentifier("settings-connection-badge")
                }

                Text("A compatible Health Dashboard server and an API key from its administrator are required. This app does not create an account or provide a hosted server.")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                DisclosureGroup(isExpanded: $showServerDetails) {
                    VStack(spacing: .dsSpacingSm) {
                        DSTextField(label: "URL", placeholder: "https://health.example.com", text: $serverURL)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .onSubmit(commitServerConfiguration)
                            .accessibilityIdentifier("settings-server-url")

                        DSSecureField(label: "API Key", placeholder: "your-secret-key", text: $apiKey)
                            .accessibilityIdentifier("settings-api-key")
                            .onChange(of: apiKey) { _, new in
                                do {
                                    try KeychainStore.shared.write(new)
                                    invalidateConnection()
                                } catch {
                                    connectionState = .failed(String(localized: "Unable to save API key"))
                                }
                            }

                        HStack {
                            Button(action: testConnection) {
                                Label("Test connection", systemImage: "network")
                            }
                            .buttonStyle(DSSecondaryButtonStyle())

                            Spacer()
                        }
                        .padding(.horizontal, .dsSpacing)
                        .padding(.top, .dsSpacingXs)
                    }
                    .padding(.top, .dsSpacingSm)
                } label: {
                    Text("Connection details")
                        .font(.dsBodySm.weight(.medium))
                        .foregroundStyle(Color.dsHorizonText)
                }
                .tint(Color.dsHorizonTextSecondary)
            }
            .padding(.horizontal, .dsSpacing)
            .padding(.top, .dsSpacingSm)
            .padding(.bottom, .dsSpacing)
        }
        .dsCard()
    }

    private var syncSection: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "Background sync")

            VStack(spacing: 0) {
                DSToggleRow(label: "Background sync", isOn: $backgroundSync)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Sync on launch", isOn: $syncOnLaunch)
                Divider().padding(.leading, .dsSpacing)
                DSPickerRow(
                    label: "Sync frequency",
                    selection: $syncIntervalMinutes,
                    options: [
                        (1,   "Every 1 min"),
                        (15,  "Every 15 min"),
                        (30,  "Every 30 min"),
                        (60,  "Every hour"),
                        (180, "Every 3 hours"),
                        (360, "Every 6 hours"),
                    ]
                )
                Text("Foreground checks follow this interval when the app is open; iOS may delay background work.")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, .dsSpacing)
                    .padding(.vertical, .dsSpacingSm)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(
                    label: "Notify on sync",
                    subtitle: "Local push after each successful sync",
                    isOn: Binding(
                        get: { notifyOnSync },
                        set: { newValue in
                            if newValue {
                                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                                    DispatchQueue.main.async { notifyOnSync = granted }
                                }
                            } else {
                                notifyOnSync = false
                            }
                        }
                    )
                )
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(
                    label: "Morning & check-in pushes",
                    subtitle: "Push notifications for reports, updates, and check-ins",
                    isOn: Binding(
                        get: { morningPushEnabled },
                        set: { newValue in
                            if newValue {
                                Task { await PushRegistrationManager.enablePushNotifications() }
                            } else {
                                morningPushEnabled = false
                                UIApplication.shared.unregisterForRemoteNotifications()
                                Task { await PushRegistrationManager.shared.disablePushNotifications() }
                            }
                        }
                    )
                )
                if morningPushEnabled {
                    switch PushRegistrationManager.shared.pushServerStatus {
                    case .notConfiguredOnServer:
                        Text("Push notifications are not configured on this server.")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, .dsSpacing)
                            .padding(.bottom, .dsSpacingSm)
                    case .untrustedRelayURL:
                        Text("Untrusted push relay configuration on this server.")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsDangerText)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, .dsSpacing)
                            .padding(.bottom, .dsSpacingSm)
                    case .appAttestUnsupported:
                        Text("App Attest is not supported on this device.")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, .dsSpacing)
                            .padding(.bottom, .dsSpacingSm)
                    case .unknown, .direct, .relay:
                        EmptyView()
                    }
                }
                if isServerConfigured {
                    Divider().padding(.leading, .dsSpacing)
                    NavigationLink(destination: NotificationPreferencesView()) {
                        HStack(spacing: .dsSpacing) {
                            Image(systemName: "bell.badge")
                                .foregroundStyle(Color.dsHorizonTextSecondary)
                                .frame(minWidth: 20)
                                .accessibilityHidden(true)
                            Text("Notification preferences")
                                .font(.dsBody)
                                .foregroundStyle(Color.dsHorizonText)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(Color.dsHorizonTextSecondary)
                                .font(.dsCaption.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, .dsSpacing)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("notification-preferences-link")
                }
            }
        }
        .dsCard()
    }

    private var metricsSection: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "Metrics")

            VStack(spacing: 0) {
                DSToggleRow(
                    label: "Vital signs",
                    subtitle: "Heart rate, HRV, SpO₂ and body signals",
                    color: .dsHeart,
                    isOn: $syncVitals
                )
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(
                    label: "Activity",
                    subtitle: "Steps, calories, distance and movement",
                    color: .dsActivity,
                    isOn: $syncActivity
                )
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(
                    label: "Sleep",
                    subtitle: "Sleep duration and stages",
                    color: .dsSleep,
                    isOn: $syncSleep
                )
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(
                    label: "Other metrics",
                    subtitle: "Cardio, body, environment and dietary data",
                    color: .dsCardio,
                    isOn: $syncOther
                )
            }
        }
        .dsCard()
    }

    private var workoutsSection: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "Workouts")

            VStack(spacing: 0) {
                DSToggleRow(label: "Sync workouts", isOn: $syncWorkouts)

                if syncWorkouts {
                    Divider().padding(.leading, .dsSpacing)
                    DSToggleRow(
                        label: "Heart rate timeline",
                        subtitle: "Per-minute HR during workout",
                        isOn: $workoutHRTimeline
                    )
                    Divider().padding(.leading, .dsSpacing)
                    DSToggleRow(
                        label: "GPS route",
                        subtitle: "Increases payload size",
                        isOn: $workoutGPS
                    )
                }
            }
        }
        .dsCard()
    }

    // MARK: - Connection test

    @ViewBuilder
    private var connectionBadge: some View {
        switch connectionState {
        case .idle:
            if isServerConfigured {
                DSStatusBadge(text: "Configured", status: .neutral)
            } else {
                DSStatusBadge(text: "Missing", status: .warn)
            }
        case .testing:
            ProgressView().accessibilityLabel("Loading").scaleEffect(0.8)
        case .ok:
            DSStatusBadge(text: "Connected", status: .good)
        case .failed(let msg):
            DSStatusBadge(verbatim: msg, status: .danger)
        }
    }

    private var normalizedServerURL: URL? {
        UserDefaultsSyncConfiguration.normalizedEndpoint(serverURL)
    }

    private var isServerConfigured: Bool {
        normalizedServerURL != nil
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var serverSummaryTitle: LocalizedStringKey {
        isServerConfigured ? "Dashboard API configured" : "Dashboard API not configured"
    }

    private var serverSummarySubtitle: String {
        guard !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return String(localized: "Add the server URL and API key to read dashboard data.")
        }
        guard let endpoint = normalizedServerURL else {
            return String(localized: "Invalid server URL")
        }
        let host = endpoint.host ?? endpoint.absoluteString
        let keyState = apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? String(localized: "API key missing")
            : String(localized: "API key saved")
        return "\(host) · \(keyState)"
    }

    private func openServerDetailsFromStatus() {
        Task { @MainActor in
            await Task.yield()
            showServerDetails = true
        }
    }

    private func testConnection() {
        commitServerConfiguration()
        let requestURL = serverURL
        let requestKey = apiKey
        let requestProbeID = connectionProbeID
        connectionState = .testing
        Task {
            let result = await engine.testConnection()
            guard requestURL == serverURL, requestKey == apiKey,
                  requestProbeID == connectionProbeID else { return }
            switch result {
            case .accepted:
                connectionState = .ok
                await loadAccount(expectedProbeID: requestProbeID)
                // The app is already foregrounded after a user has verified
                // a new endpoint. Start the normal, opt-in launch sync here
                // instead of making a new account wait for the next scene
                // activation (or press a second button) before its one-time
                // sleep-history job can begin.
                _ = await engine.syncAfterConnectionTest()
            case .failed(let failure):
                connectionState = .failed(failure.localizedMessage)
            }
        }
    }

    private func invalidateConnection() {
        resetConnectionState()
        configRevision &+= 1
        engine.refreshConfiguration()
        let pushEnabled = morningPushEnabled
        Task { await PushRegistrationManager.shared.handleConfigurationChanged(pushEnabled: pushEnabled) }
    }

    private func resetConnectionState() {
        connectionState = .idle
        account = nil
        connectionProbeID = UUID()
    }

    /// Reload the app-wide client only when the effective endpoint changes.
    /// Editing a URL is intentionally local UI state until it is committed.
    private func commitServerConfiguration() {
        let endpoint = normalizedServerURL?.absoluteString
        guard endpoint != appliedServerEndpoint else { return }
        appliedServerEndpoint = endpoint
        invalidateConnection()
    }

    private func applyBackgroundSyncSetting() {
        engine.refreshConfiguration()
        BackgroundSyncManager.shared.applyConfiguration()
    }
}

// MARK: - Subviews

struct SectionHeader: View {
    let title: LocalizedStringKey
    var body: some View {
        Text(title)
            .font(.dsSubhead)
            .foregroundStyle(Color.dsHorizonText)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, .dsSpacing)
            .padding(.top, .dsSpacing)
    }
}

private struct DSTextField: View {
    let label: LocalizedStringKey
    let placeholder: LocalizedStringKey
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .accessibilityHidden(true)
            // The visible caption is the field's label; the placeholder is
            // only a prompt, so VoiceOver no longer reads it as the name.
            TextField(text: $text, prompt: Text(placeholder)) { Text(label) }
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
                .accessibilityLabel(Text(label))
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, .dsSpacingSm)
    }
}

private struct DSSecureField: View {
    let label: LocalizedStringKey
    let placeholder: LocalizedStringKey
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .accessibilityHidden(true)
            SecureField(text: $text, prompt: Text(placeholder)) { Text(label) }
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
                .accessibilityLabel(Text(label))
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, .dsSpacingSm)
    }
}

private struct DSPickerRow: View {
    let label: LocalizedStringKey
    @Binding var selection: Int
    let options: [(Int, LocalizedStringKey)]

    var body: some View {
        DSAdaptiveRow {
            Text(label)
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
                .accessibilityHidden(true)
        } trailing: {
            // The visible caption is drawn separately; the hidden label
            // still names the control for VoiceOver.
            Picker(selection: $selection) {
                ForEach(options, id: \.0) { value, title in
                    Text(title).tag(value)
                }
            } label: {
                Text(label)
            }
            .labelsHidden()
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
    }
}

private struct DSToggleRow: View {
    let label: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    /// Metric rows supply their semantic colour. Rows without one use the
    /// neutral accent treatment, including its inverted on-state thumb.
    var color: Color? = nil
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.dsBody)
                    .foregroundStyle(Color.dsHorizonText)
                if let subtitle {
                    Text(subtitle)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
        }
        .toggleStyle(DSSwitchStyle(
            onColor: color ?? .dsAccent,
            thumbOnColor: color == nil ? .dsAccentForeground : .dsControlThumb
        ))
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
    }
}

/// Toggle row whose title and subtitle are server-localized text shown as-is
/// (never looked up in the strings catalog).
private struct DSVerbatimToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.dsBody)
                    .foregroundStyle(Color.dsHorizonText)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
        }
        .toggleStyle(DSSwitchStyle(onColor: .dsAccent, thumbOnColor: .dsAccentForeground))
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
    }
}

/// Custom track colours are needed because iOS applies `.tint` to a native
/// switch's off-track. Keep the interaction a Button rather than a bare tap
/// gesture: it preserves an actionable accessibility element and announces
/// both the label and current state.
private struct DSSwitchStyle: ToggleStyle {
    let onColor: Color
    let thumbOnColor: Color

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) {
                configuration.isOn.toggle()
            }
        } label: {
            HStack(spacing: 12) {
                configuration.label
                Spacer()
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? onColor : Color.dsSurface3)
                        .overlay(
                            // The off track needs 3:1 against the card.
                            Capsule().strokeBorder(
                                configuration.isOn ? Color.clear : Color.dsHorizonTextSecondary,
                                lineWidth: 1
                            )
                        )
                    Circle()
                        .fill(configuration.isOn ? thumbOnColor : Color.dsControlThumb)
                        .shadow(color: Color.dsControlThumbShadow, radius: 2, y: 1)
                        .padding(2)
                }
                .frame(width: 51, height: 31)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? Text("On") : Text("Off"))
        .accessibilityAddTraits(.isToggle)
    }
}

#Preview {
    SettingsView()
}

// MARK: - Notification Preferences

struct NotificationPreferencesView: View {
    @State private var prefs: NotificationPreferencesResponse?
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var isSaving = false
    @State private var saveNotice: String?
    @State private var saveIsError = false

    @State private var pushMorningReport = true
    @State private var pushEveningReport = true
    @State private var pushCheckins = true
    @State private var pushDaytimeUpdates = true
    @State private var pushDigestsNudges = true
    @State private var morningWeekdayHour = 8
    @State private var morningWeekendHour = 9
    @State private var eveningWeekdayHour = 20
    @State private var eveningWeekendHour = 21
    @State private var daytimeEnabled = false
    @State private var daytimeStartHour = 9
    @State private var daytimeEndHour = 21
    @State private var ruleModel = DaytimeRuleToggleModel()

    var body: some View {
        ScrollView {
            VStack(spacing: .dsSpacingLg) {
                if isLoading && prefs == nil {
                    ProgressView().accessibilityLabel("Loading")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, .dsSpacingXl)
                } else if let loadError, prefs == nil {
                    VStack(spacing: .dsSpacingSm) {
                        Text(verbatim: loadError)
                            .font(.dsBodySm)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                        Button("Try again") {
                            Task { await load() }
                        }
                        .buttonStyle(DSPrimaryButtonStyle())
                    }
                    .padding(.dsSpacing)
                    .dsCard()
                } else if let prefs {
                    Group {
                        channelsCard(prefs)
                        pushCategoriesCard
                        scheduleCard
                        daytimeRulesCard
                    }
                    .disabled(isSaving)

                    Button(isSaving ? "Saving…" : "Save preferences") {
                        Task { await save() }
                    }
                    .frame(maxWidth: .infinity)
                    .buttonStyle(DSPrimaryButtonStyle())
                    .disabled(isSaving || ruleModel.isBusy)

                    if let saveNotice {
                        Text(verbatim: saveNotice)
                            .font(.dsBodySm)
                            .foregroundStyle(saveIsError ? Color.dsDangerText : Color.dsGoodText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.dsSpacing)
            .padding(.bottom, .dsTabBarClearance)
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        .background(Color.dsHorizonBackground)
        .navigationTitle("Notification preferences")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
        }
    }

    private func channelsCard(_ prefs: NotificationPreferencesResponse) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Channels")
            VStack(spacing: 0) {
                statusRow(label: "Inbox", value: NotificationChannelPresentation.inbox(prefs))
                Divider().padding(.leading, .dsSpacing)
                statusRow(label: "iOS Push", value: NotificationChannelPresentation.push(prefs))
            }
        }
        .dsCard()
    }

    private func statusRow(label: LocalizedStringKey, value: String) -> some View {
        DSAdaptiveRow {
            Text(label)
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
        } trailing: {
            Text(verbatim: value)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private var pushCategoriesCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "iOS push categories")
            VStack(spacing: 0) {
                DSToggleRow(label: "Morning report", isOn: $pushMorningReport)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Evening report", isOn: $pushEveningReport)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Check-ins & quick questions", isOn: $pushCheckins)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Daytime sleep & guidance updates", isOn: $pushDaytimeUpdates)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Weekly digests & notices", isOn: $pushDigestsNudges)
            }
        }
        .dsCard()
    }

    private var scheduleCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "Schedule")
            VStack(spacing: 0) {
                hourStepperRow(label: "Morning (weekday)", value: $morningWeekdayHour)
                Divider().padding(.leading, .dsSpacing)
                hourStepperRow(label: "Morning (weekend)", value: $morningWeekendHour)
                Divider().padding(.leading, .dsSpacing)
                hourStepperRow(label: "Evening (weekday)", value: $eveningWeekdayHour)
                Divider().padding(.leading, .dsSpacing)
                hourStepperRow(label: "Evening (weekend)", value: $eveningWeekendHour)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Daytime updates", isOn: $daytimeEnabled)
                if daytimeEnabled {
                    Divider().padding(.leading, .dsSpacing)
                    hourStepperRow(label: "Daytime window start", value: $daytimeStartHour)
                    Divider().padding(.leading, .dsSpacing)
                    hourStepperRow(label: "Daytime window end", value: $daytimeEndHour)
                }
            }
        }
        .dsCard()
    }

    /// Per-rule daytime toggles. Titles and descriptions come from the server
    /// verbatim; the card is absent when an older server sends no rules.
    @ViewBuilder
    private var daytimeRulesCard: some View {
        if !ruleModel.rules.isEmpty {
            VStack(alignment: .leading, spacing: .dsSpacing) {
                SectionHeader(title: "Daytime update types")
                VStack(spacing: 0) {
                    ForEach(Array(ruleModel.rules.enumerated()), id: \.element.id) { index, rule in
                        if index > 0 { Divider().padding(.leading, .dsSpacing) }
                        DSVerbatimToggleRow(
                            title: rule.title,
                            subtitle: rule.description,
                            isOn: Binding(
                                get: { ruleModel.isEnabled(rule.id) },
                                set: { newValue in
                                    Task {
                                        await ruleModel.set(rule.id, enabled: newValue) {
                                            try await ServerClient.shared.updateNotificationPreferences($0)
                                        }
                                    }
                                }
                            )
                        )
                        .accessibilityIdentifier("daytime-rule-\(rule.id)")
                    }
                }
                Text("Choose which daytime updates you get. They only apply while daytime updates are on.")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .padding(.horizontal, .dsSpacing)
                    .padding(.bottom, 12)
                if let message = ruleModel.errorMessage {
                    Text(verbatim: message)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsDangerText)
                        .padding(.horizontal, .dsSpacing)
                        .padding(.bottom, 12)
                }
            }
            .dsCard()
            .disabled(!daytimeEnabled || ruleModel.isBusy)
        }
    }

    private func hourStepperRow(label: LocalizedStringKey, value: Binding<Int>) -> some View {
        Stepper(value: value, in: 0...23) {
            HStack {
                Text(label)
                    .font(.dsBody)
                    .foregroundStyle(Color.dsHorizonText)
                Spacer()
                Text(verbatim: DisplayFormat.hour(value.wrappedValue))
                    .font(.dsMono)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 10)
    }

    private func apply(_ loaded: NotificationPreferencesResponse) {
        prefs = loaded
        ruleModel.load(loaded.daytimeRules)
        pushMorningReport = loaded.pushMorningReport
        pushEveningReport = loaded.pushEveningReport
        pushCheckins = loaded.pushCheckins
        pushDaytimeUpdates = loaded.pushDaytimeUpdates
        pushDigestsNudges = loaded.pushDigestsNudges
        morningWeekdayHour = loaded.morningWeekdayHour
        morningWeekendHour = loaded.morningWeekendHour
        eveningWeekdayHour = loaded.eveningWeekdayHour
        eveningWeekendHour = loaded.eveningWeekendHour
        daytimeEnabled = loaded.daytimeEnabled
        daytimeStartHour = loaded.daytimeStartHour
        daytimeEndHour = loaded.daytimeEndHour
    }

    private func load() async {
        isLoading = true
        loadError = nil
        do {
            let loaded = try await ServerClient.shared.notificationPreferences()
            apply(loaded)
        } catch {
            loadError = DashboardError.make(error)?.message
        }
        isLoading = false
    }

    private func save() async {
        guard !isSaving else { return }
        // Serialized with rule toggles: rejected while a rule update is in
        // flight, and holds the gate so toggles cannot start mid-save.
        _ = await ruleModel.runExclusive { await performSave() }
    }

    private func performSave() async {
        isSaving = true
        saveNotice = nil
        saveIsError = false
        defer { isSaving = false }
        let req = NotificationPreferencesRequest(
            morningWeekdayHour: morningWeekdayHour,
            morningWeekendHour: morningWeekendHour,
            eveningWeekdayHour: eveningWeekdayHour,
            eveningWeekendHour: eveningWeekendHour,
            daytimeEnabled: daytimeEnabled,
            daytimeStartHour: daytimeStartHour,
            daytimeEndHour: daytimeEndHour,
            pushMorningReport: pushMorningReport,
            pushEveningReport: pushEveningReport,
            pushCheckins: pushCheckins,
            pushDaytimeUpdates: pushDaytimeUpdates,
            pushDigestsNudges: pushDigestsNudges
        )
        do {
            let updated = try await ServerClient.shared.updateNotificationPreferences(req)
            apply(updated)
            saveNotice = String(localized: "Notification preferences saved.")
        } catch {
            saveIsError = true
            saveNotice = error.localizedDescription
        }
    }
}
