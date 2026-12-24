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
        case "missing": WatchFixture(state: .content(content(missing: true), offline: false))
        case "offline": WatchFixture(state: .content(content(date: "2026-12-11"), offline: true))
        case "offline-today": WatchFixture(state: .content(content(), offline: true))
        case "no-answer": WatchFixture(state: .noAnswer)
        case "no-data": WatchFixture(state: .noData)
        case "signed-out": WatchFixture(state: .connect)
        default: nil
        }
    }

    static func argument(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    }

    /// Stands for an answer of the server in the language of the run.
    private static func content(date: String = "9999-12-31", steps: Int = 8_412, missing: Bool = false) -> WidgetContent {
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
        if missing { values.removeAll { ["energy", "recovery", "exercise"].contains($0.id) } }
        return WidgetContent(
            date: date, generatedAt: Calendar.current.date(bySettingHour: 10, minute: 2, second: 0, of: Date()),
            values: values,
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
        let arguments = ProcessInfo.processInfo.arguments
        return content
            .dynamicTypeSize(arguments.contains("--watch-large-text") ? .accessibility2 ... .accessibility2 : .xSmall ... .accessibility5)
            .defaultScrollAnchor(arguments.contains("--watch-scroll-end") ? .bottom : .top, for: .initialOffset)
            .onAppear {
                if let linked = WatchFixture.argument("--watch-page").flatMap(WatchPage.init) { page = linked }
            }
    }
}
#endif
