#if DEBUG
import SwiftUI

private enum ScreenPreviewJSON {
    static let full = """
    {"key":"sleep","enabled":true,"title":"Сон","date":"2026-12-11","labels":{"preliminary":"предварительно"},
     "hero":{"id":"h","type":"ring","as_of":"2026-12-11",
       "action":{"kind":"open_explanation","key":"sleep_duration","date":"2026-12-11","label":"Почему так"},
       "ring":{"value_text":"6 ч 58 мин","caption":"на 42 мин меньше обычного","fraction":0.91,"tone":"neutral",
               "accessibility_label":"Сон 6 ч 58 мин"}},
     "blocks":[
      {"id":"c","type":"value_cards","value_cards":{"items":[
        {"title":"Эффективность","value_text":"91%","icon":"gauge"},
        {"title":"Бодрствование","value_text":"24 мин","icon":"wake","as_of":"2026-12-09"}]}},
      {"id":"i","type":"insight_slot","insight_slot":{"slot":"sleep"}},
      {"id":"b","type":"breakdown","title":"Структура сна","breakdown":{"segments":[
        {"stage":"deep","label":"Глубокий","value":72,"value_text":"1 ч 12 мин"},
        {"stage":"core","label":"Основной","value":246,"value_text":"4 ч 06 мин"},
        {"stage":"rem","label":"Быстрый","value":100,"value_text":"1 ч 40 мин"},
        {"stage":"awake","label":"Бодрствование","value":24,"value_text":"24 мин"}]}},
      {"id":"s","type":"chart_stacked","title":"Тренд","chart_stacked":{"unit":"hours",
        "series":[{"stage":"deep","label":"Глубокий"},{"stage":"core","label":"Основной"},{"stage":"rem","label":"Быстрый"}],
        "points":[{"date":"2026-12-08","values":{"deep":1.1,"core":4,"rem":1.5}},
                  {"date":"2026-12-09","values":{"deep":1.4,"core":3.8}},
                  {"date":"2026-12-10","values":{"deep":1.0,"core":4.4,"rem":1.7}}],
        "caption":"Часы по стадиям","accessibility_label":"Стадии сна за три ночи"}}]}
    """

    static let preliminary = """
    {"key":"sleep","enabled":true,"date":"2026-12-11","labels":{"preliminary":"предварительно"},
     "hero":{"id":"h","type":"ring","state":"preliminary",
       "ring":{"value_text":"5 ч 10 мин","caption":"пока неполная ночь","tone":"warning"}},
     "blocks":[{"id":"l","type":"list","title":"Источники","state":"preliminary","as_of":"2026-12-10",
       "list":{"rows":[{"title":"Apple Watch","value_text":"5 ч 10 мин","icon":"watch","subtitle":"основной"},
                       {"title":"iPhone","icon":"phone"}]}}]}
    """

    static let notMeasured = """
    {"key":"sleep","enabled":true,"date":"2026-12-11",
     "hero":{"id":"h","type":"ring","ring":{"value_text":"7 ч 02 мин","caption":"как обычно","fraction":1,"tone":"positive"}},
     "blocks":[{"id":"b","type":"breakdown","title":"Структура сна",
       "breakdown":{"segments":[],"note":"Источник не измеряет стадии сна"}}]}
    """

    static let unknownParts = """
    {"key":"sleep","enabled":true,"date":"2026-12-11",
     "blocks":[{"id":"x","type":"hologram","hologram":{}},
               {"id":"c","type":"value_cards","value_cards":{"items":[{"title":"Сон","value_text":"7 ч","icon":"teleport"}]}},
               {"id":"b","type":"breakdown","breakdown":{"segments":[{"stage":"lucid","label":"Осознанный","value":30,"value_text":"30 мин"}]}}]}
    """
}

struct ScreenPreviewHost: View {
    let json: String

    var body: some View {
        ScrollView {
            if let response = try? JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8)) {
                ScreenContentView(response: response,
                                  insight: { slot in AnyView(Text(verbatim: "Insight: \(slot)").padding().horizonSurface()) },
                                  onAction: { _ in })
                    .padding()
            } else {
                Text(verbatim: "Invalid preview JSON")
            }
        }
        .background(Color.dsHorizonBackground)
    }
}

#Preview("Collapsed energy details") {
    ScreenPreviewHost(json: """
    {"key":"energy","enabled":true,"catalog":3,"blocks":[
      {"id":"energy.details","type":"list","title":"Daily energy snapshots",
       "list":{"collapsed":true,"rows":[{"title":"Dec 11","value_text":"64"},{"title":"Dec 10","value_text":"58"}]}}]}
    """)
}

#Preview("sleep full") { ScreenPreviewHost(json: ScreenPreviewJSON.full) }
#Preview("sleep preliminary") { ScreenPreviewHost(json: ScreenPreviewJSON.preliminary) }
#Preview("stages not measured") { ScreenPreviewHost(json: ScreenPreviewJSON.notMeasured) }
#Preview("unknown parts") { ScreenPreviewHost(json: ScreenPreviewJSON.unknownParts) }

// MARK: - Catalog v2

/// A catalog v2 response with every new block type, worded in `lang` the way
/// the server would word it. Built from dictionaries, so no escaping.
enum ScreenV2PreviewJSON {
    private struct Words {
        let title, readiness, sleep, energy, good, why, open, verdict, verdictBody, badge, line1, line2, note: String
        let hrv, hrvCaption, overview, overviewBody, bars, active, rest, monitor, rhr, rhrState, rhrRange, night, wrist, wristState, wristRange: String
        let source, efficiency, awake, unit: String
    }

    private static func words(_ lang: String) -> Words {
        switch lang {
        case "ru":
            return Words(title: "Каталог v2", readiness: "Готовность", sleep: "Сон", energy: "Энергия", good: "хорошо",
                         why: "Почему так", open: "Открыть", verdict: "Лучше не нагружаться", verdictBody: "Сон был короче обычного.",
                         badge: "внимание", line1: "Пульс покоя выше нормы", line2: "ВСР ниже нормы", note: "по данным за ночь",
                         hrv: "ВСР", hrvCaption: "Последние 5 дней, один день без замера", overview: "Как это работает",
                         overviewBody: "Мы сравниваем ночные показатели с вашим личным диапазоном за 30 дней.", bars: "Расход энергии",
                         active: "Активные", rest: "Покой", monitor: "Монитор", rhr: "Пульс покоя", rhrState: "выше нормы",
                         rhrRange: "норма 48–56", night: "ночью", wrist: "Температура запястья", wristState: "в норме",
                         wristRange: "норма от −0,5 до +0,5 °C", source: "Apple Watch", efficiency: "Эффективность сна",
                         awake: "Бодрствование", unit: "уд/мин")
        case "sr":
            return Words(title: "Katalog v2", readiness: "Spremnost", sleep: "San", energy: "Energija", good: "dobro",
                         why: "Zašto tako", open: "Otvori", verdict: "Bolje je ne opterećivati se", verdictBody: "San je bio kraći nego obično.",
                         badge: "pažnja", line1: "Puls u mirovanju je iznad norme", line2: "HRV je ispod norme", note: "prema podacima za noć",
                         hrv: "HRV", hrvCaption: "Poslednjih 5 dana, jedan dan bez merenja", overview: "Kako ovo radi",
                         overviewBody: "Noćne pokazatelje poredimo sa vašim ličnim opsegom za 30 dana.", bars: "Potrošnja energije",
                         active: "Aktivna", rest: "Mirovanje", monitor: "Monitor", rhr: "Puls u mirovanju", rhrState: "iznad norme",
                         rhrRange: "norma 48–56", night: "noću", wrist: "Temperatura zgloba", wristState: "u normi",
                         wristRange: "norma od −0,5 do +0,5 °C", source: "Apple Watch", efficiency: "Efikasnost sna",
                         awake: "Budnost", unit: "otk/min")
        default:
            return Words(title: "Catalog v2", readiness: "Readiness", sleep: "Sleep", energy: "Energy", good: "good",
                         why: "Why?", open: "Open", verdict: "Better to go easy today", verdictBody: "Sleep was shorter than usual.",
                         badge: "heads-up", line1: "Resting heart rate is above your range", line2: "HRV is below your range", note: "based on last night",
                         hrv: "HRV", hrvCaption: "Last 5 days, one day without a reading", overview: "How it works",
                         overviewBody: "We compare overnight readings with your personal 30-day range.", bars: "Energy spent",
                         active: "Active", rest: "Resting", monitor: "Monitor", rhr: "Resting heart rate", rhrState: "above usual",
                         rhrRange: "usual 48–56", night: "overnight", wrist: "Wrist temperature", wristState: "usual",
                         wristRange: "usual −0.5 to +0.5 °C", source: "Apple Watch", efficiency: "Sleep efficiency",
                         awake: "Awake", unit: "bpm")
        }
    }

    static func json(lang: String) -> String {
        let w = words(lang)
        func why(_ key: String) -> [String: Any] { ["kind": "open_explanation", "key": key, "date": "2026-12-11", "label": w.why] }
        func screen(_ s: String, _ params: [String: String] = [:]) -> [String: Any] {
            ["kind": "open_screen", "label": w.open, "screen": s, "params": params]
        }
        let object: [String: Any] = [
            "key": "sleep", "enabled": true, "lang": lang, "title": w.title, "date": "2026-12-11", "catalog": 2,
            "labels": ["preliminary": "…"],
            "range": ["param": "days", "options": [7, 30, 90], "selected": 30],
            "hero": ["id": "hero", "type": "ring_row", "ring_row": ["items": [
                ["id": "energy", "title": w.energy, "value_text": "64", "fraction": 0.64, "caption": w.good, "tone": "positive",
                 "navigation": screen("energy"), "action": why("energy")],
                ["id": "readiness", "title": w.readiness, "value_text": "82", "fraction": 0.82, "caption": w.good, "tone": "neutral",
                 "navigation": screen("section", ["section": "recovery"]), "action": why("readiness")],
                ["id": "sleep", "title": w.sleep, "value_text": "6:58", "fraction": 0.91, "caption": w.note,
                 "navigation": screen("sleep")],
            ]]],
            "blocks": [
                ["id": "callout", "type": "callout", "callout": [
                    "title": w.verdict, "body": w.verdictBody, "badge": ["text": w.badge, "tone": "warning"],
                    "lines": [w.line1, w.line2], "tone": "warning", "note": w.note,
                    "navigation": screen("section", ["section": "recovery"]), "action": why("readiness")]],
                ["id": "stat", "type": "stat", "stat": [
                    "value_text": "54 \(w.unit)", "label": w.rhr, "caption": w.rhrState,
                    "badge": ["text": w.rhrState, "tone": "warning"], "as_of": "2026-12-11"]],
                ["id": "text", "type": "text", "text": ["title": w.overview, "paragraphs": [w.overviewBody, w.note]]],
                ["id": "line", "type": "chart_line", "title": w.hrv, "chart_line": [
                    "unit": "ms", "area": true, "axis": ["min": 30, "max": 80], "band": ["low": 42, "high": 62],
                    "series": [["id": "hrv", "label": w.hrv, "color_token": "cardio"]],
                    "points": [["date": "2026-12-07", "values": ["hrv": 48], "text": "48"],
                               ["date": "2026-12-08", "values": ["hrv": 51]],
                               ["date": "2026-12-09", "values": [String: Double]()],
                               ["date": "2026-12-10", "values": ["hrv": 55]],
                               ["date": "2026-12-11", "values": ["hrv": 52.5], "text": "52,5"]],
                    "caption": w.hrvCaption]],
                ["id": "spark", "type": "chart_line", "chart_line": [
                    "unit": "bpm", "compact": true, "series": [["id": "hr", "label": w.rhr, "color_token": "heart"]],
                    "points": [["date": "2026-12-08", "values": ["hr": 52]], ["date": "2026-12-09", "values": ["hr": 53]],
                               ["date": "2026-12-10", "values": ["hr": 51]], ["date": "2026-12-11", "values": ["hr": 54]]]]],
                ["id": "bar", "type": "chart_bar", "title": w.bars, "chart_bar": [
                    "unit": "kcal", "stacked": true,
                    "series": [["id": "active", "label": w.active, "color_token": "activity"], ["id": "rest", "label": w.rest, "color_token": "sleep"]],
                    "points": [["date": "2026-12-09", "values": ["active": 520, "rest": 1650]],
                               ["date": "2026-12-10", "values": ["active": 480, "rest": 1640]],
                               ["date": "2026-12-11", "values": ["active": 610, "rest": 1660]]]]],
                ["id": "tiles", "type": "tile_grid", "title": w.monitor, "tile_grid": ["tiles": [
                    ["id": "resting_hr", "title": w.rhr, "value_text": "54 \(w.unit)", "icon": "heart", "state_text": w.rhrState,
                     "tone": "warning", "range": ["low": 48, "high": 56, "value": 54], "range_text": w.rhrRange, "note": w.night,
                     "navigation": ["kind": "open_metric", "label": w.rhr, "metric": "resting_heart_rate",
                                    "monitor": ["key": "resting_hr", "title": w.rhr, "value_text": "54 \(w.unit)", "state_text": w.rhrState,
                                                "range_text": w.rhrRange, "band": ["low": 48, "high": 56]]],
                     "action": why("resting_hr")],
                    ["id": "wrist_temp", "title": w.wrist, "value_text": "+0,3 °C", "icon": "thermometer", "state_text": w.wristState,
                     "range": ["low": -0.5, "high": 0.5, "value": 0.3], "range_text": w.wristRange,
                     "navigation": ["kind": "open_metric", "label": w.wrist, "metric": "wrist_temperature",
                                    "monitor": ["key": "wrist_temp", "title": w.wrist, "value_text": "+0,3 °C", "state_text": w.wristState,
                                                "range_text": w.wristRange]]],
                ]]],
                ["id": "list", "type": "list", "list": ["rows": [
                    ["title": w.source, "value_text": w.good, "icon": "watch", "tone": "positive", "navigation": screen("sleep"),
                     "action": why("sleep_duration")]]]],
                ["id": "cards", "type": "value_cards", "value_cards": ["items": [
                    ["title": w.efficiency, "value_text": "91%", "icon": "gauge", "tone": "positive", "trend": "up", "action": why("sleep_score")],
                    ["title": w.awake, "value_text": "24", "icon": "wake", "trend": "down"]]]],
            ],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

/// The blocks of the v2 fixture without a scroll view (also what the screenshot test renders).
struct ScreenV2PreviewBody: View {
    let lang: String
    /// Draw only these body blocks (and the hero with the first slice); very
    /// tall pages cannot be rendered to one image.
    var slice: Range<Int>?

    private var sliced: ScreenResponse? {
        guard let response = try? JSONDecoder().decode(ScreenResponse.self, from: Data(ScreenV2PreviewJSON.json(lang: lang).utf8)) else { return nil }
        guard let slice else { return response }
        let blocks = response.blocks.enumerated().filter { slice.contains($0.offset) }.map(\.element)
        return ScreenResponse(key: response.key, enabled: true, lang: response.lang, title: response.title,
                              date: response.date, labels: response.labels,
                              hero: slice.lowerBound == 0 ? response.hero : nil, blocks: blocks,
                              range: slice.lowerBound == 0 ? response.range : nil)
    }

    var body: some View {
        if let response = sliced {
            ScreenContentView(response: response,
                              insight: { slot in AnyView(Text(verbatim: "Insight: \(slot)").padding().horizonSurface()) },
                              onAction: { _ in },
                              rangeControl: response.range.map { r in
                                  AnyView(ScreenRangeControl(range: r, selected: r.selected, appearance: .sleep) { _ in })
                              })
                .padding()
        } else {
            Text(verbatim: "Invalid preview JSON")
        }
    }
}

/// A scrolling page of the v2 fixture, inside a navigation stack so taps can push.
struct ScreenV2PreviewHost: View {
    let lang: String
    var body: some View {
        NavigationStack {
            ScrollView { ScreenV2PreviewBody(lang: lang) }
                .background(Color.dsHorizonBackground)
                .toolbar(.hidden, for: .navigationBar)
        }
        .environment(\.locale, Locale(identifier: lang))
    }
}

#Preview("v2 ru light") { ScreenV2PreviewHost(lang: "ru").preferredColorScheme(.light) }
#Preview("v2 ru dark") { ScreenV2PreviewHost(lang: "ru").preferredColorScheme(.dark) }
#Preview("v2 en light") { ScreenV2PreviewHost(lang: "en").preferredColorScheme(.light) }
#Preview("v2 en dark") { ScreenV2PreviewHost(lang: "en").preferredColorScheme(.dark) }
#Preview("v2 sr light") { ScreenV2PreviewHost(lang: "sr").preferredColorScheme(.light) }
#Preview("v2 sr dark") { ScreenV2PreviewHost(lang: "sr").preferredColorScheme(.dark) }
#Preview("v2 en accessibility XXXL") {
    ScreenV2PreviewHost(lang: "en").dynamicTypeSize(.accessibility3)
}
#endif
