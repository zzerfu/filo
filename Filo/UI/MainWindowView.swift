import AppKit
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

enum ActiveToolSheet: Identifiable {
    case batchRename([URL])
    case compressArchive([URL])
    case payloadParser(URL?)
    case customFolderIcon(URL)
    case folderCompare(URL?, URL?)
    case desktopOrganizer
    case networkConnect

    var id: String {
        switch self {
        case .batchRename: return "batchRename"
        case .compressArchive: return "compressArchive"
        case .payloadParser(let u): return "payloadParser:\(u?.path ?? "picker")"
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
    @State private var showSidebar = true
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var sidebarWidth: CGFloat = DesignTokens.sidebarIdealWidth
    @State private var sidebarDragOriginWidth: CGFloat?
    @State private var inspectorWidth: CGFloat = DesignTokens.inspectorIdealWidth
    @State private var inspectorDragOriginWidth: CGFloat?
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
        Group {
            if settings.theme == .liquidGlass {
                liquidGlassShell
            } else {
                duoGitShell
            }
        }
        .onAppear {
            settings.appearanceMode.apply()
            wireGlobalControllers()
        }
        .onChange(of: settings.appearanceMode) { _, newMode in
            newMode.apply()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filoFocusSearch)) { _ in
            expandSearch()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filoEditAddressBar)) { _ in
            toggleAddressBarForActiveTab()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filoToggleSidebar)) { _ in
            toggleSidebar()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filoOpenToolNotification)) { notif in
            guard let kind = notif.object as? String else { return }
            handleToolCommand(kind)
        }
        .onChange(of: activeTab.searchQuery) { _, newValue in
            if !newValue.isEmpty && !isSearchExpanded {
                withAnimation(DesignTokens.springSnappy) {
                    isSearchExpanded = true
                }
            }
        }
        .onChange(of: settings.showHiddenFiles) { _, _ in
            tabManager.reloadAllTabs()
        }
        .onChange(of: settings.calculateFolderSizes) { _, _ in
            tabManager.refreshFolderSizesForAllTabs()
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
                onAnalyzeDisk: { url in
                    openDiskAnalysisTool(url: url)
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
        .background(WindowFrameObserver(settings: settings, theme: settings.theme))
        .tint(settings.theme == .duoGit ? FiloTheme.accent : nil)
    }

    // MARK: - DuoGit Borderless Card Shell

    private var duoGitShell: some View {
        HStack(spacing: 0) {
            // Left: Seamless borderless Finder sidebar directly on --bg-app
            if showSidebar {
                SidebarView(
                    tabManager: tabManager,
                    settings: settings,
                    scopeManager: scopeManager,
                    onToggleSidebar: toggleSidebar,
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
                    onOpenDiskAnalysis: {
                        openDiskAnalysisTool(url: activeTab.location.directoryURL)
                    },
                    onToggleFloatingShelf: { FloatingShelfController.shared.toggle(pinned: true) },
                    onImportFinderFavorites: importFinderFavorites,
                    onFavoritesChanged: { msg in fileOps.showToast(msg) }
                )
                .frame(width: sidebarWidth)
                .transition(.move(edge: .leading).combined(with: .opacity))

                SeamlessPaneResizeHandle(
                    width: 8,
                    onDragDelta: { delta in
                        let origin = sidebarDragOriginWidth ?? sidebarWidth
                        if sidebarDragOriginWidth == nil { sidebarDragOriginWidth = origin }
                        sidebarWidth = min(max(DesignTokens.sidebarMinWidth, origin + delta), DesignTokens.sidebarMaxWidth)
                    },
                    onDragEnd: { sidebarDragOriginWidth = nil }
                )
            }

            // Right: Unified header + workspace card(s) + optional preview inspector card on --bg-app
            VStack(spacing: 0) {
                unifiedHeader

                HStack(spacing: 0) {
                    workspaceArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if settings.showPreviewInspector {
                        SeamlessPaneResizeHandle(
                            width: 10,
                            onDragDelta: { delta in
                                let origin = inspectorDragOriginWidth ?? inspectorWidth
                                if inspectorDragOriginWidth == nil { inspectorDragOriginWidth = origin }
                                inspectorWidth = min(max(DesignTokens.inspectorMinWidth, origin - delta), DesignTokens.inspectorMaxWidth)
                            },
                            onDragEnd: { inspectorDragOriginWidth = nil }
                        )

                        PreviewInspectorView(
                            tab: activeTab,
                            actions: makeBrowserActions(for: activeTab)
                        )
                        .frame(width: inspectorWidth)
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(.leading, showSidebar ? 4 : 14)
                .padding(.trailing, 14)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FiloTheme.canvas)
        .navigationTitle("")
        .overlay(alignment: .bottom) {
            floatingToastAndProgressOverlay
        }
        .animation(DesignTokens.springSilk, value: showSidebar)
        .animation(DesignTokens.springSilk, value: settings.showPreviewInspector)
        .animation(DesignTokens.springBouncy, value: settings.showTabBar)
        .animation(DesignTokens.springBouncy, value: tabManager.splitLayout)
        .animation(DesignTokens.springBouncy, value: fileOps.activeOperations.count)
        .animation(DesignTokens.springBouncy, value: fileOps.statusToast != nil)
    }

    // MARK: - macOS 26 Liquid Glass Native Shell

    private var liquidGlassShell: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(
                tabManager: tabManager,
                settings: settings,
                scopeManager: scopeManager,
                onToggleSidebar: toggleSidebar,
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
                onOpenDiskAnalysis: {
                    openDiskAnalysisTool(url: activeTab.location.directoryURL)
                },
                onToggleFloatingShelf: { FloatingShelfController.shared.toggle(pinned: true) },
                onImportFinderFavorites: importFinderFavorites,
                onFavoritesChanged: { msg in fileOps.showToast(msg) }
            )
        } detail: {
            let tabBarOverlayHeight: CGFloat = settings.showTabBar
                ? (DesignTokens.liquidGlassTabBarHeight + DesignTokens.tabBarTopPadding + DesignTokens.tabBarBottomPadding)
                : 0

            ZStack(alignment: .top) {
                SplitWorkspaceContainer(
                    tabManager: tabManager,
                    topOverlayInset: tabBarOverlayHeight,
                    theme: .liquidGlass
                ) { paneTab, _, isActive, paneTopInset in
                    BrowserPaneView(
                        tab: paneTab,
                        settings: settings,
                        clipboard: clipboard,
                        topOverlayInset: paneTopInset,
                        isSplitMode: tabManager.splitLayout != .single,
                        isActivePane: isActive,
                        embeddedInCard: false,
                        addressBarToggleRequest: addressBarToggleRequest,
                        actions: makeBrowserActions(for: paneTab),
                        onRequestAuthorizeFolder: { fileOps.authorizeFolder(in: paneTab) }
                    )
                }

                if settings.showTabBar {
                    TabBarView(
                        tabManager: tabManager,
                        settings: settings,
                        embeddedInCard: false,
                        onOpenDiskAnalysis: {
                            openDiskAnalysisTool(url: activeTab.location.directoryURL)
                        },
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
                liquidGlassToastAndProgressOverlay
            }
        }
        .navigationTitle(activeTab.title)
        .toolbar {
            liquidGlassToolbarContent
        }
    }

    @ToolbarContentBuilder
    private var liquidGlassToolbarContent: some ToolbarContent {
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
                toolsMenuItems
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
                sortMenuItems
            } label: {
                Label("排序", systemImage: "arrow.up.arrow.down")
            }
            .help("排序方式")

            Menu {
                moreMenuItems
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
                theme: .liquidGlass,
                onExpand: expandSearch,
                onCollapse: collapseSearch
            )
        }
    }

    private var liquidGlassToastAndProgressOverlay: some View {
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

    // MARK: - Unified DuoGit × Finder Header (Borderless on --bg-app)

    private var unifiedHeader: some View {
        ZStack {
            WindowDragArea()

            HStack(spacing: 10) {
                // When sidebar is hidden, reserve space for macOS traffic lights + sidebar toggle
                if !showSidebar {
                    Color.clear.frame(width: 72, height: 1)
                    Button(action: toggleSidebar) {
                        Image(systemName: "sidebar.leading")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .buttonStyle(FiloHeaderButtonStyle())
                    .help("显示边栏 (⌃⌘S)")
                }

                // Back / Forward navigation pair
                HStack(spacing: 2) {
                    Button { activeTab.goBack() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 26, height: 28)
                    }
                    .buttonStyle(FiloHeaderButtonStyle())
                    .disabled(!activeTab.canGoBack)
                    .help("返回 (⌘[)")

                    Button { activeTab.goForward() } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 26, height: 28)
                    }
                    .buttonStyle(FiloHeaderButtonStyle())
                    .disabled(!activeTab.canGoForward)
                    .help("前进 (⌘])")
                }

                // Current folder title + quiet item count (DuoGit header hierarchy)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(activeTab.title)
                        .font(FiloFont.headerTitle)
                        .foregroundStyle(FiloTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(activeTab.displayedItems.count)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(FiloTheme.textTertiary)
                        .monospacedDigit()
                }
                .allowsHitTesting(false)

                Spacer(minLength: 12)

                // Right cluster: DuoGit segmented view toggle + quiet icon buttons + expanding search
                HStack(spacing: 6) {
                    viewModeSegment

                    Button {
                        showingLayoutPopover.toggle()
                    } label: {
                        Image(systemName: tabManager.splitLayout == .single ? "rectangle.split.2x1" : "rectangle.split.2x2.fill")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(FiloHeaderButtonStyle(isActive: tabManager.splitLayout != .single))
                    .help("分屏布局（12 种）")
                    .popover(isPresented: $showingLayoutPopover, arrowEdge: .bottom) {
                        SplitLayoutPickerPopover(selectedLayout: $tabManager.splitLayout) {
                            showingLayoutPopover = false
                        }
                    }

                    toolsMenuButton
                    sortMenuButton
                    moreMenuButton

                    Button {
                        withAnimation(DesignTokens.springSilk) {
                            settings.showPreviewInspector.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.trailing")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .buttonStyle(FiloHeaderButtonStyle(isActive: settings.showPreviewInspector))
                    .help("显示/隐藏预览栏 (⇧⌘P)")

                    ExpandingToolbarSearch(
                        text: Binding(
                            get: { activeTab.searchQuery },
                            set: { activeTab.updateSearch(query: $0) }
                        ),
                        isExpanded: $isSearchExpanded,
                        isFocused: $isSearchFocused,
                        theme: .duoGit,
                        onExpand: expandSearch,
                        onCollapse: collapseSearch
                    )
                }
            }
            .padding(.leading, showSidebar ? 4 : 14)
            .padding(.trailing, 14)
        }
        .frame(height: DesignTokens.headerHeight)
    }

    /// DuoGit `.dg-segment` view switcher (List / Icon) on `--bg-track` with crisp active card pill.
    private var viewModeSegment: some View {
        HStack(spacing: 2) {
            ForEach(ViewMode.allCases) { mode in
                let isSelected = settings.viewMode == mode
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        settings.viewMode = mode
                    }
                } label: {
                    Image(systemName: mode.systemImage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isSelected ? FiloTheme.accent : FiloTheme.textSecondary)
                        .frame(width: 28, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: FiloTheme.radiusChip, style: .continuous)
                                .fill(isSelected ? FiloTheme.surface : Color.clear)
                                .shadow(color: isSelected ? FiloTheme.shadowCard : .clear, radius: 1.5, y: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(mode == .list ? "作为列表 (⌘2)" : "作为图标 (⌘1)")
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
                .fill(FiloTheme.track)
        )
    }

    @ViewBuilder
    private var toolsMenuItems: some View {
        Button("闪电搜索…", systemImage: "bolt.circle") {
            LightningSearchPanelController.shared.toggle()
        }
        Button("磁盘空间分析…", systemImage: "chart.pie") {
            openDiskAnalysisTool(url: activeTab.selectedItems.first(where: { $0.isDirectory && $0.url != nil })?.url ?? activeTab.location.directoryURL)
        }
        Divider()
        Button("批量重命名…", systemImage: "textformat.abc") {
            openBatchRenameTool(items: activeTab.selectedItems)
        }
        Button("压缩…", systemImage: "doc.zipper") {
            openCompressTool(items: activeTab.selectedItems)
        }
        Button("解析 payload.bin…", systemImage: "cpu") {
            openPayloadParserTool(items: activeTab.selectedItems)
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
    }

    @ViewBuilder
    private var sortMenuItems: some View {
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
        Toggle("实时计算文件夹大小", isOn: $settings.calculateFolderSizes)
    }

    @ViewBuilder
    private var moreMenuItems: some View {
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

        Menu("界面主题") {
            ForEach(AppTheme.allCases) { theme in
                Button {
                    settings.theme = theme
                } label: {
                    HStack {
                        Text(theme.title)
                        if settings.theme == theme {
                            Image(systemName: "checkmark")
                        }
                    }
                }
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
    }

    private var toolsMenuButton: some View {
        Menu {
            toolsMenuItems
        } label: {
            HeaderMenuIconLabel(systemName: "wrench.and.screwdriver", size: 12.5)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("内置文件工具箱")
    }

    private var sortMenuButton: some View {
        Menu {
            sortMenuItems
        } label: {
            HeaderMenuIconLabel(systemName: "arrow.up.arrow.down", size: 12.5)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("排序方式")
    }

    private var moreMenuButton: some View {
        Menu {
            moreMenuItems
        } label: {
            HeaderMenuIconLabel(systemName: "ellipsis.circle", size: 13.5)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多操作")
    }

    // MARK: - Unified Workspace Area (Single Seamless Card or Split Grid)

    @ViewBuilder
    private var workspaceArea: some View {
        if tabManager.splitLayout == .single {
            let primaryTab = tabManager.primarySelectedTab
            VStack(spacing: 0) {
                if settings.showTabBar {
                    TabBarView(
                        tabManager: tabManager,
                        settings: settings,
                        embeddedInCard: true,
                        onOpenDiskAnalysis: {
                            openDiskAnalysisTool(url: activeTab.location.directoryURL)
                        },
                        onDropFilesToTab: fileOps.handleDropFiles
                    )
                    Rectangle()
                        .fill(FiloTheme.hairline)
                        .frame(height: 1)
                }

                BrowserPaneView(
                    tab: primaryTab,
                    settings: settings,
                    clipboard: clipboard,
                    topOverlayInset: 0,
                    isSplitMode: false,
                    isActivePane: true,
                    embeddedInCard: true,
                    addressBarToggleRequest: addressBarToggleRequest,
                    actions: makeBrowserActions(for: primaryTab),
                    onRequestAuthorizeFolder: { fileOps.authorizeFolder(in: primaryTab) }
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: FiloTheme.radiusCard, style: .continuous))
            .filoCard(cornerRadius: FiloTheme.radiusCard)
        } else {
            VStack(spacing: 10) {
                if settings.showTabBar {
                    TabBarView(
                        tabManager: tabManager,
                        settings: settings,
                        embeddedInCard: false,
                        onOpenDiskAnalysis: {
                            openDiskAnalysisTool(url: activeTab.location.directoryURL)
                        },
                        onDropFilesToTab: fileOps.handleDropFiles
                    )
                }

                SplitWorkspaceContainer(
                    tabManager: tabManager,
                    topOverlayInset: 0,
                    theme: .duoGit
                ) { paneTab, _, isActive, _ in
                    BrowserPaneView(
                        tab: paneTab,
                        settings: settings,
                        clipboard: clipboard,
                        topOverlayInset: 0,
                        isSplitMode: true,
                        isActivePane: isActive,
                        embeddedInCard: false,
                        addressBarToggleRequest: addressBarToggleRequest,
                        actions: makeBrowserActions(for: paneTab),
                        onRequestAuthorizeFolder: { fileOps.authorizeFolder(in: paneTab) }
                    )
                }
            }
        }
    }

    // MARK: - Floating Progress & Toasts

    private var floatingToastAndProgressOverlay: some View {
        VStack(spacing: 10) {
            if fileOps.activeOperations.count > 3 {
                Text("另有 \(fileOps.activeOperations.count - 3) 个后台任务正在进行…")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .filoCapsule()
            }

            ForEach(fileOps.activeOperations.suffix(3)) { progress in
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(progress.title)
                                .font(FiloFont.body.weight(.semibold))
                                .foregroundStyle(FiloTheme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(progress.completed)/\(progress.total)")
                                .font(FiloFont.label)
                                .foregroundStyle(FiloTheme.textSecondary)
                                .monospacedDigit()
                        }

                        if progress.total > 1 {
                            ProgressView(value: Double(progress.completed), total: Double(progress.total))
                                .progressViewStyle(.linear)
                                .tint(FiloTheme.accent)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                                .tint(FiloTheme.accent)
                        }

                        if !progress.currentName.isEmpty {
                            Text(progress.currentName)
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(width: 260, alignment: .leading)

                    Button("取消") {
                        progress.onCancel()
                    }
                    .filoButton()
                }
                .padding(14)
                .filoCard(cornerRadius: FiloTheme.radiusCard)
                .shadow(color: Color.black.opacity(0.08), radius: 14, y: 6)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if let toast = fileOps.statusToast {
                Text(toast)
                    .font(FiloFont.control)
                    .foregroundStyle(FiloTheme.textPrimary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .filoCapsule()
                    .shadow(color: Color.black.opacity(0.08), radius: 12, y: 4)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.bottom, 54)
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
        case .compressArchive(let urls):
            ArchiveCompressSheet(
                urls: urls,
                onCompleted: { msg in
                    tabManager.reloadAllTabs()
                    fileOps.showToast(msg)
                },
                onClose: { activeToolSheet = nil }
            )
        case .payloadParser(let url):
            PayloadExtractorSheet(
                initialURL: url,
                onOpenOutputDirectory: { dir in
                    _ = tabManager.openNewTab(at: .directory(dir), select: true)
                },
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

    private func toggleSidebar() {
        withAnimation(DesignTokens.springSilk) {
            if settings.theme == .liquidGlass {
                columnVisibility = (columnVisibility == .detailOnly) ? .all : .detailOnly
            } else {
                showSidebar.toggle()
            }
        }
    }

    private func toggleAddressBarForActiveTab() {
        addressBarNonce += 1
        addressBarToggleRequest = (activeTab.id, addressBarNonce)
    }

    private func expandSearch() {
        withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.30)) {
            isSearchExpanded = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
            isSearchFocused = true
        }
    }

    private func collapseSearch() {
        isSearchFocused = false
        activeTab.updateSearch(query: "")
        withAnimation(.timingCurve(0.32, 0.0, 0.67, 1.0, duration: 0.24)) {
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
            openCompressArchive: openCompressTool,
            openPayloadParser: { activeToolSheet = .payloadParser($0) },
            extractArchive: fileOps.extractArchive,
            quickExtractArchive: fileOps.quickExtractArchive,
            openCustomFolderIcon: { item in
                if let u = item.url { activeToolSheet = .customFolderIcon(u) }
            },
            openFolderCompare: openFolderCompareTool,
            openDiskAnalysis: { targetURL in
                openDiskAnalysisTool(url: targetURL ?? tab.location.directoryURL)
            },
            addToTransit: { items in
                let urls = items.compactMap(\.url)
                guard !urls.isEmpty else { return }
                FileTransitStore.shared.add(urls: urls)
                fileOps.showToast("已发送 \(urls.count) 项到暂存区")
            },
            ejectDmg: { fileOps.ejectDmg($0, from: tab) }
        )
    }

    private func wireGlobalControllers() {
        fileOps.onOpenPayloadParser = { activeToolSheet = .payloadParser($0) }
        LightningSearchPanelController.shared.onRevealInFilo = { url in
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if exists && isDir.boolValue {
                _ = tabManager.openNewTab(at: .directory(url), select: true)
            } else if ArchiveFormatRegistry.shared.isBrowseableFileName(url.lastPathComponent),
                      ArchiveFormatRegistry.shared.descriptor(forFileName: url.lastPathComponent)?.isDmg != true {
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
        DiskAnalysisWindowController.shared.onOpenInFilo = { url, newTab in
            if newTab {
                _ = tabManager.openNewTab(at: .directory(url), select: true)
            } else {
                activeTab.navigate(to: .directory(url))
            }
            FiloMainWindowRegistry.activeWindow()?.makeKeyAndOrderFront(nil)
        }
        DiskAnalysisWindowController.shared.onTrashCompleted = { urls in
            let parents = urls.map { $0.deletingLastPathComponent() }
            tabManager.reloadTabs(affectedDirectories: parents)
        }
        DiskAnalysisWindowController.shared.onScanCompleted = {
            tabManager.refreshFolderSizesForAllTabs()
        }
        QuickLookController.shared.onBlockedPreview = { message in
            fileOps.showToast(message)
        }
    }

    private func handleToolCommand(_ kind: String) {
        switch kind {
        case "lightningSearch": LightningSearchPanelController.shared.toggle()
        case "diskAnalysis":
            let selectedFolder = activeTab.selectedItems.first(where: { $0.isDirectory && $0.url != nil })?.url
            openDiskAnalysisTool(url: selectedFolder ?? activeTab.location.directoryURL)
        case "batchRename": openBatchRenameTool(items: activeTab.selectedItems)
        case "compress": openCompressTool(items: activeTab.selectedItems)
        case "payloadParser": openPayloadParserTool(items: activeTab.selectedItems)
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

    private func openDiskAnalysisTool(url: URL?) {
        let target = url ?? activeTab.location.directoryURL ?? FileManager.default.homeDirectoryForCurrentUser
        DiskAnalysisWindowController.shared.open(rootURL: target)
    }

    private func openBatchRenameTool(items: [FileItem]) {
        let selectedURLs = items.compactMap(\.url)
        let urls = selectedURLs.isEmpty ? activeTab.displayedItems.compactMap(\.url) : selectedURLs
        guard !urls.isEmpty else {
            fileOps.showToast("请先选择要重命名的文件或文件夹")
            return
        }
        activeToolSheet = .batchRename(urls)
    }

    private func openCompressTool(items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else {
            fileOps.showToast("请先选择要压缩的文件或文件夹")
            return
        }
        activeToolSheet = .compressArchive(urls)
    }

    private func openPayloadParserTool(items: [FileItem]) {
        if let first = items.first {
            if first.isPayloadFileOnDisk(), let url = first.url {
                activeToolSheet = .payloadParser(url)
                return
            }
            if first.isBrowseableZip, let url = first.url, PayloadParser.findPayloadEntryInZip(archiveURL: url) != nil {
                activeToolSheet = .payloadParser(url)
                return
            }
            if let info = first.archiveInfo, first.isPayloadBinName {
                activeToolSheet = .payloadParser(info.archiveURL)
                return
            }
        }
        activeToolSheet = .payloadParser(nil)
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

private struct HeaderMenuIconLabel: View {
    let systemName: String
    let size: CGFloat
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
        Image(systemName: systemName)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(isHovering ? FiloTheme.textPrimary : FiloTheme.textSecondary)
            .frame(width: 30, height: 30)
            .background(shape.fill(isHovering ? FiloTheme.surfaceHover : .clear))
            .contentShape(shape)
            .onHover { isHovering = $0 }
    }
}
