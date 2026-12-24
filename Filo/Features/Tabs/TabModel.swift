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

    @Published public var items: [FileItem] = []
    @Published public var searchResults: [FileItem] = []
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

    private var directoryMonitor: DirectoryMonitor?
    private var loadTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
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
                if self.location.isDirectory && self.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                    self.reload(preservingSelection: true)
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
        let base = isSearchActive ? searchResults : items
        guard let settings else { return base }
        return FileItem.sort(
            base,
            by: settings.sortField,
            order: settings.sortOrder,
            foldersFirst: settings.foldersFirst
        )
    }

    public var selectedItems: [FileItem] {
        let active = displayedItems
        let idSet = selectedItemIDs
        return active.filter { idSet.contains($0.id) }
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
        reload(preservingSelection: false)
    }

    public func goBack() {
        guard let prev = backStack.popLast() else { return }
        forwardStack.append(location)
        searchQuery = ""
        searchResults = []
        selectedItemIDs.removeAll()
        location = prev
        reload(preservingSelection: false)
    }

    public func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(location)
        searchQuery = ""
        searchResults = []
        selectedItemIDs.removeAll()
        location = next
        reload(preservingSelection: false)
    }

    public func goUp() {
        guard let parent = location.parent else { return }
        navigate(to: parent)
    }

    public func reload(preservingSelection: Bool = true) {
        loadTask?.cancel()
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
            let scopeToken = scopeManager?.beginAccess(to: [url])
            loadTask = Task { [weak self] in
                let result: Result<([FileItem], Int64?), Error> = await Task.detached(priority: .userInitiated) {
                    defer { scopeToken?.endAccess() }
                    do {
                        let list = try FileOperations.listDirectory(url: url, showHidden: showHidden)
                        let capacity = FileOperations.availableCapacity(for: url)
                        return .success((list, capacity))
                    } catch {
                        return .failure(error)
                    }
                }.value

                guard !Task.isCancelled, let self else { return }
                self.isLoading = false
                switch result {
                case .success(let (loaded, capacity)):
                    self.items = loaded
                    self.availableCapacityBytes = capacity
                    let validIDs = Set(loaded.map(\.id))
                    self.selectedItemIDs = previousSelection.intersection(validIDs)
                    self.errorMessage = nil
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
                        return .success(list)
                    } catch {
                        return .failure(error)
                    }
                }.value

                guard !Task.isCancelled, let self else { return }
                self.isLoading = false
                switch result {
                case .success(let loaded):
                    self.items = loaded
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

    public func stopMonitoring() {
        loadTask?.cancel()
        searchTask?.cancel()
        directoryMonitor?.stop()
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
        directoryMonitor?.stop()
    }
}
