import SwiftUI

/// Report language, time zone, preferred sleep source and sleep goal: the
/// server-side profile settings the web dashboard also edits. One Save button
/// sends only what changed. Report hours and daytime updates live in
/// Notification preferences and are linked, not duplicated.
struct ReportSettingsView: View {
    let isServerConfigured: Bool
    var service: ReportSettingsService = SettingsFixtures.reportSettingsService ?? .live
    /// Called after a successful save so the Account card shows new values.
    var onSaved: () -> Void = {}

    @ViewerSetting private var viewerMode
    @State private var model: ReportSettingsModel?

    var body: some View {
        ScrollView {
            VStack(spacing: .dsSpacingLg) {
                if !isServerConfigured && !ViewerMode.isRequired {
                    notice("Add the server URL and API key in Account & server to change these settings.",
                           id: "report-not-configured")
                }
                if viewerMode {
                    notice("View only is on. These settings can be changed on another device or on the web.",
                           id: "report-viewer-mode")
                }
                if let model {
                    content(model)
                }
            }
            .padding(.dsSpacing)
            .dsTabBarPadding()
            .readableDashboard()
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.dsHorizonBackground)
        .navigationTitle("Reports & language")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let model = self.model ?? ReportSettingsModel(service: service)
            self.model = model
            // Returning from the time zone list or Notification preferences
            // re-runs this task; it must not discard unsaved edits.
            if isServerConfigured, model.phase == .idle { await model.load() }
        }
    }

    @ViewBuilder
    private func content(_ model: ReportSettingsModel) -> some View {
        switch model.phase {
        case .loading:
            ProgressView().accessibilityLabel("Loading")
                .frame(maxWidth: .infinity)
                .padding(.vertical, .dsSpacingXl)
        case .failed(let message):
            VStack(spacing: .dsSpacingSm) {
                Text(verbatim: message)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                Button("Try again") { Task { await model.load() } }
                    .buttonStyle(DSPrimaryButtonStyle())
            }
            .padding(.dsSpacing)
            .dsCard()
        case .idle, .loaded:
            if ViewerMode.isRequired {
                if model.phase == .loaded {
                    VStack(spacing: .dsSpacing) {
                        LabeledContent("Report language", value: Self.languageName(model.lang))
                        LabeledContent("Time zone", value: model.timeZone)
                        LabeledContent("Preferred sleep source", value: model.sleepSource.isEmpty
                                       ? String(localized: "Automatic") : model.sleepSource)
                        LabeledContent("Sleep goal", value: goalLabel(model))
                        if model.goalLoadFailed {
                            Text("The sleep goal could not be loaded from this server.").font(.dsCaption)
                        }
                    }
                    .foregroundStyle(Color.dsHorizonText, Color.dsHorizonTextSecondary)
                    .padding(.dsSpacing)
                    .dsCard()
                }
            } else {
                form(model)
                    .disabled(!isServerConfigured || viewerMode || model.phase != .loaded)
            }
        }
    }

    @ViewBuilder
    private func form(_ model: ReportSettingsModel) -> some View {
        @Bindable var model = model
        languageCard(model)
        sleepCard(model)
        if !viewerMode {
            scheduleLink
            saveButton(model)
        }
        switch model.saveState {
        case .saved:
            Text("Saved")
                .font(.dsBodySm)
                .foregroundStyle(Color.dsGoodText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("report-save-status")
        case .failed(let message):
            Text(verbatim: message)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsDangerText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("report-save-error")
        case .idle, .saving:
            EmptyView()
        }
    }

    private func saveButton(_ model: ReportSettingsModel) -> some View {
        Button(model.isSaving ? "Saving…" : "Save changes") {
            Task {
                await model.save()
                if model.saveState == .saved { onSaved() }
            }
        }
        .frame(maxWidth: .infinity)
        .buttonStyle(DSPrimaryButtonStyle())
        .disabled(!model.hasChanges || model.isSaving || !isServerConfigured)
        .accessibilityIdentifier("report-save")
    }

    // MARK: Cards

    private func languageCard(_ model: ReportSettingsModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Language and time zone")
            DSAdaptiveRow {
                Text("Report language")
                    .font(.dsBody)
                    .foregroundStyle(Color.dsHorizonText)
                    .accessibilityHidden(true)
            } trailing: {
                Picker(selection: $model.lang) {
                    ForEach(languageOptions(model), id: \.self) { code in
                        Text(verbatim: Self.languageName(code)).tag(code)
                    }
                } label: {
                    Text("Report language")
                }
                .labelsHidden()
                .accessibilityIdentifier("report-language")
            }
            .padding(.horizontal, .dsSpacing)
            .padding(.vertical, 12)
            Text("Briefings, explanations and metric names from the server use this language.")
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, .dsSpacing)
                .padding(.bottom, .dsSpacingSm)
            Divider().padding(.leading, .dsSpacing)
            NavigationLink {
                TimeZonePickerView(selection: $model.timeZone, saved: model.savedTimeZone)
            } label: {
                DSAdaptiveRow {
                    Text("Time zone")
                        .font(.dsBody)
                        .foregroundStyle(Color.dsHorizonText)
                } trailing: {
                    HStack(spacing: .dsSpacingSm) {
                        Text(verbatim: model.timeZone)
                            .font(.dsMono)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                        Image(systemName: "chevron.right")
                            .font(.dsCaption.weight(.semibold))
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, .dsSpacing)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("report-timezone-link")
            Text("Report days and times follow this time zone.")
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .padding(.horizontal, .dsSpacing)
                .padding(.bottom, .dsSpacingSm)
        }
        .dsCard()
    }

    private func sleepCard(_ model: ReportSettingsModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Sleep")
            DSAdaptiveRow {
                Text("Preferred sleep source")
                    .font(.dsBody)
                    .foregroundStyle(Color.dsHorizonText)
                    .accessibilityHidden(true)
            } trailing: {
                Picker(selection: $model.sleepSource) {
                    Text("Automatic").tag("")
                    ForEach(sourceOptions(model), id: \.self) { source in
                        Text(verbatim: source).tag(source)
                    }
                } label: {
                    Text("Preferred sleep source")
                }
                .labelsHidden()
                .accessibilityIdentifier("report-sleep-source")
            }
            .padding(.horizontal, .dsSpacing)
            .padding(.vertical, 12)
            Divider().padding(.leading, .dsSpacing)
            Stepper(
                value: Binding(get: { model.goalHours }, set: { model.setGoalHours($0) }),
                in: SleepGoalRequest.hoursRange,
                step: SleepGoalRequest.step
            ) {
                HStack {
                    Text("Sleep goal")
                        .font(.dsBody)
                        .foregroundStyle(Color.dsHorizonText)
                    Spacer()
                    Text(verbatim: goalLabel(model))
                        .font(.dsMono)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
            .disabled(model.goalLoadFailed)
            .padding(.horizontal, .dsSpacing)
            .padding(.vertical, 10)
            .accessibilityIdentifier("report-sleep-goal")
            Text(model.goalLoadFailed
                 ? "The sleep goal could not be loaded from this server."
                 : "A new goal applies from today. Earlier days keep the goal they had.")
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, .dsSpacing)
                .padding(.bottom, .dsSpacingSm)
        }
        .dsCard()
    }

    private var scheduleLink: some View {
        NavigationLink(destination: NotificationPreferencesView()) {
            SettingsLinkRow(systemImage: "clock", title: "Report times",
                            subtitle: "Morning and evening report hours and daytime updates are in Notification preferences.")
        }
        .buttonStyle(.plain)
        .dsCard()
        .accessibilityIdentifier("report-schedule-link")
    }

    // MARK: Helpers

    private func notice(_ text: LocalizedStringKey, id: String) -> some View {
        Text(text)
            .font(.dsBodySm)
            .foregroundStyle(Color.dsHorizonTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.dsSpacing)
            .dsCard()
            .accessibilityIdentifier(id)
    }

    /// Native names, like the web dashboard. A code the server returns that
    /// this app does not know stays selectable so it is not silently changed.
    private func languageOptions(_ model: ReportSettingsModel) -> [String] {
        var options = ReportSettingsUpdate.supportedLanguages
        for code in [model.savedLang, model.lang] where !options.contains(code) { options.append(code) }
        return options
    }

    static func languageName(_ code: String) -> String {
        switch code {
        case "en": "English"
        case "ru": "Русский"
        case "sr": "Srpski"
        default: code
        }
    }

    private func sourceOptions(_ model: ReportSettingsModel) -> [String] {
        var options = model.sleepSources
        for value in [model.savedSleepSource, model.sleepSource] where !value.isEmpty && !options.contains(value) {
            options.append(value)
        }
        return options
    }

    private func goalLabel(_ model: ReportSettingsModel) -> String {
        if model.goalLoadFailed { return "—" }
        if model.savedGoalHours == nil && !model.goalIsDirty { return String(localized: "Not set") }
        let hours = model.goalIsDirty ? model.goalHours : (model.savedGoalHours ?? model.goalHours)
        return Measurement(value: hours, unit: UnitDuration.hours)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                    numberFormatStyle: .number.precision(.fractionLength(0...1)))
                .locale(DisplayFormat.locale))
    }
}

/// Searchable list of IANA zones with the device zone first.
struct TimeZonePickerView: View {
    @Binding var selection: String
    let saved: String
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var identifiers: [String] {
        TimeZoneCatalog.identifiers(query: query, current: saved)
    }

    var body: some View {
        let device = TimeZone.current.identifier
        List {
            if identifiers.isEmpty {
                Text("No matching time zones")
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .listRowBackground(Color.dsHorizonBackground)
            }
            ForEach(identifiers, id: \.self) { id in
                Button {
                    selection = id
                    dismiss()
                } label: {
                    HStack(spacing: .dsSpacing) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: TimeZoneCatalog.displayName(id))
                                .font(.dsBody)
                                .foregroundStyle(Color.dsHorizonText)
                            HStack(spacing: .dsSpacingXs) {
                                Text(verbatim: TimeZoneCatalog.offsetLabel(id))
                                if id == device && query.isEmpty { Text("· This device") }
                            }
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                        }
                        Spacer()
                        if id == selection {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.dsAccent)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(id == selection ? .isSelected : [])
                .accessibilityIdentifier("timezone-\(id)")
                .listRowBackground(Color.dsHorizonBackground)
            }
        }
        .listStyle(.plain)
        .readableDashboard()
        .scrollContentBackground(.hidden)
        .background(Color.dsHorizonBackground)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search time zones"))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationTitle("Time zone")
        .navigationBarTitleDisplayMode(.inline)
    }
}
