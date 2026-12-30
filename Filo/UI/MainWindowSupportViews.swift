import AppKit
import FiloCore
import SwiftUI

/// Single-icon search toggle that adapts between DuoGit (`dg-input`) and Liquid Glass native toolbar styles.
struct ExpandingToolbarSearch: View {
    @Binding var text: String
    @Binding var isExpanded: Bool
    var isFocused: FocusState<Bool>.Binding
    var theme: AppTheme = .duoGit
    let onExpand: () -> Void
    let onCollapse: () -> Void

    @State private var isHovering = false

    var body: some View {
        if theme == .liquidGlass {
            liquidGlassBody
        } else {
            duoGitBody
        }
    }

    @ViewBuilder
    private var liquidGlassBody: some View {
        let open = isExpanded || !text.isEmpty
        HStack(spacing: open ? 6 : 0) {
            Button {
                if !open {
                    onExpand()
                } else {
                    isFocused.wrappedValue = true
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(open ? .secondary : .primary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                TextField("搜索", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused(isFocused)
                    .onExitCommand(perform: onCollapse)
                    .transition(.opacity.animation(.easeInOut(duration: 0.22).delay(0.10)))

                Button(action: onCollapse) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("关闭搜索 (Esc)")
                .transition(.opacity.animation(.easeInOut(duration: 0.20).delay(0.12)))
            }
        }
        .padding(.horizontal, open ? 6 : 2)
        .frame(width: open ? 208 : 28, height: 26, alignment: .leading)
        .clipped()
        .animation(DesignTokens.springBouncy, value: open)
        .help(open ? "搜索" : "搜索 (⌘F)")
    }

    @ViewBuilder
    private var duoGitBody: some View {
        let open = isExpanded || !text.isEmpty
        let shape = RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)

        HStack(spacing: open ? 6 : 0) {
            Button {
                if !open {
                    onExpand()
                } else {
                    isFocused.wrappedValue = true
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(open ? FiloTheme.textTertiary : FiloTheme.textSecondary)
                    .frame(width: open ? 18 : 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                TextField("搜索当前文件夹…", text: $text)
                    .textFieldStyle(.plain)
                    .font(FiloFont.control)
                    .foregroundStyle(FiloTheme.textPrimary)
                    .focused(isFocused)
                    .onExitCommand(perform: onCollapse)
                    .transition(.opacity.animation(.easeInOut(duration: 0.16).delay(0.06)))

                Button(action: onCollapse) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(FiloTheme.textTertiary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("关闭搜索 (Esc)")
                .transition(.opacity.animation(.easeInOut(duration: 0.14).delay(0.08)))
            }
        }
        .padding(.horizontal, open ? 8 : 0)
        .frame(width: open ? 220 : 30, height: 30, alignment: .leading)
        .background(
            shape.fill(open ? FiloTheme.surface : (isHovering ? FiloTheme.surfaceHover : Color.clear))
        )
        .overlay(
            shape.strokeBorder(
                open
                    ? (isFocused.wrappedValue ? FiloTheme.accent : FiloTheme.hairlineStrong)
                    : Color.clear,
                lineWidth: open && isFocused.wrappedValue ? 1.5 : 1
            )
        )
        .shadow(color: (open && isFocused.wrappedValue) ? FiloTheme.accent.opacity(0.16) : .clear, radius: 4, y: 0)
        .clipped()
        .onHover { isHovering = $0 }
        .animation(DesignTokens.springSnappy, value: open)
        .help(open ? "搜索" : "搜索 (⌘F)")
    }
}

/// Transparent AppKit surface that allows dragging the borderless window by its header/safe-area
/// (mirrors DuoGit's `.wails-drag` without making content areas move the window).
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragNSView {
        WindowDragNSView()
    }

    func updateNSView(_ nsView: WindowDragNSView, context: Context) {}

    final class WindowDragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}

/// Invisible borderless resize handle between sidebar / workspace / inspector panes.
/// Reveals a subtle accent pill indicator only while hovered or actively dragged — zero permanent dividing line.
struct SeamlessPaneResizeHandle: View {
    let width: CGFloat
    let onDragDelta: (CGFloat) -> Void
    let onDragEnd: () -> Void

    @State private var isHovering = false
    @State private var isDragging = false

    var body: some View {
        ZStack {
            Color.clear
            if isHovering || isDragging {
                Capsule()
                    .fill(isDragging ? FiloTheme.accent.opacity(0.55) : FiloTheme.hairlineStrong)
                    .frame(width: 3, height: 36)
                    .transition(.opacity)
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovering = hovering
            }
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    isDragging = true
                    onDragDelta(value.translation.width)
                }
                .onEnded { _ in
                    isDragging = false
                    onDragEnd()
                }
        )
    }
}

/// Tracks Filo's main browser NSWindows (excluding Settings and floating NSPanels)
/// so overlays like Lightning Search can follow the actual active Filo window.
@MainActor
enum FiloMainWindowRegistry {
    private static let windows = NSHashTable<NSWindow>.weakObjects()
    private static weak var lastActive: NSWindow?

    static func register(_ window: NSWindow) {
        windows.add(window)
        lastActive = window
    }

    static func markActive(_ window: NSWindow) {
        windows.add(window)
        lastActive = window
    }

    static func activeWindow(containing anchor: NSPoint? = nil) -> NSWindow? {
        guard !NSApp.isHidden else { return nil }
        let registered = Set(windows.allObjects.map(ObjectIdentifier.init))
        let isEligible: (NSWindow) -> Bool = { win in
            registered.contains(ObjectIdentifier(win))
                && win.isVisible
                && !win.isMiniaturized
                && win.isOnActiveSpace
        }

        if let anchor {
            if let key = NSApp.keyWindow, isEligible(key), key.frame.contains(anchor) {
                return key
            }
            if let hit = NSApp.orderedWindows.first(where: { isEligible($0) && $0.frame.contains(anchor) }) {
                return hit
            }
        }

        if let key = NSApp.keyWindow, isEligible(key) {
            return key
        }
        if let main = NSApp.mainWindow, isEligible(main) {
            return main
        }
        if let frontmost = NSApp.orderedWindows.first(where: isEligible) {
            return frontmost
        }
        if let last = lastActive, isEligible(last) {
            return last
        }
        return nil
    }
}

/// Configures macOS window chrome live for either DuoGit borderless canvas or Liquid Glass
/// unified toolbar, and persists window size/position cleanly across launches.
struct WindowFrameObserver: NSViewRepresentable {
    let settings: AppSettings
    let theme: AppTheme

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            context.coordinator.attach(to: window, theme: theme)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            context.coordinator.attach(to: window, theme: theme)
            context.coordinator.applyTheme(theme, to: window)
        } else {
            DispatchQueue.main.async { [weak nsView] in
                guard let window = nsView?.window else { return }
                context.coordinator.attach(to: window, theme: theme)
                context.coordinator.applyTheme(theme, to: window)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(settings: settings)
    }

    @MainActor
    final class Coordinator: NSObject {
        private let settings: AppSettings
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var windowKVO: [NSKeyValueObservation] = []
        private var toolbarVisibleKVO: NSKeyValueObservation?
        private var trafficLightFrameKVO: NSKeyValueObservation?
        private var hasAppliedFrame = false
        private var currentTheme: AppTheme?

        init(settings: AppSettings) {
            self.settings = settings
        }

        func attach(to window: NSWindow, theme: AppTheme) {
            let isNewWindow = (self.window !== window)
            if isNewWindow {
                self.window = window
                FiloMainWindowRegistry.register(window)
                window.minSize = NSSize(width: 820, height: 500)
                window.isMovableByWindowBackground = false

                if !hasAppliedFrame, let saved = settings.windowFrame {
                    hasAppliedFrame = true
                    let rect = NSRect(x: saved.x, y: saved.y, width: saved.width, height: saved.height)
                    if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) {
                        window.setFrame(rect, display: true)
                    }
                }

                let center = NotificationCenter.default
                for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
                    let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                        guard let self, let window else { return }
                        let frame = window.frame
                        MainActor.assumeIsolated {
                            self.positionTrafficLightsIfNeeded(on: window)
                            self.settings.windowFrame = CodableRect(
                                x: Double(frame.origin.x),
                                y: Double(frame.origin.y),
                                width: Double(frame.size.width),
                                height: Double(frame.size.height)
                            )
                        }
                    }
                    observers.append(token)
                }

                let layoutNotifications: [Notification.Name] = [
                    NSWindow.didEndLiveResizeNotification,
                    NSWindow.didExitFullScreenNotification,
                    NSWindow.didBecomeKeyNotification,
                    NSWindow.didBecomeMainNotification,
                    NSWindow.didResignKeyNotification
                ]
                for name in layoutNotifications {
                    let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                        guard let self, let window else { return }
                        MainActor.assumeIsolated {
                            if name == NSWindow.didBecomeKeyNotification || name == NSWindow.didBecomeMainNotification {
                                FiloMainWindowRegistry.markActive(window)
                            }
                            _ = self.positionTrafficLightsIfNeeded(on: window)
                        }
                    }
                    observers.append(token)
                }

                installChromeGuards(on: window)
            }
            applyTheme(theme, to: window)
        }

        private func installChromeGuards(on window: NSWindow) {
            windowKVO.removeAll()
            windowKVO = [
                window.observe(\.titlebarAppearsTransparent, options: [.new]) { [weak self] win, _ in
                    Task { @MainActor [weak self, weak win] in
                        guard let self, let win else { return }
                        self.enforceChromeIfDrifted(on: win)
                    }
                },
                window.observe(\.titleVisibility, options: [.new]) { [weak self] win, _ in
                    Task { @MainActor [weak self, weak win] in
                        guard let self, let win else { return }
                        self.enforceChromeIfDrifted(on: win)
                    }
                },
                window.observe(\.toolbar, options: [.new]) { [weak self] win, _ in
                    Task { @MainActor [weak self, weak win] in
                        guard let self, let win else { return }
                        self.observeToolbarVisibility(on: win)
                        self.enforceChromeIfDrifted(on: win)
                    }
                }
            ]
            observeToolbarVisibility(on: window)

            if let closeBtn = window.standardWindowButton(.closeButton) {
                trafficLightFrameKVO = closeBtn.observe(\.frame, options: [.new]) { [weak self, weak window] _, _ in
                    guard Thread.isMainThread, let window else { return }
                    MainActor.assumeIsolated {
                        _ = self?.positionTrafficLightsIfNeeded(on: window)
                    }
                }
            }
        }

        private func observeToolbarVisibility(on window: NSWindow) {
            toolbarVisibleKVO?.invalidate()
            toolbarVisibleKVO = window.toolbar?.observe(\.isVisible, options: [.new]) { [weak self, weak window] _, _ in
                Task { @MainActor [weak self, weak window] in
                    guard let self, let window else { return }
                    self.enforceChromeIfDrifted(on: window)
                }
            }
        }

        func applyTheme(_ theme: AppTheme, to window: NSWindow) {
            let changed = (currentTheme != theme)
            currentTheme = theme
            enforceChromeIfDrifted(on: window)

            guard changed else { return }
            // Re-verify across SwiftUI's NavigationSplitView / toolbar teardown cycles so the
            // native opaque titlebar can never linger after switching themes.
            for delay in [0.0, 0.06, 0.22] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak window] in
                    guard let self, let window, self.currentTheme == theme else { return }
                    self.observeToolbarVisibility(on: window)
                    self.enforceChromeIfDrifted(on: window)
                }
            }
        }

        private func enforceChromeIfDrifted(on window: NSWindow) {
            guard let theme = currentTheme else { return }
            var didFix = false
            switch theme {
            case .duoGit:
                if !window.styleMask.contains(.fullSizeContentView) {
                    window.styleMask.insert(.fullSizeContentView)
                    didFix = true
                }
                if window.titleVisibility != .hidden {
                    window.titleVisibility = .hidden
                    didFix = true
                }
                if !window.titlebarAppearsTransparent {
                    window.titlebarAppearsTransparent = true
                    didFix = true
                }
                if window.titlebarSeparatorStyle != .none {
                    window.titlebarSeparatorStyle = .none
                    didFix = true
                }
                // Hide NSToolbarView completely so it never intercepts clicks in our custom 52pt header.
                if window.toolbar?.isVisible == true {
                    window.toolbar?.isVisible = false
                    didFix = true
                }
                if window.backgroundColor != .filoCanvas {
                    window.backgroundColor = .filoCanvas
                    didFix = true
                }
                for buttonType in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                    if let btn = window.standardWindowButton(buttonType), btn.isHidden {
                        btn.isHidden = false
                        didFix = true
                    }
                }
                if positionTrafficLightsIfNeeded(on: window) {
                    didFix = true
                }

            case .liquidGlass:
                if window.titleVisibility != .visible {
                    window.titleVisibility = .visible
                    didFix = true
                }
                if window.titlebarAppearsTransparent {
                    window.titlebarAppearsTransparent = false
                    didFix = true
                }
                if window.titlebarSeparatorStyle != .none {
                    window.titlebarSeparatorStyle = .none
                    didFix = true
                }
                if window.toolbarStyle != .unified {
                    window.toolbarStyle = .unified
                    didFix = true
                }
                if window.toolbar?.isVisible == false {
                    window.toolbar?.isVisible = true
                    didFix = true
                }
                if window.backgroundColor != .windowBackgroundColor {
                    window.backgroundColor = .windowBackgroundColor
                    didFix = true
                }
            }
            if didFix {
                window.layoutIfNeeded()
                window.displayIfNeeded()
            }
        }

        /// Positions the three macOS traffic-light buttons in DuoGit mode to match Liquid Glass's
        /// native unified-toolbar inset (`x = 19, 42, 65`, vertically centered in the 52pt header)
        /// without keeping an `NSToolbarView` active over our SwiftUI header buttons.
        @discardableResult
        private func positionTrafficLightsIfNeeded(on window: NSWindow) -> Bool {
            guard currentTheme == .duoGit,
                  !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let mini = window.standardWindowButton(.miniaturizeButton),
                  let zoom = window.standardWindowButton(.zoomButton),
                  let titlebar = close.superview else {
                return false
            }

            let buttonHeight = close.frame.height
            let targetTopInset: CGFloat = 19.0
            let targetY = max(0, floor(titlebar.bounds.height - targetTopInset - buttonHeight))
            let targetClose = NSPoint(x: 19, y: targetY)
            let targetMini = NSPoint(x: 42, y: targetY)
            let targetZoom = NSPoint(x: 65, y: targetY)

            let needsUpdate =
                abs(close.frame.origin.x - targetClose.x) > 0.5 || abs(close.frame.origin.y - targetClose.y) > 0.5 ||
                abs(mini.frame.origin.x - targetMini.x) > 0.5 || abs(mini.frame.origin.y - targetMini.y) > 0.5 ||
                abs(zoom.frame.origin.x - targetZoom.x) > 0.5 || abs(zoom.frame.origin.y - targetZoom.y) > 0.5
            guard needsUpdate else { return false }

            close.setFrameOrigin(targetClose)
            mini.setFrameOrigin(targetMini)
            zoom.setFrameOrigin(targetZoom)
            return true
        }

        deinit {
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }
}
