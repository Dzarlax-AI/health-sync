import SwiftUI
import UIKit
import Testing
@testable import health_sync

/// Renders the v2 preview body to PNG files when `SCREENSHOT_DIR` is set
/// (`TEST_RUNNER_SCREENSHOT_DIR=… xcodebuild test`); a normal run skips it.
@MainActor
struct ScreenSnapshotRenderTests {
    @Test func renderV2Screens() throws {
        guard let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !dir.isEmpty else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let cases: [(String, String, UIUserInterfaceStyle, DynamicTypeSize)] = [
            ("en-light", "en", .light, .large), ("ru-dark", "ru", .dark, .large),
            ("sr-light", "sr", .light, .large), ("en-dark", "en", .dark, .large),
            ("en-accessibility", "en", .light, .accessibility3),
        ]
        for (name, lang, style, size) in cases {
            let view = ScreenV2PreviewBody(lang: lang)
                .frame(width: 390)
                .environment(\.locale, Locale(identifier: lang))
                .dynamicTypeSize(size)
                .background(Color.dsHorizonBackground)
            let controller = UIHostingController(rootView: view)
            controller.overrideUserInterfaceStyle = style
            let width: CGFloat = 390
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
            window.frame = CGRect(x: 0, y: 0, width: width, height: 844)
            window.rootViewController = controller
            window.overrideUserInterfaceStyle = style
            window.makeKeyAndVisible()
            let height = max(844, controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            window.frame = CGRect(x: 0, y: 0, width: width, height: height)
            controller.view.frame = window.bounds
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("v2-\(name).png"))
        }
    }
}
