import Foundation

/// Texts of the widget itself live in their own table, which both the app and
/// the widget carry.
nonisolated enum WidgetText {
    static func string(_ key: String.LocalizationValue) -> String { String(localized: key, table: "Widget") }
}
