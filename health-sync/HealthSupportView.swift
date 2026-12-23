import SwiftUI

struct HealthSupportView: View {
    private let projectURL = URL(string: "https://github.com/Dzarlax-AI/health-sync")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: .dsSpacingLg) {
                supportSection("Connect your server", text: "Ask your Health Dashboard server administrator for the server URL. In Settings, open Account & server, enter it and tap Sign in with browser. If your server offers only API keys, expand Use an API key, enter the key and tap Test connection. The app does not create server accounts or provide a hosted server.")
                if ViewerMode.isRequired {
                    supportSection("View only", text: "This iPad shows data from your server. Your iPhone sends the data.")
                } else {
                    supportSection("Choose Health access", text: "Choose the metric categories and workout options you want to upload, then run Sync now and review the Health access request. You can change access later in iOS Settings. Missing permission or missing Health records can leave charts empty.")
                    supportSection("Use a second device", text: "To see your data on another device, open Account & server there and choose View only before you sign in. The device shows what your server already has. Keep Send and view data on the iPhone that collects your Health data.")
                    supportSection("Check delivery", text: "Recent activity & re-sync shows upload results and retry actions. Server acceptance confirms delivery, not completion of server processing. iOS controls background scheduling, so the selected interval is not a guaranteed upload frequency.")
                }
                supportSection("Get help safely", text: "For server access, account details or deletion requests, contact your server administrator. For app setup and troubleshooting, open the project documentation below. Do not include API keys, health records or private server details in public reports.")
                if let projectURL {
                    Link(destination: projectURL) {
                        Label("Project documentation", systemImage: "arrow.up.right.square")
                            .font(.dsBody)
                            .foregroundStyle(Color.dsHorizonAccent)
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("support-project-link")
                }
            }
            .padding(.dsSpacing)
            .dsTabBarPadding()
            .readableDashboard()
        }
        .background(Color.dsHorizonBackground)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .navigationTitle("Setup & support")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("support-scroll")
    }

    private func supportSection(_ title: LocalizedStringKey, text: LocalizedStringKey) -> some View {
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
