import AppKit
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

enum ActiveToolSheet: Identifiable {
    case batchRename([URL])
    case imageTools([URL])
    case pdfTools([URL])
    case compressArchive([URL])
    case customFolderIcon(URL)
    case folderCompare(URL?, URL?)
    case desktopOrganizer
    case networkConnect

    var id: String {
        switch self {
        case .batchRename: return "batchRename"
        case .imageTools: return "imageTools"
        case .pdfTools: return "pdfTools"
        case .compressArchive: return "compressArchive"
        case .customFolderIcon(let u): return "customIcon:\(u.path)"
        case .folderCompare: return "folderCompare"
        case .desktopOrganizer: return "desktopOrganizer"
        case .networkConnect: return "networkConnect"
        }
    }
}

struct MainWindowView: View {
    @ObservedObject var tabManager: TabManager
    @ObservedObject var settings: AppSettings
    @ObservedObject var scopeManager: SecurityScopeManager
    @ObservedObject var clipboard: FileClipboard
    @StateObject private var fileOps: FileOperationCoordinator

    @State private var infoItem: FileItem?
    @State private var activeToolSheet: ActiveToolSheet?
    @State private var showingLayoutPopover = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isSearchExpanded = false
    @FocusState private var isSearchFocused: Bool
    @State private var addressBarToggleRequest: (tabID: UUID, nonce: Int)?
    @State private var addressBarNonce: Int = 0

    init(
        tabManager: TabManager,
        settings: AppSettings,
        scopeManager: SecurityScopeManager,
        clipboard: FileClipboard
    ) {
        self.tabManager = tabManager
        self.settings = settings
        self.scopeManager = scopeManager
        self.clipboard = clipboard
        self._fileOps = StateObject(
            wrappedValue: FileOperationCoordinator(
                tabManager: tabManager,
                scopeManager: scopeManager,
                clipboard: clipboard
            )
        )
    }

    private var activeTab: BrowserTab {
        tabManager.activeTab
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(
                tabManager: tabManager,
                settings: settings,
                scopeManager: scopeManager,
                onOpenInNewTab: { location in
                    _ = tabManager.openNewTab(at: location)
                },
                onRequestAuthorizeFolder: { fileOps.authorizeFolder(in: activeTab) },
                onDropFiles: fileOps.handleDropFiles,
                onTrashDroppedFiles: fileOps.handleTrashDroppedURLs,
                onOpenDesktopOrganizer: { anchor in
                    presentDesktopOrganizerBubble(from: anchor)
                },
                onOpenNetworkConnect: { anchor in
                    presentNetworkConnectBubble(from: anchor)
                },
                onOpenLightningSearch: { anchor in
                    LightningSearchPanelController.shared.toggle(from: anchor)
                },
                onToggleFloatingShelf: { FloatingShelfController.shared.toggle(pinned: true) },
                onImportFinderFavorites: importFinderFavorites,
                onFavoritesChanged: { msg in fileOps.showToast(msg) }
            )
        } detail: {
            let tabBarOverlayHeight: CGFloat = settings.showTabBar
                ? (DesignTokens.tabBarHeight + DesignTokens.tabBarTopPadding + DesignTokens.tabBarBottomPadding)
                : 0

            ZStack(alignment: .top) {
                SplitWorkspaceContainer(
                    tabManager: tabManager,
                    topOverlayInset: tabBarOverlayHeight
                ) { paneTab, _, isActive, paneTopInset in
                    BrowserPaneView(
                        tab: paneTab,
                        settings: settings,
                        clipboard: clipboard,
                        topOverlayInset: paneTopInset,
                        isSplitMode: tabManager.splitLayout != .single,
                        isActivePane: isActive,
                        addressBarToggleRequest: addressBarToggleRequest,
                        actions: makeBrowserActions(for: paneTab),
                        onRequestAuthorizeFolder: { fileOps.authorizeFolder(in: paneTab) }
                    )
                }

                if settings.showTabBar {
                    TabBarView(
                        tabManager: tabManager,
                        settings: settings,
                        onDropFilesToTab: fileOps.handleDropFiles
                    )
                }
            }
            .inspector(isPresented: $settings.showPreviewInspector) {
                PreviewInspectorView(
                    tab: activeTab,
                    actions: makeBrowserActions(for: activeTab)
                )
                .inspectorColumnWidth(
                    min: DesignTokens.inspectorMinWidth,
                    ideal: DesignTokens.inspectorIdealWidth,
                    max: DesignTokens.inspectorMaxWidth
                )
            }
            .animation(DesignTokens.springSilk, value: settings.showPreviewInspector)
            .animation(DesignTokens.springBouncy, value: settings.showTabBar)
            .animation(DesignTokens.springBouncy, value: tabManager.splitLayout)
            .animation(DesignTokens.springBouncy, value: fileOps.activeOperations.count)
            .animation(DesignTokens.springBouncy, value: fileOps.statusToast != nil)
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    if fileOps.activeOperations.count > 3 {
                        Text("另有 \(fileOps.activeOperations.count - 3) 个后台任务正在进行…")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .filoGlassCapsule(interactive: false)
                    }

                    ForEach(fileOps.activeOperations.suffix(3)) { progress in
                        HStack(spacing: 10) {
                            if progress.total > 1 {
                                ProgressView(value: Double(progress.completed), total: Double(progress.total))
                                    .progressViewStyle(.linear)
                                    .frame(width: 96)
                            } else {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(progress.title)（\(progress.completed)/\(progress.total)）")
                                    .font(.system(size: 11.5, weight: .semibold))
                                if !progress.currentName.isEmpty {
                                    Text(progress.currentName)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: 180, alignment: .leading)
                                }
                            }
                            Button("取消") {
                                progress.onCancel()
                            }
                            .controlSize(.small)
                            .filoGlassButton()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .filoGlassCapsule(interactive: true)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    if let toast = fileOps.statusToast {
                        Text(toast)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .filoGlassCapsule(interactive: false)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .padding(.bottom, 58)
            }
        }
        .navigationTitle(activeTab.title)
        .toolbar {
            toolbarContent
        }
        .onAppear {
            wireGlobalControllers()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filoFocusSearch)) { _ in
            expandSearch()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filoEditAddressBar)) { _ in
            toggleAddressBarForActiveTab()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filoOpenToolNotification)) { notif in
            guard let kind = notif.object as? String else { return }
            handleToolCommand(kind)
        }
        .onChange(of: activeTab.searchQuery) { _, newValue in
            if !newValue.isEmpty && !isSearchExpanded {
                withAnimation(DesignTokens.springBouncy) {
                    isSearchExpanded = true
                }
            }
        }
        .onChange(of: settings.showHiddenFiles) { _, _ in
            tabManager.reloadAllTabs()
        }
        .onChange(of: activeTab.selectedItemIDs) { _, _ in
            QuickLookController.shared.updateSelectionIfVisible(items: activeTab.selectedItems)
        }
        .sheet(item: $infoItem) { item in
            FileInfoPanel(
                item: item,
                onRename: { newName in
                    if let updatedURL = fileOps.performRename(item: item, newName: newName, in: activeTab) {
                        infoItem = FileItem.fromDiskURL(updatedURL)
                    }
                },
                onToggleTag: { tag in
                    fileOps.toggleTag(tag, items: [item])
                    if let url = item.url {
                        infoItem = FileItem.fromDiskURL(url)
                    }
                },
                onClose: { infoItem = nil }
            )
        }
        .sheet(item: $activeToolSheet) { sheet in
            toolSheetView(sheet)
        }
        .alert("操作未完成", isPresented: Binding(
            get: { fileOps.alertMessage != nil },
            set: { if !$0 { fileOps.alertMessage = nil } }
        )) {
            Button("好", role: .cancel) {
                fileOps.alertMessage = nil
            }
        } message: {
            Text(fileOps.alertMessage ?? "")
        }
        .background(WindowFrameObserver(settings: settings))
    }

    @ViewBuilder
    private func toolSheetView(_ sheet: ActiveToolSheet) -> some View {
        switch sheet {
        case .batchRename(let urls):
            BatchRenameSheet(
                urls: urls,
                onCompleted: { count in
                    tabManager.reloadAllTabs()
                    fileOps.showToast("已批量重命名 \(count) 个项目")
                },
                onClose: { activeToolSheet = nil }
            )
        case .imageTools(let urls):
            ImageToolsSheet(
                urls: urls,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    fileOps.showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .pdfTools(let urls):
            PDFToolsSheet(
                urls: urls,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    fileOps.showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .compressArchive(let urls):
            ArchiveCompressSheet(
                urls: urls,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    fileOps.showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .customFolderIcon(let folderURL):
            CustomFolderIconSheet(
                folderURL: folderURL,
                onCompleted: { msg in
                    tabManager.reloadTabs(affectedDirectories: [folderURL.deletingLastPathComponent(), folderURL])
                    fileOps.showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .folderCompare(let left, let right):
            FolderCompareSheet(
                leftURL: left,
                rightURL: right,
                onCompleted: { msg in
                    tabManager.reloadTabs(affectedDirectories: [left, right].compactMap { $0 })
                    fileOps.showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .desktopOrganizer:
            DesktopOrganizerSheet(
                settings: settings,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    fileOps.showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .networkConnect:
            NetworkConnectSheet(
                settings: settings,
                onConnected: { msg in fileOps.showToast(msg) },
                onClose: { activeToolSheet = nil }
            )
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            ControlGroup {
                Button {
                    activeTab.goBack()
                } label: {
                    Label("返回", systemImage: "chevron.left")
                }
                .disabled(!activeTab.canGoBack)
                .help("返回 (⌘[)")

                Button {
                    activeTab.goForward()
                } label: {
                    Label("前进", systemImage: "chevron.right")
                }
                .disabled(!activeTab.canGoForward)
                .help("前进 (⌘])")
            }
            .controlGroupStyle(.navigation)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Picker("视图", selection: $settings.viewMode) {
                ForEach(ViewMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.systemImage)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help("切换列表 / 图标视图")
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                showingLayoutPopover.toggle()
            } label: {
                Label("分屏布局", systemImage: tabManager.splitLayout == .single ? "rectangle.split.2x1" : "rectangle.split.2x2.fill")
            }
            .help("分屏布局（12 种）")
            .popover(isPresented: $showingLayoutPopover, arrowEdge: .bottom) {
                SplitLayoutPickerPopover(selectedLayout: $tabManager.splitLayout) {
                    showingLayoutPopover = false
                }
            }

            Menu {
                Button("闪电搜索…", systemImage: "bolt.circle") {
                    LightningSearchPanelController.shared.toggle()
                }
                Divider()
                Button("批量重命名…", systemImage: "textformat.abc") {
                    openBatchRenameTool(items: activeTab.selectedItems)
                }
                Button("图片工具箱…", systemImage: "photo.on.rectangle.angled") {
                    openImageTool(items: activeTab.selectedItems)
                }
                Button("PDF 工具箱…", systemImage: "doc.richtext") {
                    openPDFTool(items: activeTab.selectedItems)
                }
                Button("压缩 / 加密压缩…", systemImage: "doc.zipper") {
                    openCompressTool(items: activeTab.selectedItems)
                }
                Divider()
                Button("文件夹对比与同步…", systemImage: "arrow.left.arrow.right.square") {
                    openFolderCompareTool(items: activeTab.selectedItems)
                }
                Button("自定义文件夹图标…", systemImage: "folder.badge.gearshape") {
                    openCustomFolderIconTool(items: activeTab.selectedItems)
                }
                Button("桌面收纳…", systemImage: "square.grid.3x3.topleft.filled") {
                    presentDesktopOrganizerBubble(from: nil)
                }
                Divider()
                Button("文件浮窗与暂存区", systemImage: "tray.2") {
                    FloatingShelfController.shared.toggle(pinned: true)
                }
                Button("剪贴板粘贴为文件", systemImage: "doc.on.clipboard") {
                    pasteClipboardToFile()
                }
                Divider()
                Button("连接网络位置…", systemImage: "externaldrive.connected.to.line.below") {
                    presentNetworkConnectBubble(from: nil)
                }
                Button("导入访达收藏", systemImage: "square.and.arrow.down") {
                    importFinderFavorites()
                }
            } label: {
                Label("工具箱", systemImage: "wrench.and.screwdriver")
            }
            .help("内置文件工具箱")
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                ForEach(SortField.allCases) { field in
                    Button {
                        settings.toggleSort(for: field)
                    } label: {
                        HStack {
                            Text(field.title)
                            if settings.sortField == field {
                                Image(systemName: settings.sortOrder == .ascending ? "chevron.up" : "chevron.down")
                            }
                        }
                    }
                }
                Divider()
                Toggle("将文件夹保留在顶部", isOn: $settings.foldersFirst)
            } label: {
                Label("排序", systemImage: "arrow.up.arrow.down")
            }
            .help("排序方式")

            Menu {
                Button("新建文件夹", systemImage: "folder.badge.plus") {
                    fileOps.createNewFolder(in: activeTab)
                }
                .disabled(!activeTab.location.isDirectory)

                Button("新建文件", systemImage: "doc.badge.plus") {
                    fileOps.createNewFile(in: activeTab, preferredName: "未命名文件.txt", contents: "")
                }
                .disabled(!activeTab.location.isDirectory)

                Button("在新标签页中打开当前目录", systemImage: "plus.square.on.square") {
                    _ = tabManager.openNewTab(at: activeTab.location)
                }

                Divider()

                Button("显示简介", systemImage: "info.circle") {
                    showInfo(items: activeTab.selectedItems, in: activeTab)
                }

                if let dir = activeTab.location.directoryURL {
                    Button("在访达中显示当前目录", systemImage: "folder") {
                        FileOperations.revealInFinder([dir])
                    }
                }

                Divider()

                Toggle("显示隐藏文件", isOn: $settings.showHiddenFiles)
                Toggle("显示标签栏", isOn: $settings.showTabBar)
                Toggle("显示路径栏", isOn: $settings.showPathBar)
                Toggle("显示状态栏", isOn: $settings.showStatusBar)

                Divider()

                Button("授权新文件夹…", systemImage: "lock.open") {
                    fileOps.authorizeFolder(in: activeTab)
                }
            } label: {
                Label("操作", systemImage: "ellipsis.circle")
            }
            .help("更多操作")
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                settings.showPreviewInspector.toggle()
            } label: {
                Label("预览检查器", systemImage: "sidebar.trailing")
            }
            .help("显示/隐藏预览栏 (⇧⌘P)")
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        ToolbarItem(placement: .primaryAction) {
            ExpandingToolbarSearch(
                text: Binding(
                    get: { activeTab.searchQuery },
                    set: { activeTab.updateSearch(query: $0) }
                ),
                isExpanded: $isSearchExpanded,
                isFocused: $isSearchFocused,
                onExpand: expandSearch,
                onCollapse: collapseSearch
            )
        }
    }

    private func toggleAddressBarForActiveTab() {
        addressBarNonce += 1
        addressBarToggleRequest = (activeTab.id, addressBarNonce)
    }

    private func expandSearch() {
        withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.42)) {
            isSearchExpanded = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            isSearchFocused = true
        }
    }

    private func collapseSearch() {
        isSearchFocused = false
        activeTab.updateSearch(query: "")
        withAnimation(.timingCurve(0.32, 0.0, 0.67, 1.0, duration: 0.32)) {
            isSearchExpanded = false
        }
    }

    // MARK: - Actions Factory & Wiring

    private func makeBrowserActions(for tab: BrowserTab) -> BrowserActions {
        BrowserActions(
            openItems: { fileOps.openItems($0, in: tab) },
            openInNewTab: { _ = tabManager.openNewTab(at: $0) },
            revealInFinder: { items in
                let urls = items.compactMap(\.url)
                if !urls.isEmpty { FileOperations.revealInFinder(urls) }
            },
            quickLook: { items in
                QuickLookController.shared.togglePreview(for: items)
            },
            showInfo: { showInfo(items: $0, in: tab) },
            newFolder: { fileOps.createNewFolder(in: tab) },
            newFile: { name, contents in fileOps.createNewFile(in: tab, preferredName: name, contents: contents) },
            addToFavorites: { url in
                if settings.addFavorite(url: url) {
                    fileOps.showToast("已将「\(url.lastPathComponent)」添加到个人收藏")
                } else {
                    fileOps.showToast("「\(url.lastPathComponent)」已在个人收藏中")
                }
            },
            beginRename: { item in tab.pendingRenameID = item.id },
            commitRename: { item, newName in fileOps.performRename(item: item, newName: newName, in: tab) },
            copyItems: fileOps.copyItems,
            cutItems: fileOps.cutItems,
            pasteItems: { fileOps.pasteItems(into: tab) },
            movePasteItems: { fileOps.movePasteItems(into: tab) },
            duplicateItems: { fileOps.duplicateItems($0, in: tab) },
            trashItems: { fileOps.trashItems($0, in: tab) },
            toggleTag: fileOps.toggleTag,
            copyPath: fileOps.copyPath,
            copyName: fileOps.copyName,
            extractArchiveEntry: fileOps.extractArchiveEntry,
            dropFiles: fileOps.handleDropFiles,
            goUp: { tab.goUp() },
            goBack: { tab.goBack() },
            goForward: { tab.goForward() },
            canPaste: { clipboard.hasFileURLs },
            canMovePaste: { clipboard.hasFileURLs },
            isCurrentLocationWritable: { tab.location.isDirectory },
            copyToDestination: fileOps.copyToDestination,
            shareItems: fileOps.shareItems,
            openBatchRename: openBatchRenameTool,
            openImageTools: openImageTool,
            openPDFTools: openPDFTool,
            openCompressArchive: openCompressTool,
            openCustomFolderIcon: { item in
                if let u = item.url { activeToolSheet = .customFolderIcon(u) }
            },
            openFolderCompare: openFolderCompareTool,
            addToTransit: { items in
                let urls = items.compactMap(\.url)
                guard !urls.isEmpty else { return }
                FileTransitStore.shared.add(urls: urls)
                fileOps.showToast("已发送 \(urls.count) 项到暂存区")
            }
        )
    }

    private func wireGlobalControllers() {
        LightningSearchPanelController.shared.onRevealInFilo = { url in
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if exists && isDir.boolValue {
                _ = tabManager.openNewTab(at: .directory(url), select: true)
            } else if FileItem.browseableZipExtensions.contains(url.pathExtension.lowercased()) {
                _ = tabManager.openNewTab(at: .archive(archiveURL: url, innerPath: ""), select: true)
            } else {
                let newTab = tabManager.openNewTab(at: .directory(url.deletingLastPathComponent()), select: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                    newTab.selectedItemIDs = [url.standardizedFileURL.path]
                }
            }
        }
        FloatingShelfController.shared.onOpenLocationInMain = { loc in
            activeTab.navigate(to: loc)
        }
        FloatingShelfController.shared.onTriggerLightningSearch = {
            LightningSearchPanelController.shared.toggle()
        }
        FloatingShelfController.shared.onOpenMainWindow = {
            NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
        }
    }

    private func handleToolCommand(_ kind: String) {
        switch kind {
        case "lightningSearch": LightningSearchPanelController.shared.toggle()
        case "batchRename": openBatchRenameTool(items: activeTab.selectedItems)
        case "imageTools": openImageTool(items: activeTab.selectedItems)
        case "pdfTools": openPDFTool(items: activeTab.selectedItems)
        case "compress": openCompressTool(items: activeTab.selectedItems)
        case "compare": openFolderCompareTool(items: activeTab.selectedItems)
        case "folderIcon": openCustomFolderIconTool(items: activeTab.selectedItems)
        case "desktopOrganizer": presentDesktopOrganizerBubble(from: nil)
        case "floatingShelf": FloatingShelfController.shared.toggle(pinned: true)
        case "pasteClipboard": pasteClipboardToFile()
        case "networkConnect": presentNetworkConnectBubble(from: nil)
        case "newFolder": fileOps.createNewFolder(in: activeTab)
        case "newFile": fileOps.createNewFile(in: activeTab, preferredName: "未命名文件.txt", contents: "")
        case "importFinder": importFinderFavorites()
        default: break
        }
    }

    private func presentDesktopOrganizerBubble(from anchor: NSPoint?) {
        BubbleToolPanelController.shared.present(
            id: "desktopOrganizer",
            size: NSSize(width: 820, height: 560),
            anchorScreenPoint: anchor
        ) { dismiss in
            DesktopOrganizerSheet(
                settings: settings,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    fileOps.showToast(msg)
                },
                onClose: dismiss
            )
        }
    }

    private func presentNetworkConnectBubble(from anchor: NSPoint?) {
        BubbleToolPanelController.shared.present(
            id: "networkConnect",
            size: NSSize(width: 520, height: 420),
            anchorScreenPoint: anchor
        ) { dismiss in
            NetworkConnectSheet(
                settings: settings,
                onConnected: { msg in fileOps.showToast(msg) },
                onClose: dismiss
            )
        }
    }

    private func showInfo(items: [FileItem], in tab: BrowserTab) {
        if let first = items.first {
            infoItem = first
        } else if let dirURL = tab.location.directoryURL {
            infoItem = FileItem.fromDiskURL(dirURL)
        } else if let archiveURL = tab.location.archiveInfo?.archiveURL {
            infoItem = FileItem.fromDiskURL(archiveURL)
        }
    }

    // MARK: - Tool Launchers

    private func openBatchRenameTool(items: [FileItem]) {
        let selectedURLs = items.compactMap(\.url)
        let urls = selectedURLs.isEmpty ? activeTab.displayedItems.compactMap(\.url) : selectedURLs
        guard !urls.isEmpty else {
            fileOps.showToast("请先选择要重命名的文件或文件夹")
            return
        }
        activeToolSheet = .batchRename(urls)
    }

    private func openImageTool(items: [FileItem]) {
        let images = items.filter { $0.contentType?.conforms(to: .image) == true }.compactMap(\.url)
        if !images.isEmpty {
            activeToolSheet = .imageTools(images)
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = "打开图片"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            activeToolSheet = .imageTools(panel.urls)
        }
    }

    private func openPDFTool(items: [FileItem]) {
        let pdfs = items.filter { $0.contentType?.conforms(to: .pdf) == true || $0.pathExtension == "pdf" }.compactMap(\.url)
        if !pdfs.isEmpty {
            activeToolSheet = .pdfTools(pdfs)
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.prompt = "打开 PDF"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            activeToolSheet = .pdfTools(panel.urls)
        }
    }

    private func openCompressTool(items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else {
            fileOps.showToast("请先选择要压缩的文件或文件夹")
            return
        }
        activeToolSheet = .compressArchive(urls)
    }

    private func openCustomFolderIconTool(items: [FileItem]) {
        if let folder = items.first(where: { $0.isNavigableFolder && $0.url != nil })?.url {
            activeToolSheet = .customFolderIcon(folder)
        } else if let current = activeTab.location.directoryURL {
            activeToolSheet = .customFolderIcon(current)
        }
    }

    private func openFolderCompareTool(items: [FileItem]) {
        let folders = items.filter { $0.isNavigableFolder && $0.url != nil }.compactMap(\.url)
        if folders.count >= 2 {
            activeToolSheet = .folderCompare(folders[0], folders[1])
        } else if folders.count == 1 {
            activeToolSheet = .folderCompare(folders[0], tabManager.paneTabs.count > 1 ? tabManager.paneTabs[1].location.directoryURL : nil)
        } else {
            let left = tabManager.paneTabs.first?.location.directoryURL
            let right = tabManager.paneTabs.count > 1 ? tabManager.paneTabs[1].location.directoryURL : nil
            activeToolSheet = .folderCompare(left, right)
        }
    }

    private func pasteClipboardToFile() {
        let destDir = activeTab.location.directoryURL
        if let created = FileTransitStore.shared.pasteClipboardAsFile(destinationDirectory: destDir) {
            LocalFileIndex.shared.upsert(urls: [created])
            if let destDir {
                tabManager.reloadTabs(affectedDirectories: [destDir])
            } else {
                tabManager.reloadAllTabs()
            }
            fileOps.showToast("已粘贴剪贴板为文件：\(created.lastPathComponent)")
        } else {
            fileOps.showToast("剪贴板中没有可保存的文字或图片")
        }
    }

    private func importFinderFavorites() {
        let urls = FinderFavoritesImporter.discoverFinderFavorites()
        guard !urls.isEmpty else {
            fileOps.showToast("未发现可导入的访达收藏")
            return
        }
        var imported = 0
        for url in urls {
            if settings.addFavorite(url: url) {
                imported += 1
            }
        }
        if imported > 0 {
            fileOps.showToast("已导入 \(imported) 个访达收藏到个人收藏")
        } else {
            fileOps.showToast("访达收藏已在个人收藏列表中")
        }
    }
}
