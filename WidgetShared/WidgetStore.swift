import Foundation
import Security

nonisolated extension WidgetStore {
    /// Returns true when the connection changed. Another account, or none,
    /// removes the stored values of the previous one first.
    @discardableResult
    func setConnection(_ new: WidgetConnection?) -> Bool {
        let old = connection()
        if old == .locked || old == new.map(Connection.ready) ?? .signedOut { return false }
        clearContent()
        #if os(iOS)
        clearQuestions()
        setUploadPlan(nil)
        #endif
        guard let new, let data = try? JSONEncoder().encode(new) else {
            SecItemDelete(query as CFDictionary)
            return true
        }
        let attributes: [CFString: Any] = [kSecValueData: data,
                                         kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
        return true
    }

    private var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.group)?.appending(path: "widget\(space).json")
    }

    /// The stored answer with the account it belongs to: the app and the widget
    /// are two processes, so an answer may land after the account has changed.
    private struct Stored: Codable {
        let owner: String
        let answer: Data
    }

    func content() -> WidgetContent? {
        guard case .ready(let current) = connection(), let data = file.flatMap({ try? Data(contentsOf: $0) }),
              let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.owner == current.fingerprint else { return nil }
        return WidgetContent(response: stored.answer)
    }

    func saveContent(_ answer: Data, for connection: WidgetConnection) {
        guard let file, let data = try? JSONEncoder().encode(Stored(owner: connection.fingerprint, answer: answer)) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clearContent() { if let file { try? FileManager.default.removeItem(at: file) } }

    // MARK: Runs, for the hidden diagnostics screen

    /// How a run of the widget could read Apple Health.
    enum HealthRead: String, Codable, Sendable { case readable, locked, failed, notAsked }

    struct Run: Codable, Equatable, Sendable {
        let at: Date
        let health: HealthRead
        /// Readings the widget sent in this run.
        var sent: Int?
    }

    private var defaults: UserDefaults? { UserDefaults(suiteName: Self.group) }

    func runs() -> [Run] {
        defaults?.data(forKey: "runs").flatMap { try? JSONDecoder().decode([Run].self, from: $0) } ?? []
    }

    func record(_ run: Run) {
        let day = run.at.addingTimeInterval(-24 * 60 * 60)
        defaults?.set(try? JSONEncoder().encode(runs().filter { $0.at > day }.suffix(200) + [run]), forKey: "runs")
    }
}
