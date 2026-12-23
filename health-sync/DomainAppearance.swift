import SwiftUI

/// Presentation only: domain colors never determine health status or scores.
enum DomainAppearance {
    case sleep, recovery, energy, cardio, activity

    init(key: String) {
        switch key {
        case "sleep": self = .sleep
        case "energy": self = .energy
        case "cardio": self = .cardio
        case "activity": self = .activity
        default: self = .recovery
        }
    }

    var accent: Color {
        switch self {
        case .sleep: .dsHorizonSleepStart
        case .recovery: .dsHorizonRecoveryStart
        case .energy: .dsHorizonEnergyStart
        case .activity: .dsHorizonActivityStart
        case .cardio: .dsHorizonCardioStart
        }
    }

    var ringColors: [Color] {
        switch self {
        case .sleep: [.dsHorizonSleepStart, .dsHorizonSleepEnd]
        case .recovery: [.dsHorizonRecoveryStart, .dsHorizonRecoveryEnd]
        case .energy: [.dsHorizonEnergyStart, .dsHorizonEnergyEnd]
        case .activity: [.dsHorizonActivityStart, .dsHorizonActivityEnd]
        case .cardio: [.dsHorizonCardioStart, .dsHorizonCardioEnd]
        }
    }

    var imageName: String {
        switch self {
        case .sleep, .cardio: "DomainNightHero"
        default: "TodayMorningHero"
        }
    }

    var icon: String {
        switch self {
        case .sleep: "moon.stars.fill"
        case .recovery: "heart.circle.fill"
        case .energy: "bolt.fill"
        case .activity: "figure.walk"
        case .cardio: "heart.fill"
        }
    }
}

struct DomainBackdrop: View {
    let appearance: DomainAppearance
    var body: some View {
        ZStack(alignment: .top) {
            Color.dsHorizonBackground
            DomainLandscape(appearance: appearance)
                .frame(height: 550)
        }
        .ignoresSafeArea()
    }
}

/// Asset appearance and semantic veils adapt together to the system theme.
struct DomainLandscape: View {
    let appearance: DomainAppearance
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { proxy in
            Image(appearance.imageName).resizable().scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                .overlay(Color.dsHorizonVeil)
                .overlay(Color.dsHorizonBackground.opacity(contrast == .increased ? 0.65 : 0))
                .overlay {
                    LinearGradient(stops: [
                        .init(color: .dsHorizonBackground.opacity(0), location: 0),
                        .init(color: .dsHorizonBackground.opacity(0.10), location: 0.38),
                        .init(color: .dsHorizonBackground, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct DomainHeroSurface: ViewModifier {
    let appearance: DomainAppearance
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
    }
}

struct DomainSurface: ViewModifier {
    let appearance: DomainAppearance
    func body(content: Content) -> some View {
        content.horizonSurface()
    }
}

extension View {
    /// Keep foreground below the system inset. The stationary page backdrop
    /// spans the whole window, avoiding a second, discontinuous landscape crop.
    /// Content dissolves over a short top edge instead of being cut hard
    /// under the floating back button; the clip keeps the status bar inset
    /// itself untouched, which a system scroll-edge material would repaint.
    /// The bottom stays open: content scrolls on under the floating tab bar.
    func domainScrollViewport(_ appearance: DomainAppearance) -> some View {
        scrollViewport(topFade: DomainScrollEdge.fadeHeight)
    }

    /// Cuts scrolled content at the top inset only. `clipped()` would also cut
    /// it above the tab bar and leave an empty strip around the bar.
    func scrollViewport(topFade: CGFloat = 0) -> some View {
        mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: topFade)
                Rectangle()
            }
            .padding(.bottom, -DomainScrollEdge.belowBottomInset)
        }
    }

    func domainSurface(_ appearance: DomainAppearance) -> some View {
        modifier(DomainSurface(appearance: appearance))
    }
    func domainHero(_ appearance: DomainAppearance) -> some View {
        modifier(DomainHeroSurface(appearance: appearance))
    }
}

enum DomainScrollEdge {
    /// Matches the pages' resting top padding, so nothing fades at rest.
    static let fadeHeight: CGFloat = .dsSpacing
    /// More than the tab bar and the home indicator take on any device.
    static let belowBottomInset: CGFloat = 200
}

struct DomainPageHeader: View {
    /// Nil on pushed pages, whose title is in the bar beside the back button.
    var title: String?
    var date: String?
    var body: some View {
        // Leading and large, as the Today header and the system large titles.
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title).font(.dsTitle.weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if let date, DisplayFormat.isoDay(date) != nil {
                Text(verbatim: DisplayFormat.day(date, style: .header))
                    .font(.dsBodySm).foregroundStyle(Color.dsHorizonText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Title of a pushed page, in the bar right after the back button.
struct DomainBarTitle: ToolbarContent {
    let title: String
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Text(verbatim: title)
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
                .lineLimit(1).minimumScaleFactor(0.7)
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

/// The raw value is never clamped; only the arc is bounded to its track.
struct DomainGauge: View {
    let value: String
    /// `Text` so server labels can be passed verbatim.
    let label: Text
    let fraction: Double?
    let appearance: DomainAppearance
    var size: CGFloat = 178
    var compact = false
    var showsCaption = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        label.font(.callout).fixedSize()
                        Spacer(minLength: 0)
                        accessibleValue.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        label.font(.callout).fixedSize(horizontal: false, vertical: true)
                        accessibleValue
                    }
                }
                .foregroundStyle(Color.dsHorizonText)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ring
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    private var accessibleValue: some View {
        Text(value).font(.system(.title2, design: .rounded).weight(.semibold))
            .monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }

    private var ring: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(Color.dsHorizonGaugeCenter.opacity(0.94))
                Circle().stroke(Color.dsHorizonGaugeTrack, lineWidth: size * 0.055)
                    .padding(size * 0.04)
                if let fraction, fraction.isFinite, fraction > 0 {
                    Circle().trim(from: 0, to: min(1, fraction))
                        .stroke(AngularGradient(colors: appearance.ringColors.reversed(),
                                                center: .center, startAngle: .degrees(0), endAngle: .degrees(360)),
                                style: StrokeStyle(lineWidth: size * 0.055, lineCap: .round))
                        .rotationEffect(.degrees(-90)).padding(size * 0.04)
                        .shadow(color: .dsHorizonGaugeGlow, radius: 5)
                }
                VStack(spacing: 2) {
                    Text(value).font(.system(size: size * 0.24, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundStyle(Color.dsHorizonText)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    if showsCaption && compact {
                        label.font(.caption2.weight(.medium))
                            .foregroundStyle(Color.dsHorizonTextSecondary).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.horizontal, size * 0.15)
            }
            .frame(width: size, height: size)
            if showsCaption && !compact {
                label.font(.body).foregroundStyle(Color.dsHorizonText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct DomainValueCard: View {
    /// `Text` so server labels can be passed verbatim.
    let title: Text
    let value: String
    let icon: String
    let appearance: DomainAppearance
    var note: String?
    /// Short day of an older value; nil for today's.
    var dateLabel: String?
    @Environment(\.cardHeaderHeight) private var headerHeight

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label { title } icon: { Image(systemName: icon) }
                .font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                // Report the title's own height so cards side by side can
                // give their header bands the height of the tallest title.
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: CardHeaderHeightKey.self, value: proxy.size.height)
                })
                .frame(minHeight: headerHeight, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(appearance.accent.opacity(0.07))
            VStack(alignment: .leading, spacing: 4) {
                Text(value).font(.system(.title2, design: .rounded).weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                if let dateLabel {
                    Text(verbatim: dateLabel).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                }
                if let note, !note.isEmpty {
                    Text(note).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            // Header bands share one height, so values line up right under
            // them; the spare row height goes below the value and note.
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .horizonSurface(cornerRadius: 18)
    }
}

extension DomainGauge {
    /// App chrome label from the string catalog.
    init(value: String, label: LocalizedStringKey, fraction: Double?, appearance: DomainAppearance,
         size: CGFloat = 178, compact: Bool = false, showsCaption: Bool = true) {
        self.init(value: value, label: Text(label), fraction: fraction, appearance: appearance,
                  size: size, compact: compact, showsCaption: showsCaption)
    }
}

extension DomainValueCard {
    /// App chrome title from the string catalog.
    init(title: LocalizedStringKey, value: String, icon: String, appearance: DomainAppearance, note: String? = nil) {
        self.init(title: Text(title), value: value, icon: icon, appearance: appearance, note: note)
    }
}

/// A grid whose cells in one row share the row's height, so cards and
/// buttons line up even when one label wraps. `LazyVGrid` sizes each cell
/// on its own; `Grid` stretches cells that accept a flexible height.
struct EqualHeightGrid<Item, ID: Hashable, Cell: View>: View {
    let items: [Item]
    let id: KeyPath<Item, ID>
    let columns: Int
    var spacing: CGFloat = .dsSpacingSm
    @ViewBuilder let cell: (Item) -> Cell

    var body: some View {
        let count = max(columns, 1)
        let rows = stride(from: 0, to: items.count, by: count).map { Array(items[$0..<min($0 + count, items.count)]) }
        Grid(alignment: .topLeading, horizontalSpacing: spacing, verticalSpacing: spacing) {
            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    ForEach(rows[index], id: id) { item in
                        cell(item).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    // Keep the last row's cells at full-row column widths.
                    ForEach(0..<(count - rows[index].count), id: \.self) { _ in
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }
        }
    }
}

/// The tallest card title among cards laid out side by side.
struct CardHeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension EnvironmentValues {
    /// Minimum height of a `DomainValueCard` header band; nil when cards
    /// stand alone or one per row.
    @Entry var cardHeaderHeight: CGFloat?
}

private struct EqualCardHeaders: ViewModifier {
    let enabled: Bool
    @State private var tallest: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .environment(\.cardHeaderHeight, enabled && tallest > 0 ? tallest : nil)
            .onPreferenceChange(CardHeaderHeightKey.self) { [binding = $tallest] height in
                binding.wrappedValue = height
            }
    }
}

extension View {
    /// Gives every `DomainValueCard` inside the same header-band height, so
    /// titles, values and notes line up across a row.
    func equalCardHeaders(_ enabled: Bool = true) -> some View {
        modifier(EqualCardHeaders(enabled: enabled))
    }
}
