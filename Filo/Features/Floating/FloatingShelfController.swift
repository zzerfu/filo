import AppKit
import Combine
import CoreGraphics
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class ShelfPresentationState: ObservableObject {
    @Published var isExpanded = false
    @Published var hasNotch = false
    @Published var edge: FloatingEdge = .topNotch
    @Published var notchWidth: CGFloat = 190
    @Published var activeTab: ShelfTab = .transit
}

@MainActor
final class FloatingShelfController: NSObject {
    static let shared = FloatingShelfController()

    private enum OpenMode {
        case manual
        case hover
    }

    private var panel: NSPanel?
    private var statusItem: NSStatusItem?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var triggerPanels: [NSPanel] = []
    private var screenObserver: NSObjectProtocol?
    private var cachedScreens: [(frame: NSRect, hasNotch: Bool, anchorRect: NSRect)] = []
    private var lastMouseCheckTime: CFTimeInterval = 0
    private let mouseCheckInterval: CFTimeInterval = 0.05 // ~20 Hz throttle
    private var pendingEdgeCheckWorkItem: DispatchWorkItem?
    private var dwellWorkItem: DispatchWorkItem?
    private var collapseWorkItem: DispatchWorkItem?
    private var openMode: OpenMode = .hover
    private var isDraggingOverTrigger = false
    private var isAirDropPresenting = false
    private var activeScreenFrame: NSRect?
    private let presentation = ShelfPresentationState()
    private var cancellables: Set<AnyCancellable> = []

    var onOpenMainWindow: (() -> Void)?
    var onOpenLocationInMain: ((BrowserLocation) -> Void)?
    var onTriggerLightningSearch: (() -> Void)?

    func start(settings: AppSettings) {
        refreshCachedScreensAndTriggers(enabled: settings.floatingShelfEnabled)
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshCachedScreensAndTriggers(enabled: AppSettings.shared.floatingShelfEnabled)
                }
            }
        }

        updateMenuBarItem(visible: settings.showMenuBarIcon)
        updateEdgeMonitor(enabled: settings.floatingShelfEnabled)

        settings.$showMenuBarIcon
            .dropFirst()
            .sink { [weak self] show in self?.updateMenuBarItem(visible: show) }
            .store(in: &cancellables)

        settings.$floatingShelfEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                self?.updateEdgeMonitor(enabled: enabled)
                self?.refreshCachedScreensAndTriggers(enabled: enabled)
            }
            .store(in: &cancellables)

        settings.$floatingEdge
            .dropFirst()
            .sink { [weak self] _ in
                self?.refreshCachedScreensAndTriggers(enabled: AppSettings.shared.floatingShelfEnabled)
            }
            .store(in: &cancellables)
    }

    func stop() {
        dwellWorkItem?.cancel()
        dwellWorkItem = nil
        pendingEdgeCheckWorkItem?.cancel()
        pendingEdgeCheckWorkItem = nil
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let localMonitor = localMouseMonitor {
            NSEvent.removeMonitor(localMonitor)
            localMouseMonitor = nil
        }
        removeTriggerPanels()
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        panel?.orderOut(nil)
    }

    /// Detects whether a screen has a physical MacBook notch and returns the top anchor rect.
    /// For non-notch Macs or external monitors, returns the top-center strip.
    static func topAnchorInfo(for screen: NSScreen) -> (hasNotch: Bool, anchorRect: NSRect) {
        let full = screen.frame
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            let notchMinX = left.maxX
            let notchMaxX = right.minX
            if notchMaxX > notchMinX + 40 {
                let height = max(24, screen.safeAreaInsets.top)
                let rect = NSRect(
                    x: notchMinX,
                    y: full.maxY - height,
                    width: notchMaxX - notchMinX,
                    height: height
                )
                return (true, rect)
            }
        }
        let width: CGFloat = 190
        let height: CGFloat = 14
        let rect = NSRect(
            x: full.midX - width / 2,
            y: full.maxY - height,
            width: width,
            height: height
        )
        return (false, rect)
    }

    /// Returns true when the macOS top menu bar is actually visible on `screen`.
    /// In fullscreen apps where the menu bar is hidden, returns false; when the user
    /// reveals the top menu bar in fullscreen, Window Server brings the Menubar window
    /// back into view at the top edge and this returns true.
    static func isMenuBarVisible(on screen: NSScreen) -> Bool {
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return true
        }

        let mainScreenHeight = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let screenTopCGY = mainScreenHeight - screen.frame.maxY
        let screenMinCGX = screen.frame.minX
        let screenMaxCGX = screen.frame.maxX
        let menuBarLayer = Int(CGWindowLevelForKey(.mainMenuWindow))

        for info in windowList {
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  owner == "Window Server",
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == menuBarLayer,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            let overlapsX = rect.maxX > screenMinCGX + 10 && rect.minX < screenMaxCGX - 10
            let atTopEdge = abs(rect.minY - screenTopCGY) <= 8 && rect.height >= 16
            if overlapsX && atTopEdge {
                return true
            }
        }
        return false
    }

    private func screen(forFrame frame: NSRect) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame == frame })
    }

    private func refreshCachedScreensAndTriggers(enabled: Bool) {
        let screens = NSScreen.screens
        cachedScreens = screens.map { screen in
            let info = Self.topAnchorInfo(for: screen)
            return (frame: screen.frame, hasNotch: info.hasNotch, anchorRect: info.anchorRect)
        }
        rebuildTriggerPanels(enabled: enabled && AppSettings.shared.floatingEdge == .topNotch)
    }

    private func removeTriggerPanels() {
        for tp in triggerPanels {
            tp.orderOut(nil)
        }
        triggerPanels.removeAll()
    }

    /// Installs invisible always-on-top `NSDraggingDestination` strips at the notch / top-center
    /// of each screen so dragging files (from Filo OR Finder) immediately blooms open the shelf.
    private func rebuildTriggerPanels(enabled: Bool) {
        removeTriggerPanels()
        guard enabled else { return }

        for info in cachedScreens {
            let stripHeight: CGFloat = info.hasNotch ? max(24, info.anchorRect.height + 6) : 8
            let stripRect = NSRect(
                x: info.anchorRect.minX - 24,
                y: info.frame.maxY - stripHeight,
                width: info.anchorRect.width + 48,
                height: stripHeight
            )
            let tp = NSPanel(
                contentRect: stripRect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            tp.isOpaque = false
            tp.backgroundColor = .clear
            tp.hasShadow = false
            tp.ignoresMouseEvents = false
            tp.level = .statusBar + 1
            tp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

            let dropView = NotchTriggerView(frame: NSRect(origin: .zero, size: stripRect.size))
            let capturedFrame = info.frame
            dropView.onDragEntered = { [weak self] in
                guard let self else { return false }
                if let scr = self.screen(forFrame: capturedFrame), !Self.isMenuBarVisible(on: scr) {
                    return false
                }
                self.isDraggingOverTrigger = true
                self.presentation.activeTab = .transit
                self.show(mode: .hover, onScreenFrame: capturedFrame)
                return true
            }
            dropView.onDragExited = { [weak self] in
                self?.isDraggingOverTrigger = false
            }
            dropView.onPerformDrop = { [weak self] urls in
                guard let self else { return }
                self.isDraggingOverTrigger = false
                guard !urls.isEmpty else { return }
                if let scr = self.screen(forFrame: capturedFrame), !Self.isMenuBarVisible(on: scr) {
                    return
                }
                FileTransitStore.shared.add(urls: urls)
                self.presentation.activeTab = .transit
                // Keep hover mode so leaving the shelf in other apps still auto-closes cleanly.
                self.show(mode: .hover, onScreenFrame: capturedFrame)
            }
            tp.contentView = dropView
            tp.orderFrontRegardless()
            triggerPanels.append(tp)
        }
    }

    func toggle(pinned: Bool = true) {
        if let panel, panel.isVisible, presentation.isExpanded {
            hide()
        } else {
            show(mode: pinned ? .manual : .hover, onScreenFrame: nil)
        }
    }

    func show() {
        show(mode: openMode, onScreenFrame: nil)
    }

    private func show(mode: OpenMode, onScreenFrame preferredFrame: NSRect?) {
        collapseWorkItem?.cancel()
        collapseWorkItem = nil

        let targetScreen: NSScreen?
        if let preferredFrame {
            targetScreen = screen(forFrame: preferredFrame)
        } else {
            let loc = NSEvent.mouseLocation
            targetScreen = NSScreen.screens.first(where: { $0.frame.contains(loc) })
                ?? NSApp.keyWindow?.screen
                ?? NSScreen.main
        }
        guard let screen = targetScreen else { return }

        // Do not appear over fullscreen apps unless the top menu bar is revealed.
        if !Self.isMenuBarVisible(on: screen) {
            return
        }

        // Preserve manual mode if user already opened via sidebar/toolbar while Filo is active.
        if mode == .hover, presentation.isExpanded, openMode == .manual, NSApp.isActive {
            // Leave as manual.
        } else {
            openMode = mode
        }

        ensurePanel()
        guard let panel else { return }

        let edge = AppSettings.shared.floatingEdge
        let anchorInfo = Self.topAnchorInfo(for: screen)
        activeScreenFrame = screen.frame
        presentation.hasNotch = anchorInfo.hasNotch
        presentation.edge = edge
        presentation.notchWidth = anchorInfo.anchorRect.width

        positionPanel(panel, screen: screen, edge: edge, anchorInfo: anchorInfo)

        if !panel.isVisible {
            presentation.isExpanded = false
            panel.orderFrontRegardless()
            DispatchQueue.main.async {
                withAnimation(DesignTokens.springBouncy) {
                    self.presentation.isExpanded = true
                }
            }
        } else if !presentation.isExpanded {
            withAnimation(DesignTokens.springBouncy) {
                presentation.isExpanded = true
            }
        }
    }

    func hide() {
        openMode = .hover
        isDraggingOverTrigger = false
        dwellWorkItem?.cancel()
        dwellWorkItem = nil
        collapseWorkItem?.cancel()
        guard let panel, panel.isVisible else {
            presentation.isExpanded = false
            return
        }
        withAnimation(.spring(duration: 0.24, bounce: 0.12)) {
            presentation.isExpanded = false
        }
        let work = DispatchWorkItem { [weak self, weak panel] in
            guard let self else { return }
            self.collapseWorkItem = nil
            if !self.presentation.isExpanded {
                panel?.orderOut(nil)
            }
        }
        collapseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: work)
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        // Extra transparent margin keeps SwiftUI's soft shadow unclipped while disabling
        // NSPanel's rectangular window shadow/border that caused a visible dark outer frame.
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 468, height: 392),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar + 2
        p.hidesOnDeactivate = false
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.isMovableByWindowBackground = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = FloatingShelfView(
            presentation: presentation,
            transit: FileTransitStore.shared,
            onDismiss: { [weak self] in self?.hide() },
            onAirDropPresentingChanged: { [weak self] presenting in
                self?.isAirDropPresenting = presenting
            }
        )
        let hostingView = NSHostingView(rootView: root)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        p.contentView = hostingView
        self.panel = p
    }

    private func positionPanel(
        _ panel: NSPanel,
        screen: NSScreen,
        edge: FloatingEdge,
        anchorInfo: (hasNotch: Bool, anchorRect: NSRect)
    ) {
        let full = screen.frame
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let shadowPad: CGFloat = 24
        let origin: NSPoint
        switch edge {
        case .topNotch:
            let topY: CGFloat = anchorInfo.hasNotch
                ? (full.maxY - anchorInfo.anchorRect.height)
                : (full.maxY - 6)
            origin = NSPoint(x: anchorInfo.anchorRect.midX - size.width / 2, y: topY + shadowPad - size.height)
        case .left:
            origin = NSPoint(x: visible.minX + 6 - shadowPad, y: visible.midY - size.height / 2)
        case .right:
            origin = NSPoint(x: visible.maxX - size.width - 6 + shadowPad, y: visible.midY - size.height / 2)
        }
        panel.setFrameOrigin(origin)
    }

    private func updateMenuBarItem(visible: Bool) {
        if visible {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            if let button = item.button {
                button.image = NSImage(systemSymbolName: "folder.badge.gearshape", accessibilityDescription: "Filo")
                button.toolTip = "Filo 文件浮窗与快捷工具"
            }
            let menu = NSMenu()
            let shelfItem = NSMenuItem(title: "显示 / 隐藏文件浮窗", action: #selector(menuToggleShelf), keyEquivalent: "")
            shelfItem.target = self
            menu.addItem(shelfItem)

            let searchItem = NSMenuItem(title: "闪电搜索", action: #selector(menuLightningSearch), keyEquivalent: "")
            searchItem.target = self
            menu.addItem(searchItem)

            let pasteItem = NSMenuItem(title: "剪贴板粘贴为文件", action: #selector(menuPasteClipboard), keyEquivalent: "")
            pasteItem.target = self
            menu.addItem(pasteItem)

            menu.addItem(.separator())

            let mainItem = NSMenuItem(title: "打开 Filo 主窗口", action: #selector(menuOpenMain), keyEquivalent: "")
            mainItem.target = self
            menu.addItem(mainItem)

            item.menu = menu
            statusItem = item
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func updateEdgeMonitor(enabled: Bool) {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let localMonitor = localMouseMonitor {
            NSEvent.removeMonitor(localMonitor)
            localMouseMonitor = nil
        }
        dwellWorkItem?.cancel()
        dwellWorkItem = nil
        pendingEdgeCheckWorkItem?.cancel()
        pendingEdgeCheckWorkItem = nil
        guard enabled else { return }

        refreshCachedScreensAndTriggers(enabled: true)

        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            if event.type == .leftMouseUp {
                self.isDraggingOverTrigger = false
            }
            let isDragging = (event.type == .leftMouseDragged)
            let now = CFAbsoluteTimeGetCurrent()
            let elapsed = now - self.lastMouseCheckTime
            if elapsed >= self.mouseCheckInterval {
                self.pendingEdgeCheckWorkItem?.cancel()
                self.pendingEdgeCheckWorkItem = nil
                self.lastMouseCheckTime = now
                self.checkEdgeHover(isDragging: isDragging)
            } else if self.pendingEdgeCheckWorkItem == nil {
                let delay = self.mouseCheckInterval - elapsed
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingEdgeCheckWorkItem = nil
                    self.lastMouseCheckTime = CFAbsoluteTimeGetCurrent()
                    self.checkEdgeHover(isDragging: isDragging)
                }
                self.pendingEdgeCheckWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }

        // Global monitor handles events in other apps (Finder, Desktop, browsers, etc.).
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp],
            handler: handler
        )
        // Local monitor handles mouse hover & drag while Filo itself is the active frontmost app.
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        ) { event in
            handler(event)
            return event
        }
    }

    private func checkEdgeHover(isDragging: Bool) {
        guard AppSettings.shared.floatingShelfEnabled else { return }
        let loc = NSEvent.mouseLocation
        let screens = cachedScreens.isEmpty
            ? NSScreen.screens.map { s in
                let info = Self.topAnchorInfo(for: s)
                return (frame: s.frame, hasNotch: info.hasNotch, anchorRect: info.anchorRect)
            }
            : cachedScreens
        guard let target = screens.first(where: { $0.frame.contains(loc) }) ?? screens.first else { return }
        let full = target.frame
        let edge = AppSettings.shared.floatingEdge

        let inHotZone: Bool
        switch edge {
        case .topNotch:
            let padX: CGFloat = isDragging ? 72 : 44
            let depthY: CGFloat = target.hasNotch ? max(38, target.anchorRect.height + 14) : (isDragging ? 28 : 12)
            inHotZone = loc.y >= full.maxY - depthY
                && loc.x >= target.anchorRect.minX - padX
                && loc.x <= target.anchorRect.maxX + padX
        case .left:
            let depthX: CGFloat = isDragging ? 22 : 5
            inHotZone = loc.x <= full.minX + depthX && loc.y > full.minY + 80 && loc.y < full.maxY - 80
        case .right:
            let depthX: CGFloat = isDragging ? 22 : 5
            inHotZone = loc.x >= full.maxX - depthX && loc.y > full.minY + 80 && loc.y < full.maxY - 80
        }

        if inHotZone {
            guard let targetScreen = screen(forFrame: full), Self.isMenuBarVisible(on: targetScreen) else {
                dwellWorkItem?.cancel()
                dwellWorkItem = nil
                return
            }
            if !presentation.isExpanded && dwellWorkItem == nil {
                let delay: TimeInterval = isDragging ? 0.05 : 0.20
                let targetFrame = full
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.dwellWorkItem = nil
                    if isDragging {
                        self.presentation.activeTab = .transit
                    }
                    self.show(mode: .hover, onScreenFrame: targetFrame)
                }
                dwellWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        } else {
            dwellWorkItem?.cancel()
            dwellWorkItem = nil

            guard let panel, panel.isVisible, presentation.isExpanded else { return }
            if isAirDropPresenting { return }

            // In other apps, ALWAYS auto-close once the pointer leaves regardless of interaction.
            // In Filo, only auto-close if opened via hover/drag; manual sidebar/toolbar open stays open
            // until the user clicks the top bar handle (or toggles it again).
            let shouldAutoClose = (openMode == .hover) || !NSApp.isActive
            guard shouldAutoClose else { return }
            if isDraggingOverTrigger || NSEvent.pressedMouseButtons != 0 { return }

            let expanded = panel.frame.insetBy(dx: -4, dy: 0)
            let triggerTopBonus = NSRect(
                x: target.anchorRect.minX - 60,
                y: full.maxY - 48,
                width: target.anchorRect.width + 120,
                height: 48
            )
            if !expanded.contains(loc) && !(activeScreenFrame == full && triggerTopBonus.contains(loc)) {
                hide()
            }
        }
    }

    @objc private func menuToggleShelf() { toggle(pinned: true) }
    @objc private func menuLightningSearch() { onTriggerLightningSearch?() }
    @objc private func menuPasteClipboard() {
        if FileTransitStore.shared.pasteClipboardAsFile() != nil {
            presentation.activeTab = .transit
            show(mode: NSApp.isActive ? .manual : .hover, onScreenFrame: nil)
        }
    }
    @objc private func menuOpenMain() {
        NSApp.activate(ignoringOtherApps: true)
        onOpenMainWindow?()
    }
}

/// Invisible notch / top-center drag target that immediately expands the floating shelf when files enter.
private final class NotchTriggerView: NSView {
    var onDragEntered: (() -> Bool)?
    var onDragExited: (() -> Void)?
    var onPerformDrop: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let allowed = onDragEntered?() ?? false
        return allowed ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragExited?()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let classes: [AnyClass] = [NSURL.self]
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = (sender.draggingPasteboard.readObjects(forClasses: classes, options: options) as? [URL]) ?? []
        onPerformDrop?(urls)
        return !urls.isEmpty
    }
}

private enum ShelfTab: String, CaseIterable, Identifiable {
    case transit = "暂存区"
    case downloads = "下载"
    case airDrop = "隔空投送"

    var id: String { rawValue }
}

private struct FloatingShelfView: View {
    @ObservedObject var presentation: ShelfPresentationState
    @ObservedObject var transit: FileTransitStore
    let onDismiss: () -> Void
    let onAirDropPresentingChanged: (Bool) -> Void

    @State private var downloadsItems: [FileItem] = []
    @State private var selectedAirDropURLs: Set<URL> = []
    @State private var isDropTargeted = false
    @State private var isHoveringHandle = false
    @State private var isHoveringPaste = false
    @State private var toastText: String?

    private var bloomAnchor: UnitPoint {
        switch presentation.edge {
        case .topNotch: return .top
        case .left: return .leading
        case .right: return .trailing
        }
    }

    private var closedOffset: CGSize {
        switch presentation.edge {
        case .topNotch: return CGSize(width: 0, height: -18)
        case .left: return CGSize(width: -24, height: 0)
        case .right: return CGSize(width: 24, height: 0)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Clickable top white handle bar to collapse/close the shelf (replaces the old small X button).
            Button(action: onDismiss) {
                Capsule()
                    .fill(FiloTheme.textTertiary.opacity(isHoveringHandle ? 0.90 : (isDropTargeted ? 0.75 : 0.45)))
                    .frame(width: isHoveringHandle ? (presentation.hasNotch ? 78 : 58) : (presentation.hasNotch ? 62 : 44), height: isHoveringHandle ? 5.5 : 4.5)
                    .shadow(color: Color.black.opacity(0.10), radius: 2, y: 1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击收起暂存区")
            .onHover { hovering in
                withAnimation(DesignTokens.springSnappy) {
                    isHoveringHandle = hovering
                }
            }
            .padding(.top, 2)

            // Header
            HStack(spacing: 8) {
                Picker("", selection: $presentation.activeTab) {
                    ForEach(ShelfTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)

                Button {
                    if let created = transit.pasteClipboardAsFile() {
                        withAnimation(DesignTokens.springBouncy) {
                            presentation.activeTab = .transit
                        }
                        showToast("已保存：\(created.lastPathComponent)")
                    } else {
                        showToast("剪贴板中无文字、图片或文件")
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(FiloFont.body)
                        .foregroundStyle(isHoveringPaste ? FiloTheme.accent : .primary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(FiloJellyButtonStyle())
                .onHover { hovering in
                    withAnimation(DesignTokens.springSnappy) {
                        isHoveringPaste = hovering
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isHoveringPaste {
                        Text("把剪贴板粘贴为文件")
                            .font(FiloFont.label)
                            .foregroundStyle(FiloTheme.textPrimary)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .filoCapsule()
                            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                            .offset(y: 26)
                            .allowsHitTesting(false)
                            .transition(.scale(scale: 0.85, anchor: .topTrailing).combined(with: .opacity))
                            .zIndex(50)
                    }
                }
                .help("把剪贴板文字/图片粘贴成文件")
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 8)
            .zIndex(10)

            Divider().opacity(0.4)

            // Tab body
            Group {
                switch presentation.activeTab {
                case .transit:
                    transitView
                case .downloads:
                    downloadsView
                case .airDrop:
                    airDropView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(DesignTokens.springBouncy, value: presentation.activeTab)

            if let toastText {
                Text(toastText)
                    .font(FiloFont.label)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .padding(.vertical, 5)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(width: 420, height: 344)
        .filoPanel(cornerRadius: presentation.edge == .topNotch ? 22 : 18)
        .clipShape(RoundedRectangle(cornerRadius: presentation.edge == .topNotch ? 22 : 18, style: .continuous))
        .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
        .scaleEffect(
            x: presentation.isExpanded ? 1.0 : (presentation.edge == .topNotch ? 0.36 : 0.18),
            y: presentation.isExpanded ? 1.0 : (presentation.edge == .topNotch ? 0.14 : 0.36),
            anchor: bloomAnchor
        )
        .offset(presentation.isExpanded ? .zero : closedOffset)
        .opacity(presentation.isExpanded ? 1.0 : 0.0)
        .padding(24)
        .onAppear {
            loadDownloads()
            syncAirDropSelection()
        }
        .onChange(of: presentation.activeTab) { _, tab in
            if tab == .downloads { loadDownloads() }
            if tab == .airDrop { syncAirDropSelection(autoSelectAllIfEmpty: true) }
        }
        .onChange(of: transit.items) { _, _ in
            syncAirDropSelection()
        }
    }

    private var transitView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Toggle(isOn: $transit.isLocked) {
                    Label("锁定堆叠", systemImage: transit.isLocked ? "lock.fill" : "lock.open")
                        .font(FiloFont.caption)
                }
                .toggleStyle(.button)
                .controlSize(.mini)

                if !transit.items.isEmpty {
                    TransitBatchDragHandle(urls: transit.items) {
                        transit.notifyDraggedOut()
                    }
                    .frame(height: 22)
                }

                Spacer()

                if !transit.items.isEmpty {
                    Button("清空") {
                        withAnimation(DesignTokens.springBouncy) {
                            transit.clear()
                        }
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if transit.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(isDropTargeted ? FiloTheme.accent : .secondary)
                        .scaleEffect(isDropTargeted ? 1.15 : 1.0)
                        .animation(DesignTokens.springJelly, value: isDropTargeted)
                    Text(presentation.hasNotch
                         ? "将文件拖到刘海处自动展开，松开即可暂存"
                         : "将文件拖到顶部中央自动展开，松开即可暂存")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(16)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(transit.items, id: \.self) { url in
                            shelfFileRow(url: url, showRemove: true)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
            }
        }
        .background(isDropTargeted ? FiloTheme.accent.opacity(0.12) : Color.clear)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadFileURLs(from: providers) { urls in
                Task { @MainActor in
                    withAnimation(DesignTokens.springBouncy) {
                        transit.add(urls: urls)
                    }
                }
            }
            return true
        }
    }

    private var downloadsView: some View {
        ScrollView {
            VStack(spacing: 4) {
                if downloadsItems.isEmpty {
                    Text("下载目录为空或暂无读取权限")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                        .padding(.top, 48)
                } else {
                    ForEach(downloadsItems.prefix(40)) { item in
                        if let url = item.url {
                            shelfFileRow(url: url, showRemove: false)
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    private var airDropView: some View {
        let items = transit.items
        let selectedItems = items.filter { selectedAirDropURLs.contains($0) }
        let allSelected = !items.isEmpty && selectedItems.count == items.count

        return VStack(spacing: 8) {
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "wave.3.up.circle")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(isDropTargeted ? FiloTheme.accent : .secondary)
                    Text("暂存区为空，先拖入文件即可隔空投送")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(16)
            } else {
                HStack(spacing: 8) {
                    Button(allSelected ? "取消全选" : "全选") {
                        withAnimation(DesignTokens.springSnappy) {
                            if allSelected {
                                selectedAirDropURLs.removeAll()
                            } else {
                                selectedAirDropURLs = Set(items)
                            }
                        }
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderless)

                    Spacer()

                    Text("已选 \(selectedItems.count) / \(items.count) 项")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(items, id: \.self) { url in
                            let checked = selectedAirDropURLs.contains(url)
                            Button {
                                withAnimation(DesignTokens.springSnappy) {
                                    if checked {
                                        selectedAirDropURLs.remove(url)
                                    } else {
                                        selectedAirDropURLs.insert(url)
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                        .font(FiloFont.title)
                                        .foregroundStyle(checked ? FiloTheme.accent : .secondary)

                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                        .resizable()
                                        .frame(width: 20, height: 20)

                                    Text(url.lastPathComponent)
                                        .font(FiloFont.body)
                                        .lineLimit(1)
                                        .truncationMode(.middle)

                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(checked ? FiloTheme.accent.opacity(0.14) : FiloTheme.surfaceSubtle)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(FiloJellyButtonStyle(scaleDown: 0.97))
                        }
                    }
                    .padding(.horizontal, 10)
                }

                HStack {
                    Spacer()
                    let hasSelection = !selectedItems.isEmpty
                    Button {
                        sendViaAirDrop(urls: selectedItems)
                    } label: {
                        Label(
                            hasSelection ? "隔空投送（\(selectedItems.count) 项）" : "请选择文件",
                            systemImage: "wave.3.up.circle.fill"
                        )
                        .font(FiloFont.label)
                        .foregroundStyle(hasSelection ? Color.white : FiloTheme.textSecondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(hasSelection ? FiloTheme.accent : FiloTheme.hairline)
                        )
                        .shadow(
                            color: hasSelection ? FiloTheme.accent.opacity(0.20) : .clear,
                            radius: 6,
                            y: 2
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(FiloJellyButtonStyle())
                    .disabled(!hasSelection)
                    .animation(DesignTokens.springSnappy, value: hasSelection)
                    Spacer()
                }
                .padding(.bottom, 10)
            }
        }
        .background(isDropTargeted ? FiloTheme.accent.opacity(0.12) : Color.clear)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadFileURLs(from: providers) { urls in
                Task { @MainActor in
                    withAnimation(DesignTokens.springBouncy) {
                        transit.add(urls: urls)
                        selectedAirDropURLs.formUnion(urls)
                    }
                }
            }
            return true
        }
    }

    private func syncAirDropSelection(autoSelectAllIfEmpty: Bool = false) {
        let valid = Set(transit.items)
        selectedAirDropURLs = selectedAirDropURLs.intersection(valid)
        if autoSelectAllIfEmpty && selectedAirDropURLs.isEmpty && !valid.isEmpty {
            selectedAirDropURLs = valid
        }
    }

    private func sendViaAirDrop(urls: [URL]) {
        guard !urls.isEmpty else { return }
        onAirDropPresentingChanged(true)
        if let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) {
            service.perform(withItems: urls)
            showToast("已发起隔空投送（\(urls.count) 项）")
        } else {
            showToast("当前设备暂不支持隔空投送所选文件")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            onAirDropPresentingChanged(false)
        }
    }

    private func shelfFileRow(url: URL, showRemove: Bool) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 20, height: 20)

            Text(url.lastPathComponent)
                .font(FiloFont.body)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            Button {
                QuickLookController.shared.showPreview(for: [FileItem.fromDiskURL(url)])
            } label: {
                Image(systemName: "eye").font(FiloFont.caption)
            }
            .buttonStyle(FiloJellyButtonStyle())
            .help("快速查看")

            Button {
                FileClipboard.shared.copy(urls: [url])
                showToast("已拷贝：\(url.lastPathComponent)")
            } label: {
                Image(systemName: "doc.on.doc").font(FiloFont.caption)
            }
            .buttonStyle(FiloJellyButtonStyle())
            .help("拷贝文件")

            if showRemove {
                Button {
                    withAnimation(DesignTokens.springBouncy) {
                        transit.remove(url: url)
                    }
                } label: {
                    Image(systemName: "xmark").font(FiloFont.caption).foregroundStyle(FiloTheme.textSecondary)
                }
                .buttonStyle(FiloJellyButtonStyle())
                .help("从暂存区移除")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(FiloTheme.surfaceSubtle))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            FileOperations.openItem(url)
        }
        .onDrag {
            NSItemProvider(contentsOf: url) ?? NSItemProvider(object: url as NSURL)
        }
    }

    private func loadDownloads() {
        let dl = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        Task.detached(priority: .userInitiated) {
            let list = (try? FileOperations.listDirectory(url: dl, showHidden: false)) ?? []
            let sorted = FileItem.sort(list, by: .dateModified, order: .descending, foldersFirst: false)
            await MainActor.run { downloadsItems = sorted }
        }
    }

    private func showToast(_ msg: String) {
        withAnimation(DesignTokens.springSnappy) {
            toastText = msg
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation(DesignTokens.springSilk) {
                if toastText == msg { toastText = nil }
            }
        }
    }
}

/// AppKit multi-file drag handle so the entire stacked Transit batch can be dragged together in one gesture.
private struct TransitBatchDragHandle: NSViewRepresentable {
    let urls: [URL]
    let onDragCompleted: () -> Void

    func makeNSView(context: Context) -> TransitDragStackNSView {
        let v = TransitDragStackNSView()
        v.urls = urls
        v.onDragCompleted = onDragCompleted
        return v
    }

    func updateNSView(_ nsView: TransitDragStackNSView, context: Context) {
        nsView.urls = urls
        nsView.onDragCompleted = onDragCompleted
        nsView.updateLabel()
    }
}

private final class TransitDragStackNSView: NSView, NSDraggingSource {
    var urls: [URL] = []
    var onDragCompleted: (() -> Void)?
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.backgroundColor = NSColor.filoAccentSoft.cgColor
        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = .filoAccent
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = NSColor.filoAccentSoft.cgColor
        label.textColor = .filoAccent
    }

    func updateLabel() {
        label.stringValue = "⠿ 整批拖拽（\(urls.count) 项）"
    }

    override func mouseDragged(with event: NSEvent) {
        guard !urls.isEmpty else { return }
        let draggingItems: [NSDraggingItem] = urls.enumerated().map { idx, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 32, height: 32)
            item.setDraggingFrame(NSRect(x: CGFloat(idx) * 4, y: 0, width: 32, height: 32), contents: icon)
            return item
        }
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .move]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation != [] {
            onDragCompleted?()
        }
    }
}
