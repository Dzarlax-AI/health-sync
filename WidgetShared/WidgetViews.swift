#if os(iOS)
import AppIntents
#endif
import SwiftUI
import WidgetKit

nonisolated enum WidgetState: Equatable, Sendable {
    case content(WidgetContent)
    case signedOut
    /// Signed in, nothing to show yet.
    case empty
}

/// "Horizon": the landscape of the app fills the widget, the number
/// the person chose is the large one. The background is drawn by `WidgetHorizonBackground`.
struct WidgetHorizonView: View {
    let state: WidgetState
    let family: WidgetFamily
    #if os(iOS)
    var question: WidgetQuestions.Shown? = nil
    @Environment(\.widgetRenderingMode) private var renderingMode

    /// Opens "Today" of the app, where the question is too.
    static let questionLink = URL(string: "health-sync:today")
    #endif

    var body: some View {
        switch state {
        #if os(iOS)
        case .content(let content) where question != nil && [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular].contains(family):
            questionView(content).widgetURL(Self.questionLink)
        #endif
        case .content(let content): contentView(content)
        case .signedOut: message(WidgetText.string("Open the app to sign in"))
        case .empty: message(WidgetText.string("Open the app to load data"))
        }
    }

    @ViewBuilder private func contentView(_ content: WidgetContent) -> some View {
        switch family {
        case .accessoryCircular: circular(content)
        case .accessoryRectangular: rectangular(content)
        case .accessoryInline:
            Text(verbatim: Self.inlineText(content)).privacySensitive()
                .accessibilityLabel(Text(verbatim: content.values.first.map { "\($0.title), \($0.spoken)" } ?? ""))
        #if os(iOS)
        case .systemSmall: small(content)
        case .systemLarge: large(content)
        default: medium(content)
        #else
        case .accessoryCorner: corner(content)
        default: rectangular(content)
        #endif
        }
    }

    #if os(iOS)
    // MARK: Question

    @ViewBuilder private func questionView(_ content: WidgetContent) -> some View {
        switch family {
        case .accessoryRectangular:
            // Anybody can see a locked phone: neither the question nor the answer.
            if case .question = question { conclusion(content, saying: WidgetText.string("There is a question")) } else { conclusion(content) }
        case .systemSmall: smallQuestion(content)
        case .systemLarge:
            ViewThatFits(in: .vertical) {
                largeQuestion(content, valueSize: 24, buttonHeight: 40)
                largeQuestion(content, valueSize: 19, buttonHeight: 34)
            }
            .foregroundStyle(WidgetColor.text)
        default:
            VStack(alignment: .leading, spacing: 0) {
                // As many numbers as fit; the chosen one is always there.
                ViewThatFits(in: .horizontal) {
                    ForEach([3, 2, 1], id: \.self) { briefValues(content.values.prefix($0)) }
                }
                Spacer(minLength: 4)
                asked(buttonHeight: 32)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(WidgetColor.text)
        }
    }

    private func briefValues(_ values: ArraySlice<WidgetContent.Value>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            ForEach(values) { value in
                if value.id != values.first?.id { Spacer(minLength: 0) }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: value.text).font(.system(size: 15, weight: .bold, design: .rounded)).privacySensitive()
                    Text(verbatim: value.title).font(.system(size: 12, weight: .semibold))
                    if let caption = value.caption { captionText(caption) }
                }
                .lineLimit(1)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func smallQuestion(_ content: WidgetContent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let first = content.values.first { lead(first) }
            Spacer(minLength: 2)
            switch question {
            case .question(let prompt, _):
                HStack(spacing: 4) {
                    Text(verbatim: PromptNotification.shortTitle(prompt)).font(.system(size: 13, weight: .semibold)).privacySensitive()
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
                }
                .padding(.horizontal, 8).frame(height: 26)
                .background(buttonFill, in: .rect(cornerRadius: 9))
                .accessibilityElement(children: .combine)
            case .saved: Text(verbatim: WidgetText.string("Saved")).font(.system(size: 13, weight: .semibold))
            case .closed: Text(verbatim: WidgetText.string("Answer not saved")).font(.system(size: 13, weight: .semibold))
            case nil: EmptyView()
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(WidgetColor.text)
    }

    /// The question takes the place of the conclusion and its explanation.
    private func largeQuestion(_ content: WidgetContent, valueSize: CGFloat, buttonHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                if let first = content.values.first { lead(first, size: valueSize > 20 ? 54 : 40) }
                Spacer(minLength: 0)
                if let at = content.generatedAt { time(at) }
            }
            asked(buttonHeight: buttonHeight).padding(.top, 8)
            Spacer(minLength: 8)
            VStack(spacing: valueSize > 20 ? 6 : 2) {
                ForEach(content.values.dropFirst()) { row($0, valueSize: valueSize, titleSize: 14, oneLine: true) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func asked(buttonHeight: CGFloat) -> some View {
        switch question {
        case .question(let prompt, let failed):
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: failed ? WidgetText.string("Not saved. Try again.") : prompt.title)
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7).privacySensitive()
                    .fixedSize(horizontal: false, vertical: true)
                Grid(horizontalSpacing: 5, verticalSpacing: 5) {
                    ForEach([0, 2], id: \.self) { start in
                        GridRow {
                            ForEach(prompt.options.dropFirst(start).prefix(2)) { answerButton($0, prompt, height: buttonHeight) }
                        }
                    }
                }
            }
        case .saved(let answer): result(answer, WidgetText.string("Answer saved"), symbol: "checkmark")
        case .closed: result(WidgetText.string("Answer not saved"), WidgetText.string("This question is already closed."), symbol: "xmark")
        case nil: EmptyView()
        }
    }

    private func answerButton(_ option: OpenPrompt.Option, _ prompt: OpenPrompt, height: CGFloat) -> some View {
        Button(intent: AnswerQuestionIntent(promptID: prompt.id, answer: option.id)) {
            Text(verbatim: option.label).font(.system(size: 13, weight: .semibold)).privacySensitive()
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity).frame(height: height)
                .background(buttonFill, in: .rect(cornerRadius: 11))
                .contentShape(.rect(cornerRadius: 11))
        }
        .buttonStyle(.plain)
    }

    /// A tinted Home Screen paints everything in one colour, so the fill has to stay faint there.
    private var buttonFill: Color { renderingMode == .fullColor ? WidgetColor.button : .white.opacity(0.2) }

    private func result(_ title: String, _ detail: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label { Text(verbatim: title).privacySensitive() } icon: { Image(systemName: symbol) }
                .font(.system(size: 20, weight: .bold)).minimumScaleFactor(0.7)
            Text(verbatim: detail).font(.system(size: 13, weight: .medium))
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    // MARK: Home Screen

    private func small(_ content: WidgetContent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let first = content.values.first { lead(first, updated: content.generatedAt) }
            Spacer(minLength: 4)
            if content.values.count > 1 { row(content.values[1]) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(WidgetColor.text)
    }

    /// The large widget has four rows, so the date stands beside the title.
    private func row(_ value: WidgetContent.Value, valueSize: CGFloat = 22, titleSize: CGFloat = 13, oneLine: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            let layout = oneLine ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            layout {
                Text(verbatim: value.title).font(.system(size: titleSize, weight: .semibold))
                if let caption = value.caption { captionText(caption) }
            }
            Spacer(minLength: 4)
            Text(verbatim: value.text).font(.system(size: valueSize, weight: .bold, design: .rounded)).privacySensitive()
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }

    private func medium(_ content: WidgetContent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                if let first = content.values.first { lead(first, durationSize: 30).layoutPriority(1) }
                Spacer(minLength: 0)
                ForEach(content.values.dropFirst().prefix(2)) { value in
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(verbatim: value.title).font(.system(size: 13, weight: .semibold)).minimumScaleFactor(0.5)
                        Text(verbatim: value.text).font(.system(size: 24, weight: .bold, design: .rounded)).privacySensitive()
                        if let caption = value.caption { captionText(caption) }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityElement(children: .combine)
                }
            }
            Spacer(minLength: 4)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let conclusion = content.conclusion {
                    Text(verbatim: conclusion).font(.system(size: 17, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.75).privacySensitive()
                }
                Spacer(minLength: 0)
                if let at = content.generatedAt { time(at) }
            }
        }
        .foregroundStyle(WidgetColor.text)
    }

    /// Every value the server sends, the conclusion and its explanation. The
    /// explanation is cut only when it does not fit in smaller type either.
    private func large(_ content: WidgetContent) -> some View {
        ViewThatFits(in: .vertical) {
            large(content, lines: nil, valueSize: 26)
            large(content, lines: nil, valueSize: 21)
            ForEach([nil, 7, 6, 5, 4, 3, 2], id: \.self) { large(content, lines: $0, valueSize: 21, detailSize: 13) }
        }
        .foregroundStyle(WidgetColor.text)
    }

    private func large(_ content: WidgetContent, lines: Int?, valueSize: CGFloat, detailSize: CGFloat = 14) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                if let first = content.values.first { lead(first) }
                Spacer(minLength: 0)
                if let at = content.generatedAt { time(at) }
            }
            if let conclusion = content.conclusion {
                Text(verbatim: conclusion).font(.system(size: 19, weight: .semibold))
                    .lineLimit(3).minimumScaleFactor(0.75).privacySensitive()
                    .padding(.top, 2)
                if let detail = content.detail {
                    Text(verbatim: detail).font(.system(size: detailSize, weight: .medium)).lineLimit(lines).privacySensitive()
                        .padding(.top, 3)
                }
            }
            Spacer(minLength: 8)
            VStack(spacing: valueSize > 22 ? 10 : 5) {
                ForEach(content.values.dropFirst()) { row($0, valueSize: valueSize, titleSize: valueSize > 22 ? 16 : 14, oneLine: true) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func time(_ at: Date) -> some View {
        Text(at, format: .dateTime.hour().minute()).font(.system(size: 11)).foregroundStyle(WidgetColor.secondary)
            .accessibilityLabel(Text(verbatim: WidgetText.string("Updated at \(at.formatted(date: .omitted, time: .shortened))")))
    }

    private func lead(_ value: WidgetContent.Value, updated: Date? = nil, durationSize: CGFloat = 54, size: CGFloat = 54) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: value.title).font(.system(size: 13, weight: .semibold))
            // "7 h 20 min" at full size would push the other values out.
            Text(verbatim: value.text).font(.system(size: value.text.contains(where: \.isLetter) ? min(durationSize, size) : size, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.4).privacySensitive().widgetAccentable()
            if let caption = value.caption { captionText(caption) } else if let updated { time(updated) }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }

    private func captionText(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 11, weight: .medium)).foregroundStyle(WidgetColor.secondary)
    }

    #endif

    // MARK: Lock Screen and watch face

    /// The line above the clock. A value of an earlier day keeps its date.
    static func inlineText(_ content: WidgetContent) -> String {
        #if os(watchOS)
        // The end of the line is cut there: the number and its date go first.
        if let first = content.values.first, let caption = first.caption { return "\(first.text) · \(caption) · \(first.title)" }
        #endif
        return content.values.first.map { lineText($0) } ?? ""
    }

    private static func lineText(_ value: WidgetContent.Value) -> String {
        "\(value.title) \(value.text)" + (value.caption.map { " · \($0)" } ?? "")
    }

    @ViewBuilder private func circular(_ content: WidgetContent) -> some View {
        if let first = content.values.first {
            Group {
                if let fraction = first.fraction {
                    Gauge(value: fraction) { Text(verbatim: first.title) } currentValueLabel: { circularText(first) }
                        .gaugeStyle(.accessoryCircularCapacity).privacySensitive()
                } else {
                    // No arc: an empty one would read as zero.
                    ZStack {
                        AccessoryWidgetBackground().clipShape(.circle)
                        VStack(spacing: 0) {
                            Image(systemName: Self.symbols[first.id] ?? "heart").font(.system(size: 13, weight: .medium))
                            circularText(first)
                        }
                        .padding(.horizontal, 7)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: first.title))
            .accessibilityValue(Text(verbatim: first.spoken))
        }
    }

    private static let symbols = ["sleep": "bed.double.fill", "steps": "figure.walk", "exercise": "figure.run",
                                  "load": "figure.run", "resting_hr": "heart.fill", "hrv": "waveform.path.ecg", "spo2": "drop.fill"]

    private func circularText(_ value: WidgetContent.Value) -> some View {
        VStack(spacing: -2) {
            Text(verbatim: value.short ?? value.text).font(.system(value.caption == nil ? .title2 : .headline, design: .rounded, weight: .bold))
                .minimumScaleFactor(0.4).privacySensitive()
            if let caption = value.caption {
                Text(verbatim: caption).font(.system(size: 9, weight: .medium)).minimumScaleFactor(0.6)
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder private func rectangular(_ content: WidgetContent) -> some View {
        #if os(watchOS)
        if let first = content.values.first, WatchMetric(rawValue: first.id)?.isTile == true {
            tile(first)
        } else {
            conclusion(content)
        }
        #else
        conclusion(content)
        #endif
    }

    #if os(watchOS)
    /// Its own words matter more here than the conclusion of the day.
    private func tile(_ value: WidgetContent.Value) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: value.title).font(.headline).foregroundStyle(Self.colors(value)[0]).widgetAccentable()
            Text(verbatim: value.text).font(.system(.title2, design: .rounded, weight: .bold)).privacySensitive()
            if let words = value.caption ?? value.state {
                Text(verbatim: words).font(.caption).foregroundStyle(.secondary).privacySensitive()
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: value.title))
        .accessibilityValue(Text(verbatim: value.spoken))
    }
    #endif

    private func conclusion(_ content: WidgetContent, saying words: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let conclusion = words ?? content.conclusion {
                Text(verbatim: conclusion).font(.headline).minimumScaleFactor(0.7).widgetAccentable().privacySensitive()
                    #if os(watchOS)
                    .foregroundStyle(content.values.first.map { Self.colors($0)[0] } ?? .primary)
                    #endif
                if let first = content.values.first {
                    if let fraction = first.fraction {
                        ProgressView(value: fraction).progressViewStyle(.linear).privacySensitive().accessibilityHidden(true)
                    }
                    line(first).font(.caption)
                }
            } else {
                ForEach(content.values.prefix(2)) { line($0).font(.subheadline.weight(.semibold)) }
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ value: WidgetContent.Value) -> some View {
        Text(verbatim: Self.lineText(value))
            .minimumScaleFactor(0.6).privacySensitive()
    }

    #if os(watchOS)
    // MARK: Corner

    static func colors(_ value: WidgetContent.Value) -> [Color] {
        WatchPalette.colors(WatchMetric(rawValue: value.id) ?? .energy)
    }

    /// The number in the corner; along the edge the arc, or the name when there is none.
    @ViewBuilder private func corner(_ content: WidgetContent) -> some View {
        if let first = content.values.first {
            Text(verbatim: first.short ?? first.text)
                .font(.system(.title2, design: .rounded, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.4).privacySensitive()
                .accessibilityLabel(Text(verbatim: first.title))
                .accessibilityValue(Text(verbatim: first.spoken))
                .widgetLabel {
                    if let fraction = first.fraction, first.caption == nil {
                        // A gauge would mark a point here; the arc is to be filled.
                        ProgressView(value: fraction)
                            .tint(Self.colors(first)[0])
                            .widgetAccentable().privacySensitive()
                    } else {
                        // The date goes first: the end of a long line is cut.
                        Text(verbatim: [first.caption, first.title].compactMap { $0 }.joined(separator: " · "))
                    }
                }
        }
    }
    #endif

    // MARK: No content

    @ViewBuilder private func message(_ text: String) -> some View {
        #if os(watchOS)
        // The sentence of the other sizes is cut along the edge and above the dial.
        let brief = WidgetText.string(state == .signedOut ? "Sign in on iPhone" : "No data yet")
        if family == .accessoryInline {
            Text(verbatim: brief)
        } else if family == .accessoryCorner {
            Image(systemName: "heart").font(.title2)
                .accessibilityLabel(Text(verbatim: brief))
                .widgetLabel(brief)
        } else {
            plainMessage(text)
        }
        #else
        plainMessage(text)
        #endif
    }

    @ViewBuilder private func plainMessage(_ text: String) -> some View {
        if family == .accessoryInline {
            Text(verbatim: text)
        } else if family == .accessoryCircular {
            Image(systemName: "heart").font(.title2).accessibilityLabel(Text(verbatim: text))
        } else {
            Text(verbatim: text)
                .font(family == .accessoryRectangular ? .caption : .system(size: 15, weight: .semibold))
                .foregroundStyle(family == .accessoryRectangular ? AnyShapeStyle(.primary) : AnyShapeStyle(WidgetColor.text))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
    }
}

extension WidgetContent {
    /// `leading(with:)` for the watch face, where a number often stands without
    /// its name: a value the server did not send is a dash, never another number.
    func watchLeading(with metric: WatchMetric) -> WidgetContent {
        let title = (Self.sample.values + Self.sample.tiles).first { $0.id == metric.rawValue }?.title ?? metric.rawValue
        let lead = metric.value(in: self)
            ?? Value(id: metric.rawValue, title: title, text: "—", fraction: nil, caption: nil, asOf: nil)
        return WidgetContent(date: date, generatedAt: generatedAt, values: [lead] + values.filter { $0.id != lead.id }, tiles: tiles,
                             conclusion: conclusion, detail: detail)
    }

    /// For the little room of a watch face: an earlier day in digits, and a short
    /// form of a duration where the server sends none: "7:20", "1:00", and plain
    /// minutes for exercise.
    func fittedToWatch(locale: Locale = .current) -> WidgetContent {
        let day = Date.ISO8601FormatStyle().year().month().day()
        let digits = Date.FormatStyle(locale: locale, timeZone: .gmt).day().month(.defaultDigits)
        return WidgetContent(date: date, generatedAt: generatedAt, values: values.map { value in
            var caption = value.caption
            if caption != nil, let date = value.asOf.flatMap({ try? day.parse($0) }) { caption = date.formatted(digits) }
            var short = value.short
            if short == nil, [WidgetMetric.sleep, .exercise].map(\.rawValue).contains(value.id), value.text.contains(where: \.isLetter) {
                let numbers = value.text.split { !$0.isWholeNumber }.compactMap { Int($0) }
                let hasHours = value.text.contains("h") || value.text.contains("ч")
                switch (numbers.count, hasHours) {
                case (2, true): short = String(format: "%d:%02d", numbers[0], numbers[1])
                case (1, true): short = "\(numbers[0]):00"
                case (1, false): short = value.id == WidgetMetric.exercise.rawValue ? "\(numbers[0])" : String(format: "0:%02d", numbers[0])
                default: break
                }
            }
            return Value(id: value.id, title: value.title, text: value.text, fraction: value.fraction,
                         caption: caption, asOf: value.asOf, short: short, state: value.state, note: value.note)
        }, tiles: tiles, conclusion: conclusion, detail: detail)
    }
}

#if os(iOS)
/// The landscape with the veil that keeps the texts readable.
struct WidgetHorizonBackground: View {
    let family: WidgetFamily

    var body: some View {
        GeometryReader { proxy in
            Image(picture)
                .resizable()
                .scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .overlay {
                    LinearGradient(stops: [.init(color: WidgetColor.background.opacity(0.25), location: 0),
                                           .init(color: WidgetColor.background.opacity(0.08), location: family == .systemLarge ? 0.25 : 0.4),
                                           .init(color: WidgetColor.background, location: family == .systemLarge ? 0.6 : 0.88)],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .accessibilityHidden(true)
    }

    private var picture: String {
        switch family {
        case .systemSmall: "WidgetHorizonSmall"
        case .systemLarge: "WidgetHorizonLarge"
        default: "WidgetHorizonMedium"
        }
    }
}

#endif

/// Horizon colours; `WidgetTests` compares them with `DesignSystem.swift`,
/// which the widget does not carry.
enum WidgetColor {
    static let background = dynamic(0xFCFAF7, 0x1D222B)
    static let text = dynamic(0x232633, 0xF5F3FC)
    static let secondary = dynamic(0x5A6170, 0xC2C6D5)
    #if os(iOS)
    static let button = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .white.withAlphaComponent(0.18) : rgb(0x232633).withAlphaComponent(0.1) })
    #endif

    #if os(iOS)
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }

    nonisolated private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    #else
    /// The watch is always dark.
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(red: Double(dark >> 16 & 0xFF) / 255, green: Double(dark >> 8 & 0xFF) / 255, blue: Double(dark & 0xFF) / 255)
    }
    #endif
}
