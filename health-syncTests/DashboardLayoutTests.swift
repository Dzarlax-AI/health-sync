import SwiftUI
import Testing
@testable import health_sync

@MainActor
struct DashboardLayoutTests {
    @Test func widthAndTypeDetermineColumns() {
        for width: CGFloat in [320, 390, 440, 600, 711] {
            let page = DashboardLayout(viewport: width, typeSize: .large)
            #expect(page.width == width - 32 && !page.twoColumns)
        }
        #expect(DashboardLayout(viewport: 0, typeSize: .large).width == 0)
        #expect(DashboardLayout(viewport: 712, typeSize: .xxxLarge).twoColumns)
        #expect(DashboardLayout(viewport: 1366, typeSize: .large).width == 960)
        for size in DynamicTypeSize.allCases where size.isAccessibilitySize {
            #expect(!DashboardLayout(viewport: 1366, typeSize: size).twoColumns)
        }
    }

    @Test func ringsKeepPhoneSizingAndStopGrowing() {
        #expect(DashboardLayout.ringSize(width: 200) == 76)
        #expect(DashboardLayout.ringSize(width: 360) == 104)
        #expect(DashboardLayout.ringSize(width: 960) == 160)
    }

    @Test func denseBlocksSpanThePage() {
        let common = ScreenBlockCommon(id: "fixture", title: nil, asOf: nil, state: .ready, action: nil)
        #expect(DashboardLayout.isCard(.stat(.init(common: common, valueText: "1", label: "A",
                                                caption: nil, badge: nil, asOf: nil))))
        #expect(!DashboardLayout.isCard(.ringRow(.init(common: common, items: []))))
        #expect(!DashboardLayout.isCard(.chartStacked(.init(common: common, unit: .count, series: [], points: [],
                                                           caption: nil, accessibilityLabel: nil))))
        #expect(!DashboardLayout.isCard(.comparison(.init(common: common, from: nil, to: nil, previousFrom: nil,
                                                         previousTo: nil, periodText: "", note: nil, rows: []))))
    }

    @Test func rowsPreserveOrderAndFillOddSlotsBeforeAndAfterDenseBlocks() {
        let frames = DashboardLayout.frames(width: 800, spacing: 16, cards: [true, true, true, false, true]) {
            index, _ in index == 0 ? 140 : 100
        }
        #expect(frames.map(\.width) == [392, 392, 800, 800, 800])
        #expect(frames.map(\.minX) == [0, 408, 0, 0, 0])
        #expect(frames.map(\.minY) == [0, 0, 156, 272, 388])
    }

    @Test func expandedCardIsMeasuredAgainAtFullWidth() {
        let frames = DashboardLayout.frames(width: 800, spacing: 16, cards: [true, true, true]) { index, width in
            index == 0 ? (width == 800 ? 200 : 400) : 100
        }
        #expect(frames.map(\.width) == [800, 392, 392])
        #expect(frames.map(\.minY) == [0, 216, 216])
    }
}
