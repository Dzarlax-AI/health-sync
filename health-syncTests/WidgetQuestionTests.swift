import Foundation
import Synchronization
import Testing
@testable import health_sync

struct WidgetQuestionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func prompt(_ id: String, answers: Int = 4, closes: TimeInterval = 3600) -> OpenPrompt {
        OpenPrompt(id: id, kind: PromptNotification.checkinKind, title: "How do you feel?",
                   options: ["great", "ok", "meh", "sick", "more"].prefix(answers).map { .init(id: $0, label: $0.uppercased()) },
                   expires: now.addingTimeInterval(closes).formatted(.iso8601))
    }

    private func questions(_ prompts: OpenPrompt...) -> WidgetQuestions {
        var questions = WidgetQuestions()
        questions.received(prompts)
        return questions
    }

    /// The timeline has the ordinary view right behind the saved answer.
    @Test func theOrdinaryViewComesBackAfterASavedAnswer() throws {
        var questions = questions(prompt("a"))
        questions.finished("a", .saved("OK"), at: now)
        #expect(questions.justAnswered(now))
        #expect(questions.shown(at: now) == .saved("OK"))
        let back = try #require(questions.changes(after: now).first)
        #expect(back == now.addingTimeInterval(WidgetQuestions.resultStays))
        #expect(questions.shown(at: back) == nil)
        #expect(!questions.justAnswered(back))
        // An older reply of the server does not bring the question back.
        questions.received([prompt("a")])
        #expect(questions.shown(at: back) == nil)
    }

    @Test func theNextQuestionFollowsTheSavedAnswer() {
        var questions = questions(prompt("a"), prompt("b"))
        questions.finished("a", .saved("OK"), at: now)
        #expect(questions.shown(at: now) == .saved("OK"))
        #expect(questions.shown(at: now.addingTimeInterval(WidgetQuestions.resultStays)) == .question(prompt("b"), failed: false))
    }

    @Test func aClosedQuestionSaysSoAndLeaves() {
        var questions = questions(prompt("a"))
        questions.finished("a", .closed, at: now)
        #expect(questions.shown(at: now) == .closed)
        #expect(questions.shown(at: now.addingTimeInterval(WidgetQuestions.resultStays)) == nil)
    }

    @Test func aFailureKeepsTheButtonsUntilTheAnswerIsSaved() {
        var questions = questions(prompt("a"))
        questions.finished("a", .failed, at: now)
        #expect(questions.shown(at: now) == .question(prompt("a"), failed: true))
        // The question itself comes back over the buttons.
        let back = now.addingTimeInterval(WidgetQuestions.failureStays)
        #expect(questions.changes(after: now).contains(back))
        #expect(questions.shown(at: back) == .question(prompt("a"), failed: false))
        questions.finished("a", .saved("OK"), at: now.addingTimeInterval(700))
        #expect(questions.shown(at: now.addingTimeInterval(800)) == nil)
    }

    @Test func aQuestionLeavesWhenItsTimeIsOver() {
        let questions = questions(prompt("a", closes: 60))
        #expect(questions.changes(after: now) == [now.addingTimeInterval(60)])
        #expect(questions.shown(at: now) != nil)
        #expect(questions.shown(at: now.addingTimeInterval(60)) == nil)
    }

    @Test func aQuestionWithMoreAnswersWaitsInTheApp() {
        #expect(questions(prompt("a", answers: 5), prompt("b")).shown(at: now) == .question(prompt("b"), failed: false))
        #expect(questions(prompt("a", answers: 1)).shown(at: now) == nil)
    }

    @Test func anAnswerInTheAppLeavesNothingToTell() {
        var questions = questions(prompt("a"))
        questions.answeredElsewhere("a")
        #expect(questions.shown(at: now) == nil)
    }

    @Test(arguments: ["2027-01-15T08:00:00Z", "2027-01-15T08:00:00.123456Z", "2027-01-15T10:00:00+02:00"])
    func theServersTimeIsRead(text: String) throws {
        let json = #"{"prompt_id":"a","title":"t","options":[],"expires_at":"\#(text)"}"#
        let date = try #require(try JSONDecoder().decode(OpenPrompt.self, from: Data(json.utf8)).expiresAt)
        #expect(abs(date.timeIntervalSince(now)) < 1)
    }

    @Test func theWidgetAnswersInItsOwnNameAndTriesTwice() async throws {
        let sent = Mutex<[URLRequest]>([])
        var client = PromptClient(fetch: { request in sent.withLock { $0.append(request) }; return (Data(), 503) }, sleep: { _ in })
        client.pauses = [.seconds(1)]
        let connection = WidgetConnection(endpoint: try #require(URL(string: "https://example.test")), key: "k")
        #expect(await client.answer("ok", to: UUID().uuidString, from: .widget, connection) == .failed)
        let requests = sent.withLock { $0 }
        #expect(requests.count == 2)
        let body = try JSONDecoder().decode([String: String].self, from: #require(requests.first?.httpBody))
        #expect(body == ["answer": "ok", "channel": "ios_widget"])
    }

    // MARK: Store

    private static let promptID = "11111111-1111-4111-8111-111111111111"

    private func account(_ key: String) -> WidgetConnection {
        WidgetConnection(endpoint: URL(string: "https://example.test")!, key: key)
    }

    /// Runs with a store of its own, where account "a" has one open question.
    private func withStore(_ body: (WidgetStore) async throws -> Void) async throws {
        let store = WidgetStore(space: "-test-\(UUID().uuidString)")
        #expect(store.isViewOnly == nil && !store.mayAnswer(account("a")))
        store.setConnection(account("a"))
        store.setViewOnly(false)
        store.updateQuestions(for: account("a")) { $0.received([prompt(Self.promptID, closes: 86400 * 3650)]) }
        try await body(store)
        store.setConnection(nil)
        UserDefaults(suiteName: WidgetStore.group)?.removeObject(forKey: "viewOnly" + store.space)
    }

    private final class Counter: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    private final class Statuses: Sendable {
        private let left: Mutex<[Int]>
        init(_ statuses: [Int]) { left = Mutex(statuses) }
        func next() -> Int { left.withLock { $0.removeFirst() } }
    }

    private func client(_ statuses: [Int], sent: Counter? = nil, during: @escaping @Sendable () -> Void = {}) -> PromptClient {
        let left = Statuses(statuses)
        return PromptClient(fetch: { _ in
            sent?.add()
            during()
            return (Data(#"{"answer":"ok"}"#.utf8), left.next())
        }, sleep: { _ in })
    }

    @Test func aSavedAnswerIsShownAndThenTheOrdinaryView() async throws {
        try await withStore { store in
            let now = now
            await store.answer("ok", to: Self.promptID, client: client([200]), now: { now })
            #expect(store.questions().shown(at: now) == .saved("OK"))
            // A second tap before iOS has replaced the buttons changes nothing.
            let sent = Counter()
            await store.answer("ok", to: Self.promptID, client: client([503, 503], sent: sent), now: { now })
            #expect(sent.value == 0)
            #expect(store.questions().shown(at: now) == .saved("OK"))
            #expect(store.questions().shown(at: now.addingTimeInterval(WidgetQuestions.resultStays)) == nil)
        }
    }

    @Test(arguments: [([409], false), ([401], true), ([503, 503], true)])
    func otherOutcomesAreKept(statuses: [Int], failed: Bool) async throws {
        try await withStore { store in
            let now = now
            await store.answer("ok", to: Self.promptID, client: client(statuses), now: { now })
            let expected: WidgetQuestions.Shown = failed ? .question(try #require(store.questions().open.first), failed: true) : .closed
            #expect(store.questions().shown(at: now) == expected)
        }
    }

    @Test func aButtonOfThePreviousAccountSendsNothing() async throws {
        try await withStore { store in
            store.setConnection(account("b"))
            let sent = Counter()
            await store.answer("ok", to: Self.promptID, client: client([200], sent: sent))
            #expect(sent.value == 0)
            #expect(store.questions() == WidgetQuestions())
        }
    }

    @Test func anAccountThatChangesDuringTheAnswerKeepsNothingOfIt() async throws {
        try await withStore { store in
            let other = account("b")
            await store.answer("ok", to: Self.promptID, client: client([200]) { store.setConnection(other) })
            #expect(store.questions() == WidgetQuestions())
        }
    }

    @Test func viewOnlyStopsTheSecondAttemptAndHidesTheQuestion() async throws {
        try await withStore { store in
            let sent = Counter()
            await store.answer("ok", to: Self.promptID, client: client([503, 200], sent: sent) { store.setViewOnly(true) })
            #expect(sent.value == 1)
            #expect(store.questions() == WidgetQuestions())
            await store.loadQuestions(client([200], sent: sent))
            #expect(sent.value == 1)
        }
    }
}
