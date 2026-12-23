import SwiftUI
import Testing
import UIKit
@testable import health_sync

/// Content must scroll on under the floating tab bar and stay cut under the status bar.
@MainActor
struct ScrollViewportTests {
    @Test func contentIsCutAtTheTopInsetAndGoesOnUnderTheBottomOne() async throws {
        let faded = try await render { AnyView($0.domainScrollViewport(.recovery)) }
        let plain = try await render { AnyView($0.scrollViewport()) }
        for image in [faded, plain] {
            #expect(try isRed(image, y: 30) == false) // under the status bar
            #expect(try isRed(image, y: 200))
            #expect(try isRed(image, y: 370)) // under the tab bar
        }
    }

    private static let size = CGSize(width: 200, height: 400)

    private func render(_ viewport: (AnyView) -> AnyView) async throws -> CGImage {
        let scroll = ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<20) { Color.red.frame(height: 100).id($0) }
                }
            }
            .scrollEdgeEffectHidden(true, for: .all)
            .onAppear { proxy.scrollTo(10, anchor: .center) }
        }
        let host = UIHostingController(rootView: ZStack { Color.blue.ignoresSafeArea(); viewport(AnyView(scroll)) })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.size)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.additionalSafeAreaInsets = UIEdgeInsets(top: max(0, 60 - window.safeAreaInsets.top), left: 0,
                                                     bottom: max(0, 80 - window.safeAreaInsets.bottom), right: 0)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: Self.size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        return try #require(image.cgImage)
    }

    private func isRed(_ image: CGImage, y: Int) throws -> Bool {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -100, y: y - image.height + 1, width: image.width, height: image.height))
        return pixel[0] > 180 && pixel[2] < 120
    }
}
