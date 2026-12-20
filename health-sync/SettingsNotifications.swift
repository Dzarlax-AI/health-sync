import SwiftUI
import UserNotifications

/// Every notification action in one place: the local "Notify on sync" alert,
/// remote push registration, the push transport states and the server-side
/// notification preferences.
struct NotificationSettingsView: View {
    let isServerConfigured: Bool
    @AppStorage("notifyOnSync") private var notifyOnSync = false
    @AppStorage(PushNotificationConstants.enabledDefaultsKey) private var morningPushEnabled = false

    private var pushStatus: PushServerStatus {
        SettingsFixtures.pushServerStatus ?? PushRegistrationManager.shared.pushServerStatus
    }

    var body: some View {
        ScrollView {
            VStack(spacing: .dsSpacingLg) {
                if !ViewerMode.isRequired {
                    syncAlertsCard
                    pushCard
                }
            }
            .padding(.dsSpacing)
            .dsTabBarPadding()
            .readableDashboard()
        }
        .background(Color.dsHorizonBackground)
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var syncAlertsCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "Sync alerts")
            DSToggleRow(
                label: "Notify on sync",
                subtitle: "Local push after each successful sync",
                isOn: Binding(
                    get: { notifyOnSync },
                    set: { newValue in
                        if newValue, SettingsFixtures.grantsNotificationPermission {
                            notifyOnSync = true
                        } else if newValue {
                            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                                DispatchQueue.main.async { notifyOnSync = granted }
                            }
                        } else {
                            notifyOnSync = false
                        }
                    }
                )
            )
        }
        .dsCard()
    }

    private var pushCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "Push notifications")
            VStack(spacing: 0) {
                DSToggleRow(
                    label: "Morning & check-in pushes",
                    subtitle: "Push notifications for reports, updates, and check-ins",
                    isOn: Binding(
                        get: { morningPushEnabled },
                        set: { newValue in
                            if newValue, SettingsFixtures.grantsNotificationPermission {
                                morningPushEnabled = true
                            } else if newValue {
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
                    statusNote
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

    @ViewBuilder
    private var statusNote: some View {
        switch pushStatus {
        case .notConfiguredOnServer:
            note("Push notifications are not configured on this server.", id: "push-status-not-configured")
        case .untrustedRelayURL:
            note("Untrusted push relay configuration on this server.", id: "push-status-untrusted-relay", danger: true)
        case .appAttestUnsupported:
            note("App Attest is not supported on this device.", id: "push-status-app-attest")
        case .unknown, .direct, .relay:
            EmptyView()
        }
    }

    private func note(_ text: LocalizedStringKey, id: String, danger: Bool = false) -> some View {
        Text(text)
            .font(.dsCaption)
            .foregroundStyle(danger ? Color.dsDangerText : Color.dsHorizonTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, .dsSpacing)
            .padding(.bottom, .dsSpacingSm)
            .accessibilityIdentifier(id)
    }
}
