#if os(iOS) // The watch has its own screen for the questions.
import AppIntents
import Foundation
import WidgetKit

/// What the widget shows of the questions, without the network, so unit tests
/// cover it. It is a function of the time: iOS gets the answer that was saved
/// and the ordinary view behind it in one timeline, so the way back needs
/// neither another run of the widget nor the server.
nonisolated struct WidgetQuestions: Codable, Equatable, Sendable {
    enum Shown: Equatable, Sendable {
        case question(OpenPrompt, failed: Bool)
        /// The words for the answer the server keeps.
        case saved(String)
        /// The question was closed before the answer came.
        case closed
    }

    enum Result: Codable, Equatable, Sendable { case saved(String), closed, failed }

    struct Last: Codable, Equatable, Sendable {
        let promptID: String
        let result: Result
        let at: Date
    }

    /// Long enough to read one word.
    static let resultStays: TimeInterval = 8
    /// "Try again" stands where the question was, and the question has to come
    /// back: nobody should confirm a wake time that is not in sight.
    static let failureStays: TimeInterval = 60

    private(set) var open: [OpenPrompt] = []
    /// Answered or closed here; an older reply of the server may still list them.
    private(set) var done: [String] = []
    private(set) var last: Last?

    mutating func received(_ prompts: [OpenPrompt]) { open = prompts }

    mutating func finished(_ promptID: String, _ result: Result, at: Date) {
        last = Last(promptID: promptID, result: result, at: at)
        if result != .failed { markDone(promptID) }
    }

    /// Answered in the app or in a notification: nothing to tell here.
    mutating func answeredElsewhere(_ promptID: String) {
        if last?.promptID == promptID { last = nil }
        markDone(promptID)
    }

    private mutating func markDone(_ promptID: String) {
        done = done.filter { $0 != promptID }.suffix(19) + [promptID]
    }

    /// True right after a button: the result is shown before anything is loaded.
    func justAnswered(_ now: Date) -> Bool {
        guard let last else { return false }
        return last.at <= now && now < last.at.addingTimeInterval(Self.resultStays)
    }

    func shown(at date: Date) -> Shown? {
        if let last, justAnswered(date) {
            switch last.result {
            case .saved(let answer): return .saved(answer)
            case .closed: return .closed
            case .failed: break
            }
        }
        // More answers do not fit: such a question waits in the app.
        guard let prompt = open.first(where: {
            !done.contains($0.id) && (2...4).contains($0.options.count) && $0.expiresAt.map { $0 > date } ?? true
        }) else { return nil }
        return .question(prompt, failed: failedUntil.map { last?.promptID == prompt.id && date < $0 } ?? false)
    }

    private var failedUntil: Date? { last?.result == .failed ? last?.at.addingTimeInterval(Self.failureStays) : nil }

    /// True for a button of a question that still waits for its answer.
    func offers(_ answer: String, for promptID: String) -> Bool {
        !done.contains(promptID) && open.contains { $0.id == promptID && $0.options.contains { $0.id == answer } }
    }

    /// The moments after `now` when `shown` may change.
    func changes(after now: Date) -> [Date] {
        let result = last.map { $0.at.addingTimeInterval(Self.resultStays) }
        return ([result, failedUntil] + open.map(\.expiresAt)).compactMap(\.self).filter { $0 > now }.sorted()
    }
}

nonisolated extension WidgetStore {
    /// The questions with the account they belong to, as with the values.
    private struct StoredQuestions: Codable {
        let owner: String
        var questions: WidgetQuestions
    }

    private var questionDefaults: UserDefaults? { UserDefaults(suiteName: Self.group) }
    private static let questionLock = NSLock()

    /// Nil until the app has written it: without it nothing is asked.
    var isViewOnly: Bool? { questionDefaults?.object(forKey: "viewOnly" + space) as? Bool }

    /// Returns true when it changed.
    @discardableResult func setViewOnly(_ on: Bool) -> Bool {
        guard isViewOnly != on else { return false }
        questionDefaults?.set(on, forKey: "viewOnly" + space)
        return true
    }

    func mayAnswer(_ connection: WidgetConnection) -> Bool { isViewOnly == false && isStill(connection) }

    /// Nothing for another account, signed out, or view only.
    func questions() -> WidgetQuestions {
        guard isViewOnly == false, let owner = connection().ready?.fingerprint else { return WidgetQuestions() }
        return storedQuestions(owner)
    }

    /// Does nothing when the account has changed meanwhile.
    func updateQuestions(for connection: WidgetConnection, _ change: (inout WidgetQuestions) -> Void) {
        Self.questionLock.withLock {
            guard self.connection() == .ready(connection) else { return }
            var stored = StoredQuestions(owner: connection.fingerprint, questions: storedQuestions(connection.fingerprint))
            change(&stored.questions)
            questionDefaults?.set(try? JSONEncoder().encode(stored), forKey: "questions" + space)
        }
    }

    func clearQuestions() { questionDefaults?.removeObject(forKey: "questions" + space) }

    private func storedQuestions(_ owner: String) -> WidgetQuestions {
        guard let data = questionDefaults?.data(forKey: "questions" + space),
              let stored = try? JSONDecoder().decode(StoredQuestions.self, from: data), stored.owner == owner else { return WidgetQuestions() }
        return stored.questions
    }

    /// Asks the server for the open questions. A failure keeps the known ones:
    /// they leave by themselves when their time is over.
    func loadQuestions(_ client: PromptClient = PromptClient()) async {
        guard isViewOnly == false, let connection = connection().ready,
              let prompts = await client.open(connection) else { return }
        updateQuestions(for: connection) { $0.received(prompts) }
    }

    /// Sends the answer and keeps the result for the next drawing.
    func answer(_ answer: String, to promptID: String, client: PromptClient = PromptClient(), now: @Sendable () -> Date = { Date() }) async {
        guard let connection = connection().ready, mayAnswer(connection),
              // After a change of the account the old buttons stay on the screen
              // for a while; their question is not one of the new account.
              questions().offers(answer, for: promptID) else { return }
        var client = client.asking { mayAnswer(connection) }
        // A button of a widget shows no progress, so a failure is told soon.
        client.pauses = [.seconds(1)]
        let outcome = await client.answer(answer, to: promptID, from: .widget, connection)
        updateQuestions(for: connection) { questions in
            let result: WidgetQuestions.Result = switch outcome {
            case .saved(let kept, _):
                .saved(questions.open.first { $0.id == promptID }?.options.first { $0.id == kept }?.label ?? PromptNotification.label(kept) ?? kept)
            case .closed: .closed
            case .refused, .failed: .failed
            }
            questions.finished(promptID, result, at: now())
        }
    }
}

/// A button of the widget. It runs in the widget, the app stays closed.
struct AnswerQuestionIntent: AppIntent {
    static let title = LocalizedStringResource("Answer", table: "Widget")
    static let isDiscoverable = false

    @Parameter(title: LocalizedStringResource("A short question", table: "Widget")) var promptID: String
    @Parameter(title: LocalizedStringResource("Answer", table: "Widget")) var answer: String

    init() {}

    init(promptID: String, answer: String) {
        self.promptID = promptID
        self.answer = answer
    }

    func perform() async throws -> some IntentResult {
        await WidgetStore.shared.answer(answer, to: promptID)
        // iOS redraws the widget with the button; the others show the question too.
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.kind)
        return .result()
    }
}
#endif
