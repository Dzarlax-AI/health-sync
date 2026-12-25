import UserNotifications

/// Notifications of the iPhone app on the watch. The system hands a button that
/// opens the app to the watch app; an answer usually goes to the iPhone app,
/// and is sent from here if it comes here. The server keeps the first answer.
final class WatchNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = WatchNotifications()

    /// The question to open; kept until the app has a screen to show it.
    var onOpen: ((String) -> Void)? { didSet { if let waiting, let onOpen { self.waiting = nil; onOpen(waiting) } } }
    private var waiting: String?

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(PromptNotification.categories())
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        guard let promptID = PromptNotification.promptID(content.userInfo) else { return completionHandler() }
        if let answer = PromptNotification.answer(action: response.actionIdentifier) {
            Task {
                defer { completionHandler() }
                // The app may have been started only for this button.
                await PhoneLink.shared.catchUp()
                guard !PhoneLink.isViewOnly else {
                    return await PromptNotification.post(PromptNotification.refused(), for: promptID)
                }
                _ = await PromptNotification.send(answer, for: content, to: promptID,
                                                  connection: WidgetStore.shared.connection().ready,
                                                  canAnswer: { !PhoneLink.isViewOnly },
                                                  onRefusedKey: { await PhoneLink.shared.ask(rejected: true) })
            }
            return
        }
        if [UNNotificationDefaultActionIdentifier, PromptNotification.openAction].contains(response.actionIdentifier) {
            if let onOpen { onOpen(promptID) } else { waiting = promptID }
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}
