import SwiftUI

struct HealthPrivacyView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: .dsSpacingLg) {
                policySection("Apple Health access", text: "Health Sync reads the Apple Health data you authorize for selected sync categories, including vital signs, activity, sleep, body measurements and other supported metrics. Workout uploads can include workout details and an optional heart-rate timeline. The app does not write records to Apple Health.")
                policySection("Where your data goes", text: "Selected health and workout data is uploaded to the server URL you configure using its API key. Uploads include measurement dates, source labels, and the app and device model behind each source. The app retrieves dashboard records, scores and explanations from that server. Choose a server and operator you trust before connecting.")
                policySection("On your iPhone", text: "The API key is stored in Keychain. Preferences, sync progress, recent upload history and background diagnostics are stored on your device. The app does not include advertising or third-party analytics SDKs.")
                policySection("Push notifications", text: "When notifications are enabled, your server can deliver push notifications directly or use the Health Sync push relay. The relay stores the encrypted Apple push token and information used to verify the app installation and manage notification delivery. It does not receive Health records, report contents, or your server API key. Turn off push notifications in Settings to stop delivery and revoke the registration.")
                policySection("Your choices", text: "Choose the categories and workout options in Settings. You can disable background sync and sync on launch, and change Health access in iOS Settings. Manual sync remains available when configured. Revoking Health access prevents future reads of that data; it does not delete records already uploaded.")
                policySection("Server storage & deletion", text: "The operator of your configured server controls server storage, backups, retention and deletion. Ask that operator for its privacy policy and deletion process. Deleting this app or disconnecting it does not delete server-held records.")
                policySection("AI explanations", text: "Your server may provide AI-generated explanations. Before using them, check with the server operator which providers receive data, what is shared and how to give or withdraw permission. Permission to read Apple Health is separate from permission to share data with an external AI provider. Cycle, symptom and mood data goes only to your own server and is never sent to AI services.")
                policySection("General wellness", text: "Health information, scores and explanations are for general wellness and personal tracking. They are not a diagnosis, medical advice or a substitute for professional care. Do not use this app for emergencies.")
                NavigationLink("Setup & support") {
                    HealthSupportView()
                }
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonAccent)
                .frame(minHeight: 44)
            }
            .padding(.dsSpacing)
            .dsTabBarPadding()
            .readableDashboard()
        }
        .background(Color.dsHorizonBackground)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .navigationTitle("Privacy policy")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("privacy-policy-scroll")
    }

    private func policySection(_ title: LocalizedStringKey, text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Text(title)
                .font(.dsBody.weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .dsCard()
    }
}
