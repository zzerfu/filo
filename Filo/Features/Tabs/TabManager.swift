import Combine
import FiloCore
import Foundation

@MainActor
public final class TabManager: ObservableObject {
    @Published public private(set) var tabs: [BrowserTab] = []
    @Published public var selectedTabID: UUID? {
        didSet {
            syncActivePaneSelection()
            bindActiveTabObserver()
            persistSelectedTabIndex()
        }
    }
    @Published public private(set) var closedTabs: [ClosedTabRecord] = []

    // Multi-pane (12 split layouts)
    @Published public var splitLayout: SplitLayout {
        didSet {
            if settings.splitLayout != splitLayout {
                settings.splitLayout = splitLayout
            }
            ensurePaneTabs(for: splitLayout)
        }
    }
    @Published public var paneTabs: [BrowserTab] = []
    @Published public var activePaneIndex: Int = 0 {
        didSet {
            bindActiveTabObserver()
        }
    }

    public let settings: AppSettings
    public let scopeManager: SecurityScopeManager

    private var tabCancellables: [UUID: AnyCancellable] = [:]
    private var activeTabCancellable: AnyCancellable?

    public init(settings: AppSettings, scopeManager: SecurityScopeManager) {
        self.settings = settings
        self.scopeManager = scopeManager
        self.splitLayout = settings.splitLayout

        if settings.restoreTabsOnLaunch && !settings.savedTabs.isEmpty {
            for snap in settings.savedTabs {
                let valid = Self.validateRestorableLocation(snap.location)
                let tab = BrowserTab(
                    location: valid,
                    groupID: snap.groupID,
                    settings: settings,
                    scopeManager: scopeManager
                )
                tabs.append(tab)
            }
            let clampedIndex = min(max(0, settings.selectedTabIndex), max(0, tabs.count - 1))
            selectedTabID = tabs[clampedIndex].id
        }

        if tabs.isEmpty {
            let initial = Self.defaultInitialLocation(scopeManager: scopeManager)
            let tab = BrowserTab(location: initial, settings: settings, scopeManager: scopeManager)
            tabs = [tab]
            selectedTabID = tab.id
        }

        for tab in tabs {
            observeTab(tab)
            tab.reload(preservingSelection: false)
        }

        ensurePaneTabs(for: splitLayout)
        bindActiveTabObserver()
        persistTabs()
    }

    public var activeTab: BrowserTab {
        if splitLayout != .single, activePaneIndex >= 0, activePaneIndex < paneTabs.count {
            return paneTabs[activePaneIndex]
        }
        return primarySelectedTab
    }

    public var primarySelectedTab: BrowserTab {
        if let selectedTabID, let match = tabs.first(where: { $0.id == selectedTabID }) {
            return match
        }
        if let first = tabs.first {
            return first
        }
        let fallback = BrowserTab(
            location: Self.defaultInitialLocation(scopeManager: scopeManager),
            settings: settings,
            scopeManager: scopeManager
        )
        tabs.append(fallback)
        selectedTabID = fallback.id
        observeTab(fallback)
        bindActiveTabObserver()
        fallback.reload(preservingSelection: false)
        return fallback
    }

    public var canReopenClosedTab: Bool {
        !closedTabs.isEmpty
    }

    // MARK: - Split Panes

    public func activatePane(index: Int) {
        guard index >= 0 && index < paneTabs.count else { return }
        if activePaneIndex != index {
            activePaneIndex = index
        }
        if index == 0, selectedTabID != paneTabs[0].id {
            selectedTabID = paneTabs[0].id
        }
    }

    private func ensurePaneTabs(for layout: SplitLayout) {
        let needed = layout.paneCount
        var updated: [BrowserTab] = []
        let primary = primarySelectedTab
        updated.append(primary)

        // First expand existing open tabs from the top workspace tab bar in order.
        let otherOpenTabs = tabs.filter { $0.id != primary.id }
        for openTab in otherOpenTabs where updated.count < needed {
            updated.append(openTab)
        }

        // If open tabs are fewer than required panes, fill remaining panes with User Home directory.
        let homeURL = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        while updated.count < needed {
            let idx = updated.count
            if idx < paneTabs.count && !updated.contains(where: { $0.id == paneTabs[idx].id }) {
                updated.append(paneTabs[idx])
            } else {
                let paneTab = BrowserTab(
                    location: .directory(homeURL),
                    settings: settings,
                    scopeManager: scopeManager
                )
                paneTab.reload(preservingSelection: false)
                updated.append(paneTab)
            }
        }

        // Stop monitors on removed extra panes (excluding tabs still in top tab bar)
        let tabBarIDs = Set(tabs.map(\.id))
        let keptIDs = Set(updated.map(\.id))
        for old in paneTabs where !keptIDs.contains(old.id) && !tabBarIDs.contains(old.id) {
            old.stopMonitoring()
        }

        paneTabs = updated
        if activePaneIndex >= updated.count {
            activePaneIndex = 0
        }
        bindActiveTabObserver()
    }

    private func syncActivePaneSelection() {
        guard !paneTabs.isEmpty else { return }
        let selected = primarySelectedTab
        if splitLayout != .single, let existingIndex = paneTabs.firstIndex(where: { $0.id == selected.id }) {
            if activePaneIndex != existingIndex {
                activePaneIndex = existingIndex
            }
            return
        }
        if paneTabs[0].id != selected.id {
            paneTabs[0] = selected
        }
        if activePaneIndex != 0 && splitLayout == .single {
            activePaneIndex = 0
        }
    }

    // MARK: - Tabs

    @discardableResult
    public func openNewTab(at location: BrowserLocation? = nil, groupID: UUID? = nil, select: Bool = true) -> BrowserTab {
        let target = location ?? .directory(FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL)
        let tab = BrowserTab(location: target, groupID: groupID, settings: settings, scopeManager: scopeManager)
        tabs.append(tab)
        observeTab(tab)
        if select {
            activePaneIndex = 0
            selectedTabID = tab.id
        }
        tab.reload(preservingSelection: false)
        persistTabs()
        return tab
    }

    public func duplicateTab(id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let source = tabs[index]
        let copy = BrowserTab(
            location: source.location,
            groupID: source.groupID,
            settings: settings,
            scopeManager: scopeManager
        )
        tabs.insert(copy, at: index + 1)
        observeTab(copy)
        activePaneIndex = 0
        selectedTabID = copy.id
        copy.reload(preservingSelection: false)
        persistTabs()
    }

    public func closeTab(id: UUID, recordHistory: Bool = true) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removed = tabs.remove(at: index)
        tabCancellables.removeValue(forKey: removed.id)?.cancel()
        if recordHistory {
            closedTabs.append(ClosedTabRecord(location: removed.location, index: index))
            if closedTabs.count > 20 {
                closedTabs.removeFirst()
            }
        }
        removed.stopMonitoring()

        if selectedTabID == id {
            let newIndex = min(index, tabs.count - 1)
            selectedTabID = tabs[newIndex].id
        }
        persistTabs()
    }

    public func closeOtherTabs(keeping id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        let others = tabs.enumerated().filter { $0.element.id != id }
        for (idx, tab) in others {
            tabCancellables.removeValue(forKey: tab.id)?.cancel()
            closedTabs.append(ClosedTabRecord(location: tab.location, index: idx))
            tab.stopMonitoring()
        }
        if closedTabs.count > 20 {
            closedTabs.removeFirst(closedTabs.count - 20)
        }
        tabs.removeAll { $0.id != id }
        selectedTabID = id
        persistTabs()
    }

    public func reopenLastClosedTab() {
        guard let record = closedTabs.popLast() else { return }
        let tab = BrowserTab(location: Self.validateRestorableLocation(record.location), settings: settings, scopeManager: scopeManager)
        let insertAt = min(max(0, record.index), tabs.count)
        tabs.insert(tab, at: insertAt)
        observeTab(tab)
        activePaneIndex = 0
        selectedTabID = tab.id
        tab.reload(preservingSelection: false)
        persistTabs()
    }

    public func selectTab(id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        guard selectedTabID != id || activePaneIndex != 0 else { return }
        if activePaneIndex != 0 {
            activePaneIndex = 0
        }
        if selectedTabID != id {
            selectedTabID = id
        }
    }

    public func selectPreviousTab() {
        guard let index = tabs.firstIndex(where: { $0.id == primarySelectedTab.id }), tabs.count > 1 else { return }
        let prev = (index - 1 + tabs.count) % tabs.count
        activePaneIndex = 0
        selectedTabID = tabs[prev].id
    }

    public func selectNextTab() {
        guard let index = tabs.firstIndex(where: { $0.id == primarySelectedTab.id }), tabs.count > 1 else { return }
        let next = (index + 1) % tabs.count
        activePaneIndex = 0
        selectedTabID = tabs[next].id
    }

    public func moveTab(fromID: UUID, toID: UUID) {
        guard fromID != toID,
              let fromIndex = tabs.firstIndex(where: { $0.id == fromID }),
              let toIndex = tabs.firstIndex(where: { $0.id == toID }) else {
            return
        }
        let item = tabs.remove(at: fromIndex)
        tabs.insert(item, at: toIndex)
        persistTabs()
    }

    // MARK: - Tab Groups

    @discardableResult
    public func createGroup(name: String, color: FinderTag, assignTabID: UUID? = nil) -> TabGroup {
        let group = TabGroup(name: name, color: color, isCollapsed: false)
        settings.tabGroups.append(group)
        if let assignTabID, let tab = tabs.first(where: { $0.id == assignTabID }) {
            tab.groupID = group.id
            persistTabs()
        }
        objectWillChange.send()
        return group
    }

    public func assignTab(_ tabID: UUID, toGroup groupID: UUID?) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        tab.groupID = groupID
        persistTabs()
        objectWillChange.send()
    }

    public func toggleGroupCollapsed(id: UUID) {
        guard let idx = settings.tabGroups.firstIndex(where: { $0.id == id }) else { return }
        settings.tabGroups[idx].isCollapsed.toggle()
        objectWillChange.send()
    }

    public func renameGroup(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = settings.tabGroups.firstIndex(where: { $0.id == id }) else { return }
        settings.tabGroups[idx].name = trimmed
        objectWillChange.send()
    }

    public func recolorGroup(id: UUID, color: FinderTag) {
        guard let idx = settings.tabGroups.firstIndex(where: { $0.id == id }) else { return }
        settings.tabGroups[idx].color = color
        objectWillChange.send()
    }

    public func deleteGroup(id: UUID, closeTabs: Bool = false) {
        if closeTabs {
            let toClose = tabs.filter { $0.groupID == id }.map(\.id)
            for tid in toClose where tabs.count > 1 {
                closeTab(id: tid)
            }
        }
        for tab in tabs where tab.groupID == id {
            tab.groupID = nil
        }
        settings.tabGroups.removeAll { $0.id == id }
        persistTabs()
        objectWillChange.send()
    }

    // MARK: - Workspaces

    @discardableResult
    public func saveCurrentWorkspace(name: String) -> WorkspaceSnapshot {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "工作区 \(settings.workspaces.count + 1)" : trimmed
        let snap = WorkspaceSnapshot(
            name: finalName,
            tabs: tabs.map { CodableTabSnapshot(location: $0.location, groupID: $0.groupID) },
            tabGroups: settings.tabGroups,
            splitLayout: splitLayout,
            paneLocations: paneTabs.map(\.location)
        )
        settings.workspaces.append(snap)
        objectWillChange.send()
        return snap
    }

    public func applyWorkspace(_ workspace: WorkspaceSnapshot) {
        for tab in tabs { tab.stopMonitoring() }
        for pane in paneTabs { pane.stopMonitoring() }
        tabCancellables.values.forEach { $0.cancel() }
        tabCancellables.removeAll()

        settings.tabGroups = workspace.tabGroups
        var restoredTabs: [BrowserTab] = []
        for snap in workspace.tabs {
            let tab = BrowserTab(
                location: Self.validateRestorableLocation(snap.location),
                groupID: snap.groupID,
                settings: settings,
                scopeManager: scopeManager
            )
            observeTab(tab)
            tab.reload(preservingSelection: false)
            restoredTabs.append(tab)
        }
        if restoredTabs.isEmpty {
            let fallback = BrowserTab(
                location: Self.defaultInitialLocation(scopeManager: scopeManager),
                settings: settings,
                scopeManager: scopeManager
            )
            observeTab(fallback)
            fallback.reload(preservingSelection: false)
            restoredTabs = [fallback]
        }

        tabs = restoredTabs
        selectedTabID = restoredTabs[0].id
        activePaneIndex = 0
        splitLayout = workspace.splitLayout

        // Restore secondary pane locations
        for idx in 1..<min(paneTabs.count, workspace.paneLocations.count) {
            let loc = Self.validateRestorableLocation(workspace.paneLocations[idx])
            paneTabs[idx].navigate(to: loc, recordHistory: false)
        }
        persistTabs()
        objectWillChange.send()
    }

    public func deleteWorkspace(id: UUID) {
        settings.workspaces.removeAll { $0.id == id }
        objectWillChange.send()
    }

    /// Releases all DirectoryMonitor file descriptors, async load/search tasks, and DMG layout handles before app exit.
    public func stopAllTabsForTermination() {
        var seen = Set<UUID>()
        for tab in tabs + paneTabs where seen.insert(tab.id).inserted {
            tab.stopMonitoring()
            tab.dmgLayout = nil
        }
        tabCancellables.values.forEach { $0.cancel() }
        tabCancellables.removeAll()
        activeTabCancellable?.cancel()
        activeTabCancellable = nil
    }

    // MARK: - Reload & Persistence

    public func reloadAllTabs() {
        var seen = Set<UUID>()
        for tab in tabs where seen.insert(tab.id).inserted {
            tab.reload(preservingSelection: true)
        }
        for pane in paneTabs where seen.insert(pane.id).inserted {
            pane.reload(preservingSelection: true)
        }
    }

    /// Reloads only tabs/panes whose current directory, archive parent, or tag view could be affected,
    /// and refreshes live folder sizes on any ancestor directory tabs.
    public func reloadTabs(affectedDirectories directories: [URL]) {
        let targetPaths = Set(directories.map { $0.standardizedFileURL.path })
        guard !targetPaths.isEmpty else { return }
        FolderSizeService.shared.invalidate(ancestorsOf: directories)

        var seen = Set<UUID>()
        for tab in tabs + paneTabs where seen.insert(tab.id).inserted {
            switch tab.location {
            case .directory(let url):
                let tabPath = url.standardizedFileURL.path
                if targetPaths.contains(tabPath) || tab.isSearchActive {
                    tab.reload(preservingSelection: true)
                } else {
                    let prefix = tabPath == "/" ? "/" : (tabPath + "/")
                    if targetPaths.contains(where: { $0.hasPrefix(prefix) }) {
                        tab.refreshFolderSizes()
                    }
                }
            case .archive(let archiveURL, _):
                if targetPaths.contains(archiveURL.deletingLastPathComponent().standardizedFileURL.path) {
                    tab.reload(preservingSelection: true)
                }
            case .tag:
                tab.reload(preservingSelection: true)
            }
        }
    }

    public func refreshFolderSizesForAllTabs() {
        var seen = Set<UUID>()
        for tab in tabs + paneTabs where seen.insert(tab.id).inserted {
            tab.refreshFolderSizes()
        }
    }

    public func persistTabs() {
        settings.savedTabs = tabs.map { CodableTabSnapshot(location: $0.location, groupID: $0.groupID) }
        persistSelectedTabIndex()
    }

    private func persistSelectedTabIndex() {
        if let selectedTabID, let index = tabs.firstIndex(where: { $0.id == selectedTabID }) {
            if settings.selectedTabIndex != index {
                settings.selectedTabIndex = index
            }
        }
    }

    private func bindActiveTabObserver() {
        activeTabCancellable?.cancel()
        activeTabCancellable = nil
        let target = activeTab
        activeTabCancellable = target.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    private func observeTab(_ tab: BrowserTab) {
        tabCancellables[tab.id]?.cancel()
        tabCancellables[tab.id] = tab.$location
            .dropFirst()
            .sink { [weak self] _ in
                self?.persistTabs()
            }
    }

    private static func defaultInitialLocation(scopeManager: SecurityScopeManager) -> BrowserLocation {
        if let firstAuth = scopeManager.authorizedRootURLs.first {
            return .directory(firstAuth)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return .directory(home)
    }

    private static func validateRestorableLocation(_ location: BrowserLocation) -> BrowserLocation {
        let fm = FileManager.default
        switch location {
        case .directory(let url):
            if fm.fileExists(atPath: url.path) {
                return location
            }
            return .directory(fm.homeDirectoryForCurrentUser)
        case .archive(let archiveURL, _):
            if fm.fileExists(atPath: archiveURL.path) {
                return location
            }
            return .directory(fm.homeDirectoryForCurrentUser)
        case .tag:
            return location
        }
    }
}
