import Foundation

public struct FavoriteInsertResult: Equatable, Sendable {
    public let addedNames: [String]
    public let movedNames: [String]

    public init(addedNames: [String], movedNames: [String]) {
        self.addedNames = addedNames
        self.movedNames = movedNames
    }
}

public struct CodableTabSnapshot: Codable, Hashable, Sendable {
    public let location: BrowserLocation
    public let groupID: UUID?

    public init(location: BrowserLocation, groupID: UUID? = nil) {
        self.location = location
        self.groupID = groupID
    }
}

public struct CodableRect: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    private let defaults: UserDefaults
    private let keyPrefix = "filo.settings."

    @Published public var viewMode: ViewMode {
        didSet { save(viewMode, for: "viewMode") }
    }

    @Published public var theme: AppTheme {
        didSet { save(theme, for: "theme") }
    }

    @Published public var appearanceMode: AppAppearanceMode {
        didSet { save(appearanceMode, for: "appearanceMode") }
    }

    @Published public var iconSize: Double {
        didSet { defaults.set(iconSize, forKey: keyPrefix + "iconSize") }
    }

    @Published public var sortField: SortField {
        didSet { save(sortField, for: "sortField") }
    }

    @Published public var sortOrder: FileSortOrder {
        didSet { save(sortOrder, for: "sortOrder") }
    }

    @Published public var foldersFirst: Bool {
        didSet { defaults.set(foldersFirst, forKey: keyPrefix + "foldersFirst") }
    }

    @Published public var showHiddenFiles: Bool {
        didSet { defaults.set(showHiddenFiles, forKey: keyPrefix + "showHiddenFiles") }
    }

    @Published public var showPathBar: Bool {
        didSet { defaults.set(showPathBar, forKey: keyPrefix + "showPathBar") }
    }

    @Published public var showStatusBar: Bool {
        didSet { defaults.set(showStatusBar, forKey: keyPrefix + "showStatusBar") }
    }

    @Published public var showTabBar: Bool {
        didSet { defaults.set(showTabBar, forKey: keyPrefix + "showTabBar") }
    }

    @Published public var showPreviewInspector: Bool {
        didSet { defaults.set(showPreviewInspector, forKey: keyPrefix + "showPreviewInspector") }
    }

    @Published public var calculateFolderSizes: Bool {
        didSet { defaults.set(calculateFolderSizes, forKey: keyPrefix + "calculateFolderSizes") }
    }

    @Published public var searchScope: SearchScope {
        didSet { save(searchScope, for: "searchScope") }
    }

    @Published public var restoreTabsOnLaunch: Bool {
        didSet { defaults.set(restoreTabsOnLaunch, forKey: keyPrefix + "restoreTabsOnLaunch") }
    }

    // Persistence-only session state (never observed by SwiftUI views; keeping them un-@Published
    // prevents tab switches and window resizes from broadcasting full-window objectWillChange).
    public var savedTabs: [CodableTabSnapshot] {
        didSet { save(savedTabs, for: "savedTabs") }
    }

    public var selectedTabIndex: Int {
        didSet { defaults.set(selectedTabIndex, forKey: keyPrefix + "selectedTabIndex") }
    }

    public var windowFrame: CodableRect? {
        didSet {
            if let windowFrame {
                save(windowFrame, for: "windowFrame")
            } else {
                defaults.removeObject(forKey: keyPrefix + "windowFrame")
            }
        }
    }

    // MARK: - Workspaces, Groups, Favorites, Split Layout

    @Published public var tabGroups: [TabGroup] {
        didSet { save(tabGroups, for: "tabGroups") }
    }

    @Published public var favoritePaths: [String] {
        didSet { save(favoritePaths, for: "favoritePaths") }
    }

    @Published public var workspaces: [WorkspaceSnapshot] {
        didSet { save(workspaces, for: "workspaces") }
    }

    @Published public var splitLayout: SplitLayout {
        didSet { save(splitLayout, for: "splitLayout") }
    }

    // MARK: - Floating Shelf, Transit & Shortcuts

    @Published public var floatingShelfEnabled: Bool {
        didSet { defaults.set(floatingShelfEnabled, forKey: keyPrefix + "floatingShelfEnabled") }
    }

    @Published public var floatingEdge: FloatingEdge {
        didSet { save(floatingEdge, for: "floatingEdge") }
    }

    @Published public var showMenuBarIcon: Bool {
        didSet { defaults.set(showMenuBarIcon, forKey: keyPrefix + "showMenuBarIcon") }
    }

    @Published public var globalSearchShortcut: GlobalSearchShortcut {
        didSet { save(globalSearchShortcut, for: "globalSearchShortcut") }
    }

    @Published public var transitPaths: [String] {
        didSet { save(transitPaths, for: "transitPaths") }
    }

    @Published public var transitLocked: Bool {
        didSet { defaults.set(transitLocked, forKey: keyPrefix + "transitLocked") }
    }

    // MARK: - Context Menu Customization, Desktop Bins & Network Servers

    @Published public var contextMenuOrder: [ContextMenuActionID] {
        didSet { save(contextMenuOrder, for: "contextMenuOrder") }
    }

    @Published public var hiddenContextMenuActions: Set<ContextMenuActionID> {
        didSet { save(Array(hiddenContextMenuActions), for: "hiddenContextMenuActions") }
    }

    @Published public var desktopCustomBins: [DesktopCustomBin] {
        didSet { save(desktopCustomBins, for: "desktopCustomBins") }
    }

    @Published public var savedServers: [NetworkServerBookmark] {
        didSet { save(savedServers, for: "savedServers") }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let prefix = "filo.settings."

        self.viewMode = Self.load(ViewMode.self, key: prefix + "viewMode", from: defaults) ?? .list
        self.theme = Self.load(AppTheme.self, key: prefix + "theme", from: defaults) ?? .duoGit
        self.appearanceMode = Self.load(AppAppearanceMode.self, key: prefix + "appearanceMode", from: defaults) ?? .system
        let storedIconSize = defaults.object(forKey: prefix + "iconSize") as? Double ?? 80.0
        self.iconSize = min(max(storedIconSize, 48.0), 128.0)
        self.sortField = Self.load(SortField.self, key: prefix + "sortField", from: defaults) ?? .name
        self.sortOrder = Self.load(FileSortOrder.self, key: prefix + "sortOrder", from: defaults) ?? .ascending
        self.foldersFirst = defaults.object(forKey: prefix + "foldersFirst") as? Bool ?? true
        self.showHiddenFiles = defaults.object(forKey: prefix + "showHiddenFiles") as? Bool ?? false
        self.showPathBar = defaults.object(forKey: prefix + "showPathBar") as? Bool ?? true
        self.showStatusBar = defaults.object(forKey: prefix + "showStatusBar") as? Bool ?? true
        self.showTabBar = defaults.object(forKey: prefix + "showTabBar") as? Bool ?? true
        self.showPreviewInspector = defaults.object(forKey: prefix + "showPreviewInspector") as? Bool ?? true
        self.calculateFolderSizes = defaults.object(forKey: prefix + "calculateFolderSizes") as? Bool ?? true
        self.searchScope = Self.load(SearchScope.self, key: prefix + "searchScope", from: defaults) ?? .currentFolder
        self.restoreTabsOnLaunch = defaults.object(forKey: prefix + "restoreTabsOnLaunch") as? Bool ?? true
        self.savedTabs = Self.load([CodableTabSnapshot].self, key: prefix + "savedTabs", from: defaults) ?? []
        self.selectedTabIndex = defaults.integer(forKey: prefix + "selectedTabIndex")
        self.windowFrame = Self.load(CodableRect.self, key: prefix + "windowFrame", from: defaults)

        self.tabGroups = Self.load([TabGroup].self, key: prefix + "tabGroups", from: defaults) ?? []
        self.favoritePaths = Self.load([String].self, key: prefix + "favoritePaths", from: defaults) ?? Self.defaultFavoritePaths()
        self.workspaces = Self.load([WorkspaceSnapshot].self, key: prefix + "workspaces", from: defaults) ?? []
        self.splitLayout = Self.load(SplitLayout.self, key: prefix + "splitLayout", from: defaults) ?? .single

        self.floatingShelfEnabled = defaults.object(forKey: prefix + "floatingShelfEnabled") as? Bool ?? true
        self.floatingEdge = Self.load(FloatingEdge.self, key: prefix + "floatingEdge", from: defaults) ?? .topNotch
        self.showMenuBarIcon = defaults.object(forKey: prefix + "showMenuBarIcon") as? Bool ?? true
        self.globalSearchShortcut = Self.load(GlobalSearchShortcut.self, key: prefix + "globalSearchShortcut", from: defaults) ?? .optionSpace
        self.transitPaths = Self.load([String].self, key: prefix + "transitPaths", from: defaults) ?? []
        self.transitLocked = defaults.object(forKey: prefix + "transitLocked") as? Bool ?? false

        // Decode via raw strings so removed action IDs (e.g. legacy imageTools/pdfTools) don't wipe user ordering.
        let loadedOrder: [ContextMenuActionID]
        if let rawOrder = Self.load([String].self, key: prefix + "contextMenuOrder", from: defaults) {
            loadedOrder = rawOrder.compactMap(ContextMenuActionID.init(rawValue:))
        } else {
            loadedOrder = ContextMenuActionID.defaultOrder
        }
        // Ensure any newly introduced actions appear in the order list.
        let missing = ContextMenuActionID.defaultOrder.filter { !loadedOrder.contains($0) }
        self.contextMenuOrder = loadedOrder.isEmpty ? ContextMenuActionID.defaultOrder : (loadedOrder + missing)
        let hiddenRaw = Self.load([String].self, key: prefix + "hiddenContextMenuActions", from: defaults) ?? []
        self.hiddenContextMenuActions = Set(hiddenRaw.compactMap(ContextMenuActionID.init(rawValue:)))
        self.desktopCustomBins = Self.load([DesktopCustomBin].self, key: prefix + "desktopCustomBins", from: defaults) ?? []
        self.savedServers = Self.load([NetworkServerBookmark].self, key: prefix + "savedServers", from: defaults) ?? []
    }

    public func toggleSort(for field: SortField) {
        if sortField == field {
            var next = sortOrder
            next.toggle()
            sortOrder = next
        } else {
            sortField = field
            sortOrder = (field == .dateModified || field == .dateCreated || field == .size) ? .descending : .ascending
        }
    }

    @discardableResult
    public func addFavorite(url: URL) -> Bool {
        let clean = url.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: clean.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        guard !favoritePaths.contains(clean.path) else { return false }
        favoritePaths.append(clean.path)
        return true
    }

    /// Inserts dragged folders into `favoritePaths` at an exact visible slot index (moving any
    /// already-favorited folders to that slot) while preserving non-existent/unmounted tail entries.
    @discardableResult
    public func insertFavorites(
        urls: [URL],
        atVisibleIndex visibleIndex: Int,
        visiblePaths: [String]
    ) -> FavoriteInsertResult {
        let fm = FileManager.default
        var validPaths: [String] = []
        var seen = Set<String>()
        for url in urls {
            let clean = url.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: clean.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if seen.insert(clean.path).inserted {
                validPaths.append(clean.path)
            }
        }
        guard !validPaths.isEmpty else {
            return FavoriteInsertResult(addedNames: [], movedNames: [])
        }

        let existingSet = Set(favoritePaths)
        var reordered = visiblePaths
        var adjustedIndex = min(max(0, visibleIndex), reordered.count)
        var addedNames: [String] = []
        var movedNames: [String] = []

        for path in validPaths {
            let displayName = fm.displayName(atPath: path)
            if let existingVisibleIdx = reordered.firstIndex(of: path) {
                reordered.remove(at: existingVisibleIdx)
                if existingVisibleIdx < adjustedIndex {
                    adjustedIndex -= 1
                }
                movedNames.append(displayName)
            } else if existingSet.contains(path) {
                movedNames.append(displayName)
            } else {
                addedNames.append(displayName)
            }
        }

        reordered.insert(contentsOf: validPaths, at: min(max(0, adjustedIndex), reordered.count))
        let visibleSet = Set(reordered)
        let missingTail = favoritePaths.filter { !visibleSet.contains($0) }
        let updated = reordered + missingTail
        if favoritePaths != updated {
            favoritePaths = updated
        }
        return FavoriteInsertResult(addedNames: addedNames, movedNames: movedNames)
    }

    public func removeFavorite(path: String) {
        let clean = URL(fileURLWithPath: path).standardizedFileURL.path
        favoritePaths.removeAll { $0 == clean }
    }

    /// Reorders `favoritePaths` according to a drag move performed on the visible subset of items.
    public func moveFavorites(visiblePaths: [String], fromOffsets: IndexSet, toOffset: Int) {
        guard !visiblePaths.isEmpty, !fromOffsets.isEmpty else { return }
        var reordered = visiblePaths
        let moving = fromOffsets.sorted().map { reordered[$0] }
        for index in fromOffsets.sorted(by: >) {
            reordered.remove(at: index)
        }
        let adjustedTarget = min(
            max(0, toOffset - fromOffsets.filter { $0 < toOffset }.count),
            reordered.count
        )
        reordered.insert(contentsOf: moving, at: adjustedTarget)

        let visibleSet = Set(reordered)
        var missingTail = favoritePaths.filter { !visibleSet.contains($0) }
        if favoritePaths != reordered + missingTail {
            favoritePaths = reordered + missingTail
        }
        missingTail.removeAll()
    }

    public func resetFavoritesToDefaults() {
        favoritePaths = Self.defaultFavoritePaths()
    }

    public static func defaultFavoritePaths() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let fm = FileManager.default
        let candidates = [
            home.appendingPathComponent("Desktop"),
            home.appendingPathComponent("Downloads"),
            home.appendingPathComponent("Documents"),
            home.appendingPathComponent("Pictures"),
            home.appendingPathComponent("Movies"),
            home.appendingPathComponent("Music"),
            URL(fileURLWithPath: "/Applications"),
            home
        ]
        return candidates
            .filter { fm.fileExists(atPath: $0.path) }
            .map { $0.standardizedFileURL.path }
    }

    public func isContextActionVisible(_ action: ContextMenuActionID) -> Bool {
        !hiddenContextMenuActions.contains(action)
    }

    public func resetContextMenuOrder() {
        contextMenuOrder = ContextMenuActionID.defaultOrder
        hiddenContextMenuActions = []
    }

    public func resetPreferences() {
        viewMode = .list
        theme = .duoGit
        appearanceMode = .system
        iconSize = 80
        sortField = .name
        sortOrder = .ascending
        foldersFirst = true
        showHiddenFiles = false
        showPathBar = true
        showStatusBar = true
        showTabBar = true
        showPreviewInspector = true
        calculateFolderSizes = true
        searchScope = .currentFolder
        restoreTabsOnLaunch = true
        splitLayout = .single
        floatingShelfEnabled = true
        floatingEdge = .topNotch
        showMenuBarIcon = true
        globalSearchShortcut = .optionSpace
        resetContextMenuOrder()
    }

    private func save<T: Encodable>(_ value: T, for name: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: keyPrefix + name)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String, from defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
