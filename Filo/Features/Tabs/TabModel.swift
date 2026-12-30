import FiloCore
import Foundation

public struct ClosedTabRecord: Identifiable, Sendable {
    public let id = UUID()
    public let location: BrowserLocation
    public let index: Int

    public init(location: BrowserLocation, index: Int) {
        self.location = location
        self.index = index
    }
}

@MainActor
public final class BrowserTab: ObservableObject, Identifiable {
    public let id: UUID
    @Published public var location: BrowserLocation
    @Published public var groupID: UUID?
    @Published public var viewModeOverride: ViewMode?
    @Published public var backStack: [BrowserLocation] = []
    @Published public var forwardStack: [BrowserLocation] = []

    @Published public var items: [FileItem] = [] {
        didSet { itemsRevision &+= 1 }
    }
    @Published public var searchResults: [FileItem] = [] {
        didSet { searchRevision &+= 1 }
    }
    @Published public var isSearching: Bool = false
    @Published public var isLoading: Bool = false
    @Published public var errorMessage: String?
    @Published public var archiveNeedsPassword: Bool = false
    @Published public var archivePasswordHint: String?
    @Published public var archiveForceGBK: Bool = false
    @Published public var selectedItemIDs: Set<String> = []
    @Published public var searchQuery: String = ""
    @Published public var searchScope: SearchScope = .currentFolder
    @Published public var pendingRenameID: String?
    @Published public var availableCapacityBytes: Int64?
    /// Built-in installer layout of the mounted DMG this tab is browsing (nil for normal folders).
    /// Kept while the volume stays mounted; cleared once the volume is detached.
    @Published public var dmgLayout: DmgVolumeLayout?
    /// Real-time calculated sizes for visible directories and packages (keyed by standardized path).
    @Published public private(set) var folderSizes: [String: FolderSizeSnapshot] = [:]
    @Published public private(set) var folderSizeRevision: UInt64 = 0

    private struct DisplayedItemsCacheKey: Equatable {
        let isSearch: Bool
        let revision: UInt64
        let sortField: SortField?
        let sortOrder: FileSortOrder?
        let foldersFirst: Bool?
        let sizeSortRevision: UInt64
    }

    private var itemsRevision: UInt64 = 0
    private var searchRevision: UInt64 = 0
    private var sizeSortRevision: UInt64 = 0
    private var cachedDisplayedKey: DisplayedItemsCacheKey?
    private var cachedDisplayedItems: [FileItem] = []

    /// Monotonic token covering both raw content and current sort criteria, enabling O(1) reload checks in AppKit views.
    public var displayRevisionToken: Int {
        var hasher = Hasher()
        let activeSearch = isSearchActive
        hasher.combine(activeSearch)
        hasher.combine(activeSearch ? searchRevision : itemsRevision)
        hasher.combine(settings?.sortField)
        hasher.combine(settings?.sortOrder)
        hasher.combine(settings?.foldersFirst)
        if settings?.sortField == .size {
            hasher.combine(sizeSortRevision)
        }
        return hasher.finalize()
    }

    private var directoryMonitor: DirectoryMonitor?
    private var loadTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var pendingSizeResortTask: Task<Void, Never>?
    private let sizeBatchToken = UUID()
    private weak var settings: AppSettings?
    private weak var scopeManager: SecurityScopeManager?

    public init(
        id: UUID = UUID(),
        location: BrowserLocation,
        groupID: UUID? = nil,
        settings: AppSettings,
        scopeManager: SecurityScopeManager
    ) {
        self.id = id
        self.location = location
        self.groupID = groupID
        self.settings = settings
        self.scopeManager = scopeManager
        self.searchScope = settings.searchScope
        self.directoryMonitor = DirectoryMonitor { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .directory(let dirURL) = self.location {
                    FolderSizeService.shared.invalidate(ancestorsOf: [dirURL])
                    if self.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                        self.reload(preservingSelection: true)
                    }
                }
            }
        }
    }

    public var title: String {
        location.displayName
    }

    public var canGoBack: Bool {
        !backStack.isEmpty
    }

    public var canGoForward: Bool {
        !forwardStack.isEmpty
    }

    public var canGoUp: Bool {
        location.parent != nil
    }

    public var isSearchActive: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var displayedItems: [FileItem] {
        let activeSearch = isSearchActive
        let sortField = settings?.sortField
        let key = DisplayedItemsCacheKey(
            isSearch: activeSearch,
            revision: activeSearch ? searchRevision : itemsRevision,
            sortField: sortField,
            sortOrder: settings?.sortOrder,
            foldersFirst: settings?.foldersFirst,
            sizeSortRevision: sortField == .size ? sizeSortRevision : 0
        )
        if cachedDisplayedKey == key {
            return cachedDisplayedItems
        }
        let base = activeSearch ? searchResults : items
        let sorted: [FileItem]
        if let settings {
            let sizesMap = folderSizes
            sorted = FileItem.sort(
                base,
                by: settings.sortField,
                order: settings.sortOrder,
                foldersFirst: settings.foldersFirst,
                sizeOverride: settings.sortField == .size ? { item in
                    guard item.isDirectory, let url = item.url else { return nil }
                    return sizesMap[url.standardizedFileURL.path]?.sizeBytes
                } : nil
            )
        } else {
            sorted = base
        }
        cachedDisplayedKey = key
        cachedDisplayedItems = sorted
        return sorted
    }

    public var selectedItems: [FileItem] {
        let idSet = selectedItemIDs
        guard !idSet.isEmpty else { return [] }
        return displayedItems.filter { idSet.contains($0.id) }
    }

    public func navigate(to newLocation: BrowserLocation, recordHistory: Bool = true) {
        if newLocation != location {
            if recordHistory {
                backStack.append(location)
                forwardStack.removeAll()
            }
            items = []
        }
        searchQuery = ""
        searchResults = []
        isSearching = false
        searchTask?.cancel()
        selectedItemIDs.removeAll()
        pendingRenameID = nil
        location = newLocation
        pruneDmgLayout()
        reload(preservingSelection: false)
    }

    public func goBack() {
        guard let prev = backStack.popLast() else { return }
        forwardStack.append(location)
        searchQuery = ""
        searchResults = []
        selectedItemIDs.removeAll()
        location = prev
        pruneDmgLayout()
        reload(preservingSelection: false)
    }

    public func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(location)
        searchQuery = ""
        searchResults = []
        selectedItemIDs.removeAll()
        location = next
        pruneDmgLayout()
        reload(preservingSelection: false)
    }

    public func goUp() {
        guard let parent = location.parent else { return }
        navigate(to: parent)
    }

    public func reload(preservingSelection: Bool = true) {
        loadTask?.cancel()
        pendingSizeResortTask?.cancel()
        FolderSizeService.shared.cancelBatch(token: sizeBatchToken)
        errorMessage = nil
        let showHidden = settings?.showHiddenFiles ?? false
        let currentLocation = location
        let previousSelection = preservingSelection ? selectedItemIDs : Set<String>()

        switch currentLocation {
        case .directory(let url):
            archiveNeedsPassword = false
            archivePasswordHint = nil
            directoryMonitor?.watch(url: url)
            isLoading = true
            let sortField = settings?.sortField ?? .name
            let sortOrder = settings?.sortOrder ?? .ascending
            let foldersFirst = settings?.foldersFirst ?? true
            let scopeToken = scopeManager?.beginAccess(to: [url])
            loadTask = Task { [weak self] in
                let result: Result<([FileItem], Int64?), Error> = await Task.detached(priority: .userInitiated) {
                    defer { scopeToken?.endAccess() }
                    do {
                        let list = try FileOperations.listDirectory(url: url, showHidden: showHidden)
                        let sorted = FileItem.sort(list, by: sortField, order: sortOrder, foldersFirst: foldersFirst)
                        FileIconCache.shared.prewarm(items: sorted, size: 18, limit: 40)
                        let capacity = FileOperations.availableCapacity(for: url)
                        return .success((sorted, capacity))
                    } catch {
                        return .failure(error)
                    }
                }.value

                guard !Task.isCancelled, let self else { return }
                self.isLoading = false
                switch result {
                case .success(let (loaded, capacity)):
                    self.items = loaded
                    if self.settings?.sortField == sortField,
                       self.settings?.sortOrder == sortOrder,
                       self.settings?.foldersFirst == foldersFirst,
                       sortField != .size {
                        self.cachedDisplayedKey = DisplayedItemsCacheKey(
                            isSearch: false,
                            revision: self.itemsRevision,
                            sortField: sortField,
                            sortOrder: sortOrder,
                            foldersFirst: foldersFirst,
                            sizeSortRevision: 0
                        )
                        self.cachedDisplayedItems = loaded
                    }
                    self.availableCapacityBytes = capacity
                    let validIDs = Set(loaded.map(\.id))
                    self.selectedItemIDs = previousSelection.intersection(validIDs)
                    self.errorMessage = nil
                    self.maybeLoadExternalDmgLayout(for: url)
                    self.refreshFolderSizes()
                case .failure(let error):
                    self.items = []
                    self.errorMessage = error.localizedDescription
                }
            }

        case .archive(let archiveURL, let innerPath):
            directoryMonitor?.stop()
            isLoading = true
            availableCapacityBytes = nil
            archiveForceGBK = ArchiveBackendManager.shared.isForceGBK(for: archiveURL)
            let sortField = settings?.sortField ?? .name
            let sortOrder = settings?.sortOrder ?? .ascending
            let foldersFirst = settings?.foldersFirst ?? true
            let scopeToken = scopeManager?.beginAccess(to: [archiveURL])
            loadTask = Task { [weak self] in
                let result: Result<[FileItem], Error> = await Task.detached(priority: .userInitiated) {
                    defer { scopeToken?.endAccess() }
                    do {
                        let list = try ArchiveBackendManager.shared.listDirectory(
                            archiveURL: archiveURL,
                            innerPath: innerPath,
                            showHidden: showHidden
                        )
                        let sorted = FileItem.sort(list, by: sortField, order: sortOrder, foldersFirst: foldersFirst)
                        FileIconCache.shared.prewarm(items: sorted, size: 18, limit: 40)
                        return .success(sorted)
                    } catch {
                        return .failure(error)
                    }
                }.value

                guard !Task.isCancelled, let self else { return }
                self.isLoading = false
                switch result {
                case .success(let loaded):
                    self.items = loaded
                    self.folderSizes.removeAll()
                    self.folderSizeRevision &+= 1
                    if self.settings?.sortField == sortField,
                       self.settings?.sortOrder == sortOrder,
                       self.settings?.foldersFirst == foldersFirst {
                        self.cachedDisplayedKey = DisplayedItemsCacheKey(
                            isSearch: false,
                            revision: self.itemsRevision,
                            sortField: sortField,
                            sortOrder: sortOrder,
                            foldersFirst: foldersFirst,
                            sizeSortRevision: 0
                        )
                        self.cachedDisplayedItems = loaded
                    }
                    let validIDs = Set(loaded.map(\.id))
                    self.selectedItemIDs = previousSelection.intersection(validIDs)
                    self.errorMessage = nil
                    self.archiveNeedsPassword = false
                    self.archivePasswordHint = nil
                case .failure(let error):
                    self.items = []
                    if case ArchiveBackendError.passwordRequired = error {
                        self.archiveNeedsPassword = true
                        self.archivePasswordHint = nil
                        self.errorMessage = nil
                    } else if case ArchiveBackendError.wrongPassword = error {
                        self.archiveNeedsPassword = true
                        self.archivePasswordHint = "密码不正确，请重新输入"
                        self.errorMessage = nil
                    } else {
                        self.archiveNeedsPassword = false
                        self.archivePasswordHint = nil
                        self.errorMessage = error.localizedDescription
                    }
                }
            }

        case .tag(let tag):
            directoryMonitor?.stop()
            isLoading = true
            availableCapacityBytes = nil
            items = []
            let roots = searchRootsForTags()
            let scopeToken = scopeManager?.beginAccess(to: roots)
            loadTask = Task { [weak self] in
                await Task.detached(priority: .userInitiated) {
                    defer { scopeToken?.endAccess() }
                    FileSearchService.searchByTag(tag: tag, roots: roots) { [weak self] batch in
                        Task { @MainActor [weak self] in
                            guard let self, self.location == currentLocation else { return }
                            let existing = Set(self.items.map(\.id))
                            let fresh = batch.filter { !existing.contains($0.id) }
                            if !fresh.isEmpty {
                                self.items.append(contentsOf: fresh)
                            }
                        }
                    }
                }.value
                guard !Task.isCancelled, let self else { return }
                self.isLoading = false
            }
        }
    }

    public func updateSearch(query: String? = nil, scope: SearchScope? = nil) {
        if let query { searchQuery = query }
        if let scope {
            searchScope = scope
            settings?.searchScope = scope
        }

        searchTask?.cancel()
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }

        isSearching = true
        searchResults = []
        let showHidden = settings?.showHiddenFiles ?? false
        let currentLocation = location
        let activeScope = searchScope

        let authorizedRoots = scopeManager?.authorizedRootURLs ?? []
        let roots: [URL]
        if activeScope == .authorizedFolders {
            if !authorizedRoots.isEmpty {
                roots = authorizedRoots
            } else if let dir = currentLocation.directoryURL {
                roots = [dir]
            } else {
                roots = [FileManager.default.homeDirectoryForCurrentUser]
            }
        } else {
            if let dir = currentLocation.directoryURL {
                roots = [dir]
            } else {
                roots = authorizedRoots.isEmpty ? [FileManager.default.homeDirectoryForCurrentUser] : authorizedRoots
            }
        }

        let searchScopeToken: SecurityScopeManager.ScopeAccessToken?
        if case .archive(let archiveURL, _) = currentLocation, activeScope == .currentFolder {
            searchScopeToken = scopeManager?.beginAccess(to: [archiveURL])
        } else {
            searchScopeToken = scopeManager?.beginAccess(to: roots)
        }

        searchTask = Task { [weak self] in
            defer { searchScopeToken?.endAccess() }
            // Short debounce so fast typing stays fluid
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }

            if case .archive(let archiveURL, let innerPath) = currentLocation,
               activeScope == .currentFolder {
                let archiveHits = await Task.detached(priority: .userInitiated) {
                    (try? FileSearchService.searchArchive(
                        archiveURL: archiveURL,
                        innerRoot: innerPath,
                        query: trimmed,
                        showHidden: showHidden
                    )) ?? []
                }.value
                guard !Task.isCancelled, let self else { return }
                self.searchResults = archiveHits
                self.isSearching = false
                return
            }

            await Task.detached(priority: .userInitiated) {
                FileSearchService.searchDirectories(
                    roots: roots,
                    query: trimmed,
                    showHidden: showHidden
                ) { [weak self] batch in
                    Task { @MainActor [weak self] in
                        guard let self, self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
                        let existing = Set(self.searchResults.map(\.id))
                        let fresh = batch.filter { !existing.contains($0.id) }
                        if !fresh.isEmpty {
                            self.searchResults.append(contentsOf: fresh)
                        }
                    }
                }
            }.value

            guard !Task.isCancelled, let self else { return }
            self.isSearching = false
        }
    }

    public func unlockArchive(password: String) {
        guard case .archive(let archiveURL, _) = location else { return }
        ArchiveBackendManager.shared.setSessionPassword(password, for: archiveURL)
        reload(preservingSelection: false)
    }

    public func toggleArchiveGBK() {
        guard case .archive(let archiveURL, _) = location else { return }
        let next = !ArchiveBackendManager.shared.isForceGBK(for: archiveURL)
        ArchiveBackendManager.shared.setForceGBK(next, for: archiveURL)
        archiveForceGBK = next
        reload(preservingSelection: false)
    }

    public func refreshFolderSizes() {
        pendingSizeResortTask?.cancel()
        let service = FolderSizeService.shared
        service.cancelBatch(token: sizeBatchToken)

        guard settings?.calculateFolderSizes == true else {
            if !folderSizes.isEmpty {
                folderSizes.removeAll()
                folderSizeRevision &+= 1
                if settings?.sortField == .size {
                    sizeSortRevision &+= 1
                }
            }
            return
        }

        let currentItems = isSearchActive ? searchResults : items
        let directoryURLs = currentItems.compactMap { item -> URL? in
            guard item.isDirectory, let url = item.url else { return nil }
            return url.standardizedFileURL
        }
        guard !directoryURLs.isEmpty else {
            if !folderSizes.isEmpty {
                folderSizes.removeAll()
                folderSizeRevision &+= 1
            }
            return
        }

        // Seed synchronously from cache so cached folders appear immediately without flicker.
        var nextSizes: [String: FolderSizeSnapshot] = [:]
        nextSizes.reserveCapacity(directoryURLs.count)
        for url in directoryURLs {
            let path = url.path
            if let cached = service.cachedSize(forPath: path) {
                nextSizes[path] = cached
            }
        }
        folderSizes = nextSizes
        folderSizeRevision &+= 1
        if settings?.sortField == .size && !nextSizes.isEmpty {
            sizeSortRevision &+= 1
        }

        service.scheduleBatch(
            urls: directoryURLs,
            token: sizeBatchToken,
            scopeManager: scopeManager
        ) { [weak self] path, snapshot in
            guard let self else { return }
            self.folderSizes[path] = snapshot
            self.folderSizeRevision &+= 1
            if self.settings?.sortField == .size {
                self.scheduleSizeResort(immediate: !snapshot.isPartial)
            }
        }
    }

    private func scheduleSizeResort(immediate: Bool) {
        pendingSizeResortTask?.cancel()
        let delayNs: UInt64 = immediate ? 160_000_000 : 380_000_000
        pendingSizeResortTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self else { return }
            if self.settings?.sortField == .size {
                self.sizeSortRevision &+= 1
                self.objectWillChange.send()
            }
        }
    }

    public func stopMonitoring() {
        loadTask?.cancel()
        searchTask?.cancel()
        pendingSizeResortTask?.cancel()
        FolderSizeService.shared.cancelBatch(token: sizeBatchToken)
        directoryMonitor?.stop()
    }

    /// Keeps the DMG layout while the volume stays mounted (so Back returns to the styled
    /// installer view); drops it once the volume has been detached.
    private func pruneDmgLayout() {
        guard let layout = dmgLayout else { return }
        if !FileManager.default.fileExists(atPath: layout.volumeRoot.path) {
            dmgLayout = nil
        }
    }

    /// Loads built-in `.DS_Store` installer layout for externally mounted read-only DMGs under `/Volumes/<name>`.
    private func maybeLoadExternalDmgLayout(for url: URL) {
        let clean = url.standardizedFileURL
        let components = clean.pathComponents
        guard components.count == 3, components[0] == "/", components[1] == "Volumes" else {
            return
        }
        if dmgLayout?.volumeRoot.standardizedFileURL.path == clean.path {
            return
        }
        let isFiloMounted = DmgMounter.shared.isMountedByFilo(mountPoint: clean) != nil
        let isReadOnly = (try? clean.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
        guard isFiloMounted || isReadOnly else { return }
        let dsStore = clean.appendingPathComponent(".DS_Store")
        guard FileManager.default.fileExists(atPath: dsStore.path) else { return }

        let scopeToken = scopeManager?.beginAccess(to: [clean])
        Task { [weak self] in
            let layout = await Task.detached(priority: .userInitiated) { () -> DmgVolumeLayout? in
                defer { scopeToken?.endAccess() }
                return DmgVolumeLayout.read(volumeRoot: clean)
            }.value
            guard let self,
                  let layout,
                  self.location.directoryURL?.standardizedFileURL.path == clean.path else {
                return
            }
            self.dmgLayout = layout
            if self.viewModeOverride == nil {
                self.viewModeOverride = .icon
            }
        }
    }

    private func searchRootsForTags() -> [URL] {
        var roots = scopeManager?.authorizedRootURLs ?? []
        if roots.isEmpty {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let fm = FileManager.default
            for name in ["Desktop", "Documents", "Downloads", "Pictures"] {
                let url = home.appendingPathComponent(name)
                if fm.isReadableFile(atPath: url.path) {
                    roots.append(url)
                }
            }
            if roots.isEmpty {
                roots = [home]
            }
        }
        return roots
    }

    deinit {
        loadTask?.cancel()
        searchTask?.cancel()
        pendingSizeResortTask?.cancel()
        directoryMonitor?.stop()
    }
}
