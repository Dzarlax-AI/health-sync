import os

/// Debug trace of dashboard load lifecycles (start, cancel, finish, view
/// appear/disappear). Read with
/// `log stream --level debug --predicate 'subsystem == "health-sync" AND category == "load-trace"'`.
enum LoadTrace {
    private static let log = Logger(subsystem: "health-sync", category: "load-trace")

    static func event(_ message: String) {
        log.debug("\(message, privacy: .public)")
    }
}
