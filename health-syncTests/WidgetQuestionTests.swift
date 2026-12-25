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
        #expect(questions.shown(at: now.addingTimeInterval(600)) == .question(prompt("a"), failed: true))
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
}
