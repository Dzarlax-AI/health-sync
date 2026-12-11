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
        let cases: [(String, String, UIUserInterfaceStyle, DynamicTypeSize, Range<Int>?)] = [
            ("en-light", "en", .light, .large, nil), ("ru-dark", "ru", .dark, .large, nil),
            ("sr-light", "sr", .light, .large, nil), ("en-dark", "en", .dark, .large, nil),
            ("en-accessibility-a", "en", .light, .accessibility3, 0..<3), ("en-accessibility-b", "en", .light, .accessibility3, 3..<6),
            ("en-accessibility-c", "en", .light, .accessibility3, 6..<10),
        ]
        for (name, lang, style, size, slice) in cases {
            let view = ScreenV2PreviewBody(lang: lang, slice: slice)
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
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            controller.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            // Tall pages are drawn in strips: one huge drawHierarchy can come out blank.
            let strip: CGFloat = 1600
            var index = 0
            var y: CGFloat = 0
            while y < height {
                let h = min(strip, height - y)
                let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: h), format: format).image { _ in
                    window.drawHierarchy(in: CGRect(x: 0, y: -y, width: width, height: height), afterScreenUpdates: true)
                }
                let suffix = height > strip ? "-\(index)" : ""
                try image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("v2-\(name)\(suffix).png"))
                index += 1
                y += strip
            }
        }
    }
}
