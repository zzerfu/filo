import AppKit
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class FileTreeNode: NSObject {
    var item: FileItem
    weak var parent: FileTreeNode?
    var children: [FileTreeNode]?
    var isLoading = false

    init(item: FileItem, parent: FileTreeNode? = nil) {
        self.item = item
        self.parent = parent
    }

    var isExpandable: Bool {
        item.isNavigableFolder || item.isBrowseableZip
    }

    var containerLocation: BrowserLocation? {
        if item.isNavigableFolder {
            if let url = item.url {
                return .directory(url)
            }
            if let info = item.archiveInfo {
                return .archive(archiveURL: info.archiveURL, innerPath: info.innerPath)
            }
        }
        if item.isBrowseableZip, let url = item.url {
            return .archive(archiveURL: url, innerPath: "")
        }
        return nil
    }
}

struct InspectorChildrenBrowser: View {
    let rootLocation: BrowserLocation
    let globalActions: BrowserActions
    let onRefreshMainBrowser: () -> Void
    let onOpenLocationInMain: (BrowserLocation) -> Void

    @State private var selectedItems: [FileItem] = []
    @State private var rootCount: Int = 0
    @State private var rootLoadError: String?
    @State private var isLoadingRoot: Bool = false
    @State private var reloadTrigger: Int = 0
    @State private var collapseAllTrigger: Int = 0
    @State private var pendingRenameID: String?
    @State private var inlineError: String?
    @State private var targetPasteLocation: BrowserLocation?

    private var activeActionLocation: BrowserLocation {
        targetPasteLocation ?? rootLocation
    }

    var body: some View {
        VStack(spacing: 0) {
            // Tree header bar
            HStack(spacing: 6) {
                Image(systemName: rootLocation.isArchive ? "doc.zipper" : "list.bullet.indent")
                    .font(FiloFont.caption)
                    .foregroundStyle(rootLocation.isArchive ? FiloTheme.accent : FiloTheme.textSecondary)

                Text(rootLocation.isArchive ? "压缩包目录树" : "文件夹目录树")
                    .font(FiloFont.label)
                    .lineLimit(1)

                Spacer()

                Button {
                    collapseAllTrigger += 1
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("折叠全部")

                Button {
                    onOpenLocationInMain(rootLocation)
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("在主视图打开")

                Button {
                    globalActions.openInNewTab(rootLocation)
                } label: {
                    Image(systemName: "plus.square.on.square")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("在新标签页打开")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(FiloTheme.surface)

            Rectangle()
                .fill(FiloTheme.hairline)
                .frame(height: 1)

            // Native AppKit recursive NSOutlineView tree with explicit empty/error overlay
            ZStack {
                InspectorOutlineRepresentable(
                    rootLocation: rootLocation,
                    reloadTrigger: reloadTrigger,
                    collapseAllTrigger: collapseAllTrigger,
                    pendingRenameID: $pendingRenameID,
                    selectedItems: $selectedItems,
                    rootCount: $rootCount,
                    rootLoadError: $rootLoadError,
                    isLoadingRoot: $isLoadingRoot,
                    targetPasteLocation: $targetPasteLocation,
                    globalActions: globalActions,
                    onRefreshMainBrowser: onRefreshMainBrowser,
                    onOpenLocationInMain: onOpenLocationInMain,
                    onError: { msg in inlineError = msg },
                    onRequestReload: { reloadTrigger += 1 }
                )

                if isLoadingRoot && rootCount == 0 {
                    ProgressView("正在读取目录…")
                        .controlSize(.small)
                } else if let loadError = rootLoadError {
                    VStack(spacing: 8) {
                        Image(systemName: rootLocation.isArchive ? "externaldrive.badge.exclamationmark" : "exclamationmark.triangle")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(FiloTheme.textTertiary)
                        Text(rootLocation.isArchive ? "无法展开此归档 / 镜像" : "无法读取此文件夹")
                            .font(FiloFont.label)
                            .foregroundStyle(FiloTheme.textPrimary)
                        Text(friendlyTreeError(loadError))
                            .font(FiloFont.caption)
                            .foregroundStyle(FiloTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                        Button("重试") {
                            reloadTrigger += 1
                        }
                        .controlSize(.small)
                        .filoButton()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(FiloTheme.surface)
                } else if rootCount == 0 {
                    VStack(spacing: 6) {
                        Image(systemName: rootLocation.isArchive ? "doc.zipper" : "folder")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(FiloTheme.textTertiary)
                        Text(rootLocation.isArchive ? "此归档暂无可显示内容" : "此文件夹为空")
                            .font(FiloFont.caption)
                            .foregroundStyle(FiloTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.45)

            // Footer hint / quick actions
            HStack(spacing: 6) {
                if !selectedItems.isEmpty {
                    Text("已选 \(selectedItems.count) 项")
                        .font(FiloFont.label)
                        .foregroundStyle(FiloTheme.textSecondary)
                    Spacer()

                    Button {
                        globalActions.quickLook(selectedItems)
                    } label: {
                        Image(systemName: "eye")
                            .font(FiloFont.caption)
                    }
                    .buttonStyle(.plain)
                    .help("快速查看 (空格)")

                    if selectedItems.allSatisfy({ $0.url != nil }) {
                        Button {
                            globalActions.copyItems(selectedItems)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(FiloFont.caption)
                        }
                        .buttonStyle(.plain)
                        .help("拷贝 (⌘C)")

                        Button {
                            trashItems(selectedItems)
                        } label: {
                            Image(systemName: "trash")
                                .font(FiloFont.caption)
                                .foregroundStyle(.red.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                        .help("移到废纸篓 (⌘⌫)")
                    } else if selectedItems.count == 1,
                              let single = selectedItems.first,
                              !single.isDirectory && !single.isEncryptedArchiveEntry {
                        Button {
                            globalActions.extractArchiveEntry(single)
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                                .font(FiloFont.caption)
                        }
                        .buttonStyle(.plain)
                        .help("导出此文件…")
                    }
                } else {
                    Text("\(rootCount) 个顶层项 · 点 ▸ 逐层展开 · 空格预览")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textTertiary)
                    Spacer()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(FiloTheme.surfaceSubtle)
        }
        .alert("操作未完成", isPresented: Binding(
            get: { inlineError != nil },
            set: { if !$0 { inlineError = nil } }
        )) {
            Button("好", role: .cancel) { inlineError = nil }
        } message: {
            Text(inlineError ?? "")
        }
    }

    private func friendlyTreeError(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("cannot open the file as archive") || lower.contains("is not archive") {
            return "该文件不是受支持的归档或文件系统镜像格式（如虚拟机交换文件、原始裸镜像或文件已损坏）。"
        }
        return raw
    }

    private func trashItems(_ items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        do {
            try FileOperations.trashItems(urls)
            SystemSoundFeedback.playMoveToTrash()
            selectedItems = []
            reloadTrigger += 1
            onRefreshMainBrowser()
        } catch {
            inlineError = error.localizedDescription
        }
    }
}

// MARK: - Native AppKit NSOutlineView Wrapper

private struct InspectorOutlineRepresentable: NSViewRepresentable {
    let rootLocation: BrowserLocation
    let reloadTrigger: Int
    let collapseAllTrigger: Int
    @Binding var pendingRenameID: String?
    @Binding var selectedItems: [FileItem]
    @Binding var rootCount: Int
    @Binding var rootLoadError: String?
    @Binding var isLoadingRoot: Bool
    @Binding var targetPasteLocation: BrowserLocation?
    let globalActions: BrowserActions
    let onRefreshMainBrowser: () -> Void
    let onOpenLocationInMain: (BrowserLocation) -> Void
    let onError: (String) -> Void
    let onRequestReload: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.focusRingType = .none
        scrollView.drawsBackground = false

        let outline = FiloNSOutlineView()
        outline.focusRingType = .none
        outline.coordinator = context.coordinator
        outline.headerView = nil
        outline.backgroundColor = .clear
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = true
        outline.rowHeight = 25
        outline.indentationPerLevel = 15
        outline.intercellSpacing = NSSize(width: 2, height: 1)
        outline.autoresizesOutlineColumn = true
        outline.draggingDestinationFeedbackStyle = .regular
        outline.setDraggingSourceOperationMask([.copy, .move, .delete], forLocal: true)
        outline.setDraggingSourceOperationMask([.copy, .move, .delete], forLocal: false)

        var dropTypes: [NSPasteboard.PasteboardType] = [.fileURL]
        dropTypes.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        outline.registerForDraggedTypes(dropTypes)

        let col = NSTableColumn(identifier: .init("tree"))
        col.minWidth = 140
        outline.addTableColumn(col)
        outline.outlineTableColumn = col

        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.doubleAction = #selector(Coordinator.handleDoubleClick(_:))

        scrollView.documentView = outline
        context.coordinator.outlineView = outline
        context.coordinator.loadRoot(rootLocation, resetExpanded: true)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        if coordinator.loadedRootLocation != rootLocation {
            coordinator.loadRoot(rootLocation, resetExpanded: true)
        } else if coordinator.lastReloadTrigger != reloadTrigger {
            coordinator.lastReloadTrigger = reloadTrigger
            coordinator.loadRoot(rootLocation, resetExpanded: false)
        }

        if coordinator.lastCollapseAllTrigger != collapseAllTrigger {
            coordinator.lastCollapseAllTrigger = collapseAllTrigger
            coordinator.collapseAll()
        }

        if let renameID = pendingRenameID, coordinator.queuedRenameID != renameID {
            coordinator.queuedRenameID = renameID
            DispatchQueue.main.async {
                self.pendingRenameID = nil
                coordinator.beginDeferredInlineRename(itemID: renameID)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSFilePromiseProviderDelegate {
        var parent: InspectorOutlineRepresentable
        weak var outlineView: FiloNSOutlineView?
        var loadedRootLocation: BrowserLocation?
        var lastReloadTrigger: Int
        var lastCollapseAllTrigger: Int

        private var rootNodes: [FileTreeNode] = []
        private var expandedIDs: Set<String> = []
        private var nodesByID: [String: FileTreeNode] = [:]
        private var isSyncingSelection = false
        var queuedRenameID: String?
        private var renamingItemID: String?
        private var draggedItems: [FileItem] = []
        private var promiseMap: [String: (archiveURL: URL, innerPath: String, fileName: String)] = [:]
        private let promiseQueue: OperationQueue = {
            let q = OperationQueue()
            q.name = "app.filo.treePromiseQueue"
            q.qualityOfService = .userInitiated
            return q
        }()
        private let iconCache: NSCache<NSString, NSImage> = {
            let c = NSCache<NSString, NSImage>()
            c.countLimit = 800
            return c
        }()

        init(parent: InspectorOutlineRepresentable) {
            self.parent = parent
            self.lastReloadTrigger = parent.reloadTrigger
            self.lastCollapseAllTrigger = parent.collapseAllTrigger
        }

        private func cachedIcon(for item: FileItem) -> NSImage {
            let key = item.id as NSString
            if let cached = iconCache.object(forKey: key) {
                return cached
            }
            let img = item.icon(size: 16)
            iconCache.setObject(img, forKey: key)
            return img
        }

        // MARK: - Loading Tree Nodes

        func loadRoot(_ location: BrowserLocation, resetExpanded: Bool) {
            loadedRootLocation = location
            if resetExpanded {
                expandedIDs.removeAll()
                parent.selectedItems = []
            }
            parent.rootLoadError = nil
            parent.isLoadingRoot = true
            let keepExpanded = expandedIDs

            Task {
                let result = await Self.fetchChildren(of: location)
                guard self.loadedRootLocation == location else { return }
                self.parent.isLoadingRoot = false

                switch result {
                case .success(let items):
                    self.parent.rootLoadError = nil
                    self.nodesByID.removeAll()
                    let nodes = items.map { item -> FileTreeNode in
                        let node = FileTreeNode(item: item, parent: nil)
                        self.nodesByID[item.id] = node
                        return node
                    }
                    self.rootNodes = nodes
                    self.parent.rootCount = nodes.count
                    self.outlineView?.reloadData()

                    // Re-expand previously open branches automatically.
                    for node in nodes where keepExpanded.contains(node.item.id) {
                        self.loadChildrenAndExpand(node: node, restoreSet: keepExpanded)
                    }
                    if resetExpanded {
                        self.isSyncingSelection = true
                        self.outlineView?.deselectAll(nil)
                        self.isSyncingSelection = false
                    }
                case .failure(let error):
                    self.nodesByID.removeAll()
                    self.rootNodes = []
                    self.parent.rootCount = 0
                    self.parent.rootLoadError = error.localizedDescription
                    self.outlineView?.reloadData()
                }
            }
        }

        private func loadChildrenAndExpand(node: FileTreeNode, restoreSet: Set<String> = []) {
            guard let loc = node.containerLocation, !node.isLoading else { return }
            node.isLoading = true

            Task {
                let items = (try? await Self.fetchChildren(of: loc).get()) ?? []
                node.isLoading = false
                let childNodes = items.map { item -> FileTreeNode in
                    let child = FileTreeNode(item: item, parent: node)
                    self.nodesByID[item.id] = child
                    return child
                }
                node.children = childNodes
                self.outlineView?.reloadItem(node, reloadChildren: true)
                self.outlineView?.expandItem(node)

                if !restoreSet.isEmpty {
                    for child in childNodes where restoreSet.contains(child.item.id) {
                        self.loadChildrenAndExpand(node: child, restoreSet: restoreSet)
                    }
                }
            }
        }

        private func reloadNode(_ node: FileTreeNode?) {
            if let node {
                let keep = expandedIDs
                loadChildrenAndExpand(node: node, restoreSet: keep)
            } else if let root = loadedRootLocation {
                loadRoot(root, resetExpanded: false)
            }
        }

        func collapseAll() {
            expandedIDs.removeAll()
            guard let outlineView else { return }
            for node in rootNodes {
                outlineView.collapseItem(node, collapseChildren: true)
            }
        }

        private static func fetchChildren(of location: BrowserLocation) async -> Result<[FileItem], Error> {
            await Task.detached(priority: .userInitiated) {
                do {
                    let raw: [FileItem]
                    switch location {
                    case .directory(let url):
                        raw = try FileOperations.listDirectory(url: url, showHidden: false)
                    case .archive(let archiveURL, let innerPath):
                        raw = try ArchiveBackendManager.shared.listDirectory(
                            archiveURL: archiveURL,
                            innerPath: innerPath,
                            showHidden: false
                        )
                    case .tag:
                        raw = []
                    }
                    return .success(FileItem.sort(raw, by: .name, order: .ascending, foldersFirst: true))
                } catch {
                    return .failure(error)
                }
            }.value
        }

        // MARK: - NSOutlineViewDataSource

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            if item == nil {
                return rootNodes.count
            }
            guard let node = item as? FileTreeNode else { return 0 }
            return node.children?.count ?? 0
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let node = item as? FileTreeNode else { return false }
            return node.isExpandable
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            if item == nil {
                return rootNodes[index]
            }
            guard let node = item as? FileTreeNode, let children = node.children else {
                fatalError("Unexpected missing child node")
            }
            return children[index]
        }

        // MARK: - NSOutlineViewDelegate

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? FileTreeNode else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("FiloTreeCell")
            let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? TreeCellView)
                ?? TreeCellView(identifier: identifier)
            cell.configure(item: node.item, icon: cachedIcon(for: node.item), delegate: self)
            return cell
        }

        func outlineViewItemWillExpand(_ notification: Notification) {
            guard let node = notification.userInfo?["NSObject"] as? FileTreeNode else { return }
            expandedIDs.insert(node.item.id)
            if node.children == nil {
                loadChildrenAndExpand(node: node)
            }
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard let node = notification.userInfo?["NSObject"] as? FileTreeNode else { return }
            expandedIDs.remove(node.item.id)
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection else { return }
            QuickLookController.shared.registerAnchorProvider { [weak self] id in
                self?.quickLookAnchor(for: id)
            }
            let items = selectedFileItems()
            parent.selectedItems = items
            if items.count == 1, let single = items.first, let node = nodesByID[single.id] {
                if let loc = node.containerLocation {
                    parent.targetPasteLocation = loc
                } else if let parentLoc = node.parent?.containerLocation {
                    parent.targetPasteLocation = parentLoc
                } else {
                    parent.targetPasteLocation = loadedRootLocation
                }
            } else {
                parent.targetPasteLocation = loadedRootLocation
            }
        }

        // MARK: - Selection & QuickLook Anchor

        func selectedNodes() -> [FileTreeNode] {
            guard let outlineView else { return [] }
            return outlineView.selectedRowIndexes.compactMap { row in
                outlineView.item(atRow: row) as? FileTreeNode
            }
        }

        func selectedFileItems() -> [FileItem] {
            selectedNodes().map(\.item)
        }

        func quickLookAnchor(for itemID: String) -> (frame: NSRect, image: NSImage?)? {
            guard let outlineView,
                  let window = outlineView.window,
                  let node = nodesByID[itemID] else {
                return nil
            }
            let row = outlineView.row(forItem: node)
            guard row >= 0 else { return nil }
            let rowRect = outlineView.rect(ofRow: row)
            guard outlineView.visibleRect.intersects(rowRect) else { return nil }

            let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? TreeCellView
            let localRect: NSRect
            if let iconView = cell?.imageView {
                localRect = iconView.convert(iconView.bounds, to: outlineView)
            } else {
                localRect = NSRect(x: rowRect.minX + 18, y: rowRect.minY + 4, width: 16, height: 16)
            }
            let windowRect = outlineView.convert(localRect, to: nil)
            let screenRect = window.convertToScreen(windowRect)
            return (screenRect, node.item.icon(size: 128))
        }

        func triggerQuickLook(items: [FileItem]) {
            QuickLookController.shared.togglePreview(for: items) { [weak self] id in
                self?.quickLookAnchor(for: id)
            }
        }

        @objc func handleDoubleClick(_ sender: NSOutlineView) {
            let row = sender.clickedRow
            guard row >= 0, let node = sender.item(atRow: row) as? FileTreeNode else { return }
            if node.isExpandable {
                if sender.isItemExpanded(node) {
                    sender.collapseItem(node)
                } else {
                    expandedIDs.insert(node.item.id)
                    if node.children == nil {
                        loadChildrenAndExpand(node: node)
                    } else {
                        sender.expandItem(node)
                    }
                }
            } else {
                parent.globalActions.openItems([node.item])
            }
        }

        // MARK: - Drag Source (Disk URLs OR ZIP NSFilePromiseProvider)

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard let node = item as? FileTreeNode else { return nil }
            if let url = node.item.url {
                return url as NSURL
            }
            if let info = node.item.archiveInfo, !node.item.isDirectory && !info.isEncrypted {
                let uti = node.item.contentType?.identifier ?? UTType.data.identifier
                let provider = NSFilePromiseProvider(fileType: uti, delegate: self)
                let token = UUID().uuidString
                promiseMap[token] = (info.archiveURL, info.innerPath, node.item.name)
                provider.userInfo = token
                return provider
            }
            return nil
        }

        func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems draggedNodes: [Any]) {
            draggedItems = draggedNodes.compactMap { ($0 as? FileTreeNode)?.item }
        }

        func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            defer { draggedItems = [] }
            if operation == .delete {
                let remaining = draggedItems.filter { item in
                    guard let url = item.url else { return false }
                    return FileManager.default.fileExists(atPath: url.path)
                }
                if !remaining.isEmpty {
                    let urls = remaining.compactMap(\.url)
                    if !urls.isEmpty {
                        if (try? FileOperations.trashItems(urls)) != nil {
                            SystemSoundFeedback.playMoveToTrash()
                        }
                        parent.onRefreshMainBrowser()
                        parent.onRequestReload()
                    }
                }
            }
        }

        nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            MainActor.assumeIsolated {
                guard let token = filePromiseProvider.userInfo as? String,
                      let entry = promiseMap[token] else {
                    return "file"
                }
                return entry.fileName
            }
        }

        nonisolated func filePromiseProvider(
            _ filePromiseProvider: NSFilePromiseProvider,
            writePromiseTo url: URL,
            completionHandler: @escaping (Error?) -> Void
        ) {
            let info: (archiveURL: URL, innerPath: String)? = MainActor.assumeIsolated {
                guard let token = filePromiseProvider.userInfo as? String,
                      let entry = promiseMap.removeValue(forKey: token) else {
                    return nil
                }
                return (entry.archiveURL, entry.innerPath)
            }
            guard let info else {
                completionHandler(ZipReaderError.entryNotFound("unknown"))
                return
            }
            do {
                try ArchiveBackendManager.shared.extractEntry(
                    archiveURL: info.archiveURL,
                    innerPath: info.innerPath,
                    to: url
                )
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }

        nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
            MainActor.assumeIsolated { promiseQueue }
        }

        // MARK: - Drag Destination (drop onto ANY expanded/collapsed folder node OR root)

        func outlineView(
            _ outlineView: NSOutlineView,
            validateDrop info: NSDraggingInfo,
            proposedItem item: Any?,
            proposedChildIndex index: Int
        ) -> NSDragOperation {
            let hasURLs = info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            let hasPromises = info.draggingPasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
            guard hasURLs || hasPromises else { return [] }

            let isCopy = hasPromises || NSEvent.modifierFlags.contains(.option)
            if let node = item as? FileTreeNode, node.item.isNavigableFolder, node.item.url != nil {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
                return isCopy ? .copy : .move
            }
            if let rootURL = loadedRootLocation?.directoryURL {
                _ = rootURL
                outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
                return isCopy ? .copy : .move
            }
            return []
        }

        func outlineView(
            _ outlineView: NSOutlineView,
            acceptDrop info: NSDraggingInfo,
            item: Any?,
            childIndex index: Int
        ) -> Bool {
            let targetNode = item as? FileTreeNode
            let destURL: URL?
            if let targetNode, targetNode.item.isNavigableFolder, let folderURL = targetNode.item.url {
                destURL = folderURL
            } else {
                destURL = loadedRootLocation?.directoryURL
            }
            guard let destination = destURL else { return false }

            if let urls = info.draggingPasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL], !urls.isEmpty {
                let isCopy = NSEvent.modifierFlags.contains(.option)
                parent.globalActions.dropFiles(urls, destination, isCopy)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                    self?.reloadNode(nil)
                }
                return true
            }

            if let receivers = info.draggingPasteboard.readObjects(
                forClasses: [NSFilePromiseReceiver.self],
                options: nil
            ) as? [NSFilePromiseReceiver], !receivers.isEmpty {
                let group = DispatchGroup()
                for receiver in receivers {
                    group.enter()
                    receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: promiseQueue) { _, _ in
                        group.leave()
                    }
                }
                group.notify(queue: .main) { [weak self] in
                    self?.parent.globalActions.dropFiles([], destination, true)
                    self?.reloadNode(targetNode)
                }
                return true
            }

            return false
        }

        // MARK: - Inline Rename

        func beginDeferredInlineRename(itemID: String) {
            if queuedRenameID == itemID {
                queuedRenameID = nil
            }
            startInlineRename(itemID: itemID, attempt: 0)
        }

        func startInlineRename(itemID: String, attempt: Int = 0) {
            guard let outlineView,
                  let node = nodesByID[itemID],
                  node.item.url != nil else {
                return
            }
            let row = outlineView.row(forItem: node)
            guard row >= 0 else { return }
            let targetIndexes = IndexSet(integer: row)
            if outlineView.selectedRowIndexes != targetIndexes {
                isSyncingSelection = true
                outlineView.selectRowIndexes(targetIndexes, byExtendingSelection: false)
                isSyncingSelection = false
            }
            outlineView.scrollRowToVisible(row)
            outlineView.layoutSubtreeIfNeeded()
            guard let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? TreeCellView else {
                if attempt < 3 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                        self?.startInlineRename(itemID: itemID, attempt: attempt + 1)
                    }
                }
                return
            }
            if renamingItemID == itemID,
               let editor = cell.textField?.currentEditor(),
               outlineView.window?.firstResponder === editor {
                return
            }
            if let window = outlineView.window, !window.isKeyWindow {
                window.makeKey()
            }
            renamingItemID = itemID
            cell.beginEditing(item: node.item)
            let focused = (cell.textField?.currentEditor() != nil
                && outlineView.window?.firstResponder === cell.textField?.currentEditor())
            if !focused && attempt < 3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.startInlineRename(itemID: itemID, attempt: attempt + 1)
                }
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField,
                  let itemID = renamingItemID,
                  let node = nodesByID[itemID],
                  let url = node.item.url else {
                return
            }
            renamingItemID = nil
            field.isEditable = false
            field.isBordered = false
            field.drawsBackground = false

            let movement = (obj.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
            if movement == .cancel {
                field.stringValue = node.item.displayName
                return
            }
            let proposed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if proposed.isEmpty || proposed == node.item.name {
                field.stringValue = node.item.displayName
                return
            }
            do {
                _ = try FileOperations.renameItem(at: url, to: proposed)
                parent.onRefreshMainBrowser()
                reloadNode(node.parent)
            } catch {
                field.stringValue = node.item.displayName
                parent.onError(error.localizedDescription)
            }
        }

        // MARK: - Context Menu Actions

        func scopedActions(for targetNode: FileTreeNode?) -> BrowserActions {
            let pasteDir = targetNode?.containerLocation?.directoryURL
                ?? targetNode?.parent?.containerLocation?.directoryURL
                ?? loadedRootLocation?.directoryURL

            return BrowserActions(
                openItems: { [weak self] items in
                    guard let self else { return }
                    if items.count == 1, let single = items.first, let node = self.nodesByID[single.id], node.isExpandable {
                        if let loc = node.containerLocation {
                            self.parent.onOpenLocationInMain(loc)
                            return
                        }
                    }
                    self.parent.globalActions.openItems(items)
                },
                openInNewTab: parent.globalActions.openInNewTab,
                revealInFinder: parent.globalActions.revealInFinder,
                quickLook: { [weak self] items in
                    self?.triggerQuickLook(items: items)
                },
                showInfo: parent.globalActions.showInfo,
                newFolder: { [weak self] in
                    guard let self, let dir = pasteDir else { return }
                    do {
                        _ = try FileOperations.createNewFolder(in: dir)
                        self.parent.onRefreshMainBrowser()
                        self.reloadNode(targetNode?.item.isNavigableFolder == true ? targetNode : targetNode?.parent)
                    } catch {
                        self.parent.onError(error.localizedDescription)
                    }
                },
                newFile: { [weak self] fileName, contents in
                    guard let self, let dir = pasteDir else { return }
                    do {
                        let created = try FileOperations.createNewFile(in: dir, preferredName: fileName, contents: contents)
                        self.parent.onRefreshMainBrowser()
                        self.reloadNode(targetNode?.item.isNavigableFolder == true ? targetNode : targetNode?.parent)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                            self.startInlineRename(itemID: created.standardizedFileURL.path)
                        }
                    } catch {
                        self.parent.onError(error.localizedDescription)
                    }
                },
                addToFavorites: parent.globalActions.addToFavorites,
                beginRename: { [weak self] item in
                    self?.startInlineRename(itemID: item.id)
                },
                commitRename: { [weak self] item, newName in
                    guard let self, let url = item.url else { return }
                    do {
                        _ = try FileOperations.renameItem(at: url, to: newName)
                        self.parent.onRefreshMainBrowser()
                        self.reloadNode(self.nodesByID[item.id]?.parent)
                    } catch {
                        self.parent.onError(error.localizedDescription)
                    }
                },
                copyItems: parent.globalActions.copyItems,
                cutItems: parent.globalActions.cutItems,
                pasteItems: { [weak self] in
                    guard let self, let dest = pasteDir else { return }
                    let urls = FileClipboard.shared.pasteboardFileURLs()
                    guard !urls.isEmpty else { return }
                    do {
                        if FileClipboard.shared.isCutActive {
                            _ = try FileOperations.moveItems(urls, to: dest)
                            FileClipboard.shared.clearCutState()
                        } else {
                            _ = try FileOperations.copyItems(urls, to: dest)
                        }
                        SystemSoundFeedback.playTransferComplete()
                        self.parent.onRefreshMainBrowser()
                        self.reloadNode(nil)
                    } catch {
                        self.parent.onError(error.localizedDescription)
                    }
                },
                movePasteItems: { [weak self] in
                    guard let self, let dest = pasteDir else { return }
                    let urls = FileClipboard.shared.pasteboardFileURLs()
                    guard !urls.isEmpty else { return }
                    do {
                        _ = try FileOperations.moveItems(urls, to: dest)
                        FileClipboard.shared.clearCutState()
                        SystemSoundFeedback.playTransferComplete()
                        self.parent.onRefreshMainBrowser()
                        self.reloadNode(nil)
                    } catch {
                        self.parent.onError(error.localizedDescription)
                    }
                },
                duplicateItems: { [weak self] items in
                    guard let self else { return }
                    let urls = items.compactMap(\.url)
                    guard !urls.isEmpty else { return }
                    do {
                        _ = try FileOperations.duplicateItems(urls)
                        SystemSoundFeedback.playTransferComplete()
                        self.parent.onRefreshMainBrowser()
                        self.reloadNode(targetNode?.parent)
                    } catch {
                        self.parent.onError(error.localizedDescription)
                    }
                },
                trashItems: { [weak self] items in
                    guard let self else { return }
                    let urls = items.compactMap(\.url)
                    guard !urls.isEmpty else { return }
                    do {
                        try FileOperations.trashItems(urls)
                        SystemSoundFeedback.playMoveToTrash()
                        self.parent.onRefreshMainBrowser()
                        self.parent.onRequestReload()
                    } catch {
                        self.parent.onError(error.localizedDescription)
                    }
                },
                toggleTag: { [weak self] tag, items in
                    guard let self else { return }
                    let urls = items.compactMap(\.url)
                    guard !urls.isEmpty else { return }
                    do {
                        try FileOperations.toggleTag(tag, on: urls)
                        self.parent.onRefreshMainBrowser()
                        self.reloadNode(nil)
                    } catch {
                        self.parent.onError(error.localizedDescription)
                    }
                },
                copyPath: parent.globalActions.copyPath,
                copyName: parent.globalActions.copyName,
                extractArchiveEntry: parent.globalActions.extractArchiveEntry,
                dropFiles: parent.globalActions.dropFiles,
                goUp: {},
                goBack: {},
                goForward: {},
                canPaste: { FileClipboard.shared.hasFileURLs },
                canMovePaste: { FileClipboard.shared.hasFileURLs },
                isCurrentLocationWritable: { pasteDir != nil }
            )
        }

        func buildContextMenu(forRow row: Int) -> NSMenu {
            if row >= 0, let outlineView, let clickedNode = outlineView.item(atRow: row) as? FileTreeNode {
                if !outlineView.selectedRowIndexes.contains(row) {
                    outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                let targets = selectedFileItems().isEmpty ? [clickedNode.item] : selectedFileItems()
                return FileContextMenuBuilder.buildMenu(for: targets, actions: scopedActions(for: clickedNode))
            }
            return FileContextMenuBuilder.buildMenu(for: [], actions: scopedActions(for: nil))
        }
    }
}

private final class FiloNSOutlineView: NSOutlineView {
    weak var coordinator: InspectorOutlineRepresentable.Coordinator?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return coordinator?.buildContextMenu(forRow: row(at: point))
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator else {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let selectedNodes = coordinator.selectedNodes()
        let selected = selectedNodes.map(\.item)
        let actions = coordinator.scopedActions(for: selectedNodes.first)

        if event.keyCode == 49 && flags.isEmpty { // Space -> QuickLook with zoom animation
            if !selected.isEmpty {
                coordinator.triggerQuickLook(items: selected)
                return
            }
        }
        if (event.keyCode == 36 || event.keyCode == 76) && flags.isEmpty { // Return -> Inline Rename / Toggle Expand
            if selectedNodes.count == 1, let single = selectedNodes.first {
                if single.item.url != nil {
                    coordinator.startInlineRename(itemID: single.item.id)
                } else if single.isExpandable {
                    if isItemExpanded(single) { collapseItem(single) } else { expandItem(single) }
                } else {
                    actions.openItems([single.item])
                }
                return
            }
        }
        if flags == .command {
            switch event.keyCode {
            case 51: if !selected.isEmpty { actions.trashItems(selected); return }
            case 31: if !selected.isEmpty { actions.openItems(selected); return }
            case 34: actions.showInfo(selected); return
            case 8: if !selected.isEmpty { actions.copyItems(selected); return }
            case 7: if !selected.isEmpty { actions.cutItems(selected); return }
            case 9: actions.pasteItems(); return
            case 2: if !selected.isEmpty { actions.duplicateItems(selected); return }
            default: break
            }
        }
        if flags == [.command, .option] && event.keyCode == 9 {
            actions.movePasteItems()
            return
        }
        super.keyDown(with: event)
    }
}

private final class TreeCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let nameField = NSTextField()
    private let sizeLabel = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.font = .systemFont(ofSize: 12)
        nameField.isEditable = false
        nameField.isSelectable = false
        nameField.isBordered = false
        nameField.drawsBackground = false
        nameField.lineBreakMode = .byTruncatingMiddle

        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        sizeLabel.textColor = .tertiaryLabelColor
        sizeLabel.alignment = .right
        sizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(nameField)
        addSubview(sizeLabel)

        imageView = iconView
        textField = nameField

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            nameField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            nameField.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameField.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -6),

            sizeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(item: FileItem, icon: NSImage, delegate: NSTextFieldDelegate) {
        iconView.image = icon
        nameField.stringValue = item.displayName
        nameField.delegate = delegate
        nameField.isEditable = false
        nameField.isBordered = false
        nameField.drawsBackground = false
        sizeLabel.stringValue = (item.isNavigableFolder || item.isBrowseableZip) ? "" : FileFormatting.formatSize(item.fileSize)
    }

    func beginEditing(item: FileItem) {
        nameField.stringValue = item.name
        nameField.isEditable = true
        nameField.isSelectable = true
        nameField.isBordered = true
        nameField.drawsBackground = true
        nameField.backgroundColor = .textBackgroundColor
        window?.makeFirstResponder(nameField)
        if let editor = nameField.currentEditor() {
            let full = item.name as NSString
            let stemLen: Int
            if item.isDirectory {
                stemLen = full.length
            } else {
                let ext = full.pathExtension
                stemLen = ext.isEmpty ? full.length : max(0, full.length - ext.count - 1)
            }
            editor.selectedRange = NSRange(location: 0, length: stemLen)
        }
    }
}
