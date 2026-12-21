import AppKit
import SwiftUI

enum DesignTokens {
    static let tabBarHeight: CGFloat = 34
    static let tabBarTopPadding: CGFloat = 6
    static let tabBarBottomPadding: CGFloat = 4
    static let pathBarHeight: CGFloat = 30
    static let statusBarHeight: CGFloat = 30
    static let floatingBottomPadding: CGFloat = 10
    static let toolbarBannerHeight: CGFloat = 30

    static let inspectorIdealWidth: CGFloat = 308
    static let inspectorMinWidth: CGFloat = 268
    static let inspectorMaxWidth: CGFloat = 420

    static let sidebarIdealWidth: CGFloat = 224
    static let sidebarMinWidth: CGFloat = 186
    static let sidebarMaxWidth: CGFloat = 300

    static let hairline = Color(nsColor: .separatorColor)
    static let contentBackground = Color(nsColor: .controlBackgroundColor)
    static let secondaryText = Color(nsColor: .secondaryLabelColor)
    static let accent = Color.accentColor

    // Unified native spring curves for Q-elastic, silky motion across the workspace.
    static let springSilk = Animation.spring(duration: 0.36, bounce: 0.18)
    static let springSnappy = Animation.spring(duration: 0.28, bounce: 0.26)
    static let springBouncy = Animation.spring(duration: 0.42, bounce: 0.34)
    static let springJelly = Animation.spring(duration: 0.46, bounce: 0.46)
}

/// Elastic squash-and-stretch button feedback inspired by macOS 26 Liquid Glass.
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
                .overlay(shape.strokeBorder(DesignTokens.hairline.opacity(0.5), lineWidth: 0.6))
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
