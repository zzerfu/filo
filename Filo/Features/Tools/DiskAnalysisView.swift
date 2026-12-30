import AppKit
import FiloCore
import SwiftUI

// MARK: - Window Controller

@MainActor
final class DiskAnalysisWindowController: NSObject, NSWindowDelegate {
    static let shared = DiskAnalysisWindowController()

    private var window: NSWindow?
    private let store = DiskAnalysisStore()

    var onOpenInFilo: ((URL, Bool) -> Void)?
    var onTrashCompleted: (([URL]) -> Void)?
    var onScanCompleted: (() -> Void)?

    private override init() {
        super.init()
    }

    func open(rootURL: URL? = nil) {
        let target = (rootURL ?? FileManager.default.homeDirectoryForCurrentUser).standardizedFileURL
        store.onOpenInFilo = { [weak self] url, newTab in
            self?.onOpenInFilo?(url, newTab)
        }
        store.onTrashCompleted = { [weak self] urls in
            self?.onTrashCompleted?(urls)
        }
        store.onScanCompleted = { [weak self] in
            self?.onScanCompleted?()
        }

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if store.targetURL.standardizedFileURL.path != target.path || (store.result == nil && !store.isScanning) {
                store.startScan(url: target)
            }
            return
        }

        let initialSize = NSSize(width: 1020, height: 660)
        let origin = computeCenteredOrigin(size: initialSize)
        let win = NSWindow(
            contentRect: NSRect(origin: origin, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "磁盘空间分析"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 840, height: 540)
        win.backgroundColor = .filoCanvas
        win.delegate = self

        let contentView = DiskAnalysisRootView(store: store, onClose: { [weak win] in
            win?.close()
        })
        win.contentView = NSHostingView(rootView: contentView)
        self.window = win

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        store.startScan(url: target)
    }

    func windowWillClose(_ notification: Notification) {
        store.stopScan()
        window = nil
    }

    private func computeCenteredOrigin(size: NSSize) -> NSPoint {
        if let mainWin = FiloMainWindowRegistry.activeWindow() {
            let winFrame = mainWin.frame
            let visible = (mainWin.screen ?? NSScreen.main)?.visibleFrame ?? winFrame
            let rawX = winFrame.midX - size.width / 2
            let rawY = winFrame.midY - size.height / 2
            let minX = visible.minX + 20
            let maxX = max(minX, visible.maxX - size.width - 20)
            let minY = visible.minY + 20
            let maxY = max(minY, visible.maxY - size.height - 20)
            return NSPoint(
                x: min(max(minX, rawX), maxX).rounded(),
                y: min(max(minY, rawY), maxY).rounded()
            )
        }
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1280, height: 800)
        return NSPoint(
            x: (visible.midX - size.width / 2).rounded(),
            y: (visible.midY - size.height / 2).rounded()
        )
    }
}

// MARK: - View Modes & Filters

enum DiskAnalysisViewMode: String, CaseIterable, Identifiable {
    case sunburst
    case treemap
    case largeFiles

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sunburst: return "旭日图"
        case .treemap: return "矩形树图"
        case .largeFiles: return "大文件排行"
        }
    }

    var systemImage: String {
        switch self {
        case .sunburst: return "chart.pie"
        case .treemap: return "square.grid.3x2"
        case .largeFiles: return "list.number"
        }
    }
}

enum DiskLargeFileSizeFilter: String, CaseIterable, Identifiable {
    case all
    case mb10
    case mb100
    case mb500
    case gb1

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部大小"
        case .mb10: return "≥ 10 MB"
        case .mb100: return "≥ 100 MB"
        case .mb500: return "≥ 500 MB"
        case .gb1: return "≥ 1 GB"
        }
    }

    var minBytes: Int64 {
        switch self {
        case .all: return 0
        case .mb10: return 10 * 1_000_000
        case .mb100: return 100 * 1_000_000
        case .mb500: return 500 * 1_000_000
        case .gb1: return 1_000_000_000
        }
    }
}

enum DiskFileAgeFilter: String, CaseIterable, Identifiable {
    case all
    case days30
    case days180
    case year1

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部时间"
        case .days30: return "30 天未修改"
        case .days180: return "半年未修改"
        case .year1: return "1 年未修改"
        }
    }

    var cutoffDate: Date? {
        let now = Date()
        switch self {
        case .all: return nil
        case .days30: return now.addingTimeInterval(-30 * 86_400)
        case .days180: return now.addingTimeInterval(-180 * 86_400)
        case .year1: return now.addingTimeInterval(-365 * 86_400)
        }
    }
}

// MARK: - Isolated High-Frequency Hover State & Icon Cache

/// Dedicated hover coordinator decoupled from `DiskAnalysisStore` so moving the cursor across chart
/// slices or list rows never re-evaluates the window header, breadcrumbs, volume bar, or base Canvas.
@MainActor
final class DiskHoverState: ObservableObject {
    static let hoverSpring = Animation.spring(duration: 0.24, bounce: 0.14)

    @Published var hoveredNodeID: String?
    @Published var hoveredBranchID: String?

    func setHover(nodeID: String?, branchID: String? = nil) {
        let resolvedBranch = branchID ?? nodeID
        if hoveredNodeID == nodeID && hoveredBranchID == resolvedBranch {
            return
        }
        withAnimation(Self.hoverSpring) {
            hoveredNodeID = nodeID
            hoveredBranchID = resolvedBranch
        }
    }

    func clearIfMatching(_ id: String) {
        guard hoveredNodeID == id || hoveredBranchID == id else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            hoveredNodeID = nil
            hoveredBranchID = nil
        }
    }

    func clear() {
        guard hoveredNodeID != nil || hoveredBranchID != nil else { return }
        withAnimation(.easeOut(duration: 0.16)) {
            hoveredNodeID = nil
            hoveredBranchID = nil
        }
    }
}

/// Bounded in-memory icon cache so Disk Analysis list rows never call `NSWorkspace.icon(forFile:)` on hover ticks.
private final class DiskRowIconCache: @unchecked Sendable {
    static let shared = DiskRowIconCache()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1000
        return c
    }()

    func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }
        let img = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(img, forKey: key)
        return img
    }
}

// MARK: - Store

@MainActor
final class DiskAnalysisStore: ObservableObject {
    let hoverState = DiskHoverState()

    @Published var targetURL: URL = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    @Published var volumes: [DiskVolumeInfo] = []
    @Published var currentVolume: DiskVolumeInfo?
    @Published var isScanning: Bool = false
    @Published var progress: DiskScanProgress?
    @Published var result: DiskAnalysisResult?
    @Published var focusedNodeID: String?
    @Published var viewMode: DiskAnalysisViewMode = .sunburst
    @Published var selectedCategoryFilter: DiskFileCategory? = nil
    @Published var minSizeFilter: DiskLargeFileSizeFilter = .all
    @Published var ageFilter: DiskFileAgeFilter = .all
    @Published var fileSearchText: String = ""
    @Published var statusToast: String?

    var onOpenInFilo: ((URL, Bool) -> Void)?
    var onTrashCompleted: (([URL]) -> Void)?
    var onScanCompleted: (() -> Void)?

    private var scanTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var scanGeneration: UInt64 = 0

    var focusedNode: DiskAnalysisNode? {
        guard let result else { return nil }
        if let id = focusedNodeID, let found = result.rootNode.node(forID: id) {
            return found
        }
        return result.rootNode
    }

    var breadcrumbs: [DiskAnalysisNode] {
        guard let result else { return [] }
        if let id = focusedNodeID, let path = result.rootNode.breadcrumbPath(to: id) {
            return path
        }
        return [result.rootNode]
    }

    var canGoUp: Bool {
        breadcrumbs.count > 1
    }

    var filteredLargeFiles: [DiskFileEntry] {
        guard let result else { return [] }
        let query = fileSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let minBytes = minSizeFilter.minBytes
        let cutoff = ageFilter.cutoffDate

        return result.largestFiles.filter { entry in
            if let cat = selectedCategoryFilter, entry.category != cat {
                return false
            }
            if entry.sizeBytes < minBytes {
                return false
            }
            if let cutoff {
                guard let mtime = entry.modificationDate, mtime <= cutoff else {
                    return false
                }
            }
            if !query.isEmpty {
                let nameMatch = entry.name.lowercased().contains(query)
                let pathMatch = entry.parentPath.lowercased().contains(query)
                if !nameMatch && !pathMatch {
                    return false
                }
            }
            return true
        }
    }

    func refreshVolumes() {
        let target = targetURL
        Task.detached(priority: .utility) {
            let discovered = DiskVolumeInfo.discoverVolumes()
            let current = DiskVolumeInfo.volumeInfo(for: target)
            await MainActor.run { [weak self] in
                self?.volumes = discovered
                self?.currentVolume = current
            }
        }
    }

    func startScan(url: URL) {
        let clean = url.standardizedFileURL
        scanTask?.cancel()
        scanGeneration &+= 1
        let gen = scanGeneration

        targetURL = clean
        isScanning = true
        progress = nil
        result = nil
        focusedNodeID = clean.path
        hoverState.clear()
        refreshVolumes()

        let scopeToken = SecurityScopeManager.shared.beginAccess(to: [clean])
        let emitProgress: @Sendable (DiskScanProgress) -> Void = { [weak self] snap in
            guard let store = self else { return }
            Task { @MainActor in
                guard store.scanGeneration == gen else { return }
                store.progress = snap
            }
        }
        scanTask = Task { [weak self] in
            defer { scopeToken.endAccess() }
            let scanResult = await DiskAnalysisEngine.scanAsync(
                rootURL: clean,
                maxLargestFiles: 300,
                maxDirectFilesPerFolder: 180,
                progressInterval: 0.12,
                onProgress: emitProgress
            )

            guard let self, self.scanGeneration == gen else { return }
            self.isScanning = false
            self.result = scanResult
            self.focusedNodeID = scanResult.rootNode.id
            self.progress = nil

            if !scanResult.wasCancelled {
                FolderSizeService.shared.seed(from: scanResult.rootNode)
                self.onScanCompleted?()
            }
            self.refreshVolumes()
        }
    }

    func stopScan() {
        scanTask?.cancel()
    }

    func drillInto(_ node: DiskAnalysisNode) {
        guard node.canDrillDown else { return }
        hoverState.clear()
        withAnimation(DesignTokens.springSnappy) {
            focusedNodeID = node.id
        }
    }

    func drillUp() {
        let crumbs = breadcrumbs
        guard crumbs.count > 1 else { return }
        hoverState.clear()
        withAnimation(DesignTokens.springSnappy) {
            focusedNodeID = crumbs[crumbs.count - 2].id
        }
    }

    func focusBreadcrumb(_ node: DiskAnalysisNode) {
        hoverState.clear()
        withAnimation(DesignTokens.springSnappy) {
            focusedNodeID = node.id
        }
    }

    func openInFilo(url: URL, newTab: Bool) {
        let target: URL
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            target = url
        } else {
            target = url.deletingLastPathComponent()
        }
        onOpenInFilo?(target, newTab)
        NSApp.activate(ignoringOtherApps: true)
    }

    func quickLook(url: URL) {
        let item = FileItem.fromDiskURL(url)
        guard PreviewSafetyPolicy.canUseQuickLook(for: item) else {
            showToast(PreviewSafetyPolicy.blockedPreviewMessage(for: item))
            return
        }
        QuickLookController.shared.togglePreview(for: [item])
    }

    func trashItem(id: String, url: URL, name: String) {
        let scopeToken = SecurityScopeManager.shared.beginAccess(to: [url, url.deletingLastPathComponent()])
        Task { [weak self] in
            let trashedResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                defer { scopeToken.endAccess() }
                do {
                    try FileOperations.trashItems([url])
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            switch trashedResult {
            case .success:
                SystemSoundFeedback.playMoveToTrash()
                LocalFileIndex.shared.remove(urls: [url])
                FolderSizeService.shared.invalidate(ancestorsOf: [url])
                if let current = self.result {
                    let updated = current.removingNode(id: id)
                    self.result = updated
                    if let focusID = self.focusedNodeID, updated.rootNode.node(forID: focusID) == nil {
                        self.focusedNodeID = updated.rootNode.id
                    }
                }
                if self.hoverState.hoveredNodeID == id || self.hoverState.hoveredBranchID == id {
                    self.hoverState.clear()
                }
                self.refreshVolumes()
                self.onTrashCompleted?([url])
                self.showToast("已将「\(name)」移到废纸篓")
            case .failure(let error):
                self.showToast("无法移到废纸篓：\(error.localizedDescription)")
            }
        }
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(DesignTokens.springSnappy) {
            statusToast = message
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(DesignTokens.springSnappy) {
                self?.statusToast = nil
            }
        }
    }
}

// MARK: - Harmonious Palette

private enum DiskChartPalette {
    static let branchColors: [Color] = [
        Color(red: 0.24, green: 0.51, blue: 0.98), // Blue
        Color(red: 0.38, green: 0.42, blue: 0.96), // Indigo
        Color(red: 0.14, green: 0.68, blue: 0.65), // Teal
        Color(red: 0.20, green: 0.72, blue: 0.47), // Emerald
        Color(red: 0.95, green: 0.62, blue: 0.18), // Amber
        Color(red: 0.94, green: 0.42, blue: 0.35), // Coral
        Color(red: 0.85, green: 0.33, blue: 0.56), // Rose
        Color(red: 0.64, green: 0.40, blue: 0.94), // Violet
        Color(red: 0.18, green: 0.67, blue: 0.88), // Cyan
        Color(red: 0.56, green: 0.64, blue: 0.74)  // Slate
    ]

    static func branchColor(index: Int, depth: Int = 0, synthetic: Bool = false) -> Color {
        if synthetic {
            return Color.secondary.opacity(0.32)
        }
        let base = branchColors[index % branchColors.count]
        let opacity = max(0.50, 1.0 - Double(depth) * 0.14)
        return base.opacity(opacity)
    }

    static func categoryColor(_ category: DiskFileCategory) -> Color {
        switch category {
        case .video: return branchColors[5]
        case .archiveAndImage: return branchColors[4]
        case .application: return branchColors[0]
        case .image: return branchColors[6]
        case .audio: return branchColors[7]
        case .documentAndCode: return branchColors[2]
        case .cacheAndBuild: return branchColors[8]
        case .other: return branchColors[9]
        }
    }
}

// MARK: - Root View

struct DiskAnalysisRootView: View {
    @ObservedObject var store: DiskAnalysisStore
    @ObservedObject private var settings = AppSettings.shared
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Rectangle().fill(FiloTheme.hairline).frame(height: 1)

            if let volume = store.currentVolume {
                volumeOverviewStrip(volume: volume)
                Rectangle().fill(FiloTheme.hairline).frame(height: 1)
            }

            mainContentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle().fill(FiloTheme.hairline).frame(height: 1)
            bottomFooterStrip
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(FiloTheme.canvas)
        .overlay(alignment: .bottom) {
            if let toast = store.statusToast {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(FiloTheme.statusGood)
                    Text(toast)
                        .font(FiloFont.label)
                        .foregroundStyle(FiloTheme.textPrimary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(FiloTheme.surface)
                        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                )
                .overlay(Capsule().strokeBorder(FiloTheme.hairlineStrong, lineWidth: 1))
                .padding(.bottom, 52)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .tint(settings.theme == .duoGit ? FiloTheme.accent : nil)
    }

    // MARK: - Header

    private var topHeaderBar: some View {
        HStack(spacing: 12) {
            // Reserve space for macOS traffic lights on fullSizeContentView titlebar
            Spacer().frame(width: 68)

            Menu {
                Section("常用目录") {
                    let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
                    Button("用户主目录 (\(home.lastPathComponent))", systemImage: "house") {
                        store.startScan(url: home)
                    }
                    Button("应用程序 (/Applications)", systemImage: "square.grid.2x2") {
                        store.startScan(url: URL(fileURLWithPath: "/Applications"))
                    }
                    Button("下载", systemImage: "arrow.down.circle") {
                        store.startScan(url: home.appendingPathComponent("Downloads"))
                    }
                    Button("文稿", systemImage: "doc") {
                        store.startScan(url: home.appendingPathComponent("Documents"))
                    }
                    Button("资源库 (~/Library)", systemImage: "books.vertical") {
                        store.startScan(url: home.appendingPathComponent("Library"))
                    }
                }

                if !store.volumes.isEmpty {
                    Section("已挂载卷") {
                        ForEach(store.volumes) { vol in
                            Button {
                                store.startScan(url: vol.url)
                            } label: {
                                Label(
                                    "\(vol.name)（已用 \(FileFormatting.formatSize(vol.usedBytes)) / \(FileFormatting.formatSize(vol.totalBytes))）",
                                    systemImage: vol.isInternal ? "internaldrive" : "externaldrive"
                                )
                            }
                        }
                    }
                }

                Divider()
                Button("选择任意文件夹…", systemImage: "folder.badge.plus") {
                    pickFolderToScan()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: store.targetURL.path))
                        .resizable()
                        .frame(width: 18, height: 18)
                    Text(store.targetURL.path == "/" ? (store.currentVolume?.name ?? "Macintosh HD") : store.targetURL.lastPathComponent)
                        .font(FiloFont.title)
                        .foregroundStyle(FiloTheme.textPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(FiloTheme.textTertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
                        .fill(FiloTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
                        .strokeBorder(FiloTheme.borderCard, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help("切换扫描目录或磁盘卷")

            Spacer()

            Picker("", selection: $store.viewMode) {
                ForEach(DiskAnalysisViewMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)

            Spacer()

            if store.isScanning {
                Button {
                    store.stopScan()
                } label: {
                    Label("停止扫描", systemImage: "stop.circle")
                }
                .controlSize(.small)
                .filoButton()
            } else {
                Button {
                    store.startScan(url: store.targetURL)
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .filoButton()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .background(FiloTheme.canvas)
    }

    // MARK: - Volume Capacity Overview Strip

    private func volumeOverviewStrip(volume: DiskVolumeInfo) -> some View {
        let barColor: Color = volume.usedFraction > 0.90
            ? FiloTheme.statusFailed
            : (volume.usedFraction > 0.78 ? .orange : FiloTheme.accent)
        let scannedBytes = store.isScanning
            ? (store.progress?.scannedBytes ?? 0)
            : (store.result?.rootNode.sizeBytes ?? 0)
        let scannedShare = volume.totalBytes > 0 ? min(1.0, Double(scannedBytes) / Double(volume.totalBytes)) : 0

        return HStack(spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: volume.isInternal ? "internaldrive.fill" : "externaldrive.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(FiloTheme.textSecondary)
                Text(volume.name)
                    .font(FiloFont.label)
                    .foregroundStyle(FiloTheme.textPrimary)
                Text("可用 \(FileFormatting.formatSize(volume.availableBytes)) / 共 \(FileFormatting.formatSize(volume.totalBytes))")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .monospacedDigit()
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(FiloTheme.track)
                    Capsule()
                        .fill(barColor.opacity(0.32))
                        .frame(width: max(4, geo.size.width * volume.usedFraction))
                    if scannedBytes > 0 {
                        Capsule()
                            .fill(FiloTheme.accent)
                            .frame(width: max(4, geo.size.width * scannedShare))
                    }
                }
            }
            .frame(height: 7)

            if scannedBytes > 0 {
                Text("当前分析 \(FileFormatting.formatSize(scannedBytes))")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.accent)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(FiloTheme.surface)
    }

    // MARK: - Main Content

    @ViewBuilder
    private var mainContentArea: some View {
        if store.isScanning && store.result == nil {
            liveScanningView
        } else if let result = store.result {
            switch store.viewMode {
            case .sunburst, .treemap:
                visualAndListSplitView(result: result)
            case .largeFiles:
                LargeFilesAnalysisView(store: store, result: result)
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "chart.pie")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(FiloTheme.textTertiary)
                Text("选择目录或磁盘开始空间分析")
                    .font(FiloFont.title)
                    .foregroundStyle(FiloTheme.textSecondary)
                Button("开始扫描") {
                    store.startScan(url: store.targetURL)
                }
                .filoButton(prominent: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Live Streaming Scan State

    private var liveScanningView: some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在实时扫描磁盘占用…")
                        .font(FiloFont.title)
                        .foregroundStyle(FiloTheme.textPrimary)
                }

                if let prog = store.progress {
                    HStack(spacing: 18) {
                        FiloMetric(value: FileFormatting.formatSize(prog.scannedBytes), label: "已统计体积", compact: true)
                        FiloMetric(value: "\(prog.fileCount)", label: "文件数", compact: true)
                        FiloMetric(value: "\(prog.folderCount)", label: "文件夹数", compact: true)
                        FiloMetric(value: String(format: "%.1fs", prog.elapsedSeconds), label: "耗时", compact: true)
                    }
                    .padding(.top, 4)

                    Text(prog.currentPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(FiloTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 640)
                }
            }
            .padding(.top, 24)

            if let preview = store.progress?.topPreviewChildren, !preview.isEmpty {
                let maxSize = max(1, preview.first?.sizeBytes ?? 1)
                VStack(alignment: .leading, spacing: 8) {
                    Text("实时 Top 目录排行")
                        .font(FiloFont.label)
                        .foregroundStyle(FiloTheme.textSecondary)
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(Array(preview.enumerated()), id: \.element.id) { idx, child in
                                let ratio = min(1.0, Double(child.sizeBytes) / Double(maxSize))
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(DiskChartPalette.branchColor(index: idx))
                                        .frame(width: 8, height: 8)
                                    Text(child.name)
                                        .font(FiloFont.body)
                                        .foregroundStyle(FiloTheme.textPrimary)
                                        .lineLimit(1)
                                        .frame(width: 180, alignment: .leading)
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(FiloTheme.track)
                                            Capsule()
                                                .fill(DiskChartPalette.branchColor(index: idx).opacity(0.85))
                                                .frame(width: max(4, geo.size.width * ratio))
                                        }
                                    }
                                    .frame(height: 8)
                                    Text(FileFormatting.formatSize(child.sizeBytes))
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(FiloTheme.textSecondary)
                                        .monospacedDigit()
                                        .frame(width: 86, alignment: .trailing)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 280)
                }
                .padding(16)
                .filoCard(cornerRadius: FiloTheme.radiusCard)
                .frame(maxWidth: 680)
            }

            Spacer()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Split Visualization + Ranked List

    private func visualAndListSplitView(result: DiskAnalysisResult) -> some View {
        let focused = store.focusedNode ?? result.rootNode

        return VStack(spacing: 0) {
            breadcrumbBar
            Rectangle().fill(FiloTheme.hairline).frame(height: 1)

            HStack(spacing: 12) {
                // Left: Interactive Chart Card
                VStack(spacing: 0) {
                    if store.viewMode == .sunburst {
                        SunburstChartView(
                            rootNode: focused,
                            canGoUp: store.canGoUp,
                            hoverState: store.hoverState,
                            onSelectNode: { node in
                                if node.canDrillDown {
                                    store.drillInto(node)
                                } else if let url = node.url {
                                    store.quickLook(url: url)
                                }
                            },
                            onGoUp: { store.drillUp() }
                        )
                    } else {
                        TreemapChartView(
                            rootNode: focused,
                            hoverState: store.hoverState,
                            onSelectNode: { node in
                                if node.canDrillDown {
                                    store.drillInto(node)
                                } else if let url = node.url {
                                    store.quickLook(url: url)
                                }
                            }
                        )
                    }
                }
                .frame(minWidth: 370, maxWidth: .infinity, maxHeight: .infinity)
                .filoCard(cornerRadius: FiloTheme.radiusCard)

                // Right: Ranked Children List Card (isolated hover observer + gliding highlight pill)
                DiskRankedListView(
                    focused: focused,
                    hoverState: store.hoverState,
                    onDrillDown: { store.drillInto($0) },
                    onOpenInFilo: { url, newTab in store.openInFilo(url: url, newTab: newTab) },
                    onQuickLook: { url in store.quickLook(url: url) },
                    onRevealInFinder: { url in FileOperations.revealInFinder([url]) },
                    onTrash: { node in
                        if let url = node.url {
                            store.trashItem(id: node.id, url: url, name: node.name)
                        }
                    }
                )
                .frame(width: 410)
                .frame(maxHeight: .infinity)
                .filoCard(cornerRadius: FiloTheme.radiusCard)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Breadcrumbs

    private var breadcrumbBar: some View {
        HStack(spacing: 8) {
            Button {
                store.drillUp()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(FiloHeaderButtonStyle())
            .disabled(!store.canGoUp)
            .help("返回上一级目录")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(store.breadcrumbs.enumerated()), id: \.element.id) { idx, node in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(FiloTheme.textTertiary)
                        }
                        let isCurrent = (idx == store.breadcrumbs.count - 1)
                        Button {
                            store.focusBreadcrumb(node)
                        } label: {
                            Text(node.name)
                                .font(isCurrent ? FiloFont.label : FiloFont.caption)
                                .foregroundStyle(isCurrent ? FiloTheme.textPrimary : FiloTheme.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isCurrent ? FiloTheme.accentSoft : .clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer()

            if let focusedURL = store.focusedNode?.url {
                Button {
                    store.openInFilo(url: focusedURL, newTab: true)
                } label: {
                    Label("在 Filo 打开", systemImage: "arrow.up.forward.app")
                }
                .controlSize(.small)
                .filoButton()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(FiloTheme.surface)
    }

    // MARK: - Bottom Category Breakdown Footer

    private var bottomFooterStrip: some View {
        HStack(spacing: 12) {
            if let result = store.result {
                let totalCatBytes = max(1, result.categoryBreakdown.reduce(Int64(0)) { $0 + $1.sizeBytes })
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(result.categoryBreakdown.prefix(6)) { stat in
                            let share = Double(stat.sizeBytes) / Double(totalCatBytes) * 100
                            Button {
                                store.selectedCategoryFilter = stat.category
                                store.viewMode = .largeFiles
                            } label: {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(DiskChartPalette.categoryColor(stat.category))
                                        .frame(width: 7, height: 7)
                                    Text(stat.category.title)
                                        .font(FiloFont.caption)
                                        .foregroundStyle(FiloTheme.textPrimary)
                                    Text("\(FileFormatting.formatSize(stat.sizeBytes)) (\(String(format: "%.0f%%", share)))")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(FiloTheme.textSecondary)
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(FiloTheme.surfaceSubtle)
                                )
                            }
                            .buttonStyle(.plain)
                            .help("点击查看「\(stat.category.title)」大文件排行")
                        }
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if result.wasCancelled {
                        Text("已中止（部分结果）")
                            .font(FiloFont.caption)
                            .foregroundStyle(.orange)
                    }
                    if result.skippedCount > 0 {
                        Text("跳过 \(result.skippedCount) 个无权限目录")
                            .font(FiloFont.caption)
                            .foregroundStyle(FiloTheme.textTertiary)
                            .help("可在系统设置中开启完全磁盘访问权限以扫描受保护目录")
                    }
                    Text("\(result.rootNode.fileCount) 文件 · \(String(format: "%.1fs", result.durationSeconds))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(FiloTheme.textTertiary)
                        .monospacedDigit()
                }
            } else {
                Text("Rust 多线程并行引擎 · macOS getattrlistbulk 高速扫描 · 硬链接去重与稀疏文件识别")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textTertiary)
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(FiloTheme.surface)
    }

    private func pickFolderToScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "分析此目录"
        panel.directoryURL = store.targetURL
        if panel.runModal() == .OK, let url = panel.url {
            store.startScan(url: url)
        }
    }
}

// MARK: - Interactive Sunburst Chart (Cached Metal Base + Smooth Animated Highlight)

private struct SunburstArc: Identifiable, Equatable {
    let id: String
    let node: DiskAnalysisNode
    let startAngle: Double // radians, 0 at top (-pi/2)
    let endAngle: Double
    let depth: Int // 0 = innermost ring
    let branchIndex: Int
    let branchNodeID: String
    let isSynthetic: Bool

    static func == (lhs: SunburstArc, rhs: SunburstArc) -> Bool {
        lhs.id == rhs.id
            && lhs.startAngle == rhs.startAngle
            && lhs.endAngle == rhs.endAngle
            && lhs.depth == rhs.depth
            && lhs.branchIndex == rhs.branchIndex
            && lhs.branchNodeID == rhs.branchNodeID
            && lhs.node.sizeBytes == rhs.node.sizeBytes
    }
}

private struct AnimatableSunburstArcShape: Shape {
    var startAngle: Double
    var endAngle: Double
    var innerRadius: CGFloat
    var outerRadius: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<CGFloat, CGFloat>> {
        get {
            AnimatablePair(
                AnimatablePair(startAngle, endAngle),
                AnimatablePair(innerRadius, outerRadius)
            )
        }
        set {
            startAngle = newValue.first.first
            endAngle = newValue.first.second
            innerRadius = newValue.second.first
            outerRadius = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        guard outerRadius > innerRadius + 0.5, endAngle > startAngle + 0.0005 else {
            return Path()
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.addArc(
            center: center,
            radius: outerRadius,
            startAngle: .radians(startAngle - .pi / 2),
            endAngle: .radians(endAngle - .pi / 2),
            clockwise: false
        )
        path.addArc(
            center: center,
            radius: innerRadius,
            startAngle: .radians(endAngle - .pi / 2),
            endAngle: .radians(startAngle - .pi / 2),
            clockwise: true
        )
        path.closeSubpath()
        return path
    }
}

private struct SunburstChartView: View {
    let rootNode: DiskAnalysisNode
    let canGoUp: Bool
    let hoverState: DiskHoverState
    let onSelectNode: (DiskAnalysisNode) -> Void
    let onGoUp: () -> Void

    @State private var isHoveringCenter = false
    @State private var cachedArcs: [SunburstArc] = []
    @State private var arcLookup: [String: SunburstArc] = [:]

    private let maxRings = 4
    private let innerHoleFraction: CGFloat = 0.285
    private let outerLimitFraction: CGFloat = 0.93

    private var cacheKey: String {
        "\(rootNode.id)#\(rootNode.sizeBytes)#\(rootNode.children.count)"
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let maxR = max(60, side / 2 * outerLimitFraction)
            let holeR = max(36, side / 2 * innerHoleFraction)
            let ringWidth = (maxR - holeR) / CGFloat(maxRings)

            ZStack {
                // Layer 1: Static Metal-cached base Canvas (never redraws on hover; only GPU-fades opacity!)
                SunburstBaseLayer(
                    arcs: cachedArcs,
                    holeR: holeR,
                    ringWidth: ringWidth,
                    hoverState: hoverState
                )

                // Layer 2: Smoothly morphing & popping highlight slice (120 FPS spring interpolation)
                SunburstHighlightOverlay(
                    arcLookup: arcLookup,
                    holeR: holeR,
                    ringWidth: ringWidth,
                    hoverState: hoverState
                )
                .allowsHitTesting(false)

                // Layer 3: Interactive transparent hit-testing surface
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let pt):
                            hitTest(point: pt, center: center, holeR: holeR, ringWidth: ringWidth)
                        case .ended:
                            if isHoveringCenter {
                                withAnimation(.easeOut(duration: 0.16)) { isHoveringCenter = false }
                            }
                            hoverState.clear()
                        }
                    }
                    .onTapGesture(coordinateSpace: .local) { pt in
                        handleTap(point: pt, center: center, holeR: holeR, ringWidth: ringWidth)
                    }

                // Layer 4: Smooth animated Center Hub
                SunburstCenterHub(
                    rootNode: rootNode,
                    canGoUp: canGoUp,
                    isHoveringCenter: isHoveringCenter,
                    diameter: holeR * 1.88,
                    arcLookup: arcLookup,
                    hoverState: hoverState
                )
                .position(center)
                .allowsHitTesting(false)
            }
        }
        .padding(12)
        .onAppear { rebuildArcCache() }
        .onChange(of: cacheKey) { _, _ in rebuildArcCache() }
    }

    private func rebuildArcCache() {
        let built = Self.buildArcs(root: rootNode, maxRings: maxRings)
        cachedArcs = built
        var map: [String: SunburstArc] = [:]
        map.reserveCapacity(built.count)
        for arc in built {
            map[arc.id] = arc
        }
        arcLookup = map
    }

    private func hitTest(point: CGPoint, center: CGPoint, holeR: CGFloat, ringWidth: CGFloat) {
        let dx = point.x - center.x
        let dy = point.y - center.y
        let dist = hypot(dx, dy)

        if dist < holeR {
            if !isHoveringCenter {
                withAnimation(DiskHoverState.hoverSpring) { isHoveringCenter = true }
            }
            hoverState.clear()
            return
        }
        if isHoveringCenter {
            withAnimation(.easeOut(duration: 0.16)) { isHoveringCenter = false }
        }

        let ringIndex = Int((dist - holeR) / max(1, ringWidth))
        guard ringIndex >= 0 && ringIndex < maxRings else {
            hoverState.clear()
            return
        }

        var angle = atan2(dy, dx) + .pi / 2
        if angle < 0 { angle += 2 * .pi }

        if let match = cachedArcs.first(where: { $0.depth == ringIndex && angle >= $0.startAngle && angle <= $0.endAngle }) {
            hoverState.setHover(nodeID: match.id, branchID: match.branchNodeID)
        } else {
            hoverState.clear()
        }
    }

    private func handleTap(point: CGPoint, center: CGPoint, holeR: CGFloat, ringWidth: CGFloat) {
        let dx = point.x - center.x
        let dy = point.y - center.y
        let dist = hypot(dx, dy)

        if dist < holeR {
            if canGoUp { onGoUp() }
            return
        }

        let ringIndex = Int((dist - holeR) / max(1, ringWidth))
        guard ringIndex >= 0 && ringIndex < maxRings else { return }

        var angle = atan2(dy, dx) + .pi / 2
        if angle < 0 { angle += 2 * .pi }

        if let match = cachedArcs.first(where: { $0.depth == ringIndex && angle >= $0.startAngle && angle <= $0.endAngle }) {
            onSelectNode(match.node)
        }
    }

    private static func buildArcs(root: DiskAnalysisNode, maxRings: Int) -> [SunburstArc] {
        guard root.sizeBytes > 0 else { return [] }
        var output: [SunburstArc] = []

        func populate(
            parent: DiskAnalysisNode,
            startAngle: Double,
            endAngle: Double,
            depth: Int,
            inheritedBranch: Int?,
            inheritedBranchNodeID: String?
        ) {
            guard depth < maxRings else { return }
            let span = endAngle - startAngle
            guard span > 0.02 else { return }

            let total = Double(max(1, parent.sizeBytes))
            let minRadians = depth == 0 ? 0.022 : 0.032
            var cursor = startAngle
            var remainderBytes: Int64 = 0
            var remainderFiles = 0
            var remainderCount = 0

            for (idx, child) in parent.children.enumerated() {
                guard child.sizeBytes > 0 else { continue }
                let sweep = span * (Double(child.sizeBytes) / total)
                if sweep < minRadians {
                    remainderBytes += child.sizeBytes
                    remainderFiles += max(1, child.fileCount)
                    remainderCount += 1
                    continue
                }
                let branch = inheritedBranch ?? idx
                let branchID = inheritedBranchNodeID ?? child.id
                let arcEnd = min(endAngle, cursor + sweep)
                output.append(
                    SunburstArc(
                        id: child.id,
                        node: child,
                        startAngle: cursor,
                        endAngle: arcEnd,
                        depth: depth,
                        branchIndex: branch,
                        branchNodeID: branchID,
                        isSynthetic: child.isSyntheticGroup
                    )
                )
                if child.isDirectory && !child.isSyntheticGroup && !child.children.isEmpty {
                    populate(
                        parent: child,
                        startAngle: cursor,
                        endAngle: arcEnd,
                        depth: depth + 1,
                        inheritedBranch: branch,
                        inheritedBranchNodeID: branchID
                    )
                }
                cursor = arcEnd
            }

            if remainderBytes > 0 && endAngle - cursor >= 0.014 {
                let synthetic = DiskAnalysisNode(
                    id: "__sunburst_other__::\(parent.id)::\(depth)",
                    url: nil,
                    name: "其余 \(remainderCount) 个较小项",
                    isDirectory: false,
                    isSyntheticGroup: true,
                    sizeBytes: remainderBytes,
                    allocatedBytes: remainderBytes,
                    logicalBytes: remainderBytes,
                    fileCount: remainderFiles,
                    folderCount: 0
                )
                output.append(
                    SunburstArc(
                        id: synthetic.id,
                        node: synthetic,
                        startAngle: cursor,
                        endAngle: endAngle,
                        depth: depth,
                        branchIndex: inheritedBranch ?? 9,
                        branchNodeID: inheritedBranchNodeID ?? synthetic.id,
                        isSynthetic: true
                    )
                )
            }
        }

        populate(
            parent: root,
            startAngle: 0,
            endAngle: 2 * .pi,
            depth: 0,
            inheritedBranch: nil,
            inheritedBranchNodeID: nil
        )
        return output
    }
}

private struct SunburstBaseLayer: View {
    let arcs: [SunburstArc]
    let holeR: CGFloat
    let ringWidth: CGFloat
    @ObservedObject var hoverState: DiskHoverState

    var body: some View {
        let hasHover = (hoverState.hoveredNodeID != nil)
        SunburstStaticCanvas(arcs: arcs, holeR: holeR, ringWidth: ringWidth)
            .opacity(hasHover ? 0.44 : 1.0)
            .animation(.easeOut(duration: 0.20), value: hasHover)
            .allowsHitTesting(false)
    }
}

private struct SunburstStaticCanvas: View, Equatable {
    let arcs: [SunburstArc]
    let holeR: CGFloat
    let ringWidth: CGFloat

    static func == (lhs: SunburstStaticCanvas, rhs: SunburstStaticCanvas) -> Bool {
        lhs.arcs == rhs.arcs
            && abs(lhs.holeR - rhs.holeR) < 0.25
            && abs(lhs.ringWidth - rhs.ringWidth) < 0.25
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let separatorColor = Color(nsColor: .filoSurface)
            for arc in arcs {
                let r0 = holeR + CGFloat(arc.depth) * ringWidth + 1.5
                let r1 = holeR + CGFloat(arc.depth + 1) * ringWidth - 1.5

                var path = Path()
                path.addArc(
                    center: center,
                    radius: r1,
                    startAngle: .radians(arc.startAngle - .pi / 2),
                    endAngle: .radians(arc.endAngle - .pi / 2),
                    clockwise: false
                )
                path.addArc(
                    center: center,
                    radius: r0,
                    startAngle: .radians(arc.endAngle - .pi / 2),
                    endAngle: .radians(arc.startAngle - .pi / 2),
                    clockwise: true
                )
                path.closeSubpath()

                let fillColor = DiskChartPalette.branchColor(
                    index: arc.branchIndex,
                    depth: arc.depth,
                    synthetic: arc.isSynthetic
                )
                context.fill(path, with: .color(fillColor))
                context.stroke(path, with: .color(separatorColor), lineWidth: 1.0)
            }
        }
        .drawingGroup()
    }
}

private struct SunburstHighlightOverlay: View {
    let arcLookup: [String: SunburstArc]
    let holeR: CGFloat
    let ringWidth: CGFloat
    @ObservedObject var hoverState: DiskHoverState

    @State private var displayStart: Double = 0
    @State private var displayEnd: Double = 0
    @State private var displayInnerR: CGFloat = 0
    @State private var displayOuterR: CGFloat = 0
    @State private var displayColor: Color = .clear
    @State private var isHighlightVisible: Bool = false

    private var activeArc: SunburstArc? {
        if let id = hoverState.hoveredNodeID, let found = arcLookup[id] {
            return found
        }
        if let branchID = hoverState.hoveredBranchID, let found = arcLookup[branchID] {
            return found
        }
        return nil
    }

    var body: some View {
        let shape = AnimatableSunburstArcShape(
            startAngle: displayStart,
            endAngle: displayEnd,
            innerRadius: displayInnerR,
            outerRadius: displayOuterR
        )

        ZStack {
            shape
                .fill(displayColor)
                .shadow(color: displayColor.opacity(0.36), radius: 10, x: 0, y: 2)
            shape
                .stroke(Color.white.opacity(0.88), lineWidth: 2.0)
            shape
                .stroke(Color.primary.opacity(0.26), lineWidth: 0.8)
        }
        .opacity(isHighlightVisible ? 1.0 : 0.0)
        .onChange(of: activeArc?.id) { _, _ in
            syncHighlight(to: activeArc)
        }
        .onChange(of: holeR) { _, _ in
            if let arc = activeArc {
                syncHighlight(to: arc, animate: false)
            }
        }
    }

    private func syncHighlight(to arc: SunburstArc?, animate: Bool = true) {
        guard let arc else {
            if isHighlightVisible {
                withAnimation(.easeOut(duration: 0.18)) {
                    isHighlightVisible = false
                    displayOuterR = max(displayInnerR + 1, displayOuterR - 5.0)
                }
            }
            return
        }

        let targetInner = holeR + CGFloat(arc.depth) * ringWidth + 1.0
        let restingOuter = holeR + CGFloat(arc.depth + 1) * ringWidth - 1.0
        let liftedOuter = restingOuter + 5.5
        let targetColor = DiskChartPalette.branchColor(
            index: arc.branchIndex,
            depth: arc.depth,
            synthetic: arc.isSynthetic
        )

        if !isHighlightVisible || !animate {
            // Snap cleanly to exact slice geometry before popping outward so it never flies in from 0°.
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                displayStart = arc.startAngle
                displayEnd = arc.endAngle
                displayInnerR = targetInner
                displayOuterR = animate ? restingOuter : liftedOuter
                displayColor = targetColor
            }
            if animate {
                withAnimation(.spring(duration: 0.26, bounce: 0.22)) {
                    displayOuterR = liftedOuter
                    isHighlightVisible = true
                }
            } else {
                isHighlightVisible = true
            }
        } else {
            // Shortest angular path around the wheel (handles 12 o'clock / 2π wrap smoothly!).
            let currentMid = (displayStart + displayEnd) * 0.5
            let targetMid = (arc.startAngle + arc.endAngle) * 0.5
            let turns = ((currentMid - targetMid) / (2 * .pi)).rounded()
            let shift = turns * 2 * .pi
            let nextStart = arc.startAngle + shift
            let nextEnd = arc.endAngle + shift

            withAnimation(.spring(duration: 0.26, bounce: 0.14)) {
                displayStart = nextStart
                displayEnd = nextEnd
                displayInnerR = targetInner
                displayOuterR = liftedOuter
                displayColor = targetColor
                isHighlightVisible = true
            }
        }
    }
}

private struct SunburstCenterHub: View {
    let rootNode: DiskAnalysisNode
    let canGoUp: Bool
    let isHoveringCenter: Bool
    let diameter: CGFloat
    let arcLookup: [String: SunburstArc]
    @ObservedObject var hoverState: DiskHoverState

    private var hoveredNode: DiskAnalysisNode? {
        if let id = hoverState.hoveredNodeID, let found = arcLookup[id]?.node {
            return found
        }
        if let branchID = hoverState.hoveredBranchID, let found = arcLookup[branchID]?.node {
            return found
        }
        return nil
    }

    var body: some View {
        let targetNode = hoveredNode ?? rootNode
        let shareText: String? = {
            guard let hovered = hoveredNode, rootNode.sizeBytes > 0 else { return nil }
            let pct = Double(hovered.sizeBytes) / Double(rootNode.sizeBytes) * 100
            return String(format: "%.1f%%", pct)
        }()

        VStack(spacing: 3) {
            if isHoveringCenter && canGoUp && hoveredNode == nil {
                Image(systemName: "arrow.uturn.left.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(FiloTheme.accent)
                Text("返回上级")
                    .font(FiloFont.label)
                    .foregroundStyle(FiloTheme.accent)
            } else {
                Text(targetNode.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FiloTheme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
                Text(FileFormatting.formatSize(targetNode.sizeBytes))
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(FiloTheme.accent)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if let shareText {
                    Text(targetNode.canDrillDown ? "\(shareText) · 点击进入" : shareText)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(FiloTheme.textSecondary)
                } else {
                    Text(canGoUp ? "\(targetNode.fileCount) 文件 · 点此返回" : "\(targetNode.fileCount) 个文件")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(FiloTheme.textTertiary)
                }
            }
        }
        .padding(10)
        .frame(width: diameter, height: diameter)
        .background(
            Circle()
                .fill(isHoveringCenter && canGoUp ? FiloTheme.accentSoft : FiloTheme.surface)
                .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
        )
        .overlay(
            Circle()
                .strokeBorder(isHoveringCenter && canGoUp ? FiloTheme.accentBorder : FiloTheme.hairline, lineWidth: 1)
        )
        .scaleEffect(isHoveringCenter && canGoUp ? 1.035 : 1.0)
        .animation(.easeOut(duration: 0.18), value: targetNode.id)
        .animation(DiskHoverState.hoverSpring, value: isHoveringCenter)
    }
}

// MARK: - Interactive Squarified Treemap Chart (Cached Base + Gliding Highlight Tile)

private struct TreemapTileModel: Identifiable, Equatable {
    let id: String
    let rect: CGRect
    let node: DiskAnalysisNode
    let colorIndex: Int

    static func == (lhs: TreemapTileModel, rhs: TreemapTileModel) -> Bool {
        lhs.id == rhs.id
            && lhs.rect == rhs.rect
            && lhs.colorIndex == rhs.colorIndex
            && lhs.node.sizeBytes == rhs.node.sizeBytes
    }
}

private struct TreemapChartView: View {
    let rootNode: DiskAnalysisNode
    let hoverState: DiskHoverState
    let onSelectNode: (DiskAnalysisNode) -> Void

    @State private var canvasSize: CGSize = .zero
    @State private var cachedTiles: [TreemapTileModel] = []
    @State private var tileLookup: [String: TreemapTileModel] = [:]

    private var layoutCacheKey: String {
        "\(rootNode.id)#\(rootNode.sizeBytes)#\(Int(canvasSize.width.rounded()))x\(Int(canvasSize.height.rounded()))"
    }

    var body: some View {
        let parentTotal = max(1, rootNode.sizeBytes)

        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Layer 1: Cached static base Treemap (never redraws on hover; GPU-composited fade!)
                TreemapBaseLayer(
                    tiles: cachedTiles,
                    parentTotal: parentTotal,
                    hoverState: hoverState
                )

                // Layer 2: Smooth gliding highlight tile + bottom info pill
                TreemapHighlightOverlay(
                    tileLookup: tileLookup,
                    parentTotal: parentTotal,
                    hoverState: hoverState
                )
                .allowsHitTesting(false)

                // Layer 3: Hit-testing overlay
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let pt):
                            if let hit = cachedTiles.first(where: { $0.rect.contains(pt) }) {
                                hoverState.setHover(nodeID: hit.id, branchID: hit.id)
                            } else {
                                hoverState.clear()
                            }
                        case .ended:
                            hoverState.clear()
                        }
                    }
                    .onTapGesture(coordinateSpace: .local) { pt in
                        if let hit = cachedTiles.first(where: { $0.rect.contains(pt) }) {
                            onSelectNode(hit.node)
                        }
                    }
            }
            .onAppear {
                canvasSize = geo.size
                rebuildTiles(for: geo.size)
            }
            .onChange(of: geo.size) { _, newSize in
                canvasSize = newSize
            }
            .onChange(of: layoutCacheKey) { _, _ in
                rebuildTiles(for: canvasSize)
            }
        }
    }

    private func rebuildTiles(for size: CGSize) {
        guard size.width > 20, size.height > 20 else {
            cachedTiles = []
            tileLookup = [:]
            return
        }
        let children = rootNode.children.filter { $0.sizeBytes > 0 }
        let nodeByID = Dictionary(uniqueKeysWithValues: children.map { ($0.id, $0) })
        let indexByID = Dictionary(uniqueKeysWithValues: children.enumerated().map { ($0.element.id, $0.offset) })
        let insetBounds = CGRect(origin: .zero, size: size).insetBy(dx: 10, dy: 10)
        let rects = TreemapLayoutEngine.squarify(
            items: children.prefix(64).map { ($0.id, $0.sizeBytes) },
            in: insetBounds
        )
        var models: [TreemapTileModel] = []
        models.reserveCapacity(rects.count)
        var lookup: [String: TreemapTileModel] = [:]
        lookup.reserveCapacity(rects.count)
        for tile in rects {
            guard let node = nodeByID[tile.id] else { continue }
            let model = TreemapTileModel(
                id: tile.id,
                rect: tile.rect,
                node: node,
                colorIndex: indexByID[tile.id] ?? 0
            )
            models.append(model)
            lookup[tile.id] = model
        }
        cachedTiles = models
        tileLookup = lookup
    }
}

private struct TreemapBaseLayer: View {
    let tiles: [TreemapTileModel]
    let parentTotal: Int64
    @ObservedObject var hoverState: DiskHoverState

    var body: some View {
        let hasHover = (hoverState.hoveredNodeID != nil)
        TreemapStaticCanvas(tiles: tiles, parentTotal: parentTotal)
            .opacity(hasHover ? 0.48 : 1.0)
            .animation(.easeOut(duration: 0.20), value: hasHover)
            .allowsHitTesting(false)
    }
}

private struct TreemapStaticCanvas: View, Equatable {
    let tiles: [TreemapTileModel]
    let parentTotal: Int64

    static func == (lhs: TreemapStaticCanvas, rhs: TreemapStaticCanvas) -> Bool {
        lhs.tiles == rhs.tiles && lhs.parentTotal == rhs.parentTotal
    }

    var body: some View {
        Canvas { context, _ in
            for tile in tiles {
                let insetRect = tile.rect.insetBy(dx: 1.5, dy: 1.5)
                guard insetRect.width > 1 && insetRect.height > 1 else { continue }

                let corner = min(8, min(insetRect.width, insetRect.height) * 0.22)
                let rounded = Path(roundedRect: insetRect, cornerRadius: corner)
                let fill = DiskChartPalette.branchColor(index: tile.colorIndex, synthetic: tile.node.isSyntheticGroup)
                context.fill(rounded, with: .color(fill))

                if insetRect.width >= 64 && insetRect.height >= 36 {
                    let pct = Double(tile.node.sizeBytes) / Double(parentTotal) * 100
                    let title = Text(tile.node.name)
                        .font(.system(size: insetRect.width > 130 ? 12 : 10.5, weight: .semibold))
                        .foregroundColor(.white)
                    let detail = Text("\(FileFormatting.formatSize(tile.node.sizeBytes)) · \(String(format: "%.1f%%", pct))")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(.white.opacity(0.86))

                    let textRect = insetRect.insetBy(dx: 7, dy: 6)
                    context.drawLayer { layerCtx in
                        layerCtx.clip(to: Path(roundedRect: textRect, cornerRadius: 2))
                        layerCtx.draw(title, at: CGPoint(x: textRect.minX, y: textRect.minY), anchor: .topLeading)
                        if insetRect.height >= 48 {
                            layerCtx.draw(detail, at: CGPoint(x: textRect.minX, y: textRect.minY + 17), anchor: .topLeading)
                        }
                    }
                }
            }
        }
        .drawingGroup()
    }
}

private struct TreemapHighlightOverlay: View {
    let tileLookup: [String: TreemapTileModel]
    let parentTotal: Int64
    @ObservedObject var hoverState: DiskHoverState

    @State private var displayRect: CGRect = .zero
    @State private var displayColor: Color = .clear
    @State private var displayNode: DiskAnalysisNode?
    @State private var isHighlightVisible: Bool = false

    private var activeTile: TreemapTileModel? {
        if let id = hoverState.hoveredNodeID, let found = tileLookup[id] {
            return found
        }
        if let branchID = hoverState.hoveredBranchID, let found = tileLookup[branchID] {
            return found
        }
        return nil
    }

    var body: some View {
        let insetRect = displayRect.insetBy(dx: 1.5, dy: 1.5)
        let corner = min(9, max(4, min(insetRect.width, insetRect.height) * 0.22))

        ZStack(alignment: .topLeading) {
            if insetRect.width > 1 && insetRect.height > 1 {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(displayColor)
                        .shadow(color: displayColor.opacity(0.42), radius: 12, x: 0, y: 4)
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.92), lineWidth: 2.0)

                    if let node = displayNode, insetRect.width >= 64 && insetRect.height >= 36 {
                        let pct = Double(node.sizeBytes) / Double(parentTotal) * 100
                        VStack(alignment: .leading, spacing: 2) {
                            Text(node.name)
                                .font(.system(size: insetRect.width > 130 ? 12 : 10.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if insetRect.height >= 48 {
                                Text("\(FileFormatting.formatSize(node.sizeBytes)) · \(String(format: "%.1f%%", pct))")
                                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.90))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 6)
                    }
                }
                .frame(width: insetRect.width, height: insetRect.height)
                .scaleEffect(isHighlightVisible ? 1.014 : 0.985)
                .position(x: insetRect.midX, y: insetRect.midY)
                .opacity(isHighlightVisible ? 1.0 : 0.0)
            }

            if let node = activeTile?.node {
                let pct = Double(node.sizeBytes) / Double(parentTotal) * 100
                HStack(spacing: 8) {
                    Text(node.name)
                        .font(FiloFont.label)
                        .foregroundStyle(FiloTheme.textPrimary)
                        .lineLimit(1)
                    Text(FileFormatting.formatSize(node.sizeBytes))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(FiloTheme.accent)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(String(format: "%.1f%%", pct))
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                        .monospacedDigit()
                    if node.canDrillDown {
                        Text("· 点击进入")
                            .font(FiloFont.caption)
                            .foregroundStyle(FiloTheme.textTertiary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(FiloTheme.surface.opacity(0.96))
                        .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
                )
                .overlay(Capsule().strokeBorder(FiloTheme.hairlineStrong, lineWidth: 1))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 16)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .animation(.spring(duration: 0.24, bounce: 0.12), value: activeTile?.id)
        .onChange(of: activeTile?.id) { _, _ in
            syncHighlight(to: activeTile)
        }
    }

    private func syncHighlight(to tile: TreemapTileModel?) {
        guard let tile else {
            if isHighlightVisible {
                withAnimation(.easeOut(duration: 0.16)) {
                    isHighlightVisible = false
                }
            }
            return
        }
        let color = DiskChartPalette.branchColor(index: tile.colorIndex, synthetic: tile.node.isSyntheticGroup)
        if !isHighlightVisible {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                displayRect = tile.rect
                displayColor = color
                displayNode = tile.node
            }
            withAnimation(.spring(duration: 0.24, bounce: 0.18)) {
                isHighlightVisible = true
            }
        } else {
            withAnimation(.spring(duration: 0.25, bounce: 0.14)) {
                displayRect = tile.rect
                displayColor = color
                displayNode = tile.node
                isHighlightVisible = true
            }
        }
    }
}

// MARK: - Right Ranked List with Gliding Magnetic Highlight Pill

private struct DiskRankedListView: View {
    let focused: DiskAnalysisNode
    @ObservedObject var hoverState: DiskHoverState
    let onDrillDown: (DiskAnalysisNode) -> Void
    let onOpenInFilo: (URL, Bool) -> Void
    let onQuickLook: (URL) -> Void
    let onRevealInFinder: (URL) -> Void
    let onTrash: (DiskAnalysisNode) -> Void

    @Namespace private var rowHighlightNS

    var body: some View {
        let highlightedID = hoverState.hoveredBranchID ?? hoverState.hoveredNodeID
        VStack(spacing: 0) {
            HStack {
                Text(focused.name)
                    .font(FiloFont.label)
                    .foregroundStyle(FiloTheme.textPrimary)
                    .lineLimit(1)
                Text("· \(focused.children.count) 项")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                Spacer()
                Text(FileFormatting.formatSize(focused.sizeBytes))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(FiloTheme.accent)
                    .monospacedDigit()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle().fill(FiloTheme.hairline).frame(height: 1)

            if focused.children.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(FiloTheme.textTertiary)
                    Text("此目录为空")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(focused.children.enumerated()), id: \.element.id) { idx, child in
                            let isRowHighlighted = (highlightedID == child.id)
                            let accent = DiskChartPalette.branchColor(
                                index: idx,
                                synthetic: child.isSyntheticGroup
                            )
                            DiskRankedRow(
                                node: child,
                                parentBytes: max(1, focused.sizeBytes),
                                accentColor: accent,
                                isHighlighted: isRowHighlighted,
                                highlightNamespace: rowHighlightNS,
                                onHoverChanged: { inside in
                                    if inside {
                                        hoverState.setHover(nodeID: child.id, branchID: child.id)
                                    } else {
                                        hoverState.clearIfMatching(child.id)
                                    }
                                },
                                onDrillDown: { onDrillDown(child) },
                                onOpenInFilo: { newTab in
                                    if let url = child.url {
                                        onOpenInFilo(url, newTab)
                                    }
                                },
                                onQuickLook: {
                                    if let url = child.url {
                                        onQuickLook(url)
                                    }
                                },
                                onRevealInFinder: {
                                    if let url = child.url {
                                        onRevealInFinder(url)
                                    }
                                },
                                onTrash: { onTrash(child) }
                            )
                            if idx + 1 < focused.children.count {
                                Rectangle()
                                    .fill(FiloTheme.hairline)
                                    .frame(height: 1)
                                    .padding(.leading, 38)
                                    .opacity(isRowHighlighted ? 0 : 1)
                            }
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 5)
                    .animation(DiskHoverState.hoverSpring, value: highlightedID)
                }
            }
        }
    }
}

private struct DiskRankedRow: View {
    let node: DiskAnalysisNode
    let parentBytes: Int64
    let accentColor: Color
    let isHighlighted: Bool
    let highlightNamespace: Namespace.ID
    let onHoverChanged: (Bool) -> Void
    let onDrillDown: () -> Void
    let onOpenInFilo: (Bool) -> Void
    let onQuickLook: () -> Void
    let onRevealInFinder: () -> Void
    let onTrash: () -> Void

    private var fraction: Double {
        guard parentBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(node.sizeBytes) / Double(parentBytes)))
    }

    var body: some View {
        let showActions = isHighlighted && !node.isSyntheticGroup && node.url != nil

        HStack(spacing: 9) {
            Circle()
                .fill(accentColor)
                .frame(width: isHighlighted ? 9 : 7.5, height: isHighlighted ? 9 : 7.5)
                .shadow(color: isHighlighted ? accentColor.opacity(0.45) : .clear, radius: 4)

            iconView

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(node.name)
                        .font(FiloFont.body)
                        .foregroundStyle(node.isSyntheticGroup ? FiloTheme.textSecondary : FiloTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if node.isDirectory && !node.isSyntheticGroup {
                        Text("\(node.fileCount) 文件")
                            .font(.system(size: 10))
                            .foregroundStyle(FiloTheme.textTertiary)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 4)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(FiloTheme.track)
                        Capsule()
                            .fill(accentColor.opacity(isHighlighted ? 0.96 : 0.72))
                            .frame(width: max(3, geo.size.width * fraction))
                    }
                }
                .frame(height: isHighlighted ? 5 : 4)
            }

            // Fixed-width trailing slot prevents layout jitter while crossfading size <-> quick actions.
            ZStack(alignment: .trailing) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(FileFormatting.formatSize(node.sizeBytes))
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(FiloTheme.textPrimary)
                        .monospacedDigit()
                    Text(String(format: "%.1f%%", fraction * 100))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(FiloTheme.textTertiary)
                        .monospacedDigit()
                }
                .opacity(showActions ? 0.0 : 1.0)
                .scaleEffect(showActions ? 0.92 : 1.0, anchor: .trailing)
                .allowsHitTesting(!showActions)

                if !node.isSyntheticGroup && node.url != nil {
                    HStack(spacing: 3) {
                        Button(action: onQuickLook) {
                            Image(systemName: "eye")
                                .font(.system(size: 11))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(FiloHeaderButtonStyle())
                        .help("快速查看")

                        Button {
                            onOpenInFilo(true)
                        } label: {
                            Image(systemName: "arrow.up.forward.app")
                                .font(.system(size: 11))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(FiloHeaderButtonStyle())
                        .help("在 Filo 新标签页打开")

                        Button(action: onTrash) {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundStyle(FiloTheme.statusFailed)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(FiloHeaderButtonStyle())
                        .help("移到废纸篓")
                    }
                    .opacity(showActions ? 1.0 : 0.0)
                    .scaleEffect(showActions ? 1.0 : 0.90, anchor: .trailing)
                    .allowsHitTesting(showActions)
                }
            }
            .frame(width: 78, alignment: .trailing)

            if node.canDrillDown {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHighlighted ? FiloTheme.textPrimary : FiloTheme.textTertiary)
                    .offset(x: isHighlighted ? 1.5 : 0)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(FiloTheme.surfaceHover)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(accentColor.opacity(0.28), lineWidth: 1)
                    )
                    .matchedGeometryEffect(id: "diskRowHighlightPill", in: highlightNamespace)
            }
        }
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.16), value: isHighlighted)
        .onHover { onHoverChanged($0) }
        .onTapGesture {
            if node.canDrillDown {
                onDrillDown()
            } else if node.url != nil {
                onQuickLook()
            }
        }
        .contextMenu {
            if !node.isSyntheticGroup, node.url != nil {
                if node.canDrillDown {
                    Button("进入分析此目录", systemImage: "chart.pie") { onDrillDown() }
                }
                Button("在 Filo 中打开", systemImage: "folder") { onOpenInFilo(false) }
                Button("在 Filo 新标签页打开", systemImage: "plus.square.on.square") { onOpenInFilo(true) }
                Button("快速查看", systemImage: "eye") { onQuickLook() }
                Button("在访达中显示", systemImage: "magnifyingglass") { onRevealInFinder() }
                Divider()
                Button("移到废纸篓", systemImage: "trash", role: .destructive) { onTrash() }
            }
        }
    }

    @ViewBuilder
    private var iconView: some View {
        if !node.isSyntheticGroup {
            Image(nsImage: DiskRowIconCache.shared.icon(forPath: node.id))
                .resizable()
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 14))
                .foregroundStyle(FiloTheme.textTertiary)
                .frame(width: 20, height: 20)
        }
    }
}

// MARK: - Large & Old Files View

private struct LargeFilesAnalysisView: View {
    @ObservedObject var store: DiskAnalysisStore
    let result: DiskAnalysisResult

    @State private var hoveredFileID: String?
    @Namespace private var largeFileHoverNS

    var body: some View {
        let items = store.filteredLargeFiles
        let maxBytes = max(1, items.first?.sizeBytes ?? 1)
        let totalFilteredBytes = items.reduce(Int64(0)) { $0 + $1.sizeBytes }

        return VStack(spacing: 0) {
            // Filter bar
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FiloTheme.textTertiary)
                        TextField("按文件名或路径筛选大文件…", text: $store.fileSearchText)
                            .textFieldStyle(.plain)
                            .font(FiloFont.body)
                        if !store.fileSearchText.isEmpty {
                            Button {
                                store.fileSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(FiloTheme.textTertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
                            .fill(FiloTheme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
                            .strokeBorder(FiloTheme.borderCard, lineWidth: 1)
                    )
                    .frame(maxWidth: 280)

                    Picker("体积", selection: $store.minSizeFilter) {
                        ForEach(DiskLargeFileSizeFilter.allCases) { f in
                            Text(f.title).tag(f)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 116)

                    Picker("修改时间", selection: $store.ageFilter) {
                        ForEach(DiskFileAgeFilter.allCases) { a in
                            Text(a.title).tag(a)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 118)

                    Spacer()

                    Text("显示 \(items.count) 个大文件 · 共 \(FileFormatting.formatSize(totalFilteredBytes))")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                        .monospacedDigit()
                }

                // Category filter pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        categoryChip(title: "全部类型", color: FiloTheme.accent, active: store.selectedCategoryFilter == nil) {
                            store.selectedCategoryFilter = nil
                        }
                        ForEach(result.categoryBreakdown) { stat in
                            categoryChip(
                                title: "\(stat.category.title) \(FileFormatting.formatSize(stat.sizeBytes))",
                                color: DiskChartPalette.categoryColor(stat.category),
                                active: store.selectedCategoryFilter == stat.category
                            ) {
                                store.selectedCategoryFilter = (store.selectedCategoryFilter == stat.category) ? nil : stat.category
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(FiloTheme.surface)

            Rectangle().fill(FiloTheme.hairline).frame(height: 1)

            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(FiloTheme.textTertiary)
                    Text("没有符合当前筛选条件的大文件")
                        .font(FiloFont.body)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, entry in
                            let isHovered = (hoveredFileID == entry.id)
                            LargeFileRow(
                                rank: idx + 1,
                                entry: entry,
                                maxBytes: maxBytes,
                                isHovered: isHovered,
                                highlightNamespace: largeFileHoverNS,
                                onHoverChanged: { inside in
                                    if inside {
                                        withAnimation(DiskHoverState.hoverSpring) {
                                            hoveredFileID = entry.id
                                        }
                                    } else if hoveredFileID == entry.id {
                                        withAnimation(.easeOut(duration: 0.16)) {
                                            hoveredFileID = nil
                                        }
                                    }
                                },
                                onQuickLook: { store.quickLook(url: entry.url) },
                                onOpenInFilo: { store.openInFilo(url: entry.url, newTab: true) },
                                onRevealInFinder: { FileOperations.revealInFinder([entry.url]) },
                                onTrash: { store.trashItem(id: entry.id, url: entry.url, name: entry.name) }
                            )
                            if idx + 1 < items.count {
                                Rectangle()
                                    .fill(FiloTheme.hairline)
                                    .frame(height: 1)
                                    .padding(.leading, 56)
                                    .opacity(isHovered ? 0 : 1)
                            }
                        }
                    }
                    .padding(10)
                    .filoCard(cornerRadius: FiloTheme.radiusCard)
                    .padding(12)
                }
            }
        }
    }

    private func categoryChip(title: String, color: Color, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(active ? color.opacity(0.18) : FiloTheme.surfaceSubtle))
            .overlay(Capsule().strokeBorder(active ? color.opacity(0.45) : .clear, lineWidth: 1))
            .foregroundStyle(active ? FiloTheme.textPrimary : FiloTheme.textSecondary)
        }
        .buttonStyle(.plain)
    }
}

private struct LargeFileRow: View {
    let rank: Int
    let entry: DiskFileEntry
    let maxBytes: Int64
    let isHovered: Bool
    let highlightNamespace: Namespace.ID
    let onHoverChanged: (Bool) -> Void
    let onQuickLook: () -> Void
    let onOpenInFilo: () -> Void
    let onRevealInFinder: () -> Void
    let onTrash: () -> Void

    private var ratio: Double {
        guard maxBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(entry.sizeBytes) / Double(maxBytes)))
    }

    var body: some View {
        HStack(spacing: 10) {
            Text("#\(rank)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(FiloTheme.textTertiary)
                .frame(width: 28, alignment: .trailing)

            Image(nsImage: DiskRowIconCache.shared.icon(forPath: entry.url.path))
                .resizable()
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(FiloFont.body)
                        .foregroundStyle(FiloTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(entry.category.title)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(DiskChartPalette.categoryColor(entry.category))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(DiskChartPalette.categoryColor(entry.category).opacity(0.14)))
                }
                Text(entry.parentPath)
                    .font(.system(size: 10.5))
                    .foregroundStyle(FiloTheme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(FileFormatting.formatDate(entry.modificationDate))
                .font(FiloFont.caption)
                .foregroundStyle(FiloTheme.textSecondary)
                .frame(width: 112, alignment: .trailing)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(FiloTheme.track)
                    Capsule()
                        .fill(DiskChartPalette.categoryColor(entry.category).opacity(isHovered ? 0.96 : 0.78))
                        .frame(width: max(3, geo.size.width * ratio))
                }
            }
            .frame(width: 96, height: 6)

            Text(FileFormatting.formatSize(entry.sizeBytes))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(FiloTheme.textPrimary)
                .monospacedDigit()
                .frame(width: 82, alignment: .trailing)

            HStack(spacing: 4) {
                Button(action: onQuickLook) {
                    Image(systemName: "eye")
                        .font(.system(size: 11))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(FiloHeaderButtonStyle())
                .help("快速查看")

                Button(action: onOpenInFilo) {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(FiloHeaderButtonStyle())
                .help("在 Filo 中打开所在目录")

                Button(action: onTrash) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(FiloTheme.statusFailed)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(FiloHeaderButtonStyle())
                .help("移到废纸篓")
            }
            .opacity(isHovered ? 1.0 : 0.42)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background {
            if isHovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(FiloTheme.surfaceHover)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(FiloTheme.hairlineStrong.opacity(0.6), lineWidth: 1)
                    )
                    .matchedGeometryEffect(id: "largeFileHoverPill", in: highlightNamespace)
            }
        }
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.16), value: isHovered)
        .onHover { onHoverChanged($0) }
        .contextMenu {
            Button("快速查看", systemImage: "eye") { onQuickLook() }
            Button("在 Filo 中打开所在目录", systemImage: "folder") { onOpenInFilo() }
            Button("在访达中显示", systemImage: "magnifyingglass") { onRevealInFinder() }
            Divider()
            Button("移到废纸篓", systemImage: "trash", role: .destructive) { onTrash() }
        }
    }
}
