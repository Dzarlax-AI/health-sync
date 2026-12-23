import AuthenticationServices
import SwiftUI

enum ServerConnectionState {
    case idle, testing, ok, failed(String)
}

/// Pure helpers shared by the Settings main row and the Account & server screen.
enum ServerSummary {
    static func isConfigured(serverURL: String, apiKey: String) -> Bool {
        if SettingsFixtures.connected { return true }
        return UserDefaultsSyncConfiguration.normalizedEndpoint(serverURL) != nil
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func title(serverURL: String, apiKey: String) -> LocalizedStringKey {
        isConfigured(serverURL: serverURL, apiKey: apiKey) ? "Dashboard API configured" : "Dashboard API not configured"
    }

    static func subtitle(serverURL: String, apiKey: String) -> String {
        if SettingsFixtures.connected { return "health.example.com · " + String(localized: "API key saved") }
        guard !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return String(localized: "Enter the server address and sign in.")
        }
        guard let endpoint = UserDefaultsSyncConfiguration.normalizedEndpoint(serverURL) else {
            return String(localized: "Invalid server URL")
        }
        let host = endpoint.host ?? endpoint.absoluteString
        let keyState = apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? String(localized: "API key missing")
            : String(localized: "API key saved")
        return "\(host) · \(keyState)"
    }
}

/// Server identity plus connection badge. At accessibility sizes the badge
/// moves below the summary, so the title and host are not squeezed.
struct ServerSummaryRow: View {
    let serverURL: String
    let apiKey: String
    let state: ServerConnectionState
    /// Signed-in account name when the server has answered; replaces the
    /// generic "configured" title.
    var accountName: String?
    /// Only the main-screen instance carries the UI-test identifiers.
    var identified = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var configured: Bool { ServerSummary.isConfigured(serverURL: serverURL, apiKey: apiKey) }

    var body: some View {
        DSAdaptiveRow(alignment: .top) {
            HStack(alignment: .top, spacing: .dsSpacing) {
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "server.rack")
                        .foregroundStyle(Color.dsAccent)
                        .frame(minWidth: 22)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Group {
                        if configured, let accountName, !accountName.isEmpty {
                            Text(verbatim: accountName)
                        } else {
                            Text(ServerSummary.title(serverURL: serverURL, apiKey: apiKey))
                        }
                    }
                    .font(.dsBody)
                    .foregroundStyle(Color.dsHorizonText)
                    .accessibilityIdentifier(identified ? "settings-server-summary" : "account-server-summary")
                    Text(verbatim: ServerSummary.subtitle(serverURL: serverURL, apiKey: apiKey))
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                }
            }
        } trailing: {
            badge
                .accessibilityIdentifier(identified ? "settings-connection-badge" : "account-connection-badge")
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch state {
        case .idle:
            if configured {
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
}

/// Icon, title and one-line state with a trailing chevron. The card around it
/// supplies the tap target.
struct SettingsLinkRow: View {
    let systemImage: String
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey

    var body: some View {
        HStack(spacing: .dsSpacing) {
            Image(systemName: systemImage)
                .foregroundStyle(Color.dsAccent)
                .frame(minWidth: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.dsBody)
                    .foregroundStyle(Color.dsHorizonText)
                Text(subtitle)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: .dsSpacingSm)
            Image(systemName: "chevron.right")
                .font(.dsCaption.weight(.semibold))
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .accessibilityHidden(true)
        }
        .padding(.dsSpacing)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Server URL, API key, connection test, account identity and sign out.
struct AccountServerView: View {
    /// The saved pair. The fields edit a draft of it.
    let serverURL: String
    let apiKey: String
    @Binding var showDetails: Bool
    @Binding var connectionState: ServerConnectionState
    let account: UserSettings?
    let onTestConnection: () -> Void
    let onSave: (_ url: String, _ key: String) -> Bool
    let onSignedIn: (DeviceSignIn.Outcome) -> Void

    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var draftURL = ""
    @State private var draftKey = ""
    @State private var isSigningIn = false
    @State private var isSigningOut = false
    @State private var signInError: String?
    /// False once this server has said it only knows API keys.
    @State private var offersBrowser = true
    @State private var signOutIncomplete = false
    @ViewerSetting private var viewerMode
    @State private var confirmSignOut = false
    @State private var confirmViewerOff = false

    var body: some View {
        ScrollView {
            VStack(spacing: .dsSpacingLg) {
                // Before the key, so the choice is made before the first sync.
                if ViewerMode.isRequired {
                    Text("This iPad shows data from your server. Your iPhone sends the data.")
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    deviceRoleCard
                }
                serverCard
                accountCard
                if !ViewerMode.isRequired || ServerSummary.isConfigured(serverURL: serverURL, apiKey: apiKey) {
                    reportsCard
                }
                signOutCard
            }
            .padding(.dsSpacing)
            .dsTabBarPadding()
            .readableDashboard()
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.dsHorizonBackground)
        .navigationTitle("Account & server")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Turn off view only?", isPresented: $confirmViewerOff) {
            Button("Turn off") {
                // A view-only key cannot send data: get a full one first.
                if currentAccess == "read" { signIn(access: "full") { ViewerMode.set(false) } }
                else { ViewerMode.set(false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This device will read Apple Health and send its data to the server. Keep view only on if this device has no Health data of its own.")
        }
        .alert("Sign out?", isPresented: $confirmSignOut) {
            Button("Sign out", role: .destructive) {
                Task { await signOut() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the API key from this device. Data already on the server is not deleted.")
        }
        .alert("Signed out on this device only", isPresented: $signOutIncomplete) {
            Button("Done", role: .cancel) {}
        } message: {
            Text("The server could not be reached. To disconnect this device there too, remove it under Devices on the website.")
        }
        .onChange(of: serverURL, initial: true) { _, saved in draftURL = saved }
        .onChange(of: apiKey, initial: true) { _, saved in draftKey = saved }
        .task { await checkMethods(serverURL) }
        .onChange(of: draftURL) { _, new in
            offersBrowser = true
            signInError = nil
            // The saved key belongs to the saved server: a new address needs its own.
            if draftKey == apiKey, UserDefaultsSyncConfiguration.normalizedEndpoint(new)
                != UserDefaultsSyncConfiguration.normalizedEndpoint(serverURL) { draftKey = "" }
        }
        .onDisappear {
            // A typed key is kept without the test, as before. A changed
            // address alone is not: the saved key belongs to the old server.
            if draftKey != apiKey, !draftKey.isEmpty, !isSigningOut { _ = saveDraft() }
        }
    }

    // MARK: - Sign in

    private var draftEndpoint: URL? { UserDefaultsSyncConfiguration.normalizedEndpoint(draftURL) }

    private func saveDraft() -> Bool {
        if onSave(draftURL, draftKey) { return true }
        connectionState = .failed(String(localized: "Unable to save API key"))
        return false
    }

    private var currentAccess: String? {
        guard let endpoint = UserDefaultsSyncConfiguration.normalizedEndpoint(serverURL), !apiKey.isEmpty else { return nil }
        return try? AccountRecordStore.shared
            .record(for: UserDefaultsSyncConfiguration.fingerprint(endpoint: endpoint, apiKey: apiKey))?.access
    }

    /// Asks only about an address that was saved or submitted, never about one
    /// still being typed.
    private func checkMethods(_ url: String) async {
        guard let asked = UserDefaultsSyncConfiguration.normalizedEndpoint(url), let methods = try? await ServerClient.shared.authMethods(endpoint: asked),
              asked == draftEndpoint else { return }
        offersBrowser = methods.contains("browser")
        if !offersBrowser { showDetails = true }
    }

    private func signIn(access: String, then completion: @escaping () -> Void = {}) {
        guard !isSigningIn else { return }
        signInError = nil
        guard let endpoint = draftEndpoint else {
            signInError = DeviceSignInError.invalidURL.errorDescription
            return
        }
        isSigningIn = true
        Task {
            defer { isSigningIn = false }
            do {
                let language = Locale.current.language.languageCode?.identifier ?? "en"
                let outcome = try await DeviceSignIn().run(
                    endpoint: endpoint, access: access, deviceName: UIDevice.current.name,
                    language: ["ru", "sr"].contains(language) ? language : "en"
                ) { page in
                    try await webAuthentication.authenticate(using: page, callback: .customScheme(DeviceSignInRequest.callbackScheme),
                                                             additionalHeaderFields: [:])
                }
                onSignedIn(outcome)
                completion()
            } catch DeviceSignInError.unsupported {
                offersBrowser = false
                showDetails = true
                signInError = DeviceSignInError.unsupported.errorDescription
            } catch {
                signInError = (error as? DeviceSignInError ?? .rejected).errorDescription
            }
        }
    }

    /// Revoking the device key also ends its pushes on the server. The key is
    /// removed from this device even when the server cannot be reached.
    private func signOut() async {
        guard !isSigningOut else { return }
        isSigningOut = true
        defer { isSigningOut = false }
        // Keys saved by older versions may keep surrounding spaces.
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var revoked = true
        if DeviceKey.matches(key), let endpoint = UserDefaultsSyncConfiguration.normalizedEndpoint(serverURL) {
            do { try await ServerClient.shared.revokeCurrentDevice(endpoint: endpoint, apiKey: key) }
            catch { revoked = false }
        }
        // Another key may have been saved while the server answered.
        let connection = SavedConnection()
        guard (try? connection.key()) == key, connection.url == serverURL else { return }
        if !onSave(serverURL, "") {
            connectionState = .failed(String(localized: "Unable to remove the API key. Try again."))
        } else if !revoked {
            signOutIncomplete = true
        }
    }

    private var deviceRoleCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "What is this device for?")
                .padding(.bottom, .dsSpacingSm)
            roleOption("Send and view data",
                       text: "Reads Apple Health here and sends it to your server. Choose this on the iPhone that collects your data.",
                       selected: !viewerMode, id: "device-role-sync") {
                if viewerMode { confirmViewerOff = true }
            }
            Divider().padding(.leading, .dsSpacing)
            roleOption("View only",
                       text: "Shows what is already on your server. Choose this on a second device. It does not read Apple Health, send data, answer questions or get push notifications.",
                       selected: viewerMode, id: "device-role-viewer") {
                if !viewerMode { ViewerMode.set(true) }
            }
        }
        .dsCard()
    }

    private func roleOption(_ title: LocalizedStringKey, text: LocalizedStringKey, selected: Bool,
                            id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: .dsSpacing) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.dsAccent : Color.dsHorizonTextSecondary)
                    .frame(minWidth: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: .dsSpacingXs) {
                    Text(title)
                        .font(.dsBody)
                        .foregroundStyle(Color.dsHorizonText)
                    Text(text)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, .dsSpacing)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private var serverCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Server connection")

            VStack(alignment: .leading, spacing: .dsSpacing) {
                ServerSummaryRow(serverURL: serverURL, apiKey: apiKey, state: connectionState,
                                 accountName: account?.username)

                Text("This app works with your own Health Dashboard server. It does not create an account or provide a hosted server.")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                DSTextField(label: "URL", placeholder: "https://health.example.com", text: $draftURL)
                    .padding(.horizontal, -.dsSpacing)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .onSubmit {
                        Task { await checkMethods(draftURL) }
                    }
                    .accessibilityIdentifier("settings-server-url")

                if offersBrowser {
                    Button { signIn(access: viewerMode ? "read" : "full") } label: {
                        HStack(spacing: .dsSpacingSm) {
                            if isSigningIn { ProgressView() }
                            Label("Sign in with browser", systemImage: "person.badge.key")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
                    .disabled(isSigningIn || isSigningOut || draftEndpoint == nil)
                    .accessibilityIdentifier("settings-browser-sign-in")
                }
                if let signInError {
                    Text(verbatim: signInError)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsDangerText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings-sign-in-error")
                }

                DisclosureGroup(isExpanded: $showDetails) {
                    VStack(spacing: .dsSpacingSm) {
                        DSSecureField(label: "API Key", placeholder: "your-secret-key", text: $draftKey)
                            .accessibilityIdentifier("settings-api-key")

                        HStack {
                            Button { if saveDraft() { onTestConnection() } } label: {
                                Label("Test connection", systemImage: "network")
                            }
                            .buttonStyle(DSSecondaryButtonStyle())
                            // An empty key would sign out without revoking it.
                            .disabled(isSigningIn || isSigningOut
                                      || draftKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("settings-test-connection")

                            Spacer()
                        }
                        .padding(.horizontal, .dsSpacing)
                        .padding(.top, .dsSpacingXs)
                    }
                    .padding(.top, .dsSpacingSm)
                } label: {
                    Text("Use an API key")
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

    /// Identity block: confirms which user / tenant the API key resolves to on
    /// the server, so a wrong key doesn't silently route to someone else's
    /// data. Read-only; everything is managed on the web.
    @ViewBuilder
    private var accountCard: some View {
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

    private var reportsCard: some View {
        NavigationLink(value: SettingsRoute.reports) {
            SettingsLinkRow(systemImage: "globe", title: "Reports & language",
                            subtitle: "Language, time zone and sleep goal")
        }
        .buttonStyle(.plain)
        .dsCard()
        .accessibilityIdentifier("account-reports-link")
    }

    @ViewBuilder
    private var signOutCard: some View {
        if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || SettingsFixtures.connected {
            Button(role: .destructive) {
                confirmSignOut = true
            } label: {
                Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                    .font(.dsBody)
                    .foregroundStyle(Color.dsDangerText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.dsSpacing)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isSigningOut || isSigningIn)
            .dsCard()
            .accessibilityIdentifier("settings-sign-out")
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
}
