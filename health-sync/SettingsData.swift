import SwiftUI

/// What the app uploads and when: metric groups, workouts, background sync,
/// launch sync and the foreground interval.
struct DataSettingsView: View {
    @AppStorage("backgroundSync") private var backgroundSync = true
    @AppStorage("syncOnLaunch") private var syncOnLaunch = true
    @AppStorage("syncIntervalMinutes") private var syncIntervalMinutes = 15
    @AppStorage("syncVitals") private var syncVitals = true
    @AppStorage("syncActivity") private var syncActivity = true
    @AppStorage("syncSleep") private var syncSleep = true
    @AppStorage("syncOther") private var syncOther = true
    @AppStorage("syncWorkouts") private var syncWorkouts = true
    @AppStorage("workoutHRTimeline") private var workoutHRTimeline = true
    @AppStorage("workoutGPS") private var workoutGPS = false

    private let engine = SyncEngine.shared

    var body: some View {
        ScrollView {
            VStack(spacing: .dsSpacingLg) {
                metricsCard
                workoutsCard
                backgroundCard
            }
            .padding(.dsSpacing)
            .dsTabBarPadding()
            .readableDashboard()
        }
        .background(Color.dsHorizonBackground)
        .navigationTitle("What to upload")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: backgroundSync) { applyBackgroundSyncSetting() }
        .onChange(of: syncOnLaunch) { engine.refreshConfiguration() }
        .onChange(of: syncIntervalMinutes) { applyBackgroundSyncSetting() }
        .onChange(of: syncVitals) { engine.refreshConfiguration() }
        .onChange(of: syncActivity) { engine.refreshConfiguration() }
        .onChange(of: syncSleep) { engine.refreshConfiguration() }
        .onChange(of: syncOther) { engine.refreshConfiguration() }
        .onChange(of: syncWorkouts) { engine.refreshConfiguration() }
        .onChange(of: workoutHRTimeline) { engine.refreshConfiguration() }
    }

    private func applyBackgroundSyncSetting() {
        engine.refreshConfiguration()
        BackgroundSyncManager.shared.applyConfiguration()
    }

    private var metricsCard: some View {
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

    private var workoutsCard: some View {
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

    private var backgroundCard: some View {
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
            }
        }
        .dsCard()
    }
}
