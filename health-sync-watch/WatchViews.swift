import SwiftUI

/// Gradients of the rings and the colours of the titles above the numbers.
enum WatchPalette {
    static let energy = [color(0xD7AE55), color(0xF4D88E)]
    static let recovery = [color(0xACC954), color(0xD2E89B)]
    static let sleep = [color(0xA38AF1), color(0xC7BEFF)]
    static let movement = [color(0x61C7A9), color(0x95E2CC)]
    static let track = color(0x2B3141)
    static let warning = color(0xF59E0B)

    static func colors(_ metric: WidgetMetric) -> [Color] {
        switch metric {
        case .energy: energy
        case .recovery: recovery
        case .sleep: sleep
        case .steps, .exercise: movement
        }
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct WatchRootView: View {
    let model: WatchModel
    @State private var page = WatchPage.today

    var body: some View {
        content
            .onOpenURL { if let linked = WatchPage(link: $0) { page = linked } }
            #if DEBUG
            .modifier(WatchFixtureLaunch(page: $page))
            #endif
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading: ProgressView()
        case .connect: WatchConnectView()
        case .content(let content, let offline):
            WatchPagesView(content: content.shown(on: model.now), offline: offline, page: $page)
        case .noAnswer: WatchRetryView(text: WidgetText.string("No connection to the server"), model: model)
        case .noData: WatchRetryView(text: WidgetText.string("No data yet"), model: model)
        }
    }
}

private struct WatchPagesView: View {
    let content: WidgetContent
    let offline: Bool
    @Binding var page: WatchPage

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                ForEach(WatchPage.allCases, id: \.self) { page in
                    ScrollView {
                        pageContent(page).padding(.horizontal, 10)
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Text(verbatim: title(page)).font(.headline).accessibilityAddTraits(.isHeader)
                        }
                    }
                    .containerBackground(Color.black, for: .tabView)
                    .tag(page)
                }
            }
            .tabViewStyle(.verticalPage)
        }
    }

    private func title(_ page: WatchPage) -> String {
        switch page {
        case .today: WidgetText.string("Today")
        case .night: WidgetText.string("Night")
        case .movement: WidgetText.string("Movement")
        }
    }

    @ViewBuilder private func pageContent(_ page: WatchPage) -> some View {
        switch page {
        case .today: WatchTodayView(value: value(.energy), content: content, offline: offline)
        case .night, .movement:
            VStack(alignment: .leading, spacing: 6) {
                ForEach(page.metrics, id: \.self) { metric in
                    if metric != page.metrics.first {
                        Rectangle().fill(WatchPalette.track).frame(height: 1)
                    }
                    WatchValueView(metric: metric, value: value(metric))
                }
                if offline { WatchOfflineLine() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func value(_ metric: WidgetMetric) -> WidgetContent.Value? {
        content.values.first { $0.id == metric.rawValue }
    }
}

/// The energy ring, then the conclusion of the day.
private struct WatchTodayView: View {
    let value: WidgetContent.Value?
    let content: WidgetContent
    let offline: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var diameter = 96

    var body: some View {
        VStack(spacing: 4) {
            VStack(spacing: 2) {
                WatchRing(fraction: value?.fraction, colors: WatchPalette.energy, width: 10)
                    .overlay {
                        WatchNumber(text: value?.text, style: .largeTitle).padding(.horizontal, 14)
                    }
                    .frame(maxWidth: diameter)
                    .padding(.bottom, 2)
                WatchTitle(metric: .energy, value: value)
                if let caption = value?.caption { WatchCaption(text: caption) }
            }
            .watchValue(.energy, value)
            if offline { WatchOfflineLine() }
            if let conclusion = content.conclusion {
                Text(verbatim: conclusion).font(.headline).privacySensitive()
                if let detail = content.detail {
                    Text(verbatim: detail).font(.footnote).foregroundStyle(WidgetColor.secondary).privacySensitive()
                }
            }
            if let at = content.generatedAt {
                WatchCaption(text: WidgetText.string("Updated at \(at.formatted(date: .omitted, time: .shortened))"))
                    .padding(.top, 2)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

/// A title over its number; recovery has a small ring beside it.
private struct WatchValueView: View {
    let metric: WidgetMetric
    let value: WidgetContent.Value?
    @ScaledMetric(relativeTo: .title) private var diameter = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WatchTitle(metric: metric, value: value)
            HStack(spacing: 8) {
                // "7 h 20 min" is longer than a plain number.
                WatchNumber(text: value?.text, style: metric == .sleep ? .title : .largeTitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if metric == .recovery {
                    WatchRing(fraction: value?.fraction, colors: WatchPalette.recovery, width: 6)
                        .frame(width: diameter, height: diameter)
                }
            }
            if let caption = value?.caption { WatchCaption(text: caption) }
        }
        .watchValue(metric, value)
    }
}

/// Without a fraction only the track is drawn.
private struct WatchRing: View {
    let fraction: Double?
    let colors: [Color]
    let width: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(WatchPalette.track, lineWidth: width)
            if let fraction {
                Circle().trim(from: 0, to: fraction).rotation(.degrees(-90))
                    .stroke(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                            style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
        }
        .padding(width / 2)
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private struct WatchNumber: View {
    let text: String?
    let style: Font.TextStyle

    var body: some View {
        Text(verbatim: text ?? "—")
            .font(.system(style, design: .rounded, weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .privacySensitive()
    }
}

private struct WatchTitle: View {
    let metric: WidgetMetric
    let value: WidgetContent.Value?

    var body: some View {
        let title = value?.title ?? metric.title
        // A single word shrinks rather than breaks in the middle.
        Text(verbatim: title)
            .font(.headline)
            .foregroundStyle(WatchPalette.colors(metric)[0])
            .lineLimit(title.contains(" ") ? 2 : 1)
            .minimumScaleFactor(0.7)
    }
}

private struct WatchCaption: View {
    let text: String

    var body: some View {
        Text(verbatim: text).font(.footnote).foregroundStyle(WidgetColor.secondary)
    }
}

private struct WatchOfflineLine: View {
    var body: some View {
        Text(verbatim: WidgetText.string("No connection to the server"))
            .font(.footnote)
            .foregroundStyle(WatchPalette.warning)
    }
}

/// In the middle of the screen, scrollable when the text is too large for it.
private struct WatchMessageScreen<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            stack
            ScrollView { stack }
        }
        .frame(maxHeight: .infinity)
    }

    private var stack: some View {
        VStack(spacing: 8) { content }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}

private struct WatchConnectView: View {
    var body: some View {
        WatchMessageScreen {
            Image(systemName: "iphone").font(.system(size: 48, weight: .light)).accessibilityHidden(true)
            Text(verbatim: WidgetText.string("Open Health Sync on iPhone")).font(.headline)
            Text(verbatim: WidgetText.string("and sign in")).font(.footnote).foregroundStyle(WidgetColor.secondary)
        }
    }
}

private struct WatchRetryView: View {
    let text: String
    let model: WatchModel

    var body: some View {
        WatchMessageScreen {
            Text(verbatim: text).font(.headline)
            Button(WidgetText.string("Try again")) { Task { await model.load() } }
        }
    }
}

private extension WidgetMetric {
    /// For a value the server did not send.
    var title: String {
        switch self {
        case .energy: WidgetText.string("Energy")
        case .recovery: WidgetText.string("Recovery")
        case .sleep: WidgetText.string("Sleep")
        case .steps: WidgetText.string("Steps")
        case .exercise: WidgetText.string("Exercise minutes")
        }
    }
}

private extension View {
    /// VoiceOver reads the title, the full number and its date as one.
    func watchValue(_ metric: WidgetMetric, _ value: WidgetContent.Value?) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: value?.title ?? metric.title))
            .accessibilityValue(Text(verbatim: value.map { [$0.text, $0.caption].compactMap(\.self).joined(separator: ", ") }
                ?? WidgetText.string("No data yet")))
    }
}
