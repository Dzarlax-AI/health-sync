#if DEBUG
import SwiftUI

/// States for screenshots, without the network and the Keychain:
/// `--watch-fixture <name> [--watch-page <page>] [--watch-large-text] [--watch-scroll-end]`.
@MainActor
struct WatchFixture {
    let state: WatchModel.State

    static var current: WatchFixture? {
        guard let name = argument("--watch-fixture") else { return nil }
        return switch name {
        case "normal": WatchFixture(state: .content(content(), offline: false))
        case "large-steps": WatchFixture(state: .content(content(steps: 28_888), offline: false))
        case "earlier-day": WatchFixture(state: .content(content(date: "2026-12-11"), offline: false))
        case "unusual": WatchFixture(state: .content(content(unusual: true), offline: false))
        case "waiting": WatchFixture(state: .content(content(waiting: true), offline: false))
        case "missing": WatchFixture(state: .content(content(missing: true), offline: false))
        case "offline": WatchFixture(state: .content(content(date: "2026-12-11"), offline: true))
        case "offline-today": WatchFixture(state: .content(content(), offline: true))
        case "no-answer": WatchFixture(state: .noAnswer)
        case "no-data": WatchFixture(state: .noData)
        case "signed-out": WatchFixture(state: .connect)
        default: nil
        }
    }

    /// `--watch-question checkin|wake|context|saved|closed|opened|failed`, over any state above.
    static var question: WatchQuestionState? {
        guard let name = argument("--watch-question") else { return nil }
        let language = Locale.preferredLanguages.first?.prefix(2) ?? "en"
        func pick(_ en: String, _ ru: String, _ sr: String) -> String { language == "ru" ? ru : language == "sr" ? sr : en }
        func prompt(_ kind: String, _ title: String, _ options: [String]) -> OpenPrompt {
            OpenPrompt(id: kind, kind: kind, title: title, options: options.map { .init(id: $0, label: PromptNotification.label($0) ?? $0) })
        }
        let checkin = prompt(PromptNotification.checkinKind, pick("How are you feeling this morning?", "Как ты себя чувствуешь этим утром?", "Kako se osećaš jutros?"),
                             ["great", "ok", "meh", "sick"])
        let wake = prompt(PromptNotification.wakeKind, pick("It looks like you woke up at 07:40. Is that right?", "Похоже, подъём был в 07:40. Верно?", "Izgleda da je buđenje bilo u 07:40. Da li je tačno?"),
                          ["confirmed", "earlier", "later", "returned_to_sleep"])
        return switch name {
        case "checkin": WatchQuestionState(row: .question(checkin), opened: nil, sending: .idle)
        case "wake": WatchQuestionState(row: .question(wake), opened: nil, sending: .idle)
        case "context": WatchQuestionState(row: .question(prompt("prompt_context", "", [])), opened: nil, sending: .idle)
        case "saved": WatchQuestionState(row: .saved(PromptNotification.label("ok") ?? ""), opened: nil, sending: .idle)
        case "closed": WatchQuestionState(row: .closed, opened: nil, sending: .idle)
        case "opened": WatchQuestionState(row: .question(wake), opened: wake, sending: .idle)
        case "failed": WatchQuestionState(row: .question(checkin), opened: checkin, sending: .failed)
        default: nil
        }
    }

    static func argument(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    }

    /// Stands for an answer of the server in the language of the run.
    private static func content(date: String = "9999-12-31", steps: Int = 8_412, missing: Bool = false, unusual: Bool = false, waiting: Bool = false) -> WidgetContent {
        let language = Locale.preferredLanguages.first?.prefix(2) ?? "en"
        func pick(_ en: String, _ ru: String, _ sr: String) -> String { language == "ru" ? ru : language == "sr" ? sr : en }
        func value(_ id: String, _ title: String.LocalizationValue, _ text: String, _ fraction: Double? = nil) -> WidgetContent.Value {
            .init(id: id, title: WidgetText.string(title), text: text, fraction: fraction, caption: nil, asOf: date)
        }
        var values = [
            value("energy", "Energy", "64", 0.64),
            value("recovery", "Recovery", "78", 0.78),
            value("sleep", "Sleep", pick("7 h 20 min", "7 ч 20 мин", "7 h 20 min")),
            value("steps", "Steps", steps.formatted()),
            value("exercise", "Exercise minutes", pick("42 min", "42 мин", "42 min")),
        ]
        func tile(_ id: String, _ title: String, _ text: String, _ state: String, _ tone: WidgetContent.Tone? = nil,
                  note: String? = nil, _ range: WidgetContent.Range? = nil) -> WidgetContent.Value {
            waiting ? .init(id: id, title: title, text: "—", fraction: nil, caption: nil, asOf: nil,
                            state: pick("waiting for last night's data", "ждём данные за ночь", "čekamo podatke za noć"))
                : .init(id: id, title: title, text: text, fraction: nil, caption: nil, asOf: date,
                        short: text.split(separator: " ").first.map { id == "spo2" ? "\($0)%" : String($0) }, state: state, tone: tone, note: note, range: range)
        }
        let usual = pick("as usual", "как обычно", "kao obično"), above = pick("above usual", "выше обычного", "iznad uobičajenog")
        let night = pick("overnight", "за ночь", "preko noći")
        let low = pick("readings below 90 % today: 3", "замеров ниже 90 % сегодня: 3", "merenja ispod 90 % danas: 3")
        let pulse = WidgetText.string("Heart rate during sleep"), hrv = WidgetText.string("HRV during sleep"), bpm = pick("bpm", "уд/мин", "ud/min"), ms = pick("ms", "мс", "ms")
        let tiles = missing ? [] : [
            WidgetContent.Value(id: "load", title: WidgetText.string("Load"), text: "110%", fraction: 1, caption: nil, asOf: date,
                                state: pick("more than usual", "больше обычного", "više nego obično")),
            unusual ? tile("resting_hr", pulse, "61 \(bpm)", above, .warning, .init(low: 50, high: 56, value: 61))
                : tile("resting_hr", pulse, "52 \(bpm)", usual, nil, .init(low: 50, high: 56, value: 52)),
            unusual ? tile("hrv", hrv, "38 \(ms)", pick("below usual", "ниже обычного", "ispod uobičajenog"), .warning, .init(low: 42, high: 58, value: 38))
                : tile("hrv", hrv, "61 \(ms)", above, .positive, .init(low: 42, high: 58, value: 61)),
            tile("spo2", "SpO₂", unusual ? "95 %" : "97 %", usual, note: unusual ? "\(night) · \(low)" : night, .init(low: 95, high: 98, value: unusual ? 95 : 97)),
        ]
        if missing { values.removeAll { ["energy", "recovery", "exercise"].contains($0.id) } }
        return WidgetContent(
            date: date, generatedAt: Calendar.current.date(bySettingHour: 10, minute: 2, second: 0, of: Date()),
            values: values, tiles: tiles,
            conclusion: missing ? nil : pick("A moderate load", "Умеренная нагрузка", "Umereno opterećenje"),
            detail: missing ? nil : pick(
                "You slept almost as usual. An ordinary day suits you: a walk or a calm workout, and go to bed on time.",
                "Сон почти как обычно. Подойдёт обычный день: прогулка или спокойная тренировка, и ложись вовремя.",
                "San je skoro kao i obično. Prijaće ti običan dan: šetnja ili lagan trening, i lezi na vreme."))
    }
}

struct WatchFixtureLaunch: ViewModifier {
    @Binding var page: WatchPage

    func body(content: Content) -> some View {
        content
            .modifier(WatchFixtureLook())
            .onAppear {
                if let linked = WatchFixture.argument("--watch-page").flatMap(WatchPage.init) { page = linked }
            }
    }
}

/// Apart, because a sheet does not take these from the screen under it.
struct WatchFixtureLook: ViewModifier {
    func body(content: Content) -> some View {
        let arguments = ProcessInfo.processInfo.arguments
        return content
            .dynamicTypeSize(arguments.contains("--watch-large-text") ? .accessibility2 ... .accessibility2 : .xSmall ... .accessibility5)
            .defaultScrollAnchor(arguments.contains("--watch-scroll-end") ? .bottom : .top, for: .initialOffset)
            .defaultScrollAnchor(arguments.contains("--watch-scroll-end") ? .bottom : .top, for: .sizeChanges)
    }
}
#endif
