import UserNotifications
import WidgetKit

/// Puts the wake time into the question about it. The push carries no health
/// data: the time comes from the person's own server. Without it the neutral
/// text and its one button stay.
nonisolated final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock = NSLock()
    private var deliver: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let content = request.content
        guard content.userInfo["kind"] as? String == PromptNotification.wakeKind,
              let promptID = PromptNotification.promptID(content.userInfo),
              let connection = WidgetStore.shared.connection().ready else { return contentHandler(content) }
        lock.withLock {
            deliver = contentHandler
            original = content
            work = Task {
                // The buttons are in the language of the device, so the text is too.
                let language = Bundle.main.preferredLocalizations.first.map { String($0.prefix(2)) }
                let prompts = await PromptClient().open(connection, language: language) ?? []
                // The account may have changed while the server was answering.
                self.finish(text: WidgetStore.shared.isStill(connection) ? PromptNotification.wakeText(prompts, promptID: promptID) : nil)
            }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        lock.withLock { work }?.cancel()
        finish(text: nil)
    }

    /// Only the first call delivers.
    private func finish(text: String?) {
        let (deliver, original) = lock.withLock {
            defer { self.deliver = nil }
            return (self.deliver, self.original)
        }
        guard let deliver, let original else { return }
        guard let text, let content = original.mutableCopy() as? UNMutableNotificationContent else { return deliver(original) }
        content.body = text
        content.categoryIdentifier = PromptNotification.Category.wake
        deliver(content)
        // The same question may stand in the widget. Apple does not say whether an
        // extension may ask for this; without it the widget comes to it by itself.
        WidgetCenter.shared.reloadAllTimelines()
    }
}
