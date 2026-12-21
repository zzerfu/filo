import AppKit
import SwiftUI

/// Observable state driving elastic bubble pop-out and shrink-back animations from a sidebar anchor.
@MainActor
final class BubbleTransitionState: ObservableObject {
    @Published var isPresented = false
    @Published var originUnitPoint: UnitPoint = .leading

    func expand(from unitPoint: UnitPoint) {
        originUnitPoint = unitPoint
        isPresented = false
        DispatchQueue.main.async {
            withAnimation(DesignTokens.springBouncy) {
                self.isPresented = true
            }
        }
    }

    func collapse(completion: @escaping @MainActor () -> Void) {
        withAnimation(.spring(duration: 0.24, bounce: 0.1)) {
            isPresented = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            completion()
        }
    }
}

/// Wraps any floating tool panel content so it blooms like a Liquid Glass bubble from its anchor edge.
struct BubbleAnimatedContainer<Content: View>: View {
    @ObservedObject var state: BubbleTransitionState
    let cornerRadius: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .filoGlassRounded(cornerRadius: cornerRadius)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .scaleEffect(
                x: state.isPresented ? 1.0 : 0.16,
                y: state.isPresented ? 1.0 : 0.12,
                anchor: state.originUnitPoint
            )
            .opacity(state.isPresented ? 1.0 : 0.0)
            .offset(
                x: state.isPresented ? 0 : -18,
                y: state.isPresented ? 0 : 0
            )
    }
}

final class KeyableBorderlessPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Reusable floating bubble panel presenter for sidebar tools (Desktop Organizer, Network Connect).
@MainActor
final class BubbleToolPanelController: NSObject, NSWindowDelegate {
    static let shared = BubbleToolPanelController()

    private struct HostedPanel {
        let panel: NSPanel
        let state: BubbleTransitionState
        var anchorScreenPoint: NSPoint?
        var isClosing = false
    }

    private var active: [String: HostedPanel] = [:]

    func present<Content: View>(
        id: String,
        size: NSSize,
        anchorScreenPoint: NSPoint?,
        cornerRadius: CGFloat = 18,
        @ViewBuilder content: @escaping (_ dismiss: @escaping () -> Void) -> Content
    ) {
        if let existing = active[id], existing.panel.isVisible, !existing.isClosing {
            dismiss(id: id)
            return
        }

        // Compute resting frame centered near main window (or screen) and shifted slightly right of sidebar.
        let targetFrame = computeTargetFrame(size: size, anchor: anchorScreenPoint)
        let originUnit = computeUnitPoint(anchor: anchorScreenPoint, targetFrame: targetFrame)

        let state = BubbleTransitionState()
        let panel = KeyableBorderlessPanel(
            contentRect: targetFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self

        let root = BubbleAnimatedContainer(state: state, cornerRadius: cornerRadius) { [weak self] in
            content { [weak self] in
                self?.dismiss(id: id)
            }
            .frame(width: size.width, height: size.height)
        }
        panel.contentView = NSHostingView(rootView: root)
        panel.setFrame(targetFrame, display: true)
        active[id] = HostedPanel(panel: panel, state: state, anchorScreenPoint: anchorScreenPoint)

        panel.makeKeyAndOrderFront(nil)
        state.expand(from: originUnit)
    }

    func dismiss(id: String) {
        guard var entry = active[id], !entry.isClosing else { return }
        entry.isClosing = true
        active[id] = entry
        let originUnit = computeUnitPoint(anchor: entry.anchorScreenPoint, targetFrame: entry.panel.frame)
        entry.state.originUnitPoint = originUnit
        entry.state.collapse { [weak self] in
            entry.panel.orderOut(nil)
            self?.active.removeValue(forKey: id)
        }
    }

    private func computeTargetFrame(size: NSSize, anchor: NSPoint?) -> NSRect {
        let hostScreen = anchor.flatMap { pt in
            NSScreen.screens.first(where: { $0.frame.contains(pt) })
        } ?? NSApp.keyWindow?.screen ?? NSScreen.main
        let visible = hostScreen?.visibleFrame ?? NSRect(x: 120, y: 120, width: 1280, height: 800)

        var x: CGFloat
        var y: CGFloat
        if let anchor {
            x = anchor.x + 18
            y = anchor.y - size.height / 2
        } else if let keyFrame = NSApp.keyWindow?.frame {
            x = keyFrame.midX - size.width / 2
            y = keyFrame.midY - size.height / 2
        } else {
            x = visible.midX - size.width / 2
            y = visible.midY - size.height / 2
        }

        // Clamp comfortably inside visible screen bounds.
        x = min(max(visible.minX + 16, x), visible.maxX - size.width - 16)
        y = min(max(visible.minY + 16, y), visible.maxY - size.height - 16)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func computeUnitPoint(anchor: NSPoint?, targetFrame: NSRect) -> UnitPoint {
        guard let anchor else { return .leading }
        let clampedX = min(max(anchor.x, targetFrame.minX - 60), targetFrame.maxX)
        let nx = (clampedX - targetFrame.minX) / max(1, targetFrame.width)
        let ny = 1.0 - (anchor.y - targetFrame.minY) / max(1, targetFrame.height)
        return UnitPoint(x: min(max(-0.25, nx), 1.0), y: min(max(0.05, ny), 0.95))
    }

    /// Computes a screen-space anchor point on the trailing edge of the main window's sidebar at the clicked row's Y.
    static func sidebarAnchorPoint() -> NSPoint {
        let mouse = NSEvent.mouseLocation
        if let win = NSApp.keyWindow ?? NSApp.mainWindow {
            let sidebarRightX = win.frame.minX + DesignTokens.sidebarIdealWidth
            let clampedY = min(max(mouse.y, win.frame.minY + 40), win.frame.maxY - 40)
            return NSPoint(x: sidebarRightX, y: clampedY)
        }
        return mouse
    }
}
