import SwiftUI
import UIKit
import Charts

// MARK: - Hex parsing

extension UIColor {
    /// Parse a hex color string. Accepts only 6-char (RRGGBB) or 8-char
    /// (RRGGBBAA) hex; CSS shorthand (3-char #RGB) and other lengths fail
    /// fast in DEBUG builds and fall through to opaque black in Release so
    /// a typo doesn't crash users in the wild. Leading `#` and other
    /// non-alphanumerics are stripped before validation.
    convenience init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard hex.count == 6 || hex.count == 8 else {
            assertionFailure("UIColor(hex:) requires 6- or 8-char hex; got \(hex.count) chars: \"\(hex)\"")
            self.init(red: 0, green: 0, blue: 0, alpha: 1)
            return
        }
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b, a: CGFloat
        if hex.count == 8 {
            r = CGFloat((int >> 24) & 0xFF) / 255
            g = CGFloat((int >> 16) & 0xFF) / 255
            b = CGFloat((int >> 8)  & 0xFF) / 255
            a = CGFloat( int        & 0xFF) / 255
        } else {
            r = CGFloat((int >> 16) & 0xFF) / 255
            g = CGFloat((int >> 8)  & 0xFF) / 255
            b = CGFloat( int        & 0xFF) / 255
            a = 1.0
        }
        self.init(red: r, green: g, blue: b, alpha: a)
    }
}

extension Color {
    init(hex: String) { self.init(uiColor: UIColor(hex: hex)) }
}

// MARK: - Dynamic color helper

private func dsDynamic(light: UIColor, dark: UIColor) -> Color {
    Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark ? dark : light
    })
}

private func dsDynamic(lightHex: String, darkHex: String) -> Color {
    dsDynamic(light: UIColor(hex: lightHex), dark: UIColor(hex: darkHex))
}

// MARK: - Colors (mirror of dzarlax design-system tokens, light + dark)

extension Color {
    // Backgrounds
    static let dsBackground = dsDynamic(lightHex: "#FCFAF7", darkHex: "#1A1D21")
    static let dsSurface    = dsDynamic(lightHex: "#FFFFFF", darkHex: "#22252A")
    static let dsSurface2   = dsDynamic(lightHex: "#E8E6E3", darkHex: "#2A2D32")
    // Elevated surface — for sheets, popovers, layered cards over dsSurface
    static let dsSurface3   = dsDynamic(lightHex: "#DCDAD7", darkHex: "#33363B")

    // Text
    static let dsText = dsDynamic(lightHex: "#1A1A1E", darkHex: "#F5F5F5")
    static let dsTextSecondary = dsDynamic(
        light: UIColor(hex: "#1A1A1E").withAlphaComponent(0.7),
        dark:  UIColor(hex: "#F5F5F5").withAlphaComponent(0.7)
    )
    // 0.65 / 0.6 keep small tertiary text at 4.5:1 or better on the
    // light and dark surfaces (0.5 measured 3.3:1 on white).
    static let dsTextTertiary = dsDynamic(
        light: UIColor(hex: "#1A1A1E").withAlphaComponent(0.65),
        dark:  UIColor(hex: "#F5F5F5").withAlphaComponent(0.6)
    )

    // Accent — graphite on light, off-white on dark (CSS --accent inverted)
    static let dsAccent = dsDynamic(lightHex: "#18181B", darkHex: "#F5F5F5")
    // Foreground that reads on dsAccent (i.e. inverse of accent)
    static let dsAccentForeground = dsDynamic(lightHex: "#FFFFFF", darkHex: "#1A1A1E")

    // Controls — intentionally separate from accent foreground: metric toggles
    // stay legible on saturated colors, while neutral toggles invert on accent.
    static let dsControlThumb = dsDynamic(lightHex: "#FFFFFF", darkHex: "#F5F5F5")
    static let dsControlThumbShadow = dsDynamic(
        light: UIColor.black.withAlphaComponent(0.15),
        dark: UIColor.black.withAlphaComponent(0.28)
    )

    // Borders
    static let dsBorder = dsDynamic(
        light: UIColor.black.withAlphaComponent(0.08),
        dark:  UIColor.white.withAlphaComponent(0.08)
    )
    static let dsBorderHover = dsDynamic(
        light: UIColor.black.withAlphaComponent(0.12),
        dark:  UIColor.white.withAlphaComponent(0.12)
    )

    // Status — foreground brightened on dark for readability;
    // bg uses translucent tint on dark to avoid neon pastels.
    static let dsGood = dsDynamic(lightHex: "#16a34a", darkHex: "#22c55e")
    static let dsGoodBg = dsDynamic(
        light: UIColor(hex: "#f0fdf4"),
        dark:  UIColor(red: 22/255, green: 163/255, blue: 74/255, alpha: 0.15)
    )
    static let dsWarn = dsDynamic(lightHex: "#d97706", darkHex: "#f59e0b")
    static let dsWarnBg = dsDynamic(
        light: UIColor(hex: "#fffbeb"),
        dark:  UIColor(red: 217/255, green: 119/255, blue: 6/255, alpha: 0.15)
    )
    static let dsDanger = dsDynamic(lightHex: "#dc2626", darkHex: "#ef4444")
    static let dsDangerBg = dsDynamic(
        light: UIColor(hex: "#fef2f2"),
        dark:  UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 0.15)
    )

    // Text-safe status colours. The fills above are for icons, bars and
    // chips; as caption text they measure about 3.1:1. These reach 4.5:1 on
    // white, the Horizon surfaces and their own tinted backgrounds.
    static let dsGoodText = dsDynamic(lightHex: "#15803d", darkHex: "#22c55e")
    static let dsWarnText = dsDynamic(lightHex: "#b45309", darkHex: "#f59e0b")
    static let dsDangerText = dsDynamic(lightHex: "#b91c1c", darkHex: "#fca5a5")

    // Health categories — slightly brightened on dark so they read on #1A1D21
    static let dsHeart    = dsDynamic(lightHex: "#e11d48", darkHex: "#fb7185")
    static let dsActivity = dsDynamic(lightHex: "#059669", darkHex: "#34d399")
    static let dsSleep    = dsDynamic(lightHex: "#7c3aed", darkHex: "#a78bfa")
    /// Primary score colour for the light, scenic Today surface.
    static let dsReadiness = dsDynamic(lightHex: "#5B5AC8", darkHex: "#AAA7FF")
    // Intentionally night-specific surfaces for the Sleep experience.
    static let dsSleepNightBackground = dsDynamic(lightHex: "#071126", darkHex: "#071126")
    static let dsSleepNightTop = dsDynamic(lightHex: "#13265A", darkHex: "#13265A")
    static let dsSleepNightSurface = dsDynamic(lightHex: "#142244", darkHex: "#142244")
    static let dsSleepNightBorder = dsDynamic(
        light: UIColor.white.withAlphaComponent(0.12),
        dark: UIColor.white.withAlphaComponent(0.12)
    )
    static let dsSleepNightText = dsDynamic(lightHex: "#F4F6FF", darkHex: "#F4F6FF")
    static let dsSleepNightTextSecondary = dsDynamic(
        light: UIColor(hex: "#F4F6FF").withAlphaComponent(0.68),
        dark: UIColor(hex: "#F4F6FF").withAlphaComponent(0.68)
    )
    static let dsCardio   = dsDynamic(lightHex: "#0284c7", darkHex: "#38bdf8")
    // Chart band for `sleep_unspecified` — coarse asleep time from sources
    // without stage tracking. Neutral grey-blue, deliberately muted so it
    // reads as "not classified" next to the saturated stage colours.
    // Mirrors `#9ba3b0` from health_dashboard PR #74.
    static let dsSleepUnspecified = dsDynamic(lightHex: "#9ba3b0", darkHex: "#5b6378")
    /// Fixed sleep-stage hues. They must not inherit the page accent: a stage
    /// keeps the same meaning in the nightly structure and historical chart.
    static let dsSleepStageCore = dsDynamic(lightHex: "#AFA6F4", darkHex: "#AFA6F4")
    static let dsSleepStageAwake = dsDynamic(lightHex: "#F2B45B", darkHex: "#F2B45B")
}

// MARK: - Scenic dashboard materials

extension Color {
    // Fixed materials retain the same lighting and domain identity in both themes.
    static let dsDashboardBackground = dsDynamic(lightHex: "#F5F6F8", darkHex: "#1D2025")
    static let dsRingShellLight = dsDynamic(lightHex: "#596271", darkHex: "#596271")
    static let dsRingShellMid = dsDynamic(lightHex: "#3C4452", darkHex: "#3C4452")
    static let dsRingShellDark = dsDynamic(lightHex: "#232A34", darkHex: "#232A34")
    static let dsRingCenterLight = dsDynamic(lightHex: "#464E5C", darkHex: "#464E5C")
    static let dsRingCenterDark = dsDynamic(lightHex: "#343B48", darkHex: "#343B48")
    static let dsRingGroove = dsDynamic(lightHex: "#161C26", darkHex: "#161C26")
    static let dsRingHighlight = dsDynamic(lightHex: "#697384", darkHex: "#697384")
    static let dsRingText = dsDynamic(lightHex: "#F6F7FC", darkHex: "#F6F7FC")
    static let dsRingTextSecondary = dsDynamic(lightHex: "#BDC5D3", darkHex: "#BDC5D3")
    static let dsRingSleepStart = dsDynamic(lightHex: "#7956E5", darkHex: "#7956E5")
    static let dsRingSleepEnd = dsDynamic(lightHex: "#B9D6FF", darkHex: "#B9D6FF")
    static let dsRingRecoveryStart = dsDynamic(lightHex: "#8DA63A", darkHex: "#8DA63A")
    static let dsRingRecoveryEnd = dsDynamic(lightHex: "#DAF675", darkHex: "#DAF675")
    static let dsRingEnergyStart = dsDynamic(lightHex: "#C28C35", darkHex: "#C28C35")
    static let dsRingEnergyEnd = dsDynamic(lightHex: "#FFE7A0", darkHex: "#FFE7A0")
    static let dsRingActivityStart = dsDynamic(lightHex: "#218871", darkHex: "#218871")
    static let dsRingActivityEnd = dsDynamic(lightHex: "#82E8C2", darkHex: "#82E8C2")
    static let dsRingCardioStart = dsDynamic(lightHex: "#B75E79", darkHex: "#B75E79")
    static let dsRingCardioEnd = dsDynamic(lightHex: "#FFB4CA", darkHex: "#FFB4CA")
    static let dsRecovery = dsDynamic(lightHex: "#5C741E", darkHex: "#DAF675")
}

// MARK: - Horizon colors (generated canonical declarations)

extension Color {
    // Horizon
    static let dsHorizonBackground = dsDynamic(lightHex: "#FCFAF7", darkHex: "#1D222B")
    static let dsHorizonSurface = dsDynamic(lightHex: "#FFFFFF", darkHex: "#2B3141")
    static let dsHorizonSurfaceTint = dsDynamic(lightHex: "#F3EEF9", darkHex: "#343A50")
    static let dsHorizonText = dsDynamic(lightHex: "#232633", darkHex: "#F5F3FC")
    static let dsHorizonTextSecondary = dsDynamic(lightHex: "#5A6170", darkHex: "#C2C6D5")
    static let dsHorizonAccent = dsDynamic(lightHex: "#7754C9", darkHex: "#B5A6FF")
    static let dsHorizonGaugeCenter = dsDynamic(lightHex: "#F6F3FA", darkHex: "#242B3C")
    static let dsHorizonGaugeTrack = dsDynamic(lightHex: "#ECE8F2", darkHex: "#444B62")
    static let dsHorizonBorder = dsDynamic(lightHex: "#D8D3E1", darkHex: "#697187")
    static let dsHorizonVeil = dsDynamic(
        light: UIColor(hex: "#FCFAF7").withAlphaComponent(0.72),
        dark:  UIColor(hex: "#1D222B").withAlphaComponent(0.68)
    )
    static let dsHorizonGaugeGlow = dsDynamic(
        light: UIColor(hex: "#7754C9").withAlphaComponent(0.0),
        dark:  UIColor(hex: "#B5A6FF").withAlphaComponent(0.15)
    )
    static let dsHorizonEnergyStart = dsDynamic(lightHex: "#986413", darkHex: "#D7AE55")
    static let dsHorizonEnergyEnd = dsDynamic(lightHex: "#AE751C", darkHex: "#F4D88E")
    static let dsHorizonRecoveryStart = dsDynamic(lightHex: "#52732B", darkHex: "#ACC954")
    static let dsHorizonRecoveryEnd = dsDynamic(lightHex: "#6A8434", darkHex: "#D2E89B")
    static let dsHorizonSleepStart = dsDynamic(lightHex: "#7042C2", darkHex: "#A38AF1")
    static let dsHorizonSleepEnd = dsDynamic(lightHex: "#8A65D0", darkHex: "#C7BEFF")
    static let dsHorizonActivityStart = dsDynamic(lightHex: "#1C7963", darkHex: "#61C7A9")
    static let dsHorizonActivityEnd = dsDynamic(lightHex: "#318C75", darkHex: "#95E2CC")
    static let dsHorizonCardioStart = dsDynamic(lightHex: "#AB4465", darkHex: "#E58BA7")
    static let dsHorizonCardioEnd = dsDynamic(lightHex: "#C05475", darkHex: "#FFB4CA")

}

// MARK: - Typography

extension Font {
    // Headings — one rounded system family keeps the visual language while
    // allowing Dynamic Type to scale the hierarchy.
    static let dsTitle    = Font.system(.largeTitle, design: .rounded)
    static let dsHeading  = Font.system(.title2, design: .rounded)
    static let dsSubhead  = Font.system(.headline, design: .rounded)

    // Body — SF Pro text styles, scaled by the user's accessibility setting.
    static let dsBody     = Font.system(.body)
    static let dsBodySm   = Font.system(.callout)
    static let dsCaption  = Font.system(.footnote)
    static let dsMono     = Font.system(.footnote, design: .monospaced)
}

// MARK: - Radius & Spacing

extension CGFloat {
    static let dsRadius: CGFloat   = 8
    static let dsRadiusLg: CGFloat = 12
    /// Large, calm corners for primary Bevel surfaces such as the Today hero.
    static let dsRadiusHero: CGFloat = 28
    /// Rounded corners for cards that sit above the page surface.
    static let dsRadiusElevatedCard: CGFloat = 20
    /// Soft shadow blur for a card raised one level above its parent surface.
    static let dsElevationCard: CGFloat = 10
    /// Slightly stronger shadow blur for a primary hero surface.
    static let dsElevationHero: CGFloat = 18
    static let dsElevationOffset: CGFloat = 6
    static let dsSpacingXs: CGFloat = 4
    static let dsSpacingSm: CGFloat = 8
    static let dsSpacing: CGFloat   = 16
    static let dsSpacingLg: CGFloat = 24
    static let dsSpacingXl: CGFloat = 32
    /// iOS 26's floating tab bar intentionally overlays scroll content. Keep
    /// the final row/action above it rather than relying on the system fade.
    static let dsTabBarClearance: CGFloat = 76
}

private struct TabBarPadding: ViewModifier {
    @Environment(\.tabBarPlacement) private var placement

    func body(content: Content) -> some View {
        content.padding(.bottom, placement == .topBar || placement == .sidebar ? .dsSpacing : .dsTabBarClearance)
    }
}

extension View {
    func dsTabBarPadding() -> some View { modifier(TabBarPadding()) }
}

// MARK: - Quiet Bevel

extension Color {
    /// Opaque base and highlight for the gradient-only hero fallback.
    static let dsHeroSurface = dsDynamic(lightHex: "#5965D9", darkHex: "#303B8C")
    static let dsHeroHighlight = dsDynamic(lightHex: "#95A2EE", darkHex: "#5869BD")

    /// Use these for text that appears over `DSHeroVeil`, including an image-backed hero.
    static let dsHeroForeground = dsDynamic(lightHex: "#FFFFFF", darkHex: "#F8F8FC")
    static let dsHeroForegroundSecondary = dsDynamic(
        light: UIColor.white.withAlphaComponent(0.78),
        dark: UIColor.white.withAlphaComponent(0.76)
    )

    /// A dark adaptive veil keeps hero content readable over either a gradient or future scenery.
    static let dsHeroVeil = dsDynamic(
        light: UIColor.black.withAlphaComponent(0.24),
        dark: UIColor.black.withAlphaComponent(0.38)
    )
    static let dsHeroVeilStrong = dsDynamic(
        light: UIColor.black.withAlphaComponent(0.60),
        dark: UIColor.black.withAlphaComponent(0.70)
    )

    static let dsElevatedSurface = dsDynamic(lightHex: "#FFFFFF", darkHex: "#292D34")
    static let dsElevatedBorder = dsDynamic(
        light: UIColor.white.withAlphaComponent(0.72),
        dark: UIColor.white.withAlphaComponent(0.12)
    )
    static let dsElevatedShadow = dsDynamic(
        light: UIColor.black.withAlphaComponent(0.14),
        dark: UIColor.black.withAlphaComponent(0.32)
    )
}

/// Selects the backing treatment for a Quiet Bevel hero.
/// Use `.scenic` only when the caller already provides an image or other decorative backing.
enum DSHeroBackdrop {
    case gradient
    case scenic
}

/// The gradient-only fallback for a primary hero. It intentionally needs no image asset.
struct DSHeroGradient: View {
    var body: some View {
        LinearGradient(
            colors: [.dsHeroHighlight, .dsHeroSurface],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

/// Apply above a scenic backing to preserve contrast before placing hero content on top.
struct DSHeroVeil: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [.dsHeroVeil, .dsHeroVeilStrong],
                startPoint: .top,
                endPoint: .bottom
            )
            Rectangle()
                .fill(.thinMaterial)
                .opacity(0.18)
        }
    }
}

/// A light wash for the selected scenic Today direction. Unlike `DSHeroVeil`,
/// it preserves the morning scene and keeps dark score text legible.
struct DSMorningHeroVeil: View {
    var body: some View {
        LinearGradient(
            colors: [
                Color.dsSurface.opacity(0.10),
                Color.dsSurface.opacity(0.42),
                Color.dsSurface.opacity(0.78)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Styles a primary hero. The default is self-contained and gradient-only;
/// `.scenic` retains an already-supplied backdrop while adding the same safe veil.
struct DSHeroContainer: ViewModifier {
    let backdrop: DSHeroBackdrop

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Color.dsHeroForeground)
            .background {
                ZStack {
                    if backdrop == .gradient {
                        DSHeroGradient()
                    }
                    DSHeroVeil()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: .dsRadiusHero, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: .dsRadiusHero, style: .continuous)
                    .stroke(Color.dsElevatedBorder, lineWidth: 1)
            }
            .shadow(color: .dsElevatedShadow, radius: .dsElevationHero, y: .dsElevationOffset)
    }
}

/// The standard material card for narrative and supporting content that deserves elevation.
/// Keep `dsCard()` for regular, flat dashboard cards.
struct DSElevatedCard: ViewModifier {
    func body(content: Content) -> some View {
        content.horizonSurface()
    }
}

/// Opaque tonal materials stay legible over scenery without a live blur pass.
struct DSHorizonSurface: ViewModifier {
    var tinted = false
    var cornerRadius: CGFloat = 20
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency {
                    Color.dsHorizonSurface
                } else {
                    LinearGradient(
                        colors: [tinted ? .dsHorizonSurfaceTint : .dsHorizonSurface,
                                 .dsHorizonSurface],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.dsHorizonTextSecondary, lineWidth: 1)
                }
            }
    }
}

extension View {
    func horizonSurface(tinted: Bool = false, cornerRadius: CGFloat = 20) -> some View {
        modifier(DSHorizonSurface(tinted: tinted, cornerRadius: cornerRadius))
    }
    /// Wrap readiness/headline content in the primary Quiet Bevel hero treatment.
    func dsHeroContainer(backdrop: DSHeroBackdrop = .gradient) -> some View {
        modifier(DSHeroContainer(backdrop: backdrop))
    }

    /// Raises a card above its parent surface with a restrained material and shadow.
    func dsElevatedCard() -> some View {
        modifier(DSElevatedCard())
    }

    /// Applies a metric-aware domain only when the chart policy supplies one.
    @ViewBuilder
    func dsChartYScale(domain: ClosedRange<Double>?) -> some View {
        if let domain {
            chartYScale(domain: domain)
        } else {
            self
        }
    }
}

/// One scaling policy for dashboard line charts. It avoids a misleading zero
/// baseline for a stable biomarker, but retains zero for accumulated values
/// such as steps and calories. The bounds are always shown on the chart, so a
/// compact scale never hides its actual magnitude.
enum DashboardChartScale {
    /// Server display bounds (`axis_min`/`axis_max`, health_dashboard #350).
    struct AxisHint: Hashable, Sendable {
        var min: Double?
        var max: Double?

        /// nil when the server sent neither bound.
        var nonEmpty: AxisHint? { min == nil && max == nil ? nil : self }
    }

    static func domain(for metric: String, values: [Double], isBar: Bool,
                       axis: AxisHint? = nil) -> ClosedRange<Double>? {
        guard !isBar, let minimum = values.min(), let maximum = values.max() else { return nil }

        // The server's bounds win when it sends both, e.g. SpO2 80-100 or
        // 0-100 for other percentages. An observed value outside them still
        // widens the scale, so nothing is ever clipped.
        if let lower = axis?.min, let upper = axis?.max, lower.isFinite, upper.isFinite, lower < upper {
            return (minimum < lower ? floor(minimum) : lower)...(maximum > upper ? ceil(maximum) : upper)
        }

        // Fallback for servers without bounds. Saturation is expressed as a percentage and is clinically read on
        // this conventional band; a zero baseline makes 94–98% unreadable.
        // Retain the conventional context but never clip an observed low value.
        if metric == "blood_oxygen_saturation" {
            return min(80, floor(minimum))...max(100, ceil(maximum))
        }

        let magnitude = max(abs(minimum), abs(maximum), 1)
        let observedSpan = maximum - minimum
        let targetSpan = max(observedSpan * 1.4, magnitude * 0.08)
        let step = niceStep(for: targetSpan / 4)
        var lower = floor((minimum - (targetSpan - observedSpan) / 2) / step) * step
        var upper = ceil((maximum + (targetSpan - observedSpan) / 2) / step) * step

        if lower == upper {
            lower -= step * 2
            upper += step * 2
        }
        if minimum >= 0 {
            lower = max(0, lower)
        }
        return lower...upper
    }

    private static func niceStep(for value: Double) -> Double {
        let base = pow(10, floor(log10(max(value, 0.000_001))))
        let normalized = value / base
        let multiplier: Double
        switch normalized {
        case ...1: multiplier = 1
        case ...2: multiplier = 2
        case ...5: multiplier = 5
        default: multiplier = 10
        }
        return multiplier * base
    }
}

// MARK: - Card modifier

struct DSCard: ViewModifier {
    func body(content: Content) -> some View {
        content.horizonSurface()
    }
}

/// A consistent quiet container for analytical details. It has the same
/// generous radius as dashboard surfaces, but no material/shadow competition
/// with the data drawn inside it.
struct DSDetailCard: ViewModifier {
    func body(content: Content) -> some View {
        content.horizonSurface()
    }
}

extension View {
    func dsCard() -> some View {
        modifier(DSCard())
    }

    func dsDetailCard() -> some View {
        modifier(DSDetailCard())
    }
}

// MARK: - Status badge

struct DSStatusBadge: View {
    enum Status { case good, warn, danger, neutral }

    /// Pre-built `Text` so callers can choose between iOS chrome
    /// localization (`Text("Some Key")` — looks up in xcstrings) and
    /// server-provided verbatim text (`Text(verbatim: serverLabel)` —
    /// rendered as-is). The two `init`s below cover both call sites
    /// without forcing callers to construct `Text` explicitly.
    private let text: Text
    let status: Status

    /// Localized via xcstrings. Use for iOS-side chrome strings.
    init(text: LocalizedStringKey, status: Status) {
        self.text = Text(text)
        self.status = status
    }

    /// Verbatim — server already localized the string per `report_lang`,
    /// so a second xcstrings lookup would re-translate it into the iOS
    /// UI locale and violate the content/chrome split (Codex review on
    /// PR #12).
    init(verbatim: String, status: Status) {
        self.text = Text(verbatim: verbatim)
        self.status = status
    }

    var body: some View {
        text
            .font(.dsCaption)
            .fontWeight(.medium)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(bgColor)
            .foregroundStyle(fgColor)
            .clipShape(Capsule())
    }

    private var bgColor: Color {
        switch status {
        case .good:    return .dsGoodBg
        case .warn:    return .dsWarnBg
        case .danger:  return .dsDangerBg
        case .neutral: return .dsSurface2
        }
    }

    private var fgColor: Color {
        switch status {
        case .good:    return .dsGoodText
        case .warn:    return .dsWarnText
        case .danger:  return .dsDangerText
        case .neutral: return .dsTextSecondary
        }
    }
}

// MARK: - Primary button style

/// A custom style does not dim itself, so both styles read `isEnabled`: a
/// disabled button gets a neutral fill and secondary text, and keeps a 44 pt
/// minimum target at every text size.
struct DSPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.dsBody.weight(.medium))
            .foregroundStyle(isEnabled ? Color.dsAccentForeground : Color.dsTextSecondary)
            .padding(.horizontal, .dsSpacingLg)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .background(isEnabled
                        ? Color.dsAccent.opacity(configuration.isPressed ? 0.8 : 1)
                        : Color.dsSurface2)
            .clipShape(RoundedRectangle(cornerRadius: .dsRadius))
            .contentShape(RoundedRectangle(cornerRadius: .dsRadius))
    }
}

struct DSSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.dsBody.weight(.medium))
            .foregroundStyle(isEnabled
                             ? Color.dsAccent.opacity(configuration.isPressed ? 0.5 : 1)
                             : Color.dsTextSecondary)
            .padding(.horizontal, .dsSpacingLg)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .background(Color.dsSurface2.opacity(configuration.isPressed || !isEnabled ? 0.5 : 1))
            .clipShape(RoundedRectangle(cornerRadius: .dsRadius))
            .contentShape(RoundedRectangle(cornerRadius: .dsRadius))
    }
}

// MARK: - Adaptive row

/// A leading label and a trailing value side by side. At accessibility text
/// sizes the two stack, so neither column wraps one syllable per line.
struct DSAdaptiveRow<Leading: View, Trailing: View>: View {
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat = .dsSpacing
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: .dsSpacingXs) {
                leading
                trailing
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: alignment, spacing: spacing) {
                leading
                Spacer(minLength: 0)
                trailing
            }
        }
    }
}
