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

    @State private var infoItem: FileItem?
    @State private var activeToolSheet: ActiveToolSheet?
    @State private var showingLayoutPopover = false
    @State private var alertMessage: String?
    @State private var statusToast: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isSearchExpanded = false
    @FocusState private var isSearchFocused: Bool
    @State private var addressBarToggleRequest: (tabID: UUID, nonce: Int)?
    @State private var addressBarNonce: Int = 0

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
                onRequestAuthorizeFolder: authorizeFolder,
                onDropFiles: handleDropFiles,
                onTrashDroppedFiles: handleTrashDroppedURLs,
                onOpenDesktopOrganizer: { activeToolSheet = .desktopOrganizer },
                onOpenNetworkConnect: { activeToolSheet = .networkConnect },
                onOpenLightningSearch: { LightningSearchPanelController.shared.toggle() },
                onToggleFloatingShelf: { FloatingShelfController.shared.toggle(pinned: true) },
                onImportFinderFavorites: importFinderFavorites,
                onFavoritesChanged: { msg in showToast(msg) }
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
                        onRequestAuthorizeFolder: authorizeFolder
                    )
                }

                if settings.showTabBar {
                    TabBarView(
                        tabManager: tabManager,
                        settings: settings,
                        onDropFilesToTab: handleDropFiles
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
            .overlay(alignment: .bottom) {
                if let toast = statusToast {
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .filoGlassCapsule(interactive: false)
                        .padding(.bottom, 58)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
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
                withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.42)) {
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
                    performRename(item: item, newName: newName, in: activeTab)
                    if let url = item.url {
                        let newURL = url.deletingLastPathComponent().appendingPathComponent(newName)
                        infoItem = FileItem.fromDiskURL(newURL)
                    }
                },
                onToggleTag: { tag in
                    toggleTag(tag, items: [item])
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
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好", role: .cancel) {
                alertMessage = nil
            }
        } message: {
            Text(alertMessage ?? "")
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
                    showToast("已批量重命名 \(count) 个项目")
                },
                onClose: { activeToolSheet = nil }
            )
        case .imageTools(let urls):
            ImageToolsSheet(
                urls: urls,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .pdfTools(let urls):
            PDFToolsSheet(
                urls: urls,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .compressArchive(let urls):
            ArchiveCompressSheet(
                urls: urls,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .customFolderIcon(let folderURL):
            CustomFolderIconSheet(
                folderURL: folderURL,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .folderCompare(let left, let right):
            FolderCompareSheet(
                leftURL: left,
                rightURL: right,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .desktopOrganizer:
            DesktopOrganizerSheet(
                settings: settings,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .networkConnect:
            NetworkConnectSheet(
                settings: settings,
                onConnected: { msg in showToast(msg) },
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
                    activeToolSheet = .desktopOrganizer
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
                    activeToolSheet = .networkConnect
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
                    createNewFolder(in: activeTab)
                }
                .disabled(!activeTab.location.isDirectory)

                Button("新建文件", systemImage: "doc.badge.plus") {
                    createNewFile(in: activeTab, preferredName: "未命名文件.txt", contents: "")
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
                    authorizeFolder()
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

    // MARK: - Actions Factory

    private func makeBrowserActions(for tab: BrowserTab) -> BrowserActions {
        BrowserActions(
            openItems: { openItems($0, in: tab) },
            openInNewTab: { _ = tabManager.openNewTab(at: $0) },
            revealInFinder: { items in
                let urls = items.compactMap(\.url)
                if !urls.isEmpty { FileOperations.revealInFinder(urls) }
            },
            quickLook: { items in
                QuickLookController.shared.togglePreview(for: items)
            },
            showInfo: { showInfo(items: $0, in: tab) },
            newFolder: { createNewFolder(in: tab) },
            newFile: { name, contents in createNewFile(in: tab, preferredName: name, contents: contents) },
            addToFavorites: { url in
                if settings.addFavorite(url: url) {
                    showToast("已将「\(url.lastPathComponent)」添加到个人收藏")
                } else {
                    showToast("「\(url.lastPathComponent)」已在个人收藏中")
                }
            },
            beginRename: { item in tab.pendingRenameID = item.id },
            commitRename: { item, newName in performRename(item: item, newName: newName, in: tab) },
            copyItems: copyItems,
            cutItems: cutItems,
            pasteItems: { pasteItems(into: tab) },
            movePasteItems: { movePasteItems(into: tab) },
            duplicateItems: { duplicateItems($0, in: tab) },
            trashItems: { trashItems($0, in: tab) },
            toggleTag: toggleTag,
            copyPath: copyPath,
            copyName: copyName,
            extractArchiveEntry: extractArchiveEntry,
            dropFiles: handleDropFiles,
            goUp: { tab.goUp() },
            goBack: { tab.goBack() },
            goForward: { tab.goForward() },
            canPaste: { clipboard.hasFileURLs },
            canMovePaste: { clipboard.hasFileURLs },
            isCurrentLocationWritable: { tab.location.isDirectory },
            copyToDestination: copyToDestination,
            shareItems: shareItems,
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
                showToast("已发送 \(urls.count) 项到暂存区")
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
        case "desktopOrganizer": activeToolSheet = .desktopOrganizer
        case "floatingShelf": FloatingShelfController.shared.toggle(pinned: true)
        case "pasteClipboard": pasteClipboardToFile()
        case "networkConnect": activeToolSheet = .networkConnect
        case "newFile": createNewFile(in: activeTab, preferredName: "未命名文件.txt", contents: "")
        case "importFinder": importFinderFavorites()
        default: break
        }
    }

    // MARK: - Tool Launchers

    private func openBatchRenameTool(items: [FileItem]) {
        let selectedURLs = items.compactMap(\.url)
        let urls = selectedURLs.isEmpty ? activeTab.displayedItems.compactMap(\.url) : selectedURLs
        guard !urls.isEmpty else {
            showToast("请先选择要重命名的文件或文件夹")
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
            showToast("请先选择要压缩的文件或文件夹")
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
            tabManager.reloadAllTabs()
            showToast("已粘贴剪贴板为文件：\(created.lastPathComponent)")
        } else {
            showToast("剪贴板中没有可保存的文字或图片")
        }
    }

    private func importFinderFavorites() {
        let urls = FinderFavoritesImporter.discoverFinderFavorites()
        guard !urls.isEmpty else {
            showToast("未发现可导入的访达收藏")
            return
        }
        var imported = 0
        for url in urls {
            if settings.addFavorite(url: url) {
                imported += 1
            }
        }
        if imported > 0 {
            showToast("已导入 \(imported) 个访达收藏到个人收藏")
        } else {
            showToast("访达收藏已在个人收藏列表中")
        }
    }

    // MARK: - Core File Actions

    private func openItems(_ items: [FileItem], in tab: BrowserTab) {
        guard let first = items.first else { return }
        if items.count == 1 {
            if first.isNavigableFolder {
                if let url = first.url {
                    tab.navigate(to: .directory(url))
                } else if let info = first.archiveInfo {
                    tab.navigate(to: .archive(archiveURL: info.archiveURL, innerPath: info.innerPath))
                }
                return
            }
            if first.isBrowseableZip, let url = first.url {
                tab.navigate(to: .archive(archiveURL: url, innerPath: ""))
                return
            }
        }

        for item in items {
            switch item.source {
            case .disk(let url):
                FileOperations.openItem(url)
            case .archiveEntry(let archiveURL, let innerPath, _, _, let isEncrypted):
                if isEncrypted {
                    alertMessage = "「\(item.displayName)」已加密，当前版本暂不支持直接预览加密条目。"
                    return
                }
                if !item.isDirectory {
                    Task {
                        do {
                            let tempURL = try await Task.detached(priority: .userInitiated) {
                                try ArchivePreviewCache.shared.temporaryFileURL(archiveURL: archiveURL, innerPath: innerPath)
                            }.value
                            FileOperations.openItem(tempURL)
                        } catch {
                            alertMessage = error.localizedDescription
                        }
                    }
                }
            }
        }
    }

    private func copyToDestination(_ items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "复制到此处"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            let copied = try FileOperations.copyItems(urls, to: dest)
            tabManager.reloadAllTabs()
            showToast("已复制 \(copied.count) 项到「\(dest.lastPathComponent)」")
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func shareItems(_ items: [FileItem], anchorView: NSView?) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        let picker = NSSharingServicePicker(items: urls)
        if let view = anchorView ?? NSApp.keyWindow?.contentView {
            let rect = NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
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

    private func createNewFolder(in tab: BrowserTab) {
        guard let dirURL = tab.location.directoryURL else { return }
        do {
            let created = try scopeManager.withAccess(to: dirURL) { url in
                try FileOperations.createNewFolder(in: url)
            }
            tab.reload(preservingSelection: false)
            let newID = created.standardizedFileURL.path
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                tab.selectedItemIDs = [newID]
                tab.pendingRenameID = newID
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func createNewFile(in tab: BrowserTab, preferredName: String, contents: String) {
        guard let dirURL = tab.location.directoryURL else { return }
        do {
            let created = try scopeManager.withAccess(to: dirURL) { url in
                try FileOperations.createNewFile(in: url, preferredName: preferredName, contents: contents)
            }
            tab.reload(preservingSelection: false)
            let newID = created.standardizedFileURL.path
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                tab.selectedItemIDs = [newID]
                tab.pendingRenameID = newID
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func performRename(item: FileItem, newName: String, in tab: BrowserTab) {
        guard let url = item.url else { return }
        do {
            let updated = try scopeManager.withAccess(to: url) { target in
                try FileOperations.renameItem(at: target, to: newName)
            }
            tabManager.reloadAllTabs()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                tab.selectedItemIDs = [updated.standardizedFileURL.path]
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func copyItems(_ items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        clipboard.copy(urls: urls)
        showToast(urls.count == 1 ? "已拷贝“\(urls[0].lastPathComponent)”" : "已拷贝 \(urls.count) 个项目")
    }

    private func cutItems(_ items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        clipboard.cut(urls: urls)
        showToast(urls.count == 1 ? "已剪切“\(urls[0].lastPathComponent)”，按 ⌥⌘V 移动" : "已剪切 \(urls.count) 个项目，按 ⌥⌘V 移动")
    }

    private func pasteItems(into tab: BrowserTab) {
        guard let destURL = tab.location.directoryURL else { return }
        let urls = clipboard.pasteboardFileURLs()
        guard !urls.isEmpty else { return }
        if clipboard.isCutActive {
            movePasteItems(into: tab)
            return
        }
        do {
            let pasted = try scopeManager.withAccess(to: destURL) { target in
                try FileOperations.copyItems(urls, to: target)
            }
            tabManager.reloadAllTabs()
            tab.selectedItemIDs = Set(pasted.map { $0.standardizedFileURL.path })
            showToast("已粘贴 \(pasted.count) 个项目")
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func movePasteItems(into tab: BrowserTab) {
        guard let destURL = tab.location.directoryURL else { return }
        let urls = clipboard.pasteboardFileURLs()
        guard !urls.isEmpty else { return }
        do {
            let moved = try scopeManager.withAccess(to: destURL) { target in
                try FileOperations.moveItems(urls, to: target)
            }
            clipboard.clearCutState()
            tabManager.reloadAllTabs()
            tab.selectedItemIDs = Set(moved.map { $0.standardizedFileURL.path })
            showToast("已移动 \(moved.count) 个项目")
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func duplicateItems(_ items: [FileItem], in tab: BrowserTab) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        do {
            let created = try FileOperations.duplicateItems(urls)
            tabManager.reloadAllTabs()
            tab.selectedItemIDs = Set(created.map { $0.standardizedFileURL.path })
            showToast("已复制副本 \(created.count) 项")
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func trashItems(_ items: [FileItem], in tab: BrowserTab) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        do {
            try FileOperations.trashItems(urls)
            tab.selectedItemIDs.removeAll()
            tabManager.reloadAllTabs()
            showToast(urls.count == 1 ? "已将“\(urls[0].lastPathComponent)”移到废纸篓" : "已将 \(urls.count) 个项目移到废纸篓")
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func toggleTag(_ tag: FinderTag, items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        do {
            try FileOperations.toggleTag(tag, on: urls)
            tabManager.reloadAllTabs()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func copyPath(_ items: [FileItem]) {
        let text = items.map(\.fullPath).joined(separator: "\n")
        clipboard.copyText(text)
        showToast("已拷贝路径")
    }

    private func copyName(_ items: [FileItem]) {
        let text = items.map(\.name).joined(separator: "\n")
        clipboard.copyText(text)
        showToast("已拷贝名称")
    }

    private func extractArchiveEntry(_ item: FileItem) {
        guard let info = item.archiveInfo, !item.isDirectory else { return }
        if info.isEncrypted {
            alertMessage = "「\(item.displayName)」已加密，当前版本暂不支持导出。"
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.name
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let destURL = panel.url else { return }

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try ZipArchiveReader.shared.extractEntry(
                        archiveURL: info.archiveURL,
                        innerPath: info.innerPath,
                        to: destURL
                    )
                }.value
                showToast("已导出“\(item.name)”")
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    private func handleTrashDroppedURLs(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        do {
            try FileOperations.trashItems(existing)
            tabManager.reloadAllTabs()
            showToast(existing.count == 1 ? "已将“\(existing[0].lastPathComponent)”移到废纸篓" : "已将 \(existing.count) 个项目移到废纸篓")
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func handleDropFiles(_ urls: [URL], to destinationDirectory: URL, isCopy: Bool) {
        if urls.isEmpty {
            tabManager.reloadAllTabs()
            showToast("已解压并添加到「\(destinationDirectory.lastPathComponent)」")
            return
        }
        do {
            if isCopy {
                let copied = try scopeManager.withAccess(to: destinationDirectory) { dest in
                    try FileOperations.copyItems(urls, to: dest)
                }
                guard !copied.isEmpty else { return }
                showToast("已拷贝 \(copied.count) 项到「\(destinationDirectory.lastPathComponent)」")
            } else {
                let moved = try scopeManager.withAccess(to: destinationDirectory) { dest in
                    try FileOperations.moveItems(urls, to: dest)
                }
                guard !moved.isEmpty else { return }
                showToast("已移动 \(moved.count) 项到「\(destinationDirectory.lastPathComponent)」")
            }
            tabManager.reloadAllTabs()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func authorizeFolder() {
        if let folder = scopeManager.requestFolderAuthorization(),
           let url = scopeManager.url(for: folder) {
            activeTab.navigate(to: .directory(url))
            let roots = LocalFileIndex.shared.defaultIndexRoots(scopeManager: scopeManager)
            LocalFileIndex.shared.rebuildIndex(roots: roots)
            showToast("已授权并添加「\(folder.displayName)」")
        }
    }

    private func showToast(_ message: String) {
        toastDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.16)) {
            statusToast = message
        }
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: 2_100_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeIn(duration: 0.2)) {
                    if statusToast == message {
                        statusToast = nil
                    }
                }
            }
        }
    }
}

/// Single-icon search toggle in toolbar that glides smoothly open when clicked.
private struct ExpandingToolbarSearch: View {
    @Binding var text: String
    @Binding var isExpanded: Bool
    var isFocused: FocusState<Bool>.Binding
    let onExpand: () -> Void
    let onCollapse: () -> Void

    var body: some View {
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
        .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.42), value: open)
        .help(open ? "搜索" : "搜索 (⌘F)")
    }
}

/// Persists and restores main window size/position cleanly across launches.
private struct WindowFrameObserver: NSViewRepresentable {
    let settings: AppSettings

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            context.coordinator.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(settings: settings)
    }

    @MainActor
    final class Coordinator: NSObject {
        private let settings: AppSettings
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var hasAppliedFrame = false

        init(settings: AppSettings) {
            self.settings = settings
        }

        func attach(to window: NSWindow) {
            guard self.window !== window else { return }
            self.window = window
            window.minSize = NSSize(width: 820, height: 500)
            window.titlebarSeparatorStyle = .none
            window.toolbarStyle = .unified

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
                    guard let self, let frame = window?.frame else { return }
                    Task { @MainActor in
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
        }

        deinit {
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }
}
