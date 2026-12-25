import Foundation
import Observation

/// Reads the open questions of the server and sends the answers.
@Observable @MainActor
final class WatchQuestions {
    private(set) var state = WatchQuestionState()
    var opened: OpenPrompt? {
        get { state.opened }
        set { state.present(newValue) }
    }

    @ObservationIgnored private var run = 0
    /// Changes only when everything is removed, unlike `run`.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var fixed = false
    private static let resultDuration: Duration = .seconds(4)

    init() {
        #if DEBUG
        if WatchFixture.current != nil {
            fixed = true
            state = WatchFixture.question ?? WatchQuestionState()
        }
        #endif
    }

    func load() async {
        guard !fixed else { return }
        run += 1
        let current = run
        guard !PhoneLink.isViewOnly else { return clear() }
        switch WidgetStore.shared.connection() {
        case .locked: return
        case .signedOut: clear()
        case .ready(let connection):
            let prompts = await PromptClient().open(connection)
            // Without an answer the question stays; sending will tell.
            guard current == run, let prompts, WidgetStore.shared.connection() == .ready(connection) else { return }
            state.received(prompts)
        }
    }

    func clear() {
        guard !fixed else { return }
        run += 1
        epoch += 1
        hiding?.cancel()
        state.clear()
    }

    /// The person opened the notification of this question.
    func request(_ promptID: String) { state.request(promptID) }

    func answer(_ option: OpenPrompt.Option, to prompt: OpenPrompt) async {
        guard !fixed else { return }
        guard !PhoneLink.isViewOnly else { return clear() }
        guard state.startSending() else { return }
        guard let connection = WidgetStore.shared.connection().ready else { return state.failed(prompt) }
        let current = epoch
        let client = PromptClient().asking { !PhoneLink.isViewOnly && WidgetStore.shared.isStill(connection) }
        let outcome = await client.answer(option.id, to: prompt.id, from: .app, connection)
        // Another account or view only meanwhile: `clear` has removed the question.
        guard current == epoch, WidgetStore.shared.isStill(connection) else { return }
        switch outcome {
        case .saved(let answer, _):
            state.finished(prompt, saved: prompt.options.first { $0.id == answer }?.label ?? option.label)
        case .closed: state.finished(prompt, saved: nil)
        case .refused:
            // As with the numbers: the iPhone may have a new key.
            PhoneLink.shared.ask(rejected: true)
            return state.failed(prompt)
        case .failed: return state.failed(prompt)
        }
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: Self.resultDuration)
            if !Task.isCancelled { state.resultWasShown() }
        }
    }
}
