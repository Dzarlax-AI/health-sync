import Foundation

/// Synthetic UI fixtures are unreachable unless the app's isolated test mode
/// is explicitly enabled. They never read credentials or make network calls.
enum InsightFixtures {
    static var enabled: Bool {
        ProcessInfo.processInfo.arguments.contains("--ui-test-mode") &&
        ProcessInfo.processInfo.arguments.contains("--insights-fixture")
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
        return try JSONDecoder().decode(TodayInsightsResponse.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// Synthetic Today v2 fields (`--insights-v2`): a morning with one
    /// multi-day finding, or `--insights-v2-evening` with the bedtime line,
    /// or `--insights-v2-waiting` before the night's data arrives.
    private static func todayV2(ru: Bool, sr: Bool, arguments: [String]) -> [String: Any] {
        func t(_ en: String, _ ruText: String, _ srText: String) -> String { ru ? ruText : sr ? srText : en }
        let evening = arguments.contains("--insights-v2-evening")
        let waiting = arguments.contains("--insights-v2-waiting")
        var verdict: [String: Any] = [
            "state": waiting ? "waiting_sleep" : "ready", "mode": "easy",
            "day_part": evening ? "evening" : "morning",
            "title": waiting ? t("Waiting for sleep data from the watch", "Жду данные сна с часов", "Čekam podatke o snu sa sata")
                : evening ? t("🌙 Keep the evening calm", "🌙 Оставь вечер спокойным", "🌙 Neka veče bude mirno")
                : t("Better take it easy today", "Сегодня лучше полегче", "Danas je bolje lakše"),
            "assessed_at": "2026-09-26T06:10:00Z",
            "assessed_label": evening ? t("Evening · 26 September", "Вечер · 26 сентября", "Veče · 26. septembar")
                : t("Morning assessment · 08:10", "Утренняя оценка · 08:10", "Jutarnja procena · 08:10"),
        ]
        if !waiting {
            verdict["reason"] = evening
                ? t("Sleep and morning heart rate were as usual.", "Сон и утренний пульс были как обычно.", "San i jutarnji puls su bili kao obično.")
                : t("Resting heart rate went up and the night was shorter.", "Пульс покоя вырос, а ночь была короче.", "Puls u mirovanju je porastao, a noć je bila kraća.")
            verdict["action"] = ["id": "light_activity", "text": evening
                ? t("Wind down an hour before bed.", "За час до сна убери экраны.", "Sat vremena pre spavanja skloni ekrane.")
                : t("Choose light activity and go to bed half an hour earlier.", "Выбери лёгкую активность и ляг на полчаса раньше.", "Izaberi laganu aktivnost i lezi pola sata ranije.")]
        }
        func tile(_ key: String, _ label: String, _ value: Double, _ text: String, _ low: Double, _ high: Double,
                  _ state: String, adverse: Bool = false, note: String? = nil) -> [String: Any] {
            var tile: [String: Any] = ["key": key, "label": label, "value": value, "value_text": text,
                                       "usual_low": low, "usual_high": high, "state": state, "adverse": adverse,
                                       "state_label": stateLabel(state)]
            tile["range_text"] = t("usual \(low.formatted())–\(high.formatted())", "обычно \(low.formatted())–\(high.formatted())",
                                   "obično \(low.formatted())–\(high.formatted())")
            if let note { tile["note"] = note }
            if ["resting_hr", "hrv", "sleep_duration"].contains(key) { tile["explanation_key"] = key }
            return tile
        }
        func stateLabel(_ state: String) -> String {
            switch state {
            case "above": return t("above usual", "выше обычного", "iznad uobičajenog")
            case "below": return t("below usual", "ниже обычного", "ispod uobičajenog")
            case "insufficient": return t("not enough data", "мало данных", "malo podataka")
            default: return t("as usual", "как обычно", "kao obično")
            }
        }
        let overnight = t("overnight", "за ночь", "tokom noći")
        let signal = !evening && !waiting
        var fields: [String: Any] = [
            "verdict": verdict,
            "monitor": [
                tile("resting_hr", t("Resting HR", "Пульс покоя", "Puls u mirovanju"), signal ? 64 : 56,
                     t(signal ? "64 bpm" : "56 bpm", signal ? "64 уд/мин" : "56 уд/мин", signal ? "64 otk/min" : "56 otk/min"),
                     52, 58, signal ? "above" : "usual", adverse: signal),
                tile("hrv", t("HRV", "ВСР", "HRV"), signal ? 31 : 41, signal ? "31 ms" : "41 ms", 36, 48,
                     signal ? "below" : "usual", adverse: signal),
                tile("respiratory_rate", t("Breathing", "Дыхание", "Disanje"), 16.8, t("16.8 /min", "16,8 /мин", "16,8 /min"), 15.9, 17.4,
                     "usual", note: overnight),
                tile("wrist_temp", t("Wrist temperature", "Температура запястья", "Temperatura zgloba"), 0.1, "+0.1°", -0.3, 0.3, "usual"),
                ["key": "spo2", "label": "SpO₂", "state": "insufficient", "state_label": stateLabel("insufficient"), "note": overnight],
                tile("sleep_duration", t("Sleep", "Сон", "San"), signal ? 6.2 : 8.05,
                     signal ? t("6 h 12 min", "6 ч 12 мин", "6 h 12 min") : t("8 h 3 min", "8 ч 3 мин", "8 h 3 min"),
                     6.9, 8.2, signal ? "below" : "usual", adverse: signal),
            ],
            "findings": signal ? [[
                "key": "sleep_debt_3n", "kind": "multiday", "novelty": "new", "rank": 1,
                "text": t("Over 3 nights, 2 h 40 min less sleep than usual", "За 3 ночи на 2 ч 40 мин меньше обычного", "Za 3 noći 2 h 40 min manje sna nego obično"),
                "detail": t("Usual: 7 h 35 min a night", "Обычно: 7 ч 35 мин за ночь", "Obično: 7 h 35 min po noći"),
                "explanation_key": "sleep_duration", "destination": ["kind": "sleep", "id": "sleep"],
            ]] : [[String: Any]](),
            "lines": signal ? [[
                "key": "hrv_low_chronic", "kind": "signal", "novelty": "chronic",
                "text": t("HRV has been below usual for 9 days", "ВСР ниже обычного уже 9 дней", "HRV je ispod uobičajenog već 9 dana"),
                "destination": ["kind": "section", "id": "recovery"],
            ]] : [[String: Any]](),
        ]
        if evening {
            fields["evening"] = ["wake": "07:30", "bedtime": "23:15",
                                 "text": t("To get up at 7:30, aim to be asleep by 23:15.", "Если хочешь встать в 7:30, ориентир для сна — 23:15.",
                                           "Ako želiš da ustaneš u 7:30, cilj za san je 23:15.")]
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
        return try JSONDecoder().decode(BriefingResponse.self, from: Data(#"{"date":"2026-09-26","sleep":{"nights":1,"total_avg":7.3,"deep_avg":0.8,"rem_avg":1.8,"awake_avg":0.38,"efficiency":95},"readiness_today":72,"recovery_pct":84,"readiness_today_label":"Steady","energy_bank":{"capacity":85,"current":58,"drain_so_far":27,"strain":12,"stress":8,"action_verdict":"moderate","verdict_label":"Moderate","verdict_reason":"Synthetic data"}}"#.utf8))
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
