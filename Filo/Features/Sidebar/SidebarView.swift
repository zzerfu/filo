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

struct SidebarView: View {
    @ObservedObject var tabManager: TabManager
    @ObservedObject var settings: AppSettings
    @ObservedObject var scopeManager: SecurityScopeManager
    @StateObject private var volumesObserver = SidebarVolumesObserver()

    let onOpenInNewTab: (BrowserLocation) -> Void
    let onRequestAuthorizeFolder: () -> Void
    let onDropFiles: ([URL], URL, Bool) -> Void
    let onTrashDroppedFiles: ([URL]) -> Void
    let onOpenDesktopOrganizer: (NSPoint) -> Void
    let onOpenNetworkConnect: (NSPoint) -> Void
    let onOpenLightningSearch: (NSPoint) -> Void
    let onToggleFloatingShelf: () -> Void
    let onImportFinderFavorites: () -> Void
    let onFavoritesChanged: (String) -> Void

    @State private var hoveredDropTarget: String?
    @State private var hoveredFavoriteID: String?
    @State private var draggingFavoriteID: String?
    @State private var dragStartIndex: Int?
    @State private var dragTargetIndex: Int?
    @State private var dragTranslationY: CGFloat = 0
    @State private var settlingFavoriteID: String?
    @State private var settlingOffsetY: CGFloat = 0
    @State private var isFavoriteAddTargeted = false
    @State private var showingFavoritesPopover = false
    @State private var showingSaveWorkspaceSheet = false
    @State private var newWorkspaceName = ""

    @Environment(\.controlActiveState) private var controlActiveState

    private static let favoriteRowHeight: CGFloat = 28
    private static let favoriteRowSpacing: CGFloat = 2
    private static let favoriteRowPitch: CGFloat = favoriteRowHeight + favoriteRowSpacing
    private static let magneticSpring = Animation.spring(duration: 0.28, bounce: 0.24)

    private var trashURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").standardizedFileURL
    }

    private var iCloudDriveURL: URL? {
        let url = BrowserLocation.iCloudDriveURL
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private var favoriteItems: [SidebarFavoriteItem] {
        settings.favoritePaths.compactMap { path in
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let info = Self.favoriteAppearance(for: url)
            return SidebarFavoriteItem(id: url.path, title: info.title, systemImage: info.icon, url: url)
        }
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
            get: {
                let loc = tabManager.activeTab.location
                switch loc {
                case .directory(let url):
                    return .directory(url.standardizedFileURL)
                case .tag(let tag):
                    return .tag(tag)
                case .archive:
                    return nil
                }
            },
            set: { newLocation in
                guard let newLocation else { return }
                tabManager.activeTab.navigate(to: newLocation)
            }
        )
    }

    var body: some View {
        List(selection: selectionBinding) {
            Section {
                favoritesCardStack
                    .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                // Dedicated drop zone to add any folder straight into Favorites
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(isFavoriteAddTargeted ? Color.accentColor : .secondary)
                    Text(isFavoriteAddTargeted ? "松开以添加到个人收藏" : "拖入文件夹添加收藏")
                        .font(.system(size: 11))
                        .foregroundStyle(isFavoriteAddTargeted ? Color.accentColor : .secondary)
                    Spacer()
                }
                .padding(.vertical, 3)
                .padding(.horizontal, 4)
                .modifier(DropTargetHighlight(isTargeted: isFavoriteAddTargeted))
                .contentShape(Rectangle())
                .onDrop(of: [.fileURL], isTargeted: $isFavoriteAddTargeted) { providers in
                    handleAddFavoriteDrop(providers: providers)
                }
            } header: {
                HStack {
                    Text("个人收藏")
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
                }
                .contentShape(Rectangle())
                .onDrop(of: [.fileURL], isTargeted: $isFavoriteAddTargeted) { providers in
                    handleAddFavoriteDrop(providers: providers)
                }
            }

            // Saved Workspaces Section
            Section {
                if settings.workspaces.isEmpty {
                    sidebarActionButton(title: "保存当前布局为工作区…", systemImage: "rectangle.3.group", tint: .secondary) {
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

            // Quick Tools Shortcuts (full-row hit targets + bubble window launch anchors)
            Section("工作台") {
                sidebarActionButton(title: "闪电搜索", systemImage: "bolt.circle") {
                    onOpenLightningSearch(BubbleToolPanelController.sidebarAnchorPoint())
                }

                sidebarActionButton(title: "桌面收纳", systemImage: "square.grid.3x3.topleft.filled") {
                    onOpenDesktopOrganizer(BubbleToolPanelController.sidebarAnchorPoint())
                }

                sidebarActionButton(title: "文件浮窗与暂存", systemImage: "tray.2") {
                    onToggleFloatingShelf()
                }

                sidebarActionButton(title: "连接网络位置", systemImage: "externaldrive.connected.to.line.below") {
                    onOpenNetworkConnect(BubbleToolPanelController.sidebarAnchorPoint())
                }
            }

            // Optional manually added shortcut folders (only shown when non-empty; Full Disk Access covers normal browsing)
            if !scopeManager.authorizedFolders.isEmpty {
                Section {
                    ForEach(scopeManager.authorizedFolders) { folder in
                        authorizedFolderRow(folder)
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
                    Label("iCloud 云盘", systemImage: "icloud")
                        .lineLimit(1)
                        .tag(BrowserLocation.directory(iCloudURL))
                        .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == iCloudURL.path))
                        .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: iCloudURL.path)) { providers in
                            handleDrop(providers: providers, to: iCloudURL)
                        }
                        .contextMenu {
                            Button("在新标签页中打开") {
                                onOpenInNewTab(.directory(iCloudURL))
                            }
                            Button("在访达中显示") {
                                FileOperations.revealInFinder([iCloudURL])
                            }
                            Button("拷贝路径") {
                                FileClipboard.shared.copyText(iCloudURL.path)
                            }
                        }
                }

                ForEach(volumesObserver.volumes) { volume in
                    HStack(spacing: 6) {
                        Label(
                            volume.name,
                            systemImage: volume.systemImage
                        )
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
                    .tag(BrowserLocation.directory(volume.url))
                    .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == volume.url.path))
                    .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: volume.url.path)) { providers in
                        handleDrop(providers: providers, to: volume.url)
                    }
                    .contextMenu {
                        Button("在新标签页中打开") {
                            onOpenInNewTab(.directory(volume.url))
                        }
                        Button("在访达中显示") {
                            FileOperations.revealInFinder([volume.url])
                        }
                        if volume.canEject {
                            Divider()
                            Button("推出“\(volume.name)”") {
                                ejectVolume(volume)
                            }
                        }
                    }
                }

                // Trash target: click to browse Trash, drop files/folders directly to move to Trash
                Label("废纸篓", systemImage: "trash")
                    .lineLimit(1)
                    .tag(BrowserLocation.directory(trashURL))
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
                        Button("在新标签页中打开") {
                            onOpenInNewTab(.directory(trashURL))
                        }
                        Button("在访达中显示") {
                            FileOperations.revealInFinder([trashURL])
                        }
                    }
            }

            Section("标签") {
                ForEach(FinderTag.allCases) { tag in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(tag.color)
                            .frame(width: 9, height: 9)
                            .overlay(
                                Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5)
                            )
                        Text(tag.displayName)
                            .lineLimit(1)
                    }
                    .tag(BrowserLocation.tag(tag))
                    .contextMenu {
                        Button("在新标签页中打开") {
                            onOpenInNewTab(.tag(tag))
                        }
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
        .sheet(isPresented: $showingSaveWorkspaceSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("保存工作区")
                    .font(.headline)
                Text("将保存当前 \(tabManager.tabs.count) 个标签页、分组及「\(tabManager.splitLayout.title)」分屏布局。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("工作区名称（如：设计整理、开发工作）", text: $newWorkspaceName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { showingSaveWorkspaceSheet = false }
                        .filoGlassButton()
                    Button("保存") {
                        _ = tabManager.saveCurrentWorkspace(name: newWorkspaceName)
                        showingSaveWorkspaceSheet = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .filoGlassButton(prominent: true)
                }
            }
            .padding(18)
            .frame(width: 340)
        }
    }

    @ViewBuilder
    private func sidebarActionButton(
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
    }

    private func handleAddFavoriteDrop(providers: [NSItemProvider]) -> Bool {
        loadFileURLs(from: providers) { urls in
            var addedNames: [String] = []
            Task { @MainActor in
                for url in urls {
                    if settings.addFavorite(url: url) {
                        addedNames.append(FileManager.default.displayName(atPath: url.path))
                    }
                }
                if !addedNames.isEmpty {
                    onFavoritesChanged(addedNames.count == 1
                        ? "已将「\(addedNames[0])」添加到个人收藏"
                        : "已添加 \(addedNames.count) 个文件夹到个人收藏")
                }
            }
        }
        return !providers.isEmpty
    }

    @ViewBuilder
    private var favoritesCardStack: some View {
        let items = favoriteItems
        let count = items.count
        let totalHeight = count == 0
            ? 0
            : CGFloat(count) * Self.favoriteRowHeight + CGFloat(max(0, count - 1)) * Self.favoriteRowSpacing
        let maxY = CGFloat(max(0, count - 1)) * Self.favoriteRowPitch
        let isKeyWindow = controlActiveState == .key

        ZStack(alignment: .topLeading) {
            // Magnetic drop slot indicator while dragging a favorite card.
            if draggingFavoriteID != nil, let target = dragTargetIndex {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                Color.accentColor.opacity(0.38),
                                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                            )
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.favoriteRowHeight)
                    .offset(y: CGFloat(target) * Self.favoriteRowPitch)
                    .animation(Self.magneticSpring, value: target)
                    .transition(.opacity)
            }

            ForEach(Array(items.enumerated()), id: \.element.id) { index, fav in
                let isDragging = draggingFavoriteID == fav.id
                let isSettling = settlingFavoriteID == fav.id
                let isSelected = selectionBinding.wrappedValue == .directory(fav.url)
                let isHovered = hoveredFavoriteID == fav.id && draggingFavoriteID == nil
                let visualY: CGFloat = {
                    if isDragging, let start = dragStartIndex {
                        let rawY = min(max(-4, CGFloat(start) * Self.favoriteRowPitch + dragTranslationY), maxY + 4)
                        let snappedSlot = min(max(0, Int((rawY / Self.favoriteRowPitch).rounded())), max(0, count - 1))
                        let slotY = CGFloat(snappedSlot) * Self.favoriteRowPitch
                        return rawY + (slotY - rawY) * 0.24
                    }
                    let slot = displacedFavoriteSlot(for: index)
                    let base = CGFloat(slot) * Self.favoriteRowPitch
                    return isSettling ? base + settlingOffsetY : base
                }()

                favoriteCardRow(
                    fav: fav,
                    isSelected: isSelected,
                    isKeyWindow: isKeyWindow,
                    isHovered: isHovered,
                    isDragging: isDragging,
                    isSettling: isSettling
                )
                .offset(y: visualY)
                .zIndex(isDragging ? 100 : (isSettling ? 50 : 1))
                .onHover { hovering in
                    if hovering {
                        hoveredFavoriteID = fav.id
                    } else if hoveredFavoriteID == fav.id {
                        hoveredFavoriteID = nil
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: totalHeight, alignment: .topLeading)
        .overlay {
            if count > 0 {
                FavoritesDragOverlay(
                    itemCount: count,
                    rowPitch: Self.favoriteRowPitch,
                    onClick: { idx in
                        guard idx >= 0 && idx < items.count else { return }
                        selectionBinding.wrappedValue = .directory(items[idx].url)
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
                        let rawY = min(max(-4, CGFloat(start) * Self.favoriteRowPitch + dy), maxY + 4)
                        let nextTarget = min(max(0, Int((rawY / Self.favoriteRowPitch).rounded())), max(0, count - 1))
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
                        let rawY = min(max(-4, CGFloat(start) * Self.favoriteRowPitch + dy), maxY + 4)
                        let snappedY = CGFloat(target) * Self.favoriteRowPitch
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
                    }
                )
            }
        }
        .onChange(of: items.map(\.id)) { _, ids in
            if let draggingFavoriteID, !ids.contains(draggingFavoriteID) {
                resetFavoriteDragState()
            }
        }
    }

    private func displacedFavoriteSlot(for index: Int) -> Int {
        guard let start = dragStartIndex, let target = dragTargetIndex else {
            return index
        }
        if target > start, index > start, index <= target {
            return index - 1
        }
        if target < start, index >= target, index < start {
            return index + 1
        }
        return index
    }

    private func resetFavoriteDragState() {
        draggingFavoriteID = nil
        dragStartIndex = nil
        dragTargetIndex = nil
        dragTranslationY = 0
    }

    @ViewBuilder
    private func favoriteCardRow(
        fav: SidebarFavoriteItem,
        isSelected: Bool,
        isKeyWindow: Bool,
        isHovered: Bool,
        isDragging: Bool,
        isSettling: Bool
    ) -> some View {
        let iconColor: Color = (isSelected && isKeyWindow) ? .white : .accentColor
        let textColor: Color = (isSelected && isKeyWindow) ? .white : .primary
        let location = BrowserLocation.directory(fav.url)

        HStack(spacing: 8) {
            Image(systemName: fav.systemImage)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(iconColor)
                .frame(width: 18, alignment: .center)
            Text(fav.title)
                .font(.system(size: 13))
                .foregroundStyle(textColor)
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.favoriteRowHeight)
        .background {
            if isDragging || isSettling {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.thinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(isDragging ? 0.55 : 0.25), lineWidth: 0.9)
                    )
            } else if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isKeyWindow ? Color.accentColor : Color.primary.opacity(0.11))
            } else if isHovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            }
        }
        .scaleEffect(isDragging ? 1.03 : 1.0)
        .shadow(
            color: Color.black.opacity(isDragging ? 0.22 : (isSettling ? 0.10 : 0)),
            radius: isDragging ? 9 : 4,
            y: isDragging ? 4 : 1.5
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == fav.url.path))
        .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: fav.url.path)) { providers in
            handleDrop(providers: providers, to: fav.url)
        }
        .contextMenu {
            Button("在新标签页中打开") {
                onOpenInNewTab(location)
            }
            Button("在访达中显示") {
                FileOperations.revealInFinder([fav.url])
            }
            Button("拷贝路径") {
                FileClipboard.shared.copyText(fav.url.path)
            }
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
            HStack(spacing: 6) {
                Label(folder.displayName, systemImage: folder.isSecurityScoped ? "lock.open.doc" : "folder.badge.person.crop")
                    .symbolRenderingMode(.hierarchical)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if isUnavailable {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
            }
            .tag(BrowserLocation.directory(resolved))
            .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == resolved.path))
            .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: resolved.path)) { providers in
                handleDrop(providers: providers, to: resolved)
            }
            .contextMenu {
                Button("在新标签页中打开") {
                    onOpenInNewTab(.directory(resolved))
                }
                Button("在访达中显示") {
                    FileOperations.revealInFinder([resolved])
                }
                Button("拷贝路径") {
                    FileClipboard.shared.copyText(resolved.path)
                }
                Divider()
                Button("移除授权", role: .destructive) {
                    scopeManager.removeAuthorization(id: folder.id)
                }
            }
        } else {
            HStack(spacing: 6) {
                Label(folder.displayName, systemImage: "folder.badge.questionmark")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            .contextMenu {
                Button("重新授权…") {
                    onRequestAuthorizeFolder()
                }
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

        // Move any tab viewing this volume back home so directory watchers/handles are released before unmount.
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

private struct DropTargetHighlight: ViewModifier {
    let isTargeted: Bool

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isTargeted ? Color.accentColor.opacity(0.22) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isTargeted ? Color.accentColor.opacity(0.75) : Color.clear, lineWidth: 1)
            )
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

/// AppKit event-tracking overlay so vertical magnetic card dragging works smoothly inside SwiftUI `List(.sidebar)`
/// without AppKit's `NSTableView` intercepting `mouseDown` / `leftMouseDragged`.
/// Hover, right-click context menus, and external `.fileURL` drops pass straight through to the SwiftUI cards below.
private struct FavoritesDragOverlay: NSViewRepresentable {
    let itemCount: Int
    let rowPitch: CGFloat
    let onClick: (Int) -> Void
    let onDragBegan: (Int) -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: (CGFloat) -> Void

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
        view.rowPitch = rowPitch
        view.onClick = onClick
        view.onDragBegan = onDragBegan
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
    }

    final class DragTrackingView: NSView {
        var itemCount: Int = 0
        var rowPitch: CGFloat = 30
        var onClick: ((Int) -> Void)?
        var onDragBegan: ((Int) -> Void)?
        var onDragChanged: ((CGFloat) -> Void)?
        var onDragEnded: ((CGFloat) -> Void)?

        override var isFlipped: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
                        self.onDragEnded?(dy)
                    } else {
                        self.onClick?(startIndex)
                    }
                    stop.pointee = true
                    return
                }

                if !didDrag && abs(dy) >= 4 {
                    didDrag = true
                    self.onDragBegan?(startIndex)
                }
                if didDrag {
                    self.onDragChanged?(dy)
                }
            }
        }
    }
}
