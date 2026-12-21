import AppKit
import Combine
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class FloatingShelfController: NSObject {
    static let shared = FloatingShelfController()

    private var panel: NSPanel?
    private var statusItem: NSStatusItem?
    private var globalMouseMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var cachedScreenFrames: [NSRect] = []
    private var lastMouseCheckTime: CFTimeInterval = 0
    private let mouseCheckInterval: CFTimeInterval = 0.05 // ~20 Hz throttle
    private var pendingEdgeCheckWorkItem: DispatchWorkItem?
    private var dwellWorkItem: DispatchWorkItem?
    private var isPinned = false
    private var cancellables: Set<AnyCancellable> = []

    var onOpenMainWindow: (() -> Void)?
    var onOpenLocationInMain: ((BrowserLocation) -> Void)?
    var onTriggerLightningSearch: (() -> Void)?

    func start(settings: AppSettings) {
        refreshCachedScreenFrames()
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshCachedScreenFrames()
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
            .sink { [weak self] enabled in self?.updateEdgeMonitor(enabled: enabled) }
            .store(in: &cancellables)
    }

    func stop() {
        dwellWorkItem?.cancel()
        dwellWorkItem = nil
        pendingEdgeCheckWorkItem?.cancel()
        pendingEdgeCheckWorkItem = nil
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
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

    private func refreshCachedScreenFrames() {
        cachedScreenFrames = NSScreen.screens.map(\.frame)
    }

    func toggle(pinned: Bool = true) {
        if let panel, panel.isVisible {
            isPinned = false
            panel.orderOut(nil)
        } else {
            isPinned = pinned
            show()
        }
    }

    func show() {
        ensurePanel()
        guard let panel else { return }
        positionPanel(panel, edge: AppSettings.shared.floatingEdge)
        panel.orderFrontRegardless()
    }

    func hide() {
        isPinned = false
        panel?.orderOut(nil)
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 340),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = FloatingShelfView(
            transit: FileTransitStore.shared,
            settings: AppSettings.shared,
            scopeManager: SecurityScopeManager.shared,
            onDismiss: { [weak self] in self?.hide() },
            onOpenInMain: { [weak self] loc in
                NSApp.activate(ignoringOtherApps: true)
                self?.onOpenLocationInMain?(loc)
            }
        )
        p.contentView = NSHostingView(rootView: root)
        self.panel = p
    }

    private func positionPanel(_ panel: NSPanel, edge: FloatingEdge) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
            return
        }
        let frame = screen.visibleFrame
        let size = panel.frame.size
        let origin: NSPoint
        switch edge {
        case .topNotch:
            origin = NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 6)
        case .left:
            origin = NSPoint(x: frame.minX + 8, y: frame.midY - size.height / 2)
        case .right:
            origin = NSPoint(x: frame.maxX - size.width - 8, y: frame.midY - size.height / 2)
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
        dwellWorkItem?.cancel()
        dwellWorkItem = nil
        pendingEdgeCheckWorkItem?.cancel()
        pendingEdgeCheckWorkItem = nil
        guard enabled else { return }

        refreshCachedScreenFrames()
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            guard let self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let elapsed = now - self.lastMouseCheckTime
            if elapsed >= self.mouseCheckInterval {
                self.pendingEdgeCheckWorkItem?.cancel()
                self.pendingEdgeCheckWorkItem = nil
                self.lastMouseCheckTime = now
                self.checkEdgeHover()
            } else if self.pendingEdgeCheckWorkItem == nil {
                // Schedule a trailing check so a fast swipe that stops on the screen edge isn't dropped.
                let delay = self.mouseCheckInterval - elapsed
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingEdgeCheckWorkItem = nil
                    self.lastMouseCheckTime = CFAbsoluteTimeGetCurrent()
                    self.checkEdgeHover()
                }
                self.pendingEdgeCheckWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
    }

    private func checkEdgeHover() {
        guard AppSettings.shared.floatingShelfEnabled else { return }
        let loc = NSEvent.mouseLocation
        let frames = cachedScreenFrames.isEmpty ? NSScreen.screens.map(\.frame) : cachedScreenFrames
        guard let full = frames.first(where: { $0.contains(loc) }) ?? frames.first else { return }
        let edge = AppSettings.shared.floatingEdge

        let inHotZone: Bool
        switch edge {
        case .topNotch:
            let notchWidth: CGFloat = 260
            inHotZone = loc.y >= full.maxY - 4 && abs(loc.x - full.midX) <= notchWidth / 2
        case .left:
            inHotZone = loc.x <= full.minX + 3 && loc.y > full.minY + 80 && loc.y < full.maxY - 80
        case .right:
            inHotZone = loc.x >= full.maxX - 3 && loc.y > full.minY + 80 && loc.y < full.maxY - 80
        }

        if inHotZone {
            if panel?.isVisible != true && dwellWorkItem == nil {
                let work = DispatchWorkItem { [weak self] in
                    self?.dwellWorkItem = nil
                    self?.isPinned = false
                    self?.show()
                }
                dwellWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
            }
        } else {
            dwellWorkItem?.cancel()
            dwellWorkItem = nil
            if let panel, panel.isVisible, !isPinned {
                let expanded = panel.frame.insetBy(dx: -24, dy: -24)
                if !expanded.contains(loc) {
                    panel.orderOut(nil)
                }
            }
        }
    }

    @objc private func menuToggleShelf() { toggle(pinned: true) }
    @objc private func menuLightningSearch() { onTriggerLightningSearch?() }
    @objc private func menuPasteClipboard() {
        if FileTransitStore.shared.pasteClipboardAsFile() != nil {
            isPinned = true
            show()
        }
    }
    @objc private func menuOpenMain() {
        NSApp.activate(ignoringOtherApps: true)
        onOpenMainWindow?()
    }
}

private enum ShelfTab: String, CaseIterable, Identifiable {
    case transit = "暂存区"
    case downloads = "下载"
    case favorites = "收藏"
    case folders = "快捷目录"

    var id: String { rawValue }
}

private struct FloatingShelfView: View {
    @ObservedObject var transit: FileTransitStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var scopeManager: SecurityScopeManager
    let onDismiss: () -> Void
    let onOpenInMain: (BrowserLocation) -> Void

    @State private var activeTab: ShelfTab = .transit
    @State private var downloadsItems: [FileItem] = []
    @State private var isDropTargeted = false
    @State private var toastText: String?

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Picker("", selection: $activeTab) {
                    ForEach(ShelfTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)

                Button {
                    if let created = transit.pasteClipboardAsFile() {
                        activeTab = .transit
                        showToast("已保存：\(created.lastPathComponent)")
                    } else {
                        showToast("剪贴板中无文字、图片或文件")
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .help("把剪贴板文字/图片粘贴成文件")

                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider().opacity(0.4)

            // Tab body
            Group {
                switch activeTab {
                case .transit:
                    transitView
                case .downloads:
                    downloadsView
                case .favorites:
                    favoritesView
                case .folders:
                    authorizedFoldersView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let toastText {
                Text(toastText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 5)
            }
        }
        .frame(width: 420, height: 340)
        .filoGlassRounded(cornerRadius: 18)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear { loadDownloads() }
        .onChange(of: activeTab) { _, tab in
            if tab == .downloads { loadDownloads() }
        }
    }

    private var transitView: some View {
        VStack(spacing: 8) {
            // Controls row: lock stacking + drag entire stack + clear
            HStack(spacing: 8) {
                Toggle(isOn: $transit.isLocked) {
                    Label("锁定堆叠", systemImage: transit.isLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 11))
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
                    Button("清空") { transit.clear() }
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
                        .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
                    Text("将文件拖入此处暂存，或点右上角把剪贴板粘贴成文件")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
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
        .background(isDropTargeted ? Color.accentColor.opacity(0.12) : Color.clear)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadFileURLs(from: providers) { urls in
                Task { @MainActor in
                    transit.add(urls: urls)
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
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

    private var favoritesView: some View {
        ScrollView {
            VStack(spacing: 4) {
                let paths = settings.favoritePaths.filter { FileManager.default.fileExists(atPath: $0) }
                if paths.isEmpty {
                    Text("暂无个人收藏，可把文件夹拖入左侧栏添加")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 48)
                } else {
                    ForEach(paths, id: \.self) { path in
                        let url = URL(fileURLWithPath: path)
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill").foregroundStyle(.blue)
                            Text(FileManager.default.displayName(atPath: path)).font(.system(size: 12)).lineLimit(1)
                            Spacer()
                            Button("打开") { onOpenInMain(.directory(url)) }
                                .controlSize(.mini)
                                .filoGlassButton()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                    }
                }
            }
            .padding(10)
        }
    }

    private var authorizedFoldersView: some View {
        ScrollView {
            VStack(spacing: 4) {
                if scopeManager.authorizedFolders.isEmpty {
                    Text("暂无已授权目录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 48)
                } else {
                    ForEach(scopeManager.authorizedFolders) { folder in
                        if let url = scopeManager.url(for: folder) {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill").foregroundStyle(.blue)
                                VStack(alignment: .leading) {
                                    Text(folder.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                    Text(folder.originalPath).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button("打开") { onOpenInMain(.directory(url)) }
                                    .controlSize(.mini)
                                    .filoGlassButton()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    private func shelfFileRow(url: URL, showRemove: Bool) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 20, height: 20)

            Text(url.lastPathComponent)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            Button {
                QuickLookController.shared.showPreview(for: [FileItem.fromDiskURL(url)])
            } label: {
                Image(systemName: "eye").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .help("快速查看")

            Button {
                FileClipboard.shared.copy(urls: [url])
                showToast("已拷贝：\(url.lastPathComponent)")
            } label: {
                Image(systemName: "doc.on.doc").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .help("拷贝文件")

            if showRemove {
                Button {
                    transit.remove(url: url)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("从暂存区移除")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))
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
        toastText = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if toastText == msg { toastText = nil }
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
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor

        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = .controlAccentColor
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
