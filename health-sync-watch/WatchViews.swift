import SwiftUI

struct WatchRootView: View {
    let model: WatchModel
    @State private var page = WatchPage.today

    var body: some View {
        content
            .onOpenURL { if let linked = WatchPage(link: $0) { page = linked } }
            .sheet(item: Bindable(model.questions).opened) {
                WatchQuestionView(prompt: $0, questions: model.questions)
                    #if DEBUG
                    .modifier(WatchFixtureLook())
                    #endif
            }
            #if DEBUG
            .modifier(WatchFixtureLaunch(page: $page))
            #endif
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading: ProgressView()
        case .connect: WatchConnectView()
        case .content(let content, let offline):
            WatchPagesView(content: content.shown(on: model.now), offline: offline, questions: model.questions, page: $page)
        case .noAnswer: WatchRetryView(text: WidgetText.string("No connection to the server"), model: model)
        case .noData: WatchRetryView(text: WidgetText.string("No data yet"), model: model)
        }
    }
}

private struct WatchPagesView: View {
    let content: WidgetContent
    let offline: Bool
    let questions: WatchQuestions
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
        case .vitals: WidgetText.string("Vitals")
        case .movement: WidgetText.string("Movement")
        }
    }

    @ViewBuilder private func pageContent(_ page: WatchPage) -> some View {
        switch page {
        case .today: WatchTodayView(value: value(.energy), content: content, offline: offline, questions: questions)
        case .night, .vitals, .movement:
            VStack(alignment: .leading, spacing: page.metrics.count > 2 ? 3 : 6) {
                ForEach(page.metrics, id: \.self) { metric in
                    if metric != page.metrics.first {
                        Rectangle().fill(WatchPalette.track).frame(height: 1)
                    }
                    if metric.isTile {
                        WatchTileView(metric: metric, value: value(metric))
                    } else {
                        // Three numbers have to fit without scrolling.
                        WatchValueView(metric: metric, value: value(metric), compact: page == .movement)
                    }
                }
                if offline { WatchOfflineLine() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func value(_ metric: WatchMetric) -> WidgetContent.Value? {
        metric.value(in: content)
    }
}

/// The energy ring, then the conclusion of the day.
private struct WatchTodayView: View {
    let value: WidgetContent.Value?
    let content: WidgetContent
    let offline: Bool
    let questions: WatchQuestions
    @ScaledMetric(relativeTo: .largeTitle) private var diameter = 96

    var body: some View {
        VStack(spacing: 4) {
            if let row = questions.state.row { WatchQuestionRow(row: row, questions: questions).padding(.bottom, 2) }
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

/// One line, so the energy stays in sight while a question waits.
private struct WatchQuestionRow: View {
    let row: WatchQuestionState.Row
    let questions: WatchQuestions

    var body: some View {
        switch row {
        case .question(let prompt):
            Button { questions.opened = prompt } label: {
                line(title(prompt), WidgetText.string("Answer"), symbol: "chevron.right")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("watch-question")
        case .saved(let answer):
            line(WidgetText.string("Saved"), answer, symbol: "checkmark")
                .accessibilityElement(children: .combine)
        case .closed:
            line(WidgetText.string("Answer not saved"), WidgetText.string("This question is already closed."), symbol: "xmark")
                .accessibilityElement(children: .combine)
        }
    }

    private func title(_ prompt: OpenPrompt) -> String {
        switch prompt.kind {
        case PromptNotification.checkinKind: WidgetText.string("How do you feel?")
        case PromptNotification.wakeKind: WidgetText.string("Your wake time")
        default: WidgetText.string("A short question")
        }
    }

    private func line(_ title: String, _ detail: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: title).font(.footnote.weight(.semibold))
                Text(verbatim: detail).font(.caption2).foregroundStyle(WatchPalette.sleep[1]).privacySensitive()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(WatchPalette.sleep[1]).accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(WatchPalette.question, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// The question in the words of the server, with its options.
private struct WatchQuestionView: View {
    let prompt: OpenPrompt
    let questions: WatchQuestions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: prompt.title).font(.headline).privacySensitive().accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                if questions.state.sending == .failed {
                    Text(verbatim: WidgetText.string("Not saved. Try again."))
                        .font(.footnote).foregroundStyle(WatchPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(prompt.options) { option in
                    Button { Task { await questions.answer(option, to: prompt) } } label: {
                        Text(verbatim: option.label).frame(maxWidth: .infinity)
                    }
                }
                .disabled(questions.state.sending == .sending)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scenePadding(.horizontal)
        }
        .overlay { if questions.state.sending == .sending { ProgressView() } }
    }
}

/// A title over its number; recovery has a small ring beside it.
private struct WatchValueView: View {
    let metric: WatchMetric
    let value: WidgetContent.Value?
    var compact = false
    @ScaledMetric(relativeTo: .title) private var diameter = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WatchTitle(metric: metric, value: value, compact: compact)
            HStack(spacing: 8) {
                // "7 h 20 min" is longer than a plain number.
                WatchNumber(text: value?.text, style: compact ? .title3 : metric == .sleep ? .title : .largeTitle)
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

/// A number with the server's words about it: the load has a ring, the vitals
/// a line that shows where the number stands in the usual range.
private struct WatchTileView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let metric: WatchMetric
    let value: WidgetContent.Value?
    @ScaledMetric(relativeTo: .title3) private var diameter = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WatchTitle(metric: metric, value: value, compact: true)
            HStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    WatchNumber(text: number, style: .title3)
                    if let unit { Text(verbatim: unit).font(.footnote).foregroundStyle(WidgetColor.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if metric == .load {
                    WatchRing(fraction: value?.fraction, colors: WatchPalette.movement, width: 5)
                        .frame(width: diameter, height: diameter)
                        .privacySensitive()
                } else if let range = value?.range, !typeSize.isAccessibilitySize {
                    WatchRangeLine(position: range.position, color: color ?? WidgetColor.text).privacySensitive()
                }
            }
            if let words { Text(words).font(.caption2).foregroundStyle(WidgetColor.secondary).privacySensitive() }
        }
        .watchValue(metric, value)
    }

    /// "61 bpm": the unit is written smaller.
    private var parts: [Substring] { value?.text.split(separator: " ", maxSplits: 1) ?? [] }
    private var number: String? { parts.first.map(String.init) }
    private var unit: String? { parts.count == 2 ? String(parts[1]) : nil }

    private var color: Color? {
        switch value?.tone {
        case .warning: WatchPalette.warning
        case .positive: WatchPalette.movement[1]
        case nil: nil
        }
    }

    private var words: AttributedString? {
        guard let value, let first = value.caption ?? value.state ?? value.note else { return nil }
        var words = AttributedString(first)
        words.foregroundColor = color
        if let note = value.note, note != first { words += AttributedString(" · " + note) }
        return words
    }
}

/// The lighter middle is the usual range, the dot is the value.
private struct WatchRangeLine: View {
    let position: Double
    let color: Color

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(WatchPalette.track).frame(width: 56, height: 5)
            Capsule().fill(WatchPalette.usual).frame(width: 28, height: 5).offset(x: 14)
            Circle().fill(color).stroke(.black, lineWidth: 1.5).frame(width: 10, height: 10).offset(x: 46 * position)
        }
        .frame(width: 56)
        .accessibilityHidden(true)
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
    let metric: WatchMetric
    let value: WidgetContent.Value?
    /// On a page of three numbers.
    var compact = false

    var body: some View {
        let title = value?.title ?? metric.title
        // A single word shrinks rather than breaks in the middle.
        Text(verbatim: title)
            .font(compact ? .footnote.weight(.semibold) : .headline)
            .foregroundStyle(WatchPalette.colors(metric)[0])
            .lineLimit(compact ? 1 : title.contains(" ") ? 2 : 1)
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
            // The questions come from another request and may be here without the numbers.
            if let row = model.questions.state.row { WatchQuestionRow(row: row, questions: model.questions) }
            Text(verbatim: text).font(.headline)
            Button(WidgetText.string("Try again")) { Task { await model.load() } }
        }
    }
}

private extension WatchMetric {
    /// For a value the server did not send.
    var title: String {
        switch self {
        case .energy: WidgetText.string("Energy")
        case .recovery: WidgetText.string("Recovery")
        case .sleep: WidgetText.string("Sleep")
        case .steps: WidgetText.string("Steps")
        case .exercise: WidgetText.string("Exercise minutes")
        case .load: WidgetText.string("Load")
        case .pulse: WidgetText.string("Heart rate during sleep")
        case .hrv: WidgetText.string("HRV during sleep")
        case .oxygen: "SpO₂"
        }
    }
}

private extension View {
    /// VoiceOver reads the title, the full number and its date as one.
    func watchValue(_ metric: WatchMetric, _ value: WidgetContent.Value?) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: value?.title ?? metric.title))
            .accessibilityValue(Text(verbatim: value?.spoken ?? WidgetText.string("No data yet")))
    }
}
