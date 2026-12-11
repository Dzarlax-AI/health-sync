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

private struct ScreenPreviewHost: View {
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

#Preview("sleep full") { ScreenPreviewHost(json: ScreenPreviewJSON.full) }
#Preview("sleep preliminary") { ScreenPreviewHost(json: ScreenPreviewJSON.preliminary) }
#Preview("stages not measured") { ScreenPreviewHost(json: ScreenPreviewJSON.notMeasured) }
#Preview("unknown parts") { ScreenPreviewHost(json: ScreenPreviewJSON.unknownParts) }
#endif
