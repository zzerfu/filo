import AppKit
import FiloCore
import SwiftUI

// MARK: - Layout metrics

enum DesignTokens {
    static let headerHeight: CGFloat = 52
    static let tabBarHeight: CGFloat = 38
    static let liquidGlassTabBarHeight: CGFloat = 34
    static let tabBarTopPadding: CGFloat = 6
    static let tabBarBottomPadding: CGFloat = 4
    static let pathBarHeight: CGFloat = 34
    static let liquidGlassPathBarHeight: CGFloat = 30
    static let statusBarHeight: CGFloat = 34
    static let liquidGlassStatusBarHeight: CGFloat = 30
    static let floatingBottomPadding: CGFloat = 10
    static let toolbarBannerHeight: CGFloat = 30

    static let inspectorIdealWidth: CGFloat = 312
    static let inspectorMinWidth: CGFloat = 264
    static let inspectorMaxWidth: CGFloat = 440

    static let sidebarIdealWidth: CGFloat = 224
    static let sidebarMinWidth: CGFloat = 186
    static let sidebarMaxWidth: CGFloat = 300

    static let hairline = FiloTheme.hairline
    static let contentBackground = FiloTheme.surface
    static let liquidGlassContentBackground = Color(nsColor: .controlBackgroundColor)
    static let secondaryText = FiloTheme.textSecondary
    static let accent = FiloTheme.accent

    // Unified native spring curves for Q-elastic, silky motion across the workspace.
    static let springSilk = Animation.spring(duration: 0.34, bounce: 0.16)
    static let springSnappy = Animation.spring(duration: 0.24, bounce: 0.22)
    static let springBouncy = Animation.spring(duration: 0.38, bounce: 0.30)
    static let springJelly = Animation.spring(duration: 0.40, bounce: 0.38)
}

extension AppAppearanceMode {
    @MainActor
    func apply(to app: NSApplication? = nil) {
        let target = app ?? NSApp
        switch self {
        case .system:
            target?.appearance = nil
        case .light:
            target?.appearance = NSAppearance(named: .aqua)
        case .dark:
            target?.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

// MARK: - Theme (DuoGit calibrated palette, light & dark adaptive)

private func filoRGB(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1.0) -> NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

/// Resolves per appearance so surfaces, text and status tints follow light / dark automatically.
private func filoAdaptive(_ light: NSColor, _ dark: NSColor) -> NSColor {
    NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
    }
}

/// DuoGit-aligned neutral palette: calm app canvas (#f3f4f6 / #121316), clean elevated cards (#ffffff / #1b1c20),
/// whisper-thin hairlines, one clear blue accent (#2f6bff / #4c82ff), and soft status tints.
extension NSColor {
    // Surfaces (--bg-app, --bg-card, --bg-subtle, --bg-track, --bg-hover)
    static let filoCanvas = filoAdaptive(
        filoRGB(243.0 / 255.0, 244.0 / 255.0, 246.0 / 255.0),
        filoRGB(18.0 / 255.0, 19.0 / 255.0, 22.0 / 255.0)
    )
    static let filoSurface = filoAdaptive(
        filoRGB(1, 1, 1),
        filoRGB(27.0 / 255.0, 28.0 / 255.0, 32.0 / 255.0)
    )
    static let filoSurfaceSubtle = filoAdaptive(
        filoRGB(247.0 / 255.0, 248.0 / 255.0, 250.0 / 255.0),
        filoRGB(32.0 / 255.0, 33.0 / 255.0, 38.0 / 255.0)
    )
    static let filoTrack = filoAdaptive(
        filoRGB(236.0 / 255.0, 238.0 / 255.0, 241.0 / 255.0),
        filoRGB(38.0 / 255.0, 40.0 / 255.0, 45.0 / 255.0)
    )
    static let filoSurfaceHover = filoAdaptive(
        filoRGB(17.0 / 255.0, 24.0 / 255.0, 39.0 / 255.0, 0.045),
        filoRGB(1, 1, 1, 0.055)
    )

    // Borders (--border-card, --border-hairline, --border-control)
    static let filoBorderCard = filoAdaptive(
        filoRGB(17.0 / 255.0, 24.0 / 255.0, 39.0 / 255.0, 0.055),
        filoRGB(1, 1, 1, 0.065)
    )
    static let filoHairline = filoAdaptive(
        filoRGB(238.0 / 255.0, 240.0 / 255.0, 243.0 / 255.0),
        filoRGB(1, 1, 1, 0.07)
    )
    static let filoHairlineStrong = filoAdaptive(
        filoRGB(227.0 / 255.0, 230.0 / 255.0, 234.0 / 255.0),
        filoRGB(1, 1, 1, 0.12)
    )

    // Text (--text-primary, --text-secondary, --text-tertiary)
    static let filoTextPrimary = filoAdaptive(
        filoRGB(31.0 / 255.0, 35.0 / 255.0, 41.0 / 255.0),
        filoRGB(242.0 / 255.0, 243.0 / 255.0, 245.0 / 255.0)
    )
    static let filoTextSecondary = filoAdaptive(
        filoRGB(95.0 / 255.0, 102.0 / 255.0, 112.0 / 255.0),
        filoRGB(163.0 / 255.0, 168.0 / 255.0, 176.0 / 255.0)
    )
    static let filoTextTertiary = filoAdaptive(
        filoRGB(154.0 / 255.0, 161.0 / 255.0, 171.0 / 255.0),
        filoRGB(109.0 / 255.0, 114.0 / 255.0, 122.0 / 255.0)
    )

    // Accent blue (--accent, --accent-soft, --accent-ring, --bg-active, --bg-selected)
    static let filoAccent = filoAdaptive(
        filoRGB(47.0 / 255.0, 107.0 / 255.0, 1.0),
        filoRGB(76.0 / 255.0, 130.0 / 255.0, 1.0)
    )
    static let filoAccentSoft = filoAdaptive(
        filoRGB(235.0 / 255.0, 241.0 / 255.0, 1.0),
        filoRGB(76.0 / 255.0, 130.0 / 255.0, 1.0, 0.16)
    )
    static let filoAccentBorder = filoAdaptive(
        filoRGB(47.0 / 255.0, 107.0 / 255.0, 1.0, 0.22),
        filoRGB(76.0 / 255.0, 130.0 / 255.0, 1.0, 0.34)
    )
    static let filoSelection = filoAdaptive(
        filoRGB(234.0 / 255.0, 241.0 / 255.0, 1.0),
        filoRGB(76.0 / 255.0, 130.0 / 255.0, 1.0, 0.18)
    )
    static let filoSelectionInactive = filoAdaptive(
        filoRGB(243.0 / 255.0, 247.0 / 255.0, 1.0),
        filoRGB(76.0 / 255.0, 130.0 / 255.0, 1.0, 0.10)
    )

    // Status tints (--ok, --idle, --danger)
    static let filoStatusGood = filoAdaptive(
        filoRGB(31.0 / 255.0, 157.0 / 255.0, 99.0 / 255.0),
        filoRGB(60.0 / 255.0, 207.0 / 255.0, 142.0 / 255.0)
    )
    static let filoStatusGoodSoft = filoAdaptive(
        filoRGB(231.0 / 255.0, 246.0 / 255.0, 238.0 / 255.0),
        filoRGB(60.0 / 255.0, 207.0 / 255.0, 142.0 / 255.0, 0.14)
    )
    static let filoStatusIdle = filoAdaptive(
        filoRGB(184.0 / 255.0, 190.0 / 255.0, 199.0 / 255.0),
        filoRGB(91.0 / 255.0, 96.0 / 255.0, 104.0 / 255.0)
    )
    static let filoStatusIdleSoft = filoAdaptive(
        filoRGB(240.0 / 255.0, 241.0 / 255.0, 243.0 / 255.0),
        filoRGB(1, 1, 1, 0.07)
    )
    static let filoStatusFailed = filoAdaptive(
        filoRGB(229.0 / 255.0, 72.0 / 255.0, 77.0 / 255.0),
        filoRGB(1.0, 99.0 / 255.0, 105.0 / 255.0)
    )
    static let filoStatusFailedSoft = filoAdaptive(
        filoRGB(253.0 / 255.0, 238.0 / 255.0, 238.0 / 255.0),
        filoRGB(1.0, 99.0 / 255.0, 105.0 / 255.0, 0.14)
    )

    // Ultra-subtle light-mode card shadow (matches DuoGit --shadow-card)
    static let filoCardShadow = filoAdaptive(
        filoRGB(16.0 / 255.0, 24.0 / 255.0, 40.0 / 255.0, 0.04),
        filoRGB(0, 0, 0, 0.0)
    )
}

/// Finder tag dot with a card-colored ring. Layer colors do not re-resolve on appearance change,
/// so they are re-applied from `updateLayer()` instead of being assigned once.
final class FiloTagDotView: NSView {
    private let fillColor: NSColor

    init(color: NSColor, diameter: CGFloat, borderWidth: CGFloat = 0.75) {
        fillColor = color
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = diameter / 2
        layer?.borderWidth = borderWidth
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter)
        ])
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private func applyColors() {
        layer?.backgroundColor = fillColor.cgColor
        layer?.borderColor = NSColor.filoSurface.cgColor
    }
}

enum FiloTheme {
    // Surfaces
    static let canvas = Color(nsColor: .filoCanvas)
    static let surface = Color(nsColor: .filoSurface)
    static let surfaceSubtle = Color(nsColor: .filoSurfaceSubtle)
    static let track = Color(nsColor: .filoTrack)
    static let surfaceHover = Color(nsColor: .filoSurfaceHover)
    static let borderCard = Color(nsColor: .filoBorderCard)
    static let hairline = Color(nsColor: .filoHairline)
    static let hairlineStrong = Color(nsColor: .filoHairlineStrong)

    // Text
    static let textPrimary = Color(nsColor: .filoTextPrimary)
    static let textSecondary = Color(nsColor: .filoTextSecondary)
    static let textTertiary = Color(nsColor: .filoTextTertiary)

    // Single accent blue
    static let accent = Color(nsColor: .filoAccent)
    static let accentSoft = Color(nsColor: .filoAccentSoft)
    static let accentBorder = Color(nsColor: .filoAccentBorder)

    // Status tints
    static let statusGood = Color(nsColor: .filoStatusGood)
    static let statusGoodSoft = Color(nsColor: .filoStatusGoodSoft)
    static let statusIdle = Color(nsColor: .filoStatusIdle)
    static let statusIdleSoft = Color(nsColor: .filoStatusIdleSoft)
    static let statusFailed = Color(nsColor: .filoStatusFailed)
    static let statusFailedSoft = Color(nsColor: .filoStatusFailedSoft)

    // Shadows
    static let shadowCard = Color(nsColor: .filoCardShadow)

    // Radii (DuoGit: --radius-card 16px, --radius-control 10px)
    static let radiusCard: CGFloat = 16
    static let radiusPanel: CGFloat = 18
    static let radiusControl: CGFloat = 10
    static let radiusChip: CGFloat = 8

    // Spacing
    static let spaceXS: CGFloat = 4
    static let spaceS: CGFloat = 8
    static let spaceM: CGFloat = 12
    static let spaceL: CGFloat = 16
    static let spaceXL: CGFloat = 20
    static let spaceXXL: CGFloat = 24

    static func cardShadow(_ elevated: Bool = false) -> Color {
        elevated ? Color.black.opacity(0.08) : shadowCard
    }
}

// MARK: - Typography

enum FiloFont {
    static let metric = Font.system(size: 26, weight: .bold)
    static let metricCompact = Font.system(size: 18, weight: .bold)
    static let headerTitle = Font.system(size: 17, weight: .bold)
    static let title = Font.system(size: 13.5, weight: .semibold)
    static let body = Font.system(size: 13, weight: .regular)
    static let control = Font.system(size: 12.5, weight: .medium)
    static let label = Font.system(size: 11.5, weight: .medium)
    static let caption = Font.system(size: 11, weight: .regular)
}

// MARK: - Status

enum FiloStatusKind {
    case good
    case idle
    case failed

    var color: Color {
        switch self {
        case .good: return FiloTheme.statusGood
        case .idle: return FiloTheme.statusIdle
        case .failed: return FiloTheme.statusFailed
        }
    }

    var soft: Color {
        switch self {
        case .good: return FiloTheme.statusGoodSoft
        case .idle: return FiloTheme.statusIdleSoft
        case .failed: return FiloTheme.statusFailedSoft
        }
    }
}

/// Small status chip: colored dot + label on a soft tint (matches DuoGit `.dg-pill`).
struct FiloStatusBadge: View {
    let kind: FiloStatusKind
    let title: String

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(kind.color)
                .frame(width: 6, height: 6)
            Text(title)
                .font(FiloFont.label)
                .foregroundStyle(kind.color)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(Capsule().fill(kind.soft))
    }
}

/// Key metric: large bold number with a small gray label underneath.
struct FiloMetric: View {
    let value: String
    let label: String
    var unit: String? = nil
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(compact ? FiloFont.metricCompact : FiloFont.metric)
                    .foregroundStyle(FiloTheme.textPrimary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit)
                        .font(FiloFont.label)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
            }
            Text(label)
                .font(FiloFont.label)
                .foregroundStyle(FiloTheme.textSecondary)
                .lineLimit(1)
        }
    }
}

/// Small gray section label used on top of cards.
struct FiloSectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(FiloFont.label)
            .foregroundStyle(FiloTheme.textTertiary)
    }
}

// MARK: - Surfaces & Dual-Theme Primitives (DuoGit Cards + macOS 26 Liquid Glass)

/// Native macOS 26 Liquid Glass effect container with graceful fallback on macOS 14/15.
struct FiloGlassContainer<Content: View>: View {
    let spacing: CGFloat?
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}

private struct FiloGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tint: Color?
    let clear: Bool

    @available(macOS 26.0, *)
    private var resolvedGlass: Glass {
        let base: Glass = clear ? .clear : .regular
        return base.tint(tint).interactive(interactive)
    }

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(resolvedGlass, in: shape)
        } else {
            content
                .background(
                    Group {
                        if let tint {
                            shape.fill(tint.opacity(0.18))
                                .background(.regularMaterial, in: shape)
                        } else {
                            shape.fill(.regularMaterial)
                        }
                    }
                )
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.6))
        }
    }
}

private struct FiloGlassIDModifier<ID: Hashable & Sendable>: ViewModifier {
    let id: ID
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffectID(id, in: namespace)
        } else {
            content
        }
    }
}

private struct FiloGlassButtonModifier: ViewModifier {
    let prominent: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            if prominent {
                content.buttonStyle(.borderedProminent)
            } else {
                content.buttonStyle(.bordered)
            }
        }
    }
}

/// Theme-adaptive grouping container: uses `FiloGlassContainer` in Liquid Glass theme,
/// plain layout grouping in DuoGit card theme.
struct FiloCluster<Content: View>: View {
    @ObservedObject private var settings = AppSettings.shared
    let spacing: CGFloat?
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if settings.theme == .liquidGlass {
            FiloGlassContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}

private struct FiloSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let fill: Color
    let stroke: Color
    let lineWidth: CGFloat
    let interactive: Bool
    let shadow: Bool

    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(shape.fill(interactive && isHovering ? FiloTheme.surfaceHover : fill))
            .overlay(shape.strokeBorder(stroke, lineWidth: lineWidth))
            .shadow(color: shadow ? FiloTheme.shadowCard : .clear, radius: shadow ? 2 : 0, y: shadow ? 1 : 0)
            .onHover { hovering in
                guard interactive else { return }
                isHovering = hovering
            }
    }
}

private struct FiloAdaptiveCapsuleModifier: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    let fill: Color
    let stroke: Color
    let interactive: Bool
    let glassTint: Color?

    func body(content: Content) -> some View {
        if settings.theme == .liquidGlass {
            content.filoGlassCapsule(interactive: interactive, tint: glassTint)
        } else {
            content.modifier(FiloSurfaceModifier(
                shape: Capsule(),
                fill: fill,
                stroke: stroke,
                lineWidth: 1,
                interactive: interactive,
                shadow: true
            ))
        }
    }
}

private struct FiloAdaptivePanelModifier: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    let cornerRadius: CGFloat
    let interactive: Bool

    func body(content: Content) -> some View {
        if settings.theme == .liquidGlass {
            content.filoGlassRounded(cornerRadius: cornerRadius, interactive: interactive)
        } else {
            content.filoCard(cornerRadius: cornerRadius)
        }
    }
}

private struct FiloScrollEdgeSoftModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            content
        }
    }
}

extension View {
    /// DuoGit `.dg-card`: rounded 16px surface on `--bg-app` with ultra-soft border & 1px light shadow.
    func filoCard(
        cornerRadius: CGFloat = FiloTheme.radiusCard,
        fill: Color = FiloTheme.surface,
        stroke: Color = FiloTheme.borderCard,
        lineWidth: CGFloat = 1,
        interactive: Bool = false,
        shadow: Bool = true
    ) -> some View {
        modifier(FiloSurfaceModifier(
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            fill: fill,
            stroke: stroke,
            lineWidth: lineWidth,
            interactive: interactive,
            shadow: shadow
        ))
    }

    /// Floating panel surface that automatically adapts between DuoGit card and Liquid Glass.
    func filoPanel(cornerRadius: CGFloat = 18, interactive: Bool = false) -> some View {
        modifier(FiloAdaptivePanelModifier(cornerRadius: cornerRadius, interactive: interactive))
    }

    /// Surface capsule for floating chrome (toasts, chips) that adapts between DuoGit and Liquid Glass.
    func filoCapsule(
        fill: Color = FiloTheme.surface,
        stroke: Color = FiloTheme.borderCard,
        interactive: Bool = false,
        glassTint: Color? = nil
    ) -> some View {
        modifier(FiloAdaptiveCapsuleModifier(
            fill: fill,
            stroke: stroke,
            interactive: interactive,
            glassTint: glassTint
        ))
    }

    /// Soft blue-tinted capsule for selected / active states.
    func filoAccentCapsule() -> some View {
        filoCapsule(fill: FiloTheme.accentSoft, stroke: FiloTheme.accentBorder, glassTint: .accentColor)
    }

    func filoGlassCapsule(interactive: Bool = false, tint: Color? = nil, clear: Bool = false) -> some View {
        modifier(FiloGlassModifier(shape: Capsule(), interactive: interactive, tint: tint, clear: clear))
    }

    func filoGlassRounded(
        cornerRadius: CGFloat = 14,
        interactive: Bool = false,
        tint: Color? = nil,
        clear: Bool = false
    ) -> some View {
        modifier(FiloGlassModifier(
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            interactive: interactive,
            tint: tint,
            clear: clear
        ))
    }

    func filoGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        modifier(FiloGlassIDModifier(id: id, namespace: namespace))
    }

    func filoGlassButton(prominent: Bool = false) -> some View {
        modifier(FiloGlassButtonModifier(prominent: prominent))
    }

    func filoScrollEdgeSoft() -> some View {
        modifier(FiloScrollEdgeSoftModifier())
    }
}

// MARK: - DuoGit Header Controls & Buttons

/// Quiet borderless icon/label header control matching DuoGit `.dg-btn-ghost` / active `.dg-pill-accent`.
struct FiloHeaderButtonStyle: ButtonStyle {
    var isActive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        FiloHeaderButtonBody(configuration: configuration, isActive: isActive)
    }
}

private struct FiloHeaderButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isActive: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
        let bg: Color = {
            if isActive {
                return FiloTheme.accentSoft
            }
            if configuration.isPressed || isHovering {
                return FiloTheme.surfaceHover
            }
            return .clear
        }()
        configuration.label
            .foregroundStyle(isActive ? FiloTheme.accent : (isHovering ? FiloTheme.textPrimary : FiloTheme.textSecondary))
            .frame(minWidth: 30, minHeight: 30)
            .background(shape.fill(bg))
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1.0) : 0.36)
            .onHover { isHovering = $0 }
    }
}

/// DuoGit `.dg-btn` control button for header / toolbars (bordered white/card pill on canvas).
struct FiloControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FiloControlButtonBody(configuration: configuration)
    }
}

private struct FiloControlButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
        configuration.label
            .font(FiloFont.control)
            .foregroundStyle(FiloTheme.textPrimary)
            .frame(minHeight: 30)
            .background(
                shape.fill(configuration.isPressed || isHovering ? FiloTheme.surfaceSubtle : FiloTheme.surface)
            )
            .overlay(shape.strokeBorder(FiloTheme.hairlineStrong, lineWidth: 1))
            .contentShape(shape)
            .opacity(isEnabled ? 1.0 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { isHovering = $0 }
    }
}

/// Elastic squash-and-stretch press feedback.
struct FiloJellyButtonStyle: ButtonStyle {
    var scaleDown: CGFloat = 0.92

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(
                x: configuration.isPressed ? scaleDown + 0.03 : 1.0,
                y: configuration.isPressed ? scaleDown - 0.02 : 1.0
            )
            .animation(DesignTokens.springJelly, value: configuration.isPressed)
    }
}

private enum FiloButtonMetrics {
    static func height(for size: ControlSize) -> CGFloat {
        switch size {
        case .mini: return 22
        case .small: return 26
        default: return 30
        }
    }

    static func horizontalPadding(for size: ControlSize) -> CGFloat {
        switch size {
        case .mini: return 7
        case .small: return 8
        default: return 12
        }
    }

    static func font(for size: ControlSize) -> Font {
        switch size {
        case .mini: return .system(size: 11, weight: .medium)
        case .small: return .system(size: 11.5, weight: .medium)
        default: return .system(size: 12.5, weight: .medium)
        }
    }

    static func cornerRadius(for size: ControlSize) -> CGFloat {
        switch size {
        case .mini, .small: return FiloTheme.radiusChip
        default: return FiloTheme.radiusControl
        }
    }
}

/// Single blue primary action (DuoGit `.dg-btn-primary`).
struct FiloPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FiloPrimaryButtonBody(configuration: configuration)
    }
}

private struct FiloPrimaryButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        let radius = FiloButtonMetrics.cornerRadius(for: controlSize)
        configuration.label
            .font(FiloButtonMetrics.font(for: controlSize))
            .lineLimit(1)
            .foregroundStyle(Color.white)
            .padding(.horizontal, FiloButtonMetrics.horizontalPadding(for: controlSize))
            .frame(minHeight: FiloButtonMetrics.height(for: controlSize))
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(FiloTheme.accent.opacity(configuration.isPressed ? 0.84 : 1.0))
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Quiet secondary action (DuoGit `.dg-btn`).
struct FiloSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FiloSecondaryButtonBody(configuration: configuration)
    }
}

private struct FiloSecondaryButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @State private var isHovering = false

    var body: some View {
        let isDestructive = configuration.role == .destructive
        let radius = FiloButtonMetrics.cornerRadius(for: controlSize)
        let foreground: Color = isDestructive ? FiloTheme.statusFailed : FiloTheme.textPrimary
        let bg: Color = {
            if isDestructive {
                return FiloTheme.statusFailedSoft.opacity(configuration.isPressed ? 0.85 : 1.0)
            }
            return (configuration.isPressed || isHovering) ? FiloTheme.surfaceSubtle : FiloTheme.surface
        }()
        configuration.label
            .font(FiloButtonMetrics.font(for: controlSize))
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, FiloButtonMetrics.horizontalPadding(for: controlSize))
            .frame(minHeight: FiloButtonMetrics.height(for: controlSize))
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(isDestructive ? Color.clear : FiloTheme.hairlineStrong, lineWidth: 1)
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { isHovering = $0 }
    }
}

private struct FiloButtonModifier: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    let prominent: Bool

    func body(content: Content) -> some View {
        if settings.theme == .liquidGlass {
            content.filoGlassButton(prominent: prominent)
        } else if prominent {
            content.buttonStyle(FiloPrimaryButtonStyle())
        } else {
            content.buttonStyle(FiloSecondaryButtonStyle())
        }
    }
}

extension View {
    func filoButton(prominent: Bool = false) -> some View {
        modifier(FiloButtonModifier(prominent: prominent))
    }
}
