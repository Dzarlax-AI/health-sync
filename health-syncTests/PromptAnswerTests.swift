import Foundation
import os
import Testing
import UserNotifications
@testable import health_sync

struct PromptAnswerTests {
    private static let id = "22222222-2222-4222-8222-222222222222"
    private let connection = WidgetConnection(endpoint: URL(string: "https://health.example.test/base")!, key: "test-key")
    private static let wake = OpenPrompt(id: id, kind: "prompt_wake_feedback", title: "It looks like you woke up at 07:40. Is that right?",
                                         options: ["confirmed", "earlier", "later", "returned_to_sleep"].map { .init(id: $0, label: $0) })
    private static let saved = Data(#"{"status":"saved","answer":"ok","answered_at":"2026-12-25T07:00:00Z","timing":"on_time","unread_count":3}"#.utf8)

    /// Answers the requests one by one with these statuses; nil is no connection.
    private final class Server: Sendable {
        let requests = OSAllocatedUnfairLock(initialState: [URLRequest]())
        let statuses: [Int?], body: Data
        init(_ statuses: [Int?], _ body: Data = PromptAnswerTests.saved) { (self.statuses, self.body) = (statuses, body) }

        var client: PromptClient {
            PromptClient(fetch: { request in
                let index = self.requests.withLock { $0.append(request); return $0.count - 1 }
                guard let status = self.statuses[index] else { throw URLError(.notConnectedToInternet) }
                return (self.body, status)
            }, sleep: { _ in })
        }
    }

    // MARK: Sending

    @Test func sendsTheAnswerAsTheServerExpectsIt() async throws {
        let server = Server([200])
        #expect(await server.client.answer("ok", to: Self.id, from: .notification, connection) == .saved(answer: "ok", unread: 3))
        let request = try #require(server.requests.withLock { $0.first })
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://health.example.test/base/api/prompts/\(Self.id)/answer")
        #expect(request.value(forHTTPHeaderField: "X-API-Key") == "test-key")
        #expect(request.value(forHTTPHeaderField: "X-Health-Inbox-Contract") == "2")
        #expect(try JSONDecoder().decode([String: String].self, from: #require(request.httpBody)) == ["answer": "ok", "channel": "ios_push"])
    }

    @Test(arguments: [
        ([nil, 503, 200], PromptClient.Outcome.saved(answer: "ok", unread: 3), 3),
        ([nil, nil, nil], .failed, 3), ([409], .closed, 1), ([404, 404, 404], .failed, 3), ([404, 200], .saved(answer: "ok", unread: 3), 2),
        ([401], .refused, 1), ([403], .refused, 1), ([400], .failed, 1), ([302], .failed, 1),
    ] as [([Int?], PromptClient.Outcome, Int)])
    func repeatsOnlyWhatMayHelp(statuses: [Int?], outcome: PromptClient.Outcome, count: Int) async {
        let server = Server(statuses)
        #expect(await server.client.answer("ok", to: Self.id, from: .app, connection) == outcome)
        #expect(server.requests.withLock { $0.count } == count)
    }

    @Test func aLoginPageIsNotASavedAnswer() async {
        #expect(await Server([200], Data("<html>".utf8)).client.answer("ok", to: Self.id, from: .app, connection) == .failed)
    }

    @Test func theIdOfAPushCannotChangeTheAddress() async {
        let server = Server([200])
        #expect(await server.client.answer("ok", to: "../../api/settings", from: .notification, connection) == .failed)
        #expect(server.requests.withLock { $0.isEmpty })
        #expect(PromptNotification.promptID(["prompt_id": "../x"]) == nil)
        #expect(PromptNotification.promptID(["prompt_id": Self.id]) == Self.id)
    }

    @Test func allAttemptsFitIntoTheTimeOfABackgroundAction() {
        let total = PromptClient.pauses.reduce(.seconds(PromptClient.timeout * Double(PromptClient.pauses.count + 1)), +)
        #expect(total <= .seconds(27))
    }

    @Test func readsTheOpenQuestions() async {
        let body = Data("""
        {"prompts":[{"prompt_id":"\(Self.id)","kind":"prompt_checkin","local_date":"2026-12-25","expires_at":"2026-12-25T10:00:00Z",
          "title":"How are you feeling this morning?","options":[{"id":"great","label":"Great"}]}],"unread_count":1}
        """.utf8)
        let server = Server([200], body)
        let prompts = await server.client.open(connection, language: "ru")
        #expect(prompts == [OpenPrompt(id: Self.id, kind: "prompt_checkin", title: "How are you feeling this morning?", options: [.init(id: "great", label: "Great")],
                                       expires: "2026-12-25T10:00:00Z")])
        #expect(server.requests.withLock { $0.first?.url?.query() } == "lang=ru")
        #expect(await Server([503]).client.open(connection) == nil)
    }

    // MARK: Notification

    @Test func answersAreButtonsThatDoNotOpenTheApp() throws {
        let categories = Dictionary(uniqueKeysWithValues: PromptNotification.categories().map { ($0.identifier, $0.actions) })
        let checkin = try #require(categories["CHECKIN_MORNING"]), wake = try #require(categories["WAKE_FEEDBACK"])
        #expect(checkin.compactMap { PromptNotification.answer(action: $0.identifier) } == ["great", "ok", "meh", "sick"])
        #expect(wake.compactMap { PromptNotification.answer(action: $0.identifier) } == ["confirmed", "earlier", "later", "returned_to_sleep"])
        #expect((checkin + wake).allSatisfy { !$0.options.contains(.foreground) })
        #expect(categories["PROMPT_OPEN"]?.map(\.identifier) == [PromptNotification.openAction])
        #expect(categories["PROMPT_OPEN"]?.first?.options.contains(.foreground) == true)
        #expect(PromptNotification.answer(action: PromptNotification.openAction) == nil)
        #expect(PromptNotification.answer(action: "prompt.answer.other") == nil)
    }

    @Test func theWakeTimeIsShownOnlyForTheSameOpenQuestion() {
        func text(_ prompt: OpenPrompt, _ id: String = Self.id) -> String? { PromptNotification.wakeText([prompt], promptID: id) }
        #expect(text(Self.wake) == Self.wake.title)
        #expect(text(Self.wake, Self.id.uppercased()) == Self.wake.title)
        #expect(text(Self.wake, UUID().uuidString) == nil)
        #expect(PromptNotification.wakeText([], promptID: Self.id) == nil)
        #expect(text(OpenPrompt(id: Self.id, kind: Self.wake.kind, title: "It looks like you woke up at %s.", options: Self.wake.options)) == nil, "no time")
        #expect(text(OpenPrompt(id: Self.id, kind: Self.wake.kind, title: Self.wake.title, options: Array(Self.wake.options.dropLast()))) == nil, "other options")
        #expect(text(OpenPrompt(id: Self.id, kind: "prompt_checkin", title: Self.wake.title, options: Self.wake.options)) == nil)
    }

    private func notified(_ statuses: [Int?], connection: WidgetConnection?, answer: String = "ok", isCurrent: Bool = true,
                          canAnswer: Bool = true) async -> (unread: Int?, shown: [UNNotificationContent]) {
        let content = UNMutableNotificationContent()
        content.body = Self.wake.title
        content.categoryIdentifier = "WAKE_FEEDBACK"
        content.userInfo = ["kind": "prompt_wake_feedback", "prompt_id": Self.id, "reg_id": "r"]
        let shown = OSAllocatedUnfairLock(uncheckedState: [UNNotificationContent]())
        let unread = await PromptNotification.send(answer, for: content, to: Self.id, connection: connection, client: Server(statuses).client, isCurrent: { _ in isCurrent }, canAnswer: { canAnswer }) { content, _ in
            shown.withLockUnchecked { $0.append(content) }
        }
        return (unread, shown.withLockUnchecked { $0 })
    }

    @Test func anUnsavedAnswerIsAskedAgainWithTheSameButtons() async throws {
        for (statuses, connection) in [([nil, nil, nil], connection), ([], nil)] as [([Int?], WidgetConnection?)] {
            let content = try #require(await notified(statuses, connection: connection).shown.first)
            #expect(content.body == Self.wake.title)
            #expect(content.categoryIdentifier == "WAKE_FEEDBACK")
            #expect(content.userInfo["reg_id"] as? String == "r", "the profile is checked again")
            #expect(PromptNotification.promptID(content.userInfo) == Self.id)
        }
    }

    @Test func aSavedAnswerIsQuietAndAClosedQuestionOffersNoButtons() async throws {
        let saved = await notified([200], connection: connection)
        #expect(saved.unread == 3)
        #expect(saved.shown.isEmpty)
        let closed = try #require(await notified([409], connection: connection).shown.first)
        #expect(closed.categoryIdentifier.isEmpty)
        #expect(closed.userInfo.isEmpty)
    }

    @Test func anAccountChangeMeanwhileShowsNothingOfTheOldAccount() async {
        for statuses in [[200], [409], [nil, nil, nil]] as [[Int?]] {
            let result = await notified(statuses, connection: connection, isCurrent: false)
            #expect(result.unread == nil)
            #expect(result.shown.isEmpty)
        }
    }

    @Test func nothingMoreIsSentAfterThePermissionIsGone() async {
        let server = Server([503, 200])
        let outcome = await server.client.asking { server.requests.withLock { $0.isEmpty } }
            .answer("ok", to: Self.id, from: .notification, connection)
        #expect(outcome == .failed)
        #expect(server.requests.withLock { $0.count } == 1)
    }

    @Test func viewOnlyOffersNoButtonsAgain() async throws {
        let content = try #require(await notified([], connection: connection, canAnswer: false).shown.first)
        #expect(content.categoryIdentifier.isEmpty)
        #expect(content.body == PromptNotification.refused().body)
    }

    @Test func anotherAnswerKeptByTheServerIsNamed() async throws {
        let result = await notified([200], connection: connection, answer: "sick")
        #expect(result.unread == 3)
        #expect(try #require(result.shown.first).body == PromptNotification.label("ok"))
    }

    @Test @MainActor func aPushOfAnotherProfileIsNotAnswered() {
        let push: [AnyHashable: Any] = ["kind": "prompt_checkin", "prompt_id": Self.id, "reg_id": "a"]
        #expect(PushRegistrationManager.promptToAnswer(userInfo: push, expectedBindingID: "a") == Self.id)
        #expect(PushRegistrationManager.promptToAnswer(userInfo: push, expectedBindingID: "b") == nil)
        #expect(PushRegistrationManager.promptToAnswer(userInfo: push, expectedBindingID: nil) == nil)
    }

    // MARK: Watch

    private let checkin = OpenPrompt(id: "A", kind: "prompt_checkin", title: "How?", options: [.init(id: "ok", label: "OK")])

    @Test func theWatchShowsOneQuestionAfterAnother() {
        var state = WatchQuestionState()
        state.received([checkin, Self.wake])
        #expect(state.row == .question(checkin))
        state.present(checkin)
        #expect(state.startSending() == true)
        #expect(state.startSending() == false, "one answer at a time")
        state.finished(checkin, saved: "OK")
        #expect(state.row == .saved("OK"))
        #expect(state.opened == nil)
        state.received([checkin, Self.wake])
        #expect(state.row == .saved("OK"), "a new reply does not hide the result")
        state.resultWasShown()
        #expect(state.row == .question(Self.wake), "an older reply does not bring the answered question back")
    }

    @Test func theWatchSaysThatAQuestionWasClosed() {
        var state = WatchQuestionState()
        state.received([checkin, Self.wake])
        _ = state.startSending()
        state.finished(checkin, saved: nil)
        #expect(state.row == .closed)
        state.received([Self.wake])
        #expect(state.row == .closed)
        state.resultWasShown()
        #expect(state.row == .question(Self.wake))
    }

    @Test func aFailureStaysOnTheQuestion() {
        var state = WatchQuestionState()
        state.received([checkin])
        state.present(checkin)
        _ = state.startSending()
        state.present(nil)
        state.failed(checkin)
        #expect(state.opened == checkin)
        #expect(state.sending == .failed)
        #expect(state.startSending() == true)
        state.failed(checkin)
        state.present(nil)
        #expect(state.sending == .idle)
        #expect(state.row == .question(checkin))
    }

    @Test func aNotificationOpensItsQuestionWhenItArrives() {
        var state = WatchQuestionState()
        state.request(Self.id)
        #expect(state.opened == nil)
        state.received([checkin, Self.wake])
        #expect(state.opened == Self.wake)
        state.received([checkin])
        #expect(state.opened == nil, "answered on another device")
        state.received([checkin, Self.wake])
        #expect(state.opened == nil, "asked for once")
        state.clear()
        #expect(state == WatchQuestionState())
    }

    @Test func theWatchKnowsWhenTheIPhoneIsViewOnly() {
        let account = WatchMessage.Account(connection)
        let state = WatchMessage.state(account, viewOnly: true)
        #expect(WatchMessage.Account(state) == account)
        #expect(WatchMessage.isViewOnly(state) == true)
        #expect(WatchMessage.isViewOnly(WatchMessage.state(account, viewOnly: false)) == false)
        #expect(WatchMessage.isViewOnly(account.message) == false, "an iPhone app without this field")
        #expect(WatchMessage.isViewOnly([:]) == nil)
    }
}
