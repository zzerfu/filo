import AppKit
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarVolumeItem: Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL
    let isRemovable: Bool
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
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? [URL(fileURLWithPath: "/")]

        volumes = urls.map { url in
            let vals = try? url.resourceValues(forKeys: Set(keys))
            let name = vals?.volumeName ?? FileManager.default.displayName(atPath: url.path)
            let removable = (vals?.volumeIsRemovable ?? false) || (vals?.volumeIsEjectable ?? false)
            return SidebarVolumeItem(
                id: url.standardizedFileURL.path,
                name: name,
                url: url.standardizedFileURL,
                isRemovable: removable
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
    @State private var isFavoriteAddTargeted = false
    @State private var showingFavoritesPopover = false
    @State private var showingSaveWorkspaceSheet = false
    @State private var newWorkspaceName = ""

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
                ForEach(favoriteItems) { fav in
                    sidebarRow(
                        title: fav.title,
                        systemImage: fav.systemImage,
                        url: fav.url,
                        location: .directory(fav.url)
                    )
                }
                .onMove { source, destination in
                    settings.moveFavorites(
                        visiblePaths: favoriteItems.map(\.url.path),
                        fromOffsets: source,
                        toOffset: destination
                    )
                }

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
                            systemImage: volume.isRemovable ? "externaldrive" : "internaldrive"
                        )
                        .lineLimit(1)
                        Spacer(minLength: 4)
                        if volume.isRemovable {
                            Button {
                                try? NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
                            } label: {
                                Image(systemName: "eject")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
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
    private func sidebarRow(
        title: String,
        systemImage: String,
        url: URL,
        location: BrowserLocation
    ) -> some View {
        Label(title, systemImage: systemImage)
            .lineLimit(1)
            .tag(location)
            .modifier(DropTargetHighlight(isTargeted: hoveredDropTarget == url.path))
            .onDrop(of: [.fileURL], isTargeted: dropTargetBinding(for: url.path)) { providers in
                handleDrop(providers: providers, to: url)
            }
            .contextMenu {
                Button("在新标签页中打开") {
                    onOpenInNewTab(location)
                }
                Button("在访达中显示") {
                    FileOperations.revealInFinder([url])
                }
                Button("拷贝路径") {
                    FileClipboard.shared.copyText(url.path)
                }
                Divider()
                Button("从个人收藏中移除", role: .destructive) {
                    settings.removeFavorite(path: url.path)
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
