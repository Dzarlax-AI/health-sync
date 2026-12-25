import Foundation

/// What the watch shows of the open questions, without the network, so unit
/// tests cover it. `WatchQuestions` passes the events.
nonisolated struct WatchQuestionState: Equatable {
    enum Row: Equatable {
        case question(OpenPrompt)
        /// The answer the server keeps, shown for a moment.
        case saved(String)
        /// The question was closed before the answer came, shown for a moment too.
        case closed
    }

    enum Sending: Equatable { case idle, sending, failed }

    /// The line over the ring on "Today".
    private(set) var row: Row?
    /// The question on the screen with the options.
    private(set) var opened: OpenPrompt?
    private(set) var sending = Sending.idle

    private var open: [OpenPrompt] = []
    /// From a notification: opened as soon as the question is here.
    private var requested: String?
    /// Answered or closed here; an older reply of the server may still list them.
    private var done: Set<String> = []

    init(row: Row? = nil, opened: OpenPrompt? = nil, sending: Sending = .idle) {
        self.row = row
        self.opened = opened
        self.sending = sending
    }

    mutating func received(_ prompts: [OpenPrompt]) {
        open = prompts.filter { !done.contains($0.id) && !$0.options.isEmpty }
        show()
    }

    mutating func request(_ promptID: String) {
        requested = promptID
        show()
    }

    /// Nil: the person closed the screen.
    mutating func present(_ prompt: OpenPrompt?) {
        guard prompt != opened else { return }
        opened = prompt
        if sending == .failed { sending = .idle }
    }

    /// False while another answer is on its way.
    mutating func startSending() -> Bool {
        guard sending != .sending else { return false }
        sending = .sending
        return true
    }

    /// A failure is told on the question itself, also when its screen was closed.
    mutating func failed(_ prompt: OpenPrompt) {
        opened = prompt
        sending = .failed
    }

    /// `saved`: the words for the answer, nil for a question that is already closed.
    mutating func finished(_ prompt: OpenPrompt, saved: String?) {
        done.insert(prompt.id)
        open.removeAll { $0.id == prompt.id }
        if opened?.id == prompt.id { opened = nil }
        sending = .idle
        row = saved.map(Row.saved) ?? .closed
        show()
    }

    /// The result has been on the screen long enough.
    mutating func resultWasShown() {
        guard showsResult else { return }
        row = nil
        show()
    }

    /// Another account, signed out, or view only.
    mutating func clear() { self = WatchQuestionState() }

    private var showsResult: Bool {
        switch row {
        case .saved, .closed: true
        case .question, nil: false
        }
    }

    private mutating func show() {
        if let wanted = requested, let prompt = open.first(where: { $0.id.caseInsensitiveCompare(wanted) == .orderedSame }) {
            requested = nil
            present(prompt)
        }
        // Answered on another device while it was open here.
        if let opened, sending != .sending, !open.contains(where: { $0.id == opened.id }) { present(nil) }
        if showsResult { return }
        row = open.first.map(Row.question)
    }
}
