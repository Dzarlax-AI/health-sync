import Foundation

/// Synthetic Inbox data for UI tests and visual checks (`--inbox-fixture`).
/// Like `InsightFixtures`, it is unreachable without `--ui-test-mode`, never
/// reads credentials and never reaches the network.
enum InboxFixtures {
    static var enabled: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--ui-test-mode") && arguments.contains("--inbox-fixture")
    }

    static let reportID = "fixture-report"
    static let promptID = "fixture-prompt"

    static func feed(filter: String?) throws -> InboxFeedResponse {
        let items: [[String: Any]] = [
            ["id": reportID, "kind": "morning_report", "local_date": "2026-09-26",
             "created_at": "2026-09-26T07:00:00Z", "title": "Fixture morning report",
             "preview": "Synthetic report preview."],
            ["id": "fixture-update", "kind": "sleep_update", "local_date": "2026-09-25",
             "created_at": "2026-09-25T09:00:00Z", "title": "Fixture sleep update",
             "preview": "Synthetic sleep update.", "read_at": "2026-09-25T10:00:00Z"],
            ["id": "fixture-checkin", "kind": "prompt_checkin", "local_date": "2026-09-24",
             "created_at": "2026-09-24T20:00:00Z", "title": "Fixture check-in", "prompt_id": "fixture-answered",
             "status": "answered", "answer": "good", "read_at": "2026-09-24T21:00:00Z"],
        ]
        let visible = filter == "unread" ? items.filter { $0["read_at"] == nil } : items
        return try decode(["items": visible, "unread_count": 1, "snapshot_at": "2026-09-26T08:00:00Z"])
    }

    static func pending() -> InboxPendingResponse {
        InboxPendingResponse(prompts: [
            PendingCheckinPrompt(promptID: promptID, kind: "prompt_checkin", localDate: "2026-09-26",
                                 expiresAt: "2099-01-01T00:00:00Z", title: "Fixture: how do you feel?",
                                 options: [InboxPromptOption(id: "good", label: "Good"),
                                           InboxPromptOption(id: "tired", label: "Tired")]),
        ], unreadCount: 1)
    }

    static func detail(id: String) throws -> InboxDetailResponse {
        try decode(["id": id, "kind": "morning_report", "local_date": "2026-09-26",
                    "created_at": "2026-09-26T07:00:00Z", "title": "Fixture morning report",
                    "body": "Synthetic report body. Sleep was close to your usual range.",
                    "language": "en", "read_at": "2026-09-26T08:00:00Z"])
    }

    static func read(id: String) throws -> InboxReadResponse {
        try decode(["id": id, "read_at": "2026-09-26T08:00:00Z", "unread_count": 0])
    }

    static func readAll() throws -> InboxReadAllResponse {
        try decode(["updated": 1, "unread_count": 0, "before": "2026-09-26T08:00:00Z"])
    }

    static func answer(_ answer: String) -> PromptAnswerResponse {
        PromptAnswerResponse(status: "answered", answer: answer, answeredAt: "2026-09-26T08:00:00Z",
                             timing: "on_time", unreadCount: 0)
    }

    private static func decode<T: Decodable>(_ object: [String: Any]) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object))
    }
}

/// Synthetic "Why?" explanation (`--explanation-fixture`): the Sleep night is
/// explainable and the sheet renders server-style blocks without a server.
enum ExplanationScreenFixtures {
    static var enabled: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--ui-test-mode") && arguments.contains("--explanation-fixture")
    }

    static let sleepKey = "sleep_duration"

    static func comparison() -> SleepComparisonResponse {
        SleepComparisonResponse(explanationKey: sleepKey)
    }

    static func explanation(key: String, date: String?) throws -> ExplanationResponse {
        let json = #"""
        {"key":"KEY","date":"2026-09-25","rule_version":"fixture-v1","lang":"en",
         "title":"Fixture sleep duration","value":{"text":"7 h 05 min"},"status":"available",
         "blocks":[
          {"type":"summary","level":1,"tone":"positive","text":"You slept a bit longer than usual.","action":"Keep your usual bedtime tonight."},
          {"type":"equation","level":3,"terms":[{"label":"Usual","text":"6 h 40 min"},{"label":"Tonight's gap","text":"+25 min","tone":"positive"},{"label":"Result","text":"7 h 05 min","result":true}]},
          {"type":"contributions","level":2,"title":"What shaped it","scale":30,"items":[
            {"label":"Usual sleep","text":"+25 min","value":25,"tone":"positive","explanation_key":"hrv"},
            {"label":"Bedtime","text":"On time","tone":"neutral"}]},
          {"type":"changes","level":2,"items":[{"label":"Compared with usual","text":"+25 min","value":25,"tone":"positive"}]},
          {"type":"facts","items":[
            {"label":"Sleep","text":"7 h 05 min"},
            {"label":"Usual","text":"6 h 40 min"},
            {"label":"Nights","text":"21"}]},
          {"type":"notes","items":[{"text":"Synthetic data.","tone":"info"}]}
         ]}
        """#.replacingOccurrences(of: "KEY", with: key)
        return try JSONDecoder().decode(ExplanationResponse.self, from: Data(json.utf8))
    }
}
