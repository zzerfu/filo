import AppKit
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarVolumeItem: Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL
    let isRemovable: Bool
    let isNetwork: Bool
    let canEject: Bool

    var systemImage: String {
        if isNetwork {
            return "externaldrive.connected.to.line.below"
        }
        if isRemovable || canEject {
            return "externaldrive"
        }
        return "internaldrive"
    }
}

@MainActor
final class SidebarVolumesObserver: ObservableObject {
    @Published var volumes: [SidebarVolumeItem] = []

    private var observers: [NSObjectProtocol] = []

    init() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            observers.append(token)
        }
    }

    func refresh() {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsInternalKey,
            .volumeIsLocalKey,
            .volumeIsRootFileSystemKey
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? [URL(fileURLWithPath: "/")]

        volumes = urls.map { url in
            let cleanURL = url.standardizedFileURL
            let vals = try? cleanURL.resourceValues(forKeys: Set(keys))
            let name = vals?.volumeName ?? FileManager.default.displayName(atPath: cleanURL.path)
            let isRoot = (vals?.volumeIsRootFileSystem ?? false) || cleanURL.path == "/"
            let isRemovable = (vals?.volumeIsRemovable ?? false) || (vals?.volumeIsEjectable ?? false)
            let isNetwork = (vals?.volumeIsLocal == false)
            let isNonInternal = (vals?.volumeIsInternal == false)
            let canEject = !isRoot && (isRemovable || isNetwork || isNonInternal)
            return SidebarVolumeItem(
                id: cleanURL.path,
                name: name,
                url: cleanURL,
                isRemovable: isRemovable,
                isNetwork: isNetwork,
                canEject: canEject
            )
        }
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for token in observers {
            center.removeObserver(token)
        }
    }
}

struct SidebarFavoriteItem: Identifiable, Hashable {
    let id: String
    let title: String
    let systemImage: String
    let url: URL

    static func defaultFavorites() -> [SidebarFavoriteItem] {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let fm = FileManager.default
        let candidates: [(String, String, URL)] = [
            ("桌面", "menubar.dock.rectangle", home.appendingPathComponent("Desktop")),
            ("下载", "arrow.down.circle", home.appendingPathComponent("Downloads")),
            ("文稿", "doc", home.appendingPathComponent("Documents")),
            ("图片", "photo", home.appendingPathComponent("Pictures")),
            ("影片", "film", home.appendingPathComponent("Movies")),
            ("音乐", "music.note", home.appendingPathComponent("Music")),
            ("应用程序", "square.grid.2x2", URL(fileURLWithPath: "/Applications")),
            (home.lastPathComponent, "house", home)
        ]
        return candidates
            .filter { fm.fileExists(atPath: $0.2.path) }
            .map { SidebarFavoriteItem(id: $0.2.path, title: $0.0, systemImage: $0.1, url: $0.2) }
    }
}

/// Borderless DuoGit-style Finder sidebar sitting directly on `--bg-app` with zero nested cards or split seams.
struct SidebarView: View {
    @ObservedObject var tabManager: TabManager
    @ObservedObject var settings: AppSettings
    @ObservedObject var scopeManager: SecurityScopeManager
    @StateObject private var volumesObserver = SidebarVolumesObserver()

    let onToggleSidebar: () -> Void
    let onOpenInNewTab: (BrowserLocation) -> Void
    let onRequestAuthorizeFolder: () -> Void
    let onDropFiles: ([URL], URL, Bool) -> Void
    let onTrashDroppedFiles: ([URL]) -> Void
    let onOpenDesktopOrganizer: (NSPoint) -> Void
    let onOpenNetworkConnect: (NSPoint) -> Void
    let onOpenLightningSearch: (NSPoint) -> Void
    let onOpenDiskAnalysis: () -> Void
    let onToggleFloatingShelf: () -> Void
    let onImportFinderFavorites: () -> Void
    let onFavoritesChanged: (String) -> Void

    @State private var hoveredDropTarget: String?
    @State private var hoveredFavoriteID: String?
    @State private var cachedFavoriteItems: [SidebarFavoriteItem] = []
    @State private var cachedICloudDriveURL: URL?
    @State private var hasLoadedSidebarCache = false
    @State private var draggingFavoriteID: String?
    @State private var dragStartIndex: Int?
    @State private var dragTargetIndex: Int?
    @State private var dragTranslationY: CGFloat = 0
    @State private var settlingFavoriteID: String?
    @State private var settlingOffsetY: CGFloat = 0
    @State private var isFavoriteAddTargeted = false
    @State private var externalFavoriteDrop: ExternalFavoriteDropState = .none
    @State private var showingFavoritesPopover = false
    @State private var showingSaveWorkspaceSheet = false
    @State private var newWorkspaceName = ""

    @Environment(\.controlActiveState) private var controlActiveState

    private var favoriteRowHeight: CGFloat { settings.theme == .liquidGlass ? 28 : 32 }
    private static let favoriteRowSpacing: CGFloat = 2
    private var favoriteRowPitch: CGFloat { favoriteRowHeight + Self.favoriteRowSpacing }
    private static let magneticSpring = Animation.spring(duration: 0.28, bounce: 0.22)

    private var trashURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").standardizedFileURL
    }

    private var iCloudDriveURL: URL? {
        if hasLoadedSidebarCache {
            return cachedICloudDriveURL
        }
        let url = BrowserLocation.iCloudDriveURL
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private var favoriteItems: [SidebarFavoriteItem] {
        hasLoadedSidebarCache ? cachedFavoriteItems : computeFavoriteItems()
    }

    private var activeLocation: BrowserLocation? {
        let loc = tabManager.activeTab.location
        switch loc {
        case .directory(let url):
            return .directory(url.standardizedFileURL)
        case .tag(let tag):
            return .tag(tag)
        case .archive:
            return nil
        }
    }

    private func selectLocation(_ location: BrowserLocation) {
        tabManager.activeTab.navigate(to: location)
    }

    private func computeFavoriteItems() -> [SidebarFavoriteItem] {
        settings.favoritePaths.compactMap { path in
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let info = Self.favoriteAppearance(for: url)
            return SidebarFavoriteItem(id: url.path, title: info.title, systemImage: info.icon, url: url)
        }
    }

    private func refreshSidebarCache() {
        cachedFavoriteItems = computeFavoriteItems()
        let cloudURL = BrowserLocation.iCloudDriveURL
        cachedICloudDriveURL = FileManager.default.fileExists(atPath: cloudURL.path) ? cloudURL : nil
        hasLoadedSidebarCache = true
    }

    private static func favoriteAppearance(for url: URL) -> (title: String, icon: String) {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        switch path {
        case home + "/Desktop": return ("桌面", "menubar.dock.rectangle")
        case home + "/Downloads": return ("下载", "arrow.down.circle")
        case home + "/Documents": return ("文稿", "doc")
        case home + "/Pictures": return ("图片", "photo")
        case home + "/Movies": return ("影片", "film")
        case home + "/Music": return ("音乐", "music.note")
        case "/Applications": return ("应用程序", "square.grid.2x2")
        case home: return (url.lastPathComponent, "house")
        default: return (FileManager.default.displayName(atPath: path), "folder")
        }
    }

    private var selectionBinding: Binding<BrowserLocation?> {
        Binding(
            get: { activeLocation },
            set: { newLocation in
                guard let newLocation else { return }
                selectLocation(newLocation)
            }
        )
    }

    var body: some View {
        Group {
            if settings.theme == .liquidGlass {
                liquidGlassSidebarBody
            } else {
                duoGitSidebarBody
            }
        }
        .onAppear {
            if !hasLoadedSidebarCache {
                refreshSidebarCache()
            }
        }
        .onChange(of: settings.favoritePaths) { _, _ in
            refreshSidebarCache()
        }
        .sheet(isPresented: $showingSaveWorkspaceSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("保存工作区")
                    .font(FiloFont.title)
                    .foregroundStyle(FiloTheme.textPrimary)
                Text("将保存当前 \(tabManager.tabs.count) 个标签页、分组及「\(tabManager.splitLayout.title)」分屏布局。")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                TextField("工作区名称（如：设计整理、开发工作）", text: $newWorkspaceName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { showingSaveWorkspaceSheet = false }
                        .filoButton()
                    Button("保存") {
                        _ = tabManager.saveCurrentWorkspace(name: newWorkspaceName)
                        showingSaveWorkspaceSheet = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .filoButton(prominent: true)
                }
            }
            .padding(18)
            .frame(width: 340)
        }
    }

    private var duoGitSidebarBody: some View {
        VStack(spacing: 0) {
            // Safe-area drag region for macOS traffic lights + quiet sidebar collapse button
            HStack {
                Spacer()
                Button(action: onToggleSidebar) {
                    Image(systemName: "sidebar.leading")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .buttonStyle(FiloHeaderButtonStyle())
                .help("隐藏边栏 (⌃⌘S)")
            }
            .padding(.horizontal, 12)
            .frame(height: DesignTokens.headerHeight)
            .background(WindowDragArea())

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    favoritesSection
                    workspacesSection
                    workbenchSection
                    if !scopeManager.authorizedFolders.isEmpty {
                        authorizedFoldersSection
                    }
                    locationsSection
                    tagsSection
                }
                .padding(.horizontal, 12)
                .padding(.top, 2)
                .padding(.bottom, 16)
            }
        }
        .frame(maxHeight: .infinity)
        .background(FiloTheme.canvas)
    }

    private var liquidGlassSidebarBody: some View {
        List(selection: selectionBinding) {
            Section {
                favoritesCardStack
                    .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } header: {
                HStack(spacing: 6) {
                    Text("个人收藏")
                    if isFavoriteAddTargeted {
                        Text("松开添加")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer()
                    Button {
                        showingFavoritesPopover.toggle()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("添加个人收藏 / 导入访达收藏")
                    .popover(isPresented: $showingFavoritesPopover, arrowEdge: .trailing) {
                        favoritesPopoverContent
                    }
                }
                .contentShape(Rectangle())
                .onDrop(of: [.fileURL], isTargeted: $isFavoriteAddTargeted) { providers in
                    handleAddFavoriteDrop(providers: providers, atVisibleIndex: 0)
                }
            }

            Section {
                if settings.workspaces.isEmpty {
                    liquidGlassSidebarActionButton(title: "保存当前布局为工作区…", systemImage: "rectangle.3.group", tint: .secondary) {
                        newWorkspaceName = ""
                        showingSaveWorkspaceSheet = true
                    }
                } else {
                    ForEach(settings.workspaces) { ws in
                        Button {
                            withAnimation(DesignTokens.springBouncy) {
                                tabManager.applyWorkspace(ws)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Label(ws.name, systemImage: "rectangle.3.group")
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(ws.tabs.count)页·\(ws.splitLayout.paneCount)栏")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(FiloJellyButtonStyle(scaleDown: 0.96))
                        .modifier(GlassSidebarHoverModifier(isSelected: false))
                        .contextMenu {
                            Button("切换到此工作区") {
                                withAnimation(DesignTokens.springBouncy) {
                                    tabManager.applyWorkspace(ws)
                                }
                            }
                            Divider()
                            Button("删除工作区", role: .destructive) {
                                tabManager.deleteWorkspace(id: ws.id)
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("工作区")
                    Spacer()
                    Button {
                        newWorkspaceName = ""
                        showingSaveWorkspaceSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("保存当前工作区")
                }
            }

            Section("工作台") {
                liquidGlassSidebarActionButton(title: "闪电搜索", systemImage: "bolt.circle") {
                    onOpenLightningSearch(BubbleToolPanelController.sidebarAnchorPoint())
                }
                liquidGlassSidebarActionButton(title: "磁盘分析", systemImage: "chart.pie") {
                    onOpenDiskAnalysis()
                }
                liquidGlassSidebarActionButton(title: "桌面收纳", systemImage: "square.grid.3x3.topleft.filled") {
                    onOpenDesktopOrganizer(BubbleToolPanelController.sidebarAnchorPoint())
                }
                liquidGlassSidebarActionButton(title: "文件浮窗与暂存", systemImage: "tray.2") {
                    onToggleFloatingShelf()
                }
                liquidGlassSidebarActionButton(title: "连接网络位置", systemImage: "externaldrive.connected.to.line.below") {
                    onOpenNetworkConnect(BubbleToolPanelController.sidebarAnchorPoint())
                }
            }

            if !scopeManager.authorizedFolders.isEmpty {
                Section {
                    ForEach(scopeManager.authorizedFolders) { folder in
                        liquidGlassAuthorizedFolderRow(folder)
                    }
                } header: {
                    HStack {
                        Text("快捷文件夹")
                        Spacer()
                        Button {
                            onRequestAuthorizeFolder()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("添加快捷文件夹")
                    }
                }
            }

            Section("位置") {
                if let iCloudURL = iCloudDriveURL {
                    let iCloudLoc = BrowserLocation.directory(iCloudURL)
                    Label("iCloud 云盘", systemImage: "icloud")
                        .lineLimit(1)
                        .modifier(GlassSidebarHoverModifier(isSelected: activeLocation == iCloudLoc))
                        .tag(iCloudLoc)
                        .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == iCloudURL.path))
                        .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: iCloudURL.path)) { providers in
                            handleDrop(providers: providers, to: iCloudURL)
                        }
                        .contextMenu {
                            Button("在新标签页中打开") { onOpenInNewTab(iCloudLoc) }
                            Button("在访达中显示") { FileOperations.revealInFinder([iCloudURL]) }
                            Button("拷贝路径") { FileClipboard.shared.copyText(iCloudURL.path) }
                        }
                }

                ForEach(volumesObserver.volumes) { volume in
                    let volLoc = BrowserLocation.directory(volume.url)
                    HStack(spacing: 6) {
                        Label(volume.name, systemImage: volume.systemImage)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if volume.canEject {
                            Button {
                                ejectVolume(volume)
                            } label: {
                                Image(systemName: "eject.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("推出 \(volume.name)")
                        }
                    }
                    .modifier(GlassSidebarHoverModifier(isSelected: activeLocation == volLoc))
                    .tag(volLoc)
                    .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == volume.url.path))
                    .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: volume.url.path)) { providers in
                        handleDrop(providers: providers, to: volume.url)
                    }
                    .contextMenu {
                        Button("在新标签页中打开") { onOpenInNewTab(volLoc) }
                        Button("在访达中显示") { FileOperations.revealInFinder([volume.url]) }
                        if volume.canEject {
                            Divider()
                            Button("推出“\(volume.name)”") { ejectVolume(volume) }
                        }
                    }
                }

                let trashLoc = BrowserLocation.directory(trashURL)
                Label("废纸篓", systemImage: "trash")
                    .lineLimit(1)
                    .modifier(GlassSidebarHoverModifier(isSelected: activeLocation == trashLoc))
                    .tag(trashLoc)
                    .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == trashURL.path))
                    .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: trashURL.path)) { providers in
                        loadFileURLs(from: providers) { urls in
                            guard !urls.isEmpty else { return }
                            Task { @MainActor in onTrashDroppedFiles(urls) }
                        }
                        return !providers.isEmpty
                    }
                    .contextMenu {
                        Button("在新标签页中打开") { onOpenInNewTab(trashLoc) }
                        Button("在访达中显示") { FileOperations.revealInFinder([trashURL]) }
                    }
            }

            Section("标签") {
                ForEach(FinderTag.allCases) { tag in
                    let tagLoc = BrowserLocation.tag(tag)
                    HStack(spacing: 8) {
                        Circle()
                            .fill(tag.color)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
                        Text(tag.displayName)
                            .lineLimit(1)
                    }
                    .modifier(GlassSidebarHoverModifier(isSelected: activeLocation == tagLoc))
                    .tag(tagLoc)
                    .contextMenu {
                        Button("在新标签页中打开") { onOpenInNewTab(tagLoc) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(
            min: DesignTokens.sidebarMinWidth,
            ideal: DesignTokens.sidebarIdealWidth,
            max: DesignTokens.sidebarMaxWidth
        )
    }

    @ViewBuilder
    private func liquidGlassSidebarActionButton(
        title: String,
        systemImage: String,
        tint: Color = .primary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .foregroundStyle(tint)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(FiloJellyButtonStyle(scaleDown: 0.96))
        .modifier(GlassSidebarHoverModifier(isSelected: false))
    }

    @ViewBuilder
    private func liquidGlassAuthorizedFolderRow(_ folder: AuthorizedFolder) -> some View {
        let isUnavailable = scopeManager.unavailableFolderIDs.contains(folder.id)
        if let resolved = scopeManager.url(for: folder) {
            let folderLoc = BrowserLocation.directory(resolved)
            HStack(spacing: 6) {
                Label(folder.displayName, systemImage: folder.isSecurityScoped ? "lock.open.doc" : "folder.badge.person.crop")
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isUnavailable {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .modifier(GlassSidebarHoverModifier(isSelected: activeLocation == folderLoc))
            .tag(folderLoc)
            .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == resolved.path))
            .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: resolved.path)) { providers in
                handleDrop(providers: providers, to: resolved)
            }
            .contextMenu {
                Button("在新标签页中打开") { onOpenInNewTab(folderLoc) }
                Button("在访达中显示") { FileOperations.revealInFinder([resolved]) }
                Button("拷贝路径") { FileClipboard.shared.copyText(resolved.path) }
                Divider()
                Button("移除授权", role: .destructive) { scopeManager.removeAuthorization(id: folder.id) }
            }
        } else {
            Button {
                onRequestAuthorizeFolder()
            } label: {
                Label(folder.displayName, systemImage: "folder.badge.questionmark")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .modifier(GlassSidebarHoverModifier(isSelected: false))
            .contextMenu {
                Button("重新授权…") { onRequestAuthorizeFolder() }
                Button("移除记录", role: .destructive) { scopeManager.removeAuthorization(id: folder.id) }
            }
        }
    }

    private var favoritesPopoverContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                showingFavoritesPopover = false
                if let dir = tabManager.activeTab.location.directoryURL {
                    if settings.addFavorite(url: dir) {
                        onFavoritesChanged("已将「\(dir.lastPathComponent)」添加到个人收藏")
                    }
                }
            } label: {
                Label("添加当前目录", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
            }
            .buttonStyle(.plain)
            .disabled(!tabManager.activeTab.location.isDirectory)

            Button {
                showingFavoritesPopover = false
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = true
                panel.prompt = "添加到个人收藏"
                if panel.runModal() == .OK {
                    var added = 0
                    for url in panel.urls where settings.addFavorite(url: url) { added += 1 }
                    if added > 0 { onFavoritesChanged("已添加 \(added) 个文件夹到个人收藏") }
                }
            } label: {
                Label("选择文件夹…", systemImage: "folder")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
            }
            .buttonStyle(.plain)

            Button {
                showingFavoritesPopover = false
                onImportFinderFavorites()
            } label: {
                Label("导入访达收藏", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
            }
            .buttonStyle(.plain)

            Divider()

            Button {
                showingFavoritesPopover = false
                settings.resetFavoritesToDefaults()
                onFavoritesChanged("已恢复默认个人收藏")
            } label: {
                Label("恢复默认收藏", systemImage: "arrow.counterclockwise")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .frame(width: 180)
    }

    // MARK: - Sections

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                SidebarSectionHeader(title: "个人收藏")
                if isFavoriteAddTargeted {
                    Text("松开添加")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(FiloTheme.accent)
                }
                Spacer()
                Button {
                    showingFavoritesPopover.toggle()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FiloTheme.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("添加个人收藏 / 导入访达收藏")
                .popover(isPresented: $showingFavoritesPopover, arrowEdge: .trailing) {
                    favoritesPopoverContent
                }
            }
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
            .onDrop(of: [.fileURL], isTargeted: $isFavoriteAddTargeted) { providers in
                handleAddFavoriteDrop(providers: providers, atVisibleIndex: 0)
            }

            // Borderless favorites stack sitting directly on --bg-app (zero box-in-box seam)
            favoritesCardStack
        }
    }

    private var workspacesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SidebarSectionHeader(title: "工作区")
                Spacer()
                Button {
                    newWorkspaceName = ""
                    showingSaveWorkspaceSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FiloTheme.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("保存当前工作区")
            }
            .padding(.horizontal, 10)

            VStack(spacing: 2) {
                if settings.workspaces.isEmpty {
                    SidebarSourceRow(
                        title: "保存当前布局为工作区…",
                        systemImage: "rectangle.3.group",
                        isActive: false,
                        isMuted: true
                    ) {
                        newWorkspaceName = ""
                        showingSaveWorkspaceSheet = true
                    }
                } else {
                    ForEach(settings.workspaces) { ws in
                        SidebarSourceRow(
                            title: ws.name,
                            systemImage: "rectangle.3.group",
                            trailingText: "\(ws.tabs.count)页·\(ws.splitLayout.paneCount)栏",
                            isActive: false
                        ) {
                            withAnimation(DesignTokens.springBouncy) {
                                tabManager.applyWorkspace(ws)
                            }
                        }
                        .contextMenu {
                            Button("切换到此工作区") {
                                withAnimation(DesignTokens.springBouncy) {
                                    tabManager.applyWorkspace(ws)
                                }
                            }
                            Divider()
                            Button("删除工作区", role: .destructive) {
                                tabManager.deleteWorkspace(id: ws.id)
                            }
                        }
                    }
                }
            }
        }
    }

    private var workbenchSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SidebarSectionHeader(title: "工作台")
                .padding(.horizontal, 10)

            VStack(spacing: 2) {
                SidebarSourceRow(title: "闪电搜索", systemImage: "bolt.circle", isActive: false) {
                    onOpenLightningSearch(BubbleToolPanelController.sidebarAnchorPoint())
                }
                SidebarSourceRow(title: "磁盘分析", systemImage: "chart.pie", isActive: false) {
                    onOpenDiskAnalysis()
                }
                SidebarSourceRow(title: "桌面收纳", systemImage: "square.grid.3x3.topleft.filled", isActive: false) {
                    onOpenDesktopOrganizer(BubbleToolPanelController.sidebarAnchorPoint())
                }
                SidebarSourceRow(title: "文件浮窗与暂存", systemImage: "tray.2", isActive: false) {
                    onToggleFloatingShelf()
                }
                SidebarSourceRow(title: "连接网络位置", systemImage: "externaldrive.connected.to.line.below", isActive: false) {
                    onOpenNetworkConnect(BubbleToolPanelController.sidebarAnchorPoint())
                }
            }
        }
    }

    private var authorizedFoldersSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SidebarSectionHeader(title: "快捷文件夹")
                Spacer()
                Button {
                    onRequestAuthorizeFolder()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FiloTheme.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("添加快捷文件夹")
            }
            .padding(.horizontal, 10)

            VStack(spacing: 2) {
                ForEach(scopeManager.authorizedFolders) { folder in
                    authorizedFolderRow(folder)
                }
            }
        }
    }

    private var locationsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SidebarSectionHeader(title: "位置")
                .padding(.horizontal, 10)

            VStack(spacing: 2) {
                if let iCloudURL = iCloudDriveURL {
                    let loc = BrowserLocation.directory(iCloudURL)
                    SidebarSourceRow(
                        title: "iCloud 云盘",
                        systemImage: "icloud",
                        isActive: activeLocation == loc
                    ) {
                        selectLocation(loc)
                    }
                    .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == iCloudURL.path))
                    .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: iCloudURL.path)) { providers in
                        handleDrop(providers: providers, to: iCloudURL)
                    }
                    .contextMenu {
                        Button("在新标签页中打开") { onOpenInNewTab(loc) }
                        Button("在访达中显示") { FileOperations.revealInFinder([iCloudURL]) }
                        Button("拷贝路径") { FileClipboard.shared.copyText(iCloudURL.path) }
                    }
                }

                ForEach(volumesObserver.volumes) { volume in
                    let loc = BrowserLocation.directory(volume.url)
                    SidebarSourceRow(
                        title: volume.name,
                        systemImage: volume.systemImage,
                        isActive: activeLocation == loc,
                        trailingAccessory: volume.canEject ? AnyView(
                            Button {
                                ejectVolume(volume)
                            } label: {
                                Image(systemName: "eject.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(FiloTheme.textTertiary)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("推出 \(volume.name)")
                        ) : nil
                    ) {
                        selectLocation(loc)
                    }
                    .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == volume.url.path))
                    .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: volume.url.path)) { providers in
                        handleDrop(providers: providers, to: volume.url)
                    }
                    .contextMenu {
                        Button("在新标签页中打开") { onOpenInNewTab(loc) }
                        Button("在访达中显示") { FileOperations.revealInFinder([volume.url]) }
                        if volume.canEject {
                            Divider()
                            Button("推出“\(volume.name)”") { ejectVolume(volume) }
                        }
                    }
                }

                let trashLoc = BrowserLocation.directory(trashURL)
                SidebarSourceRow(
                    title: "废纸篓",
                    systemImage: "trash",
                    isActive: activeLocation == trashLoc
                ) {
                    selectLocation(trashLoc)
                }
                .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == trashURL.path))
                .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: trashURL.path)) { providers in
                    loadFileURLs(from: providers) { urls in
                        guard !urls.isEmpty else { return }
                        Task { @MainActor in
                            onTrashDroppedFiles(urls)
                        }
                    }
                    return !providers.isEmpty
                }
                .contextMenu {
                    Button("在新标签页中打开") { onOpenInNewTab(trashLoc) }
                    Button("在访达中显示") { FileOperations.revealInFinder([trashURL]) }
                }
            }
        }
    }

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SidebarSectionHeader(title: "标签")
                .padding(.horizontal, 10)

            VStack(spacing: 2) {
                ForEach(FinderTag.allCases) { tag in
                    let loc = BrowserLocation.tag(tag)
                    SidebarSourceRow(
                        title: tag.displayName,
                        dotColor: tag.color,
                        isActive: activeLocation == loc
                    ) {
                        selectLocation(loc)
                    }
                    .contextMenu {
                        Button("在新标签页中打开") { onOpenInNewTab(loc) }
                    }
                }
            }
        }
    }

    // MARK: - Favorites Magnetic Reorder & External Drop Stack

    private var externalInsertSlotIndex: Int? {
        if case .insertSlot(let idx, _) = externalFavoriteDrop {
            return idx
        }
        if isFavoriteAddTargeted {
            return 0
        }
        return nil
    }

    private var externalInsertPreviewTitle: String {
        if case .insertSlot(_, let title) = externalFavoriteDrop {
            return title
        }
        return "松开添加到个人收藏"
    }

    private var externalDropFolderIndex: Int? {
        if case .dropIntoFolder(let idx) = externalFavoriteDrop {
            return idx
        }
        return nil
    }

    private func commitExternalFavoriteInsert(urls: [URL], atVisibleIndex index: Int) {
        let visiblePaths = favoriteItems.map(\.url.path)
        let result = settings.insertFavorites(urls: urls, atVisibleIndex: index, visiblePaths: visiblePaths)
        if !result.addedNames.isEmpty {
            onFavoritesChanged(result.addedNames.count == 1
                ? "已将「\(result.addedNames[0])」添加到个人收藏"
                : "已添加 \(result.addedNames.count) 个文件夹到个人收藏")
        } else if !result.movedNames.isEmpty {
            onFavoritesChanged(result.movedNames.count == 1
                ? "已调整「\(result.movedNames[0])」在个人收藏中的位置"
                : "已调整 \(result.movedNames.count) 个收藏项的位置")
        }
    }

    private func handleAddFavoriteDrop(providers: [NSItemProvider], atVisibleIndex index: Int? = nil) -> Bool {
        loadFileURLs(from: providers) { urls in
            Task { @MainActor in
                let targetIndex = index ?? favoriteItems.count
                commitExternalFavoriteInsert(urls: urls, atVisibleIndex: targetIndex)
            }
        }
        return !providers.isEmpty
    }

    @ViewBuilder
    private var favoritesCardStack: some View {
        let items = favoriteItems
        let count = items.count
        let insertSlot = (draggingFavoriteID == nil) ? externalInsertSlotIndex : nil
        let visibleSlotCount = count + (insertSlot != nil ? 1 : 0)
        let totalHeight: CGFloat = {
            if visibleSlotCount == 0 {
                return 14
            }
            let cardsHeight = CGFloat(visibleSlotCount) * favoriteRowHeight
                + CGFloat(max(0, visibleSlotCount - 1)) * Self.favoriteRowSpacing
            // Small invisible drop tail below the last row so dragging below Favorites snaps into the bottom slot.
            return cardsHeight + (insertSlot == nil ? 8 : 0)
        }()
        let maxY = CGFloat(max(0, count - 1)) * favoriteRowPitch
        let isKeyWindow = controlActiveState == .key
        let isGlass = (settings.theme == .liquidGlass)

        ZStack(alignment: .topLeading) {
            // Magnetic drop slot indicator while reordering an existing favorite row.
            if draggingFavoriteID != nil, let target = dragTargetIndex {
                RoundedRectangle(cornerRadius: isGlass ? 8 : FiloTheme.radiusControl, style: .continuous)
                    .fill(isGlass ? Color.accentColor.opacity(0.10) : FiloTheme.accentSoft)
                    .overlay(
                        RoundedRectangle(cornerRadius: isGlass ? 8 : FiloTheme.radiusControl, style: .continuous)
                            .strokeBorder(
                                isGlass ? Color.accentColor.opacity(0.38) : FiloTheme.accentBorder,
                                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                            )
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: favoriteRowHeight)
                    .offset(y: CGFloat(target) * favoriteRowPitch)
                    .animation(Self.magneticSpring, value: target)
                    .transition(.opacity)
            }

            // Magnetic preview card when dragging a folder from the main browser / Finder into Favorites.
            if let insertSlot {
                let clampedSlot = min(max(0, insertSlot), count)
                let slotShape = RoundedRectangle(cornerRadius: isGlass ? 8 : FiloTheme.radiusControl, style: .continuous)
                let accentColor = isGlass ? Color.accentColor : FiloTheme.accent

                HStack(spacing: isGlass ? 7 : 9) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: isGlass ? 13 : 13.5, weight: .semibold))
                        .foregroundStyle(accentColor)
                        .frame(width: 18, alignment: .center)
                    Text(externalInsertPreviewTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("添加")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(accentColor.opacity(0.14)))
                }
                .padding(.horizontal, isGlass ? 8 : 10)
                .frame(maxWidth: .infinity)
                .frame(height: favoriteRowHeight)
                .background(
                    slotShape.fill(isGlass ? Color.accentColor.opacity(0.12) : FiloTheme.accentSoft)
                )
                .overlay(
                    slotShape.strokeBorder(
                        isGlass ? Color.accentColor.opacity(0.45) : FiloTheme.accentBorder,
                        style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                    )
                )
                .offset(y: CGFloat(clampedSlot) * favoriteRowPitch)
                .zIndex(20)
                .animation(Self.magneticSpring, value: clampedSlot)
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }

            ForEach(Array(items.enumerated()), id: \.element.id) { index, fav in
                let isDragging = draggingFavoriteID == fav.id
                let isSettling = settlingFavoriteID == fav.id
                let isSelected = activeLocation == .directory(fav.url)
                let isHovered = hoveredFavoriteID == fav.id && draggingFavoriteID == nil && externalFavoriteDrop == .none
                let isDropTargeted = (externalDropFolderIndex == index) || (hoveredDropTarget == fav.url.path)
                let visualY: CGFloat = {
                    if isDragging, let start = dragStartIndex {
                        let rawY = min(max(-4, CGFloat(start) * favoriteRowPitch + dragTranslationY), maxY + 4)
                        let snappedSlot = min(max(0, Int((rawY / favoriteRowPitch).rounded())), max(0, count - 1))
                        let slotY = CGFloat(snappedSlot) * favoriteRowPitch
                        return rawY + (slotY - rawY) * 0.24
                    }
                    let slot = displacedFavoriteSlot(for: index, externalInsertSlot: insertSlot)
                    let base = CGFloat(slot) * favoriteRowPitch
                    return isSettling ? base + settlingOffsetY : base
                }()

                favoriteCardRow(
                    fav: fav,
                    isSelected: isSelected,
                    isKeyWindow: isKeyWindow,
                    isHovered: isHovered,
                    isDragging: isDragging,
                    isSettling: isSettling,
                    isDropTargeted: isDropTargeted
                )
                .offset(y: visualY)
                .animation(isDragging ? nil : Self.magneticSpring, value: visualY)
                .zIndex(isDragging ? 100 : (isSettling ? 50 : 1))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: totalHeight, alignment: .topLeading)
        .animation(Self.magneticSpring, value: insertSlot)
        .overlay {
            FavoritesDragOverlay(
                itemCount: count,
                favoritePaths: items.map(\.url.path),
                rowPitch: favoriteRowPitch,
                onHoverChanged: { idx in
                    guard draggingFavoriteID == nil else {
                        if hoveredFavoriteID != nil { hoveredFavoriteID = nil }
                        return
                    }
                    let nextID = idx.flatMap { ($0 >= 0 && $0 < items.count) ? items[$0].id : nil }
                    if hoveredFavoriteID != nextID {
                        hoveredFavoriteID = nextID
                    }
                },
                onClick: { idx in
                    guard idx >= 0 && idx < items.count else { return }
                    selectLocation(.directory(items[idx].url))
                },
                onDragBegan: { idx in
                    guard count > 1, idx >= 0 && idx < items.count else { return }
                    draggingFavoriteID = items[idx].id
                    dragStartIndex = idx
                    dragTargetIndex = idx
                    dragTranslationY = 0
                    hoveredFavoriteID = nil
                },
                onDragChanged: { dy in
                    guard let start = dragStartIndex, draggingFavoriteID != nil else { return }
                    dragTranslationY = dy
                    let rawY = min(max(-4, CGFloat(start) * favoriteRowPitch + dy), maxY + 4)
                    let nextTarget = min(max(0, Int((rawY / favoriteRowPitch).rounded())), max(0, count - 1))
                    if dragTargetIndex != nextTarget {
                        withAnimation(Self.magneticSpring) {
                            dragTargetIndex = nextTarget
                        }
                    }
                },
                onDragEnded: { dy in
                    guard let favID = draggingFavoriteID,
                          let start = dragStartIndex,
                          let target = dragTargetIndex else {
                        resetFavoriteDragState()
                        return
                    }
                    let rawY = min(max(-4, CGFloat(start) * favoriteRowPitch + dy), maxY + 4)
                    let snappedY = CGFloat(target) * favoriteRowPitch
                    let releaseY = rawY + (snappedY - rawY) * 0.24
                    let residual = releaseY - snappedY
                    let visiblePaths = items.map(\.url.path)

                    var instant = Transaction()
                    instant.disablesAnimations = true
                    withTransaction(instant) {
                        if start != target {
                            let toOffset = target > start ? target + 1 : target
                            settings.moveFavorites(
                                visiblePaths: visiblePaths,
                                fromOffsets: IndexSet(integer: start),
                                toOffset: toOffset
                            )
                        }
                        settlingFavoriteID = favID
                        settlingOffsetY = residual
                        draggingFavoriteID = nil
                        dragStartIndex = nil
                        dragTargetIndex = nil
                        dragTranslationY = 0
                    }
                    DispatchQueue.main.async {
                        withAnimation(Self.magneticSpring) {
                            if settlingFavoriteID == favID {
                                settlingOffsetY = 0
                                settlingFavoriteID = nil
                            }
                        }
                    }
                },
                onExternalDropChanged: { nextState in
                    if externalFavoriteDrop != nextState {
                        withAnimation(Self.magneticSpring) {
                            externalFavoriteDrop = nextState
                        }
                    }
                },
                onPerformExternalDrop: { state, urls, shouldCopy in
                    switch state {
                    case .insertSlot(let idx, _):
                        var instant = Transaction()
                        instant.disablesAnimations = true
                        withTransaction(instant) {
                            externalFavoriteDrop = .none
                            commitExternalFavoriteInsert(urls: urls, atVisibleIndex: idx)
                        }
                        return true
                    case .dropIntoFolder(let idx):
                        externalFavoriteDrop = .none
                        guard idx >= 0 && idx < items.count, !urls.isEmpty else { return false }
                        onDropFiles(urls, items[idx].url, shouldCopy)
                        return true
                    case .none:
                        externalFavoriteDrop = .none
                        return false
                    }
                }
            )
        }
        .onChange(of: items.map(\.id)) { _, ids in
            if let draggingFavoriteID, !ids.contains(draggingFavoriteID) {
                resetFavoriteDragState()
            }
            if let hoveredFavoriteID, !ids.contains(hoveredFavoriteID) {
                self.hoveredFavoriteID = nil
            }
        }
    }

    private func displacedFavoriteSlot(for index: Int, externalInsertSlot: Int?) -> Int {
        if let start = dragStartIndex, let target = dragTargetIndex {
            if target > start, index > start, index <= target {
                return index - 1
            }
            if target < start, index >= target, index < start {
                return index + 1
            }
            return index
        }
        if let insertSlot = externalInsertSlot {
            return index >= insertSlot ? index + 1 : index
        }
        return index
    }

    private func resetFavoriteDragState() {
        draggingFavoriteID = nil
        dragStartIndex = nil
        dragTargetIndex = nil
        dragTranslationY = 0
    }

    /// Theme-adaptive favorite row: DuoGit soft blue pill vs macOS Liquid Glass native sidebar pill.
    @ViewBuilder
    private func favoriteCardRow(
        fav: SidebarFavoriteItem,
        isSelected: Bool,
        isKeyWindow: Bool,
        isHovered: Bool,
        isDragging: Bool,
        isSettling: Bool,
        isDropTargeted: Bool
    ) -> some View {
        let isGlass = (settings.theme == .liquidGlass)
        let isEmphasizedSelection = isGlass && isSelected && isKeyWindow && !isDragging
        let iconColor: Color = {
            if isGlass {
                return isEmphasizedSelection ? .white : .accentColor
            }
            return isSelected ? FiloTheme.accent : FiloTheme.textTertiary
        }()
        let textColor: Color = {
            if isGlass {
                return isEmphasizedSelection ? .white : .primary
            }
            return isSelected ? FiloTheme.accent : FiloTheme.textPrimary
        }()
        let location = BrowserLocation.directory(fav.url)
        let rowShape = RoundedRectangle(cornerRadius: isGlass ? 8 : FiloTheme.radiusControl, style: .continuous)

        HStack(spacing: isGlass ? 7 : 9) {
            Image(systemName: fav.systemImage)
                .font(.system(size: isGlass ? 13.5 : 14, weight: isSelected ? .medium : .regular))
                .foregroundStyle(iconColor)
                .frame(width: 18, alignment: .center)
            Text(fav.title)
                .font(.system(size: 13, weight: isSelected ? (isGlass ? .medium : .semibold) : .regular))
                .foregroundStyle(textColor)
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, isGlass ? 8 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: favoriteRowHeight)
        .background {
            if isGlass {
                if isDragging || isSettling {
                    rowShape
                        .fill(.regularMaterial)
                        .overlay(
                            rowShape.strokeBorder(
                                isDragging ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08),
                                lineWidth: isDragging ? 0.9 : 0.5
                            )
                        )
                } else if isSelected {
                    rowShape.fill(
                        isKeyWindow
                            ? Color.accentColor
                            : Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
                    )
                } else if isHovered {
                    rowShape.fill(Color.primary.opacity(0.06))
                }
            } else {
                if isDragging || isSettling {
                    rowShape
                        .fill(FiloTheme.surface)
                        .overlay(rowShape.strokeBorder(isDragging ? FiloTheme.accentBorder : FiloTheme.borderCard, lineWidth: 1))
                } else if isSelected {
                    rowShape.fill(FiloTheme.accentSoft)
                } else if isHovered {
                    rowShape.fill(FiloTheme.surfaceHover)
                }
            }
        }
        .scaleEffect(isDragging ? 1.025 : 1.0)
        .shadow(
            color: Color.black.opacity(isDragging ? (isGlass ? 0.16 : 0.08) : 0),
            radius: isDragging ? 8 : 0,
            y: isDragging ? 3 : 0
        )
        .contentShape(rowShape)
        .modifier(DropTargetHighlight(isTargeted: isDropTargeted))
        .contextMenu {
            Button("在新标签页中打开") { onOpenInNewTab(location) }
            Button("在访达中显示") { FileOperations.revealInFinder([fav.url]) }
            Button("拷贝路径") { FileClipboard.shared.copyText(fav.url.path) }
            Divider()
            Button("从个人收藏中移除", role: .destructive) {
                settings.removeFavorite(path: fav.url.path)
            }
        }
    }

    @ViewBuilder
    private func authorizedFolderRow(_ folder: AuthorizedFolder) -> some View {
        let isUnavailable = scopeManager.unavailableFolderIDs.contains(folder.id)
        if let resolved = scopeManager.url(for: folder) {
            let loc = BrowserLocation.directory(resolved)
            SidebarSourceRow(
                title: folder.displayName,
                systemImage: folder.isSecurityScoped ? "lock.open.doc" : "folder.badge.person.crop",
                isActive: activeLocation == loc,
                trailingAccessory: isUnavailable ? AnyView(
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.statusFailed)
                ) : nil
            ) {
                selectLocation(loc)
            }
            .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == resolved.path))
            .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: resolved.path)) { providers in
                handleDrop(providers: providers, to: resolved)
            }
            .contextMenu {
                Button("在新标签页中打开") { onOpenInNewTab(loc) }
                Button("在访达中显示") { FileOperations.revealInFinder([resolved]) }
                Button("拷贝路径") { FileClipboard.shared.copyText(resolved.path) }
                Divider()
                Button("移除授权", role: .destructive) {
                    scopeManager.removeAuthorization(id: folder.id)
                }
            }
        } else {
            SidebarSourceRow(
                title: folder.displayName,
                systemImage: "folder.badge.questionmark",
                isActive: false,
                isMuted: true
            ) {
                onRequestAuthorizeFolder()
            }
            .contextMenu {
                Button("重新授权…") { onRequestAuthorizeFolder() }
                Button("移除记录", role: .destructive) {
                    scopeManager.removeAuthorization(id: folder.id)
                }
            }
        }
    }

    private func dropTargetBinding(for path: String) -> Binding<Bool> {
        Binding(
            get: { hoveredDropTarget == path },
            set: { isHovering in
                if isHovering {
                    hoveredDropTarget = path
                } else if hoveredDropTarget == path {
                    hoveredDropTarget = nil
                }
            }
        )
    }

    private func ejectVolume(_ volume: SidebarVolumeItem) {
        let volumePath = volume.url.standardizedFileURL.path
        let homeURL = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL

        for tab in tabManager.tabs {
            if let dir = tab.location.directoryURL?.standardizedFileURL {
                if dir.path == volumePath || dir.path.hasPrefix(volumePath + "/") {
                    tab.navigate(to: .directory(homeURL))
                }
            }
        }

        let targetURL = volume.url
        let volumeName = volume.name
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                do {
                    if DmgMounter.shared.isMountedByFilo(mountPoint: targetURL) != nil {
                        try DmgMounter.shared.detach(mountPoint: targetURL)
                    } else {
                        try NSWorkspace.shared.unmountAndEjectDevice(at: targetURL)
                    }
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value

            switch result {
            case .success:
                volumesObserver.refresh()
                onFavoritesChanged("已推出「\(volumeName)」")
            case .failure(let error):
                onFavoritesChanged("无法推出「\(volumeName)」：\(error.localizedDescription)")
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider], to destination: URL) -> Bool {
        let shouldCopy = NSEvent.modifierFlags.contains(.option)
        loadFileURLs(from: providers) { urls in
            guard !urls.isEmpty else { return }
            Task { @MainActor in
                onDropFiles(urls, destination, shouldCopy)
            }
        }
        return !providers.isEmpty
    }
}

/// Unified DuoGit `SourceRow` for all non-reorderable sidebar items.
private struct SidebarSourceRow: View {
    let title: String
    var systemImage: String? = nil
    var dotColor: Color? = nil
    var trailingText: String? = nil
    var isActive: Bool
    var isMuted: Bool = false
    var trailingAccessory: AnyView? = nil
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        let rowShape = RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
        Button(action: action) {
            HStack(spacing: 9) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: isActive ? .medium : .regular))
                        .foregroundStyle(isActive ? FiloTheme.accent : FiloTheme.textTertiary)
                        .frame(width: 18, alignment: .center)
                } else if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(FiloTheme.borderCard, lineWidth: 0.5))
                        .frame(width: 18, alignment: .center)
                }

                Text(title)
                    .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(
                        isActive
                            ? FiloTheme.accent
                            : (isMuted ? FiloTheme.textSecondary : FiloTheme.textPrimary)
                    )
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let trailingText {
                    Text(trailingText)
                        .font(FiloFont.caption)
                        .foregroundStyle(isActive ? FiloTheme.accent : FiloTheme.textTertiary)
                        .monospacedDigit()
                }
                if let trailingAccessory {
                    trailingAccessory
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 32)
            .background(
                rowShape.fill(
                    isActive
                        ? FiloTheme.accentSoft
                        : (isHovering ? FiloTheme.surfaceHover : Color.clear)
                )
            )
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct SidebarSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(FiloTheme.textTertiary)
    }
}

private struct DropTargetHighlight: ViewModifier {
    let isTargeted: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
        content
            .background(shape.fill(isTargeted ? FiloTheme.accentSoft : Color.clear))
            .overlay(shape.strokeBorder(isTargeted ? FiloTheme.accentBorder : Color.clear, lineWidth: 1))
    }
}

func loadFileURLs(from providers: [NSItemProvider], completion: @escaping @Sendable ([URL]) -> Void) {
    let group = DispatchGroup()
    let lock = NSLock()
    var collected: [URL] = []

    for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        group.enter()
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            defer { group.leave() }
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else if let str = item as? String {
                url = URL(string: str)
            } else {
                url = nil
            }
            if let url {
                lock.lock()
                collected.append(url)
                lock.unlock()
            }
        }
    }

    group.notify(queue: .main) {
        completion(collected)
    }
}

private enum ExternalFavoriteDropState: Equatable {
    case none
    case insertSlot(index: Int, previewTitle: String)
    case dropIntoFolder(index: Int)
}

/// AppKit event-tracking + NSDraggingDestination overlay providing pixel-accurate flipped-coordinate
/// hover, magnetic vertical drag reordering, and Finder-style magnetic slot insertion for folders
/// dragged from the main browser or Finder into Favorites.
private struct FavoritesDragOverlay: NSViewRepresentable {
    let itemCount: Int
    let favoritePaths: [String]
    let rowPitch: CGFloat
    let onHoverChanged: (Int?) -> Void
    let onClick: (Int) -> Void
    let onDragBegan: (Int) -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: (CGFloat) -> Void
    let onExternalDropChanged: (ExternalFavoriteDropState) -> Void
    let onPerformExternalDrop: (ExternalFavoriteDropState, [URL], Bool) -> Bool

    func makeNSView(context: Context) -> DragTrackingView {
        let view = DragTrackingView()
        updateCallbacks(on: view)
        return view
    }

    func updateNSView(_ nsView: DragTrackingView, context: Context) {
        updateCallbacks(on: nsView)
    }

    private func updateCallbacks(on view: DragTrackingView) {
        view.itemCount = itemCount
        view.favoritePaths = favoritePaths
        view.rowPitch = rowPitch
        view.onHoverChanged = onHoverChanged
        view.onClick = onClick
        view.onDragBegan = onDragBegan
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
        view.onExternalDropChanged = onExternalDropChanged
        view.onPerformExternalDrop = onPerformExternalDrop
        if let current = view.lastHoverIndex, current >= itemCount {
            view.lastHoverIndex = nil
            onHoverChanged(nil)
        }
    }

    final class DragTrackingView: NSView {
        var itemCount: Int = 0
        var favoritePaths: [String] = []
        var rowPitch: CGFloat = 34
        var onHoverChanged: ((Int?) -> Void)?
        var onClick: ((Int) -> Void)?
        var onDragBegan: ((Int) -> Void)?
        var onDragChanged: ((CGFloat) -> Void)?
        var onDragEnded: ((CGFloat) -> Void)?
        var onExternalDropChanged: ((ExternalFavoriteDropState) -> Void)?
        var onPerformExternalDrop: ((ExternalFavoriteDropState, [URL], Bool) -> Bool)?
        var lastHoverIndex: Int?
        private var hoverTrackingArea: NSTrackingArea?
        private var currentExternalDrop: ExternalFavoriteDropState = .none

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            registerForDraggedTypes([.fileURL])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var isFlipped: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = hoverTrackingArea {
                removeTrackingArea(existing)
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            hoverTrackingArea = area
        }

        private func updateHover(for event: NSEvent) {
            let local = convert(event.locationInWindow, from: nil)
            let nextIndex: Int?
            if bounds.contains(local), rowPitch > 0 {
                let candidate = Int(floor(local.y / rowPitch))
                nextIndex = (candidate >= 0 && candidate < itemCount) ? candidate : nil
            } else {
                nextIndex = nil
            }
            if nextIndex != lastHoverIndex {
                lastHoverIndex = nextIndex
                onHoverChanged?(nextIndex)
            }
        }

        override func mouseEntered(with event: NSEvent) {
            updateHover(for: event)
        }

        override func mouseMoved(with event: NSEvent) {
            updateHover(for: event)
        }

        override func mouseExited(with event: NSEvent) {
            if lastHoverIndex != nil {
                lastHoverIndex = nil
                onHoverChanged?(nil)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  event.type == .leftMouseDown,
                  !event.modifierFlags.contains(.control),
                  let superview else {
                return nil
            }
            let local = convert(point, from: superview)
            guard bounds.contains(local), rowPitch > 0 else { return nil }
            let index = Int(floor(local.y / rowPitch))
            guard index >= 0 && index < itemCount else { return nil }
            return self
        }

        override func mouseDown(with event: NSEvent) {
            guard let window, rowPitch > 0 else { return }
            let startPoint = convert(event.locationInWindow, from: nil)
            let startIndex = Int(floor(startPoint.y / rowPitch))
            guard startIndex >= 0 && startIndex < itemCount else { return }

            var didDrag = false
            window.trackEvents(
                matching: [.leftMouseDragged, .leftMouseUp],
                timeout: NSEvent.foreverDuration,
                mode: .eventTracking
            ) { [weak self] nextEvent, stop in
                guard let self, let nextEvent else {
                    stop.pointee = true
                    return
                }
                let currentPoint = self.convert(nextEvent.locationInWindow, from: nil)
                let dy = currentPoint.y - startPoint.y

                if nextEvent.type == .leftMouseUp {
                    if didDrag {
                        self.lastHoverIndex = nil
                        self.onDragEnded?(dy)
                    } else {
                        self.onClick?(startIndex)
                    }
                    stop.pointee = true
                    return
                }

                if !didDrag && abs(dy) >= 4 {
                    didDrag = true
                    self.lastHoverIndex = nil
                    self.onDragBegan?(startIndex)
                }
                if didDrag {
                    self.onDragChanged?(dy)
                }
            }
        }

        // MARK: - NSDraggingDestination (External Folders -> Magnetic Slot, Files -> Drop Into Folder)

        private func readDraggedURLs(from info: NSDraggingInfo) -> [URL] {
            (info.draggingPasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL]) ?? []
        }

        private func resolvedDirectoryURLs(from urls: [URL]) -> [URL] {
            let fm = FileManager.default
            var dirs: [URL] = []
            for url in urls {
                let resolved = FileOperations.resolveDestinationDirectory(url)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                    dirs.append(url.standardizedFileURL)
                }
            }
            return dirs
        }

        private func computeExternalDropState(localY: CGFloat, urls: [URL]) -> ExternalFavoriteDropState {
            guard !urls.isEmpty, rowPitch > 0 else { return .none }
            let folderURLs = resolvedDirectoryURLs(from: urls)
            let allFolders = (folderURLs.count == urls.count)

            // Non-folder files can only be moved/copied into an existing favorite folder row.
            guard allFolders else {
                let idx = Int(floor(localY / rowPitch))
                return (idx >= 0 && idx < itemCount) ? .dropIntoFolder(index: idx) : .none
            }

            let firstName = FileManager.default.displayName(atPath: folderURLs[0].path)
            let previewTitle = folderURLs.count == 1 ? firstName : "\(firstName) 等 \(folderURLs.count) 项"
            let draggedPathSet = Set(folderURLs.map { $0.standardizedFileURL.path })

            if itemCount == 0 {
                return .insertSlot(index: 0, previewTitle: previewTitle)
            }

            // Hysteresis when a magnetic slot is already open: keep it steady while cursor stays inside it.
            if case .insertSlot(let openSlot, _) = currentExternalDrop {
                let slotFloat = localY / rowPitch
                if slotFloat >= CGFloat(openSlot) - 0.18 && slotFloat <= CGFloat(openSlot) + 1.18 {
                    return .insertSlot(index: openSlot, previewTitle: previewTitle)
                }

                let visualRow = Int(floor(localY / rowPitch))
                let frac = (localY - CGFloat(visualRow) * rowPitch) / rowPitch
                let origIndex = (visualRow < openSlot) ? visualRow : (visualRow - 1)
                return resolveFolderZone(
                    origIndex: origIndex,
                    frac: frac,
                    previewTitle: previewTitle,
                    draggedPathSet: draggedPathSet
                )
            }

            if localY < 0 {
                return .insertSlot(index: 0, previewTitle: previewTitle)
            }
            let rowIdx = Int(floor(localY / rowPitch))
            let frac = (localY - CGFloat(rowIdx) * rowPitch) / rowPitch
            return resolveFolderZone(
                origIndex: rowIdx,
                frac: frac,
                previewTitle: previewTitle,
                draggedPathSet: draggedPathSet
            )
        }

        private func resolveFolderZone(
            origIndex: Int,
            frac: CGFloat,
            previewTitle: String,
            draggedPathSet: Set<String>
        ) -> ExternalFavoriteDropState {
            if origIndex < 0 {
                return .insertSlot(index: 0, previewTitle: previewTitle)
            }
            if origIndex >= itemCount {
                return .insertSlot(index: itemCount, previewTitle: previewTitle)
            }
            // Top / bottom 34% edge of a row opens a magnetic favorite-insertion slot;
            // center 32% drops into the existing folder (unless dragging that folder onto itself).
            if frac < 0.34 {
                return .insertSlot(index: origIndex, previewTitle: previewTitle)
            }
            if frac > 0.66 {
                return .insertSlot(index: origIndex + 1, previewTitle: previewTitle)
            }
            if origIndex < favoritePaths.count && draggedPathSet.contains(favoritePaths[origIndex]) {
                return .insertSlot(index: frac < 0.5 ? origIndex : origIndex + 1, previewTitle: previewTitle)
            }
            return .dropIntoFolder(index: origIndex)
        }

        private func applyExternalDropState(_ next: ExternalFavoriteDropState) -> NSDragOperation {
            if next != currentExternalDrop {
                currentExternalDrop = next
                onExternalDropChanged?(next)
            }
            switch next {
            case .insertSlot:
                return .copy
            case .dropIntoFolder:
                return NSEvent.modifierFlags.contains(.option) ? .copy : .move
            case .none:
                return []
            }
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            let urls = readDraggedURLs(from: sender)
            let local = convert(sender.draggingLocation, from: nil)
            let next = computeExternalDropState(localY: local.y, urls: urls)
            return applyExternalDropState(next)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            let urls = readDraggedURLs(from: sender)
            let local = convert(sender.draggingLocation, from: nil)
            let next = computeExternalDropState(localY: local.y, urls: urls)
            return applyExternalDropState(next)
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            if currentExternalDrop != .none {
                currentExternalDrop = .none
                onExternalDropChanged?(.none)
            }
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            if currentExternalDrop != .none {
                currentExternalDrop = .none
                onExternalDropChanged?(.none)
            }
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let urls = readDraggedURLs(from: sender)
            let local = convert(sender.draggingLocation, from: nil)
            let state = currentExternalDrop != .none
                ? currentExternalDrop
                : computeExternalDropState(localY: local.y, urls: urls)
            currentExternalDrop = .none
            let shouldCopy = NSEvent.modifierFlags.contains(.option)
            return onPerformExternalDrop?(state, urls, shouldCopy) ?? false
        }
    }
}

/// Gives every non-favorites row in the Liquid Glass `List(.sidebar)` the same subtle rounded
/// hover highlight as Favorites, without interfering with macOS native blue selection pills.
private struct GlassSidebarHoverModifier: ViewModifier {
    let isSelected: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill((isHovered && !isSelected) ? Color.primary.opacity(0.06) : Color.clear)
                    .padding(.horizontal, -6)
                    .padding(.vertical, -3)
            )
            .onHover { isHovered = $0 }
    }
}
