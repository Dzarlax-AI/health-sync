#if os(watchOS)
import SwiftUI

/// Gradients of the rings and the colours of the titles above the numbers.
enum WatchPalette {
    static let energy = [color(0xD7AE55), color(0xF4D88E)]
    static let recovery = [color(0xACC954), color(0xD2E89B)]
    static let sleep = [color(0xA38AF1), color(0xC7BEFF)]
    static let movement = [color(0x61C7A9), color(0x95E2CC)]
    /// The ring colours of the heart section in the app.
    static let heart = [color(0xE58BA7), color(0xFFB4CA)]
    static let track = color(0x2B3141)
    static let usual = color(0x6D7690)
    /// Behind the line with a question.
    static let question = color(0x231D38)
    static let warning = color(0xF59E0B)

    static func colors(_ metric: WatchMetric) -> [Color] {
        switch metric {
        case .energy: energy
        case .recovery: recovery
        case .sleep: sleep
        case .load, .steps, .exercise: movement
        case .pulse, .hrv, .oxygen: heart
        }
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
#endif
