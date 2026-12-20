import Foundation

/// Synthetic UI fixtures are unreachable unless the app's isolated test mode
/// is explicitly enabled. They never read credentials or make network calls.
enum InsightFixtures {
    static var enabled: Bool {
        ProcessInfo.processInfo.arguments.contains("--ui-test-mode") &&
        (ProcessInfo.processInfo.arguments.contains("--insights-fixture") ||
         ProcessInfo.processInfo.arguments.contains("--first-upload-fixture"))
    }

    /// The first upload is being counted. The server dates the figures to the
    /// last complete day and supplies only a status for the new day.
    static func firstUpload(includeToday: Bool = true) throws -> TodayInsightsResponse {
        let json = """
        {
          "date":"2026-12-10","decision_id":"synthetic","snapshot_version":"synthetic-v1",
          "generation":{"state":"generating","narrative_mode":"preview","fresh_for_snapshot":false,
            "retry_after_seconds":20,"slots":[{"key":"overall","state":"disabled","fresh_for_snapshot":false}]},
          "primary":{"state":"updating","answer_kind":"data_guidance","title":"Updating your day",
            "observation":"Calculating the first upload.","fallback":true,"evidence_ids":[]},
          "domains":[],"evidence":[],"changes":[],
          "verdict":{"state":"updating","day_part":"morning","title":"Updating your day","reason":"Calculating the first upload."},
          "briefing":{"date":"2026-12-10","today":"2026-12-11","energy_bank_current":62},
          "screen":{"key":"today","catalog":5,"enabled":true,"title":"Today","lang":"en","date":"2026-12-10",
            "generated_at":"2026-12-11T07:00:00Z","refresh_after_seconds":120,
            "hero":{"id":"today.hero","type":"ring_row","as_of":"2026-12-10","ring_row":{"items":[
              {"id":"energy","title":"Energy on December 10","value_text":"62","fraction":0.62,"as_of":"2026-12-10",
               "navigation":{"kind":"open_screen","screen":"energy","label":"Energy"}},
              {"id":"activity","title":"Load on December 10","value_text":"80%","fraction":0.8,"as_of":"2026-12-10",
               "navigation":{"kind":"open_screen","screen":"energy","label":"Load"}},
              {"id":"sleep","title":"Sleep on December 10","value_text":"82","fraction":0.82,"as_of":"2026-12-10",
               "navigation":{"kind":"open_screen","screen":"sleep","label":"Sleep"}}
            ]}},
            "blocks":[
              {"id":"today.verdict","type":"callout","callout":{"title":"Updating your day","body":"Calculating the first upload.","tone":"neutral"}},
              {"id":"today.insight","type":"insight_slot","insight_slot":{"slot":"today"}},
              {"id":"today.monitor","type":"text","title":"Monitor","text":{"paragraphs":["Waiting for measurements."]}}
            ]}
        }
        """
        var data = Data(json.utf8)
        if !includeToday, var snapshot = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            snapshot.removeValue(forKey: "briefing")
            snapshot.removeValue(forKey: "screen")
            data = try JSONSerialization.data(withJSONObject: snapshot)
        }
        return try JSONDecoder().decode(TodayInsightsResponse.self, from: data)
    }

    /// Stands in for the server, so it also supplies the server's `change`.
    static func readinessHistoryResponse(days: Int) -> ReadinessHistoryResponse {
        let arguments = ProcessInfo.processInfo.arguments
        guard enabled, arguments.contains("--trends-date-fixture") else {
            let points = sleepNights(days: days).enumerated().map { ReadinessPoint(date: $0.element.date, score: 55 + $0.offset % 35) }
            return ReadinessHistoryResponse(points: points, change: fixtureChange(points))
        }
        let today = MetricDateWindow.iso(Date(), timeZone: .current)
        let end = arguments.contains("--trends-yesterday")
            ? MetricDateWindow.ending(at: today, days: 2)!.from
            : arguments.contains("--trends-historical") ? "2024-02-29" : today
        let first = MetricDateWindow.ending(at: end, days: days)!.from
        let lastScore = arguments.contains("--trends-flat") ? 55 : arguments.contains("--trends-falling") ? 45 : 65
        let points = [ReadinessPoint(date: first, score: 55), ReadinessPoint(date: end, score: lastScore)]
        return ReadinessHistoryResponse(points: points, change: fixtureChange(points))
    }

    private static func fixtureChange(_ points: [ReadinessPoint]) -> ReadinessChange? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        return ReadinessChange(fromDate: first.date, toDate: last.date, fromScore: first.score,
                               toScore: last.score, delta: last.score - first.score)
    }

    static func sleepNights(days: Int) -> [SleepNight] {
        if enabled && ProcessInfo.processInfo.arguments.contains("--insights-empty-sleep") { return [] }
        let calendar = Calendar(identifier: .gregorian)
        let end = Date(timeIntervalSince1970: 1_790_294_400)
        return (0..<days).map { index in
            let date = calendar.date(byAdding: .day, value: index - days + 1, to: end)!
            let deep = 0.5 + Double(index % 5) * 0.12
            let rem = 1.1 + Double(index % 7) * 0.15
            let core = 3.5 + Double(index % 9) * 0.2
            // Like the server: a source without stage tracking reports only
            // unspecified sleep and the stage fields are omitted. The last
            // night is staged with a short unspecified band.
            let unstaged = index % 11 == 0 && index != days - 1
            let unspecified = unstaged ? deep + rem + core : (index == days - 1 ? 0.4 : 0)
            return SleepNight(date: date.formatted(.iso8601.year().month().day().dateSeparator(.dash)),
                              asleepHours: deep + rem + core + (unstaged ? 0 : unspecified),
                              awakeHours: 0.2 + Double(index % 4) * 0.15,
                              deepHours: unstaged ? nil : deep, remHours: unstaged ? nil : rem,
                              coreHours: unstaged ? nil : core,
                              unspecifiedHours: unspecified,
                              efficiency: index == days - 1 ? 95 : 86 + Double(index % 9),
                              efficiencyEligible: true, efficiencyReason: "eligible",
                              stagesMeasured: !unstaged, source: unstaged ? "RingConn" : "Apple Watch")
        }
    }

    static func metricData(name: String, from: String?) -> MetricDataResponse {
        let points = sleepNights(days: 90).filter { from == nil || $0.date >= from! }.enumerated().map { index, night in
            let value: Double
            switch name {
            case "sleep_total": value = night.asleepHours ?? 0
            case "sleep_deep": value = night.deepHours ?? 0
            case "sleep_core": value = night.coreHours ?? 0
            case "sleep_rem": value = night.remHours ?? 0
            case "sleep_unspecified": value = night.unspecifiedHours ?? 0
            case "sleep_awake": value = night.awakeHours ?? 0
            case "vo2_max": value = 36 + Double(index % 12) * 0.2
            default: value = 4_000 + Double(index % 17) * 400
            }
            return DataPoint(date: night.date, qty: value, min: nil, max: nil)
        }
        return MetricDataResponse(metric: name, bucket: "day", agg: "sum", points: points,
                                  bySource: nil, pointsBySource: nil)
    }

    static func snapshot(state: String = "ready", mode: String = "preview", staleSlot: String? = nil, retained: Bool = false) throws -> TodayInsightsResponse {
        let arguments = ProcessInfo.processInfo.arguments
        let state = arguments.contains("--insights-failed") ? "failed" :
            arguments.contains("--insights-disabled") ? "disabled" :
            arguments.contains("--insights-generating") ? "generating" : state
        let locale = Locale.preferredLanguages.first ?? "en"
        let ru = locale.hasPrefix("ru"), sr = locale.hasPrefix("sr")
        let titles = ru ? ["Сегодня", "Сон", "Восстановление", "Энергия"] : sr ? ["Danas", "San", "Oporavak", "Energija"] : ["Today", "Sleep", "Recovery", "Energy"]
        func insight(_ title: String) -> [String: Any] {
            ["state": "factual_context", "title": title,
             "observation": arguments.contains("--insights-long-text")
                ? String(repeating: ru ? "Сегодня сон был короче обычного. Сравни самочувствие и данные за предыдущие дни. " : "Sleep was shorter than usual today. Compare how you feel with previous days. ", count: 8)
                : ru ? "Записи за сегодня доступны." : sr ? "Današnji podaci su dostupni." : "Today's records are available.",
             "meaning": ru ? "Часть контекста пока отсутствует." : sr ? "Deo konteksta još nedostaje." : "Some context is still missing.",
             "next_step": ["id": "fixture", "text": ru ? "Сверься со своим самочувствием." : sr ? "Uporedi sa svojim osećajem." : "Compare this with how you feel."],
             "evidence_ids": ["synthetic"], "fallback": false]
        }
        var ai: [String: Any] = ["text": ru ? "Это пример пояснения по тестовым данным. Оценка сервера не учитывает субъективное самочувствие." : sr ? "Ovo je primer tumačenja test podataka. Procena servera ne uključuje subjektivni osećaj." : "This is an explanation of synthetic data. The server assessment does not include how you feel.",
            "stance": "qualify", "alternative_action": ru ? "Сначала оцени, хватает ли сил на обычные дела." : sr ? "Prvo proceni energiju za uobičajene aktivnosti." : "First consider your energy for ordinary activities.", "fact_ids": ["synthetic"], "evidence_ids": ["synthetic"]]
        if retained {
            ai["stale"] = true
            ai["source_date"] = "2026-09-25"
            ai["generated_at"] = "2026-09-25T07:00:00Z"
        }
        let keys = ["overall", "sleep", "recovery", "energy"]
        let slots: [[String: Any]] = keys.map { ["key": $0, "state": state, "fresh_for_snapshot": $0 != staleSlot] }
        let domains: [[String: Any]] = Array(keys.dropFirst()).enumerated().map { index, key in
            ["key": key, "band": "fair", "data_state": "partial", "summary": titles[index + 1],
             "insight": insight(titles[index + 1]), "ai_insight": ai,
             "destination": ["kind": key == "sleep" ? "sleep" : "section", "id": key == "energy" ? "activity" : key]]
        }
        var object: [String: Any] = ["date": "2026-09-26", "decision_id": "synthetic", "snapshot_version": "synthetic-v1",
            "generation": ["state": state, "narrative_mode": mode, "fresh_for_snapshot": true, "slots": slots],
            "primary": insight(titles[0]), "ai_insight": ai, "domains": domains, "evidence": [],
            "changes": [["id": "synthetic", "domain": "energy", "severity": "info", "title": titles[3],
                         "detail": ru ? "Добавлены новые записи." : sr ? "Dodati su novi zapisi." : "New records were added.",
                         "evidence_ids": [], "destination": ["kind": "section", "id": "activity"]]]]
        if arguments.contains("--insights-v2") {
            object.merge(todayV2(ru: ru, sr: sr, arguments: arguments)) { _, new in new }
        }
        if arguments.contains("--today-evening-bundle") {
            let text = "🌇 Самый активный час пришёлся на утро\n\nУтром восстановление было ниже обычного. К вечеру осталось больше половины утренней энергии."
            object["briefing"] = ["date": "2026-09-26", "energy_bank_current": 60] as [String: Any]
            object["ai_insight"] = ["text": text, "stance": "neutral", "fact_ids": ["synthetic"]] as [String: Any]
            object["day_story"] = ["title": "Итоги дня", "text": text, "ai": true] as [String: Any]
            object["verdict"] = ["state": "ready", "mode": "moderate", "day_part": "evening", "title": "Итоги дня"]
            object["evening"] = ["text": "Ориентир для сна — 01:15."]
            // The set the server composes: three rings, the stress pill and the night card.
            let energyLink: [String: Any] = ["kind": "open_screen", "screen": "energy", "label": "Энергия"]
            let sleepLink: [String: Any] = ["kind": "open_screen", "screen": "sleep", "label": "Сон"]
            let recoveryLink: [String: Any] = ["kind": "open_screen", "screen": "section", "label": "Восстановление",
                                               "params": ["section": "recovery"]]
            let rings: [[String: Any]] = [
                ["id": "energy", "title": "Энергия сейчас", "value_text": "60", "fraction": 0.6,
                 "caption": "из 100 · Утром: 94", "navigation": energyLink],
                ["id": "activity", "title": "Нагрузка сегодня", "value_text": "146%", "fraction": 1,
                 "caption": "больше обычного", "navigation": energyLink],
                ["id": "sleep", "title": "Качество сна", "value_text": "85", "fraction": 0.85,
                 "caption": "из 100", "navigation": sleepLink]
            ]
            let night: [[String: Any]] = [
                ["title": "Восстановление", "icon": "leaf", "value_text": "66 из 100", "navigation": recoveryLink],
                ["title": "Сон", "icon": "moon", "value_text": "7 ч 12 мин",
                 "subtitle": "К восстановлению: +1,0", "navigation": sleepLink],
                ["title": "ВСР во сне", "icon": "waveform", "value_text": "45 мс", "subtitle": "К восстановлению: -5,2"],
                ["title": "Пульс во сне", "icon": "heart", "value_text": "52 уд/мин", "as_of": "2026-09-25"]
            ]
            let blocks: [[String: Any]] = [
                ["id": "today.stress", "type": "callout",
                 "callout": ["title": "Дневной стресс", "tone": "warning", "navigation": energyLink,
                             "badge": ["text": "Выше обычного", "tone": "warning"]] as [String: Any]],
                ["id": "today.verdict", "type": "callout", "callout": ["title": "Итоги дня"]],
                ["id": "today.insight", "type": "insight_slot", "insight_slot": ["slot": "today"]],
                ["id": "today.night", "type": "list", "title": "Ночь", "state": "preliminary", "list": ["rows": night]]
            ]
            object["screen"] = ["key": "today", "enabled": true, "catalog": 5, "lang": "ru",
                                "labels": ["preliminary": "предварительно"],
                                "date": "2026-09-26", "blocks": blocks,
                                "hero": ["id": "today.hero", "type": "ring_row", "ring_row": ["items": rings]]] as [String: Any]
        }
        return try JSONDecoder().decode(TodayInsightsResponse.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// Synthetic Today v2 fields (`--insights-v2`): a morning with one
    /// multi-day finding, or `--insights-v2-evening` with the bedtime line,
    /// or `--insights-v2-waiting` before the night's data arrives. Texts,
    /// units and number formats copy what the server renders
    /// (`internal/insight/present.go` and the presentation catalog).
    private static func todayV2(ru: Bool, sr: Bool, arguments: [String]) -> [String: Any] {
        func t(_ en: String, _ ruText: String, _ srText: String) -> String { ru ? ruText : sr ? srText : en }
        // Server `Number`: fixed decimals, comma for ru/sr.
        func number(_ v: Double, _ decimals: Int) -> String {
            let text = String(format: "%.\(decimals)f", v)
            return ru || sr ? text.replacingOccurrences(of: ".", with: ",") : text
        }
        // Server `Duration`: "7 h 30 min" ("ч"/"мин" in ru).
        func duration(_ hours: Double) -> String {
            let minutes = Int((abs(hours) * 60).rounded())
            let (h, m) = (minutes / 60, minutes % 60)
            let (hu, mu) = ru ? ("ч", "мин") : ("h", "min")
            if h == 0 { return "\(m) \(mu)" }
            if m == 0 { return "\(h) \(hu)" }
            return "\(h) \(hu) \(m) \(mu)"
        }
        let units: [String: String] = ["resting_hr": t("bpm", "уд/мин", "ud/min"), "hrv": t("ms", "мс", "ms"),
                                       "respiratory_rate": t("breaths/min", "вдохов/мин", "udisaja/min"),
                                       "wrist_temp": "°", "spo2": "%", "sleep_duration": ""]
        // Server `valueText`.
        func valueText(_ key: String, _ v: Double) -> String {
            switch key {
            case "sleep_duration": return duration(v)
            case "wrist_temp":
                var text = number(v, 1)
                if v > 0 { text = "+" + text }
                return text.replacingOccurrences(of: "-", with: "−") + "°"
            case "spo2": return number(v, 0) + " %"
            case "respiratory_rate": return number(v, 1) + " " + units[key]!
            default: return number(v, 0) + " " + units[key]!
            }
        }
        func stateLabel(_ state: String) -> String {
            switch state {
            case "above": return t("above usual", "выше обычного", "iznad uobičajenog")
            case "below": return t("below usual", "ниже обычного", "ispod uobičajenog")
            case "insufficient": return t("not enough data", "мало данных", "malo podataka")
            default: return t("as usual", "как обычно", "kao obično")
            }
        }
        let labels: [String: String] = ["resting_hr": t("Resting HR", "Пульс покоя", "Puls u miru"), "hrv": t("HRV", "ВСР", "HRV"),
                                        "respiratory_rate": t("Breathing", "Дыхание", "Disanje"),
                                        "wrist_temp": t("Wrist temperature", "Температура запястья", "Temperatura zgloba"),
                                        "spo2": "SpO₂", "sleep_duration": t("Sleep", "Сон", "San")]
        // Server `monitor()`: value_text, range_text from the same
        // formatter, the overnight note for breathing and SpO2.
        func tile(_ key: String, _ value: Double?, _ low: Double?, _ high: Double?, _ state: String,
                  adverse: Bool = false, favorable: Bool = false) -> [String: Any] {
            var tile: [String: Any] = ["key": key, "label": labels[key]!, "unit": units[key]!, "state": state,
                                       "state_label": stateLabel(state), "as_of": "2026-09-26"]
            if adverse { tile["adverse"] = true }
            if favorable { tile["favorable"] = true }
            if let value { tile["value"] = value; tile["value_text"] = valueText(key, value) }
            if let low, let high {
                tile["usual_low"] = low
                tile["usual_high"] = high
                let range = "\(valueText(key, low))–\(valueText(key, high))"
                tile["range_text"] = t("Usually \(range)", "Обычно \(range)", "Obično \(range)")
            }
            if key == "respiratory_rate" || key == "spo2" { tile["note"] = t("overnight", "за ночь", "preko noći") }
            if ["resting_hr", "hrv", "sleep_duration"].contains(key) { tile["explanation_key"] = key }
            return tile
        }
        let evening = arguments.contains("--insights-v2-evening")
        let waiting = arguments.contains("--insights-v2-waiting")
        let signal = !evening && !waiting
        var verdict: [String: Any] = [
            "state": waiting ? "waiting_sleep" : "ready", "mode": signal ? "active_recovery" : "moderate",
            "day_part": evening ? "evening" : "morning",
            "title": waiting ? t("Waiting for last night’s sleep data", "Ждём данные о сне за ночь", "Čekamo podatke o snu za prošlu noć")
                : evening ? t("🌙 Keep the evening calm", "🌙 Оставь вечер спокойным", "🌙 Ostavi veče mirnim")
                : t("A light day today", "Сегодня — лёгкий день", "Danas je lak dan"),
            "assessed_at": "2026-09-26T06:10:00Z",
            "assessed_label": t("Morning assessment · 08:10", "Утренняя оценка · 08:10", "Jutarnja procena · 08:10"),
        ]
        if !waiting {
            verdict["readiness"] = 52
            verdict["reason"] = evening
                ? t("Sleep and your morning measures are as usual.", "Сон и утренние показатели как обычно.", "San i jutarnji pokazatelji su kao obično.")
                : t("The last few nights were shorter than usual.", "Последние ночи были короче обычного.", "Poslednjih noći san je bio kraći nego obično.")
            verdict["action"] = ["id": evening ? "calm_evening" : "light_activity", "text": evening
                ? t("Wind down an hour before bed.", "За час до сна убери экраны.", "Sat vremena pre spavanja skloni ekrane.")
                : t("Choose light activity and go to bed half an hour earlier.", "Выбери лёгкую активность и ляг на полчаса раньше.", "Izaberi laganu aktivnost i lezi pola sata ranije.")]
        }
        if evening {
            verdict["updated_at"] = "2026-09-26T11:40:00Z"
            verdict["update_reason"] = "sleep_corrected"
            verdict["update_label"] = t("Updated at 13:40: your sleep was fully counted", "Обновлено в 13:40: досчитался сон",
                                        "Ažurirano u 13:40: san je do kraja izračunat")
        }
        var fields: [String: Any] = [
            "verdict": verdict,
            "monitor": [
                tile("resting_hr", signal ? 64 : 56, 52, 58, signal ? "above" : "usual", adverse: signal),
                tile("hrv", signal ? 31 : 41, 36, 48, signal ? "below" : "usual", adverse: signal),
                tile("respiratory_rate", 16.8, 15.9, 17.4, "usual"),
                tile("wrist_temp", 0.1, -0.3, 0.3, "usual"),
                tile("spo2", nil, nil, nil, "insufficient"),
                tile("sleep_duration", signal ? 6.2 : 8.05, 6.9, 8.2, signal ? "below" : "usual", adverse: signal),
            ],
        ]
        if signal {
            fields["findings"] = [[
                "key": "sleep_debt_3n", "kind": "multiday", "direction": "below", "novelty": "new", "rank": 1,
                "text": t("Over 3 nights you slept \(duration(2 + 40.0 / 60)) less than usual.", "За 3 ночи на \(duration(2 + 40.0 / 60)) меньше обычного.",
                          "Za 3 noći ukupno je \(duration(2 + 40.0 / 60)) manje sna nego obično."),
                "detail": t("Usually \(duration(7 + 35.0 / 60))", "Обычно \(duration(7 + 35.0 / 60))", "Obično \(duration(7 + 35.0 / 60))"),
                "explanation_key": "sleep_duration", "destination": ["kind": "sleep", "id": "sleep"],
            ]]
            fields["lines"] = [[
                "key": "hrv_low", "kind": "signal", "direction": "below", "novelty": "chronic",
                "text": t("HRV below usual for 9 days now.", "ВСР ниже обычного уже 9 дн.", "HRV ispod uobičajenog već 9 dana."),
                "destination": ["kind": "section", "id": "recovery"],
            ]]
        }
        if evening {
            fields["evening"] = ["wake": "07:30", "bedtime": "23:15",
                                 "text": t("To wake up at 07:30, aim for bedtime at 23:15.", "Если хочешь встать в 07:30, ориентир для сна — 23:15.",
                                           "Ako želiš da ustaneš u 07:30, cilj za spavanje je 23:15.")]
        }
        return fields
    }

    static func briefing() throws -> BriefingResponse {
        if ProcessInfo.processInfo.arguments.contains("--insights-missing-values") {
            return try JSONDecoder().decode(BriefingResponse.self, from: Data(#"{"date":"2026-09-26"}"#.utf8))
        }
        if ProcessInfo.processInfo.arguments.contains("--insights-server-unavailable") {
            throw URLError(.notConnectedToInternet)
        }
        if ProcessInfo.processInfo.arguments.contains("--insights-v2") {
            return try JSONDecoder().decode(BriefingResponse.self, from: Data(#"{"date":"2026-09-26","sleep":{"nights":1,"total_avg":6.2,"deep_avg":0.8,"rem_avg":1.4,"awake_avg":0.38,"efficiency":92},"sleep_quality":{"score_pct":61,"explanation_key":"sleep_score"},"readiness_today":52,"recovery_pct":52,"readiness_today_label":"Steady","readiness_explanation_key":"readiness","energy_bank":{"explanation_key":"energy","capacity":85,"current":48,"morning_level":60,"drain_so_far":12,"strain":8,"stress":4,"action_verdict":"moderate","verdict_label":"Moderate","verdict_reason":"Synthetic data"}}"#.utf8))
        }
        // The Trends date fixture runs on the device day, so the briefing's
        // `today` follows it (Trends compares the readiness day with it).
        let today = ProcessInfo.processInfo.arguments.contains("--trends-date-fixture")
            ? #""today":"\#(MetricDateWindow.iso(Date(), timeZone: .current))","# : ""
        return try JSONDecoder().decode(BriefingResponse.self, from: Data(#"{"date":"2026-09-26",\#(today)"sleep":{"nights":1,"total_avg":7.3,"deep_avg":0.8,"rem_avg":1.8,"awake_avg":0.38,"efficiency":95},"readiness_today":72,"recovery_pct":84,"readiness_today_label":"Steady","energy_bank":{"capacity":85,"current":58,"drain_so_far":27,"strain":12,"stress":8,"action_verdict":"moderate","verdict_label":"Moderate","verdict_reason":"Synthetic data"}}"#.utf8))
    }

    static func energyHistory() throws -> EnergyHistoryResponse {
        var points: [[String: Any]] = []
        for index in 0..<14 {
            let current: Int = index == 12 ? -12 : (index == 13 ? 54 : 75 - index * 4)
            let point: [String: Any] = ["date": String(format: "2026-09-%02d", index + 12),
                                        "capacity": 85, "current_eod": current,
                                        "drain": 85 - current, "verdict": "moderate"]
            points.append(point)
        }
        let data = try JSONSerialization.data(withJSONObject: ["granularity": "day", "points": points])
        return try JSONDecoder().decode(EnergyHistoryResponse.self, from: data)
    }
}
