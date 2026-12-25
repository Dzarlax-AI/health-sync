import Foundation
import UserNotifications

/// The questions that can be answered in the notification itself, on the
/// iPhone and on the watch. The watch takes the buttons from the iPhone app.
nonisolated enum PromptNotification {
    static let checkinKind = "prompt_checkin", wakeKind = "prompt_wake_feedback"

    enum Category {
        static let checkin = "CHECKIN_MORNING"
        /// Set by the notification extension only together with the time: a
        /// time nobody has seen must not be confirmed.
        static let wake = "WAKE_FEEDBACK"
        /// One button that opens the app.
        static let open = "PROMPT_OPEN"
    }

    static let openAction = "prompt.open"
    private static let answerPrefix = "prompt.answer."
    private static let checkinAnswers = ["great", "ok", "meh", "sick"]
    private static let wakeAnswers = ["confirmed", "earlier", "later", "returned_to_sleep"]

    static func categories() -> Set<UNNotificationCategory> {
        func category(_ id: String, _ actions: [UNNotificationAction]) -> UNNotificationCategory {
            UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [])
        }
        func answers(_ ids: [String]) -> [UNNotificationAction] {
            // Without `.foreground`: the answer is sent and the app stays closed.
            ids.map { UNNotificationAction(identifier: answerPrefix + $0, title: label($0) ?? $0) }
        }
        return [
            category(Category.checkin, answers(checkinAnswers)),
            category(Category.wake, answers(wakeAnswers)),
            category(Category.open, [UNNotificationAction(identifier: openAction, title: WidgetText.string("Answer"),
                                                          options: [.foreground])]),
        ]
    }

    /// The words of the server for an answer. Nil: not one of these questions.
    static func label(_ answer: String) -> String? {
        switch answer {
        case "great": WidgetText.string("Great")
        case "ok": WidgetText.string("OK")
        case "meh": WidgetText.string("Not great")
        case "sick": WidgetText.string("Unwell")
        case "confirmed": WidgetText.string("Yes")
        case "earlier": WidgetText.string("Earlier")
        case "later": WidgetText.string("Later")
        case "returned_to_sleep": WidgetText.string("I went back to sleep")
        default: nil
        }
    }

    /// A few words for a place where the question itself does not fit.
    static func shortTitle(_ prompt: OpenPrompt) -> String {
        switch prompt.kind {
        case checkinKind: WidgetText.string("How do you feel?")
        case wakeKind: WidgetText.string("Your wake time")
        default: WidgetText.string("A short question")
        }
    }

    /// The answer behind a button of the notification.
    static func answer(action: String) -> String? {
        guard action.hasPrefix(answerPrefix) else { return nil }
        let answer = String(action.dropFirst(answerPrefix.count))
        return (checkinAnswers + wakeAnswers).contains(answer) ? answer : nil
    }

    static func promptID(_ userInfo: [AnyHashable: Any]) -> String? {
        (userInfo["prompt_id"] as? String).flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
    }

    /// The text with the wake time, when the server has this question open and
    /// the buttons fit it.
    static func wakeText(_ prompts: [OpenPrompt], promptID: String) -> String? {
        guard let prompt = prompts.first(where: { $0.id.caseInsensitiveCompare(promptID) == .orderedSame }),
              prompt.kind == wakeKind, Set(prompt.options.map(\.id)) == Set(wakeAnswers),
              prompt.title.contains(/\d{1,2}:\d{2}/) else { return nil }
        return prompt.title
    }

    /// Shown when the answer did not get through: the same question and buttons again.
    static func retry(of content: UNNotificationContent) -> UNNotificationContent {
        let retry = UNMutableNotificationContent()
        retry.title = WidgetText.string("Answer not saved")
        retry.body = content.body
        retry.categoryIdentifier = content.categoryIdentifier
        retry.userInfo = content.userInfo
        retry.sound = .default
        return retry
    }

    static func closed() -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = WidgetText.string("Answer not saved")
        content.body = WidgetText.string("This question is already closed.")
        content.sound = .default
        return content
    }

    /// For a notification this device must not answer: view only, or another profile.
    static func refused() -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = WidgetText.string("Answer not saved")
        content.body = WidgetText.string("Open the app to answer.")
        content.sound = .default
        return content
    }

    /// The server keeps the first answer; the person has to know when it is another one.
    static func answeredEarlier(_ answer: String) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = WidgetText.string("Already answered")
        content.body = label(answer) ?? answer
        return content
    }

    /// Sends the answer; when it is not saved, says so in a notification.
    /// Returns the number of unread items when the server told it.
    static func send(_ answer: String, for content: UNNotificationContent, to promptID: String,
                     connection: WidgetConnection?, client: PromptClient = PromptClient(),
                     isCurrent: @escaping @Sendable (WidgetConnection) async -> Bool = { WidgetStore.shared.isStill($0) },
                     canAnswer: @escaping @Sendable () async -> Bool = { true },
                     onRefusedKey: @Sendable () async -> Void = {},
                     onDone: @Sendable () async -> Void = {},
                     notify: @Sendable (UNNotificationContent, String) async -> Void = post) async -> Int? {
        let outcome = if let connection {
            await client.asking {
                guard await isCurrent(connection) else { return false }
                return await canAnswer()
            }.answer(answer, to: promptID, from: .notification, connection)
        } else {
            PromptClient.Outcome.failed
        }
        // Another account must not get the question or the count of this one.
        if let connection, await !isCurrent(connection) { return nil }
        if outcome != .failed, outcome != .refused { await onDone() }
        switch outcome {
        case .saved(let kept, let unread):
            if kept != answer { await notify(answeredEarlier(kept), promptID) }
            return unread
        case .closed: await notify(closed(), promptID)
        case .refused, .failed:
            if outcome == .refused { await onRefusedKey() }
            await notify(await canAnswer() ? retry(of: content) : refused(), promptID)
        }
        return nil
    }

    static func post(_ content: UNNotificationContent, for promptID: String) async {
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "prompt.unsaved.\(promptID)", content: content, trigger: nil))
    }
}

nonisolated extension PromptClient {
    func asking(_ mayTry: @escaping @Sendable () async -> Bool) -> PromptClient {
        var client = self
        client.mayTry = mayTry
        return client
    }
}

nonisolated extension WidgetStore {
    /// False after the account has changed. A Keychain that cannot be read says nothing about it.
    func isStill(_ expected: WidgetConnection) -> Bool {
        switch connection() {
        case .ready(let connection): connection == expected
        case .locked: true
        case .signedOut: false
        }
    }
}

nonisolated extension WidgetStore.Connection {
    var ready: WidgetConnection? { if case .ready(let connection) = self { connection } else { nil } }
}
