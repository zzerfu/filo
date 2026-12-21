import AppKit
import Foundation

public struct AuthorizedFolder: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var displayName: String
    public var originalPath: String
    public var bookmarkData: Data
    public var isSecurityScoped: Bool
    public var dateAdded: Date

    public init(
        id: UUID = UUID(),
        displayName: String,
        originalPath: String,
        bookmarkData: Data,
        isSecurityScoped: Bool,
        dateAdded: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.originalPath = originalPath
        self.bookmarkData = bookmarkData
        self.isSecurityScoped = isSecurityScoped
        self.dateAdded = dateAdded
    }
}

@MainActor
public final class SecurityScopeManager: ObservableObject {
    public static let shared = SecurityScopeManager()

    @Published public private(set) var authorizedFolders: [AuthorizedFolder] = []
    @Published public private(set) var resolvedURLs: [UUID: URL] = [:]
    @Published public private(set) var unavailableFolderIDs: Set<UUID> = []
    @Published public private(set) var hasFullDiskAccess: Bool = false

    private var activeScopedURLs: [UUID: URL] = [:]
    private let defaults: UserDefaults
    private let storageKey = "filo.securityBookmarks.v1"

    public var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    public var authorizedRootURLs: [URL] {
        authorizedFolders.compactMap { resolvedURLs[$0.id] }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadAndResolveBookmarks()
        refreshFullDiskAccessStatus()
    }

    /// Probes standard TCC-protected user directories (read-only) to report whether
    /// Full Disk Access has been granted to this non-sandboxed app in System Settings.
    public func refreshFullDiskAccessStatus() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let protectedTargets = [
            home.appendingPathComponent("Library/Safari"),
            home.appendingPathComponent("Library/Mail"),
            home.appendingPathComponent("Library/Messages"),
            URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC")
        ]
        var readable = false
        for target in protectedTargets {
            if fm.fileExists(atPath: target.path) {
                if (try? fm.contentsOfDirectory(atPath: target.path)) != nil {
                    readable = true
                    break
                }
            }
        }
        hasFullDiskAccess = readable
    }

    public func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    public func revealAppInFinder() {
        let bundleURL = Bundle.main.bundleURL
        NSWorkspace.shared.activateFileViewerSelecting([bundleURL])
    }

    public func loadAndResolveBookmarks() {
        stopAllActiveScopes()
        resolvedURLs.removeAll()
        unavailableFolderIDs.removeAll()

        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([AuthorizedFolder].self, from: data) else {
            authorizedFolders = []
            return
        }

        var updated = decoded
        var didRefresh = false

        for index in updated.indices {
            let folder = updated[index]
            var isStale = false
            do {
                let options: URL.BookmarkResolutionOptions = folder.isSecurityScoped
                    ? [.withSecurityScope, .withoutUI]
                    : [.withoutUI]
                let resolved = try URL(
                    resolvingBookmarkData: folder.bookmarkData,
                    options: options,
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )

                if folder.isSecurityScoped, resolved.startAccessingSecurityScopedResource() {
                    activeScopedURLs[folder.id] = resolved
                }

                resolvedURLs[folder.id] = resolved.standardizedFileURL

                if isStale {
                    let createOptions: URL.BookmarkCreationOptions = folder.isSecurityScoped
                        ? [.withSecurityScope]
                        : [.minimalBookmark]
                    if let refreshed = try? resolved.bookmarkData(
                        options: createOptions,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    ) {
                        updated[index].bookmarkData = refreshed
                        updated[index].originalPath = resolved.standardizedFileURL.path
                        updated[index].displayName = FileManager.default.displayName(atPath: resolved.path)
                        didRefresh = true
                    }
                }
            } catch {
                // Keep entry visible so user can see / re-authorize or remove it.
                unavailableFolderIDs.insert(folder.id)
            }
        }

        authorizedFolders = updated
        if didRefresh {
            persist()
        }
    }

    @discardableResult
    public func addAuthorization(url: URL) throws -> AuthorizedFolder {
        let standardized = url.standardizedFileURL
        if let existing = authorizedFolders.first(where: {
            resolvedURLs[$0.id]?.path == standardized.path || $0.originalPath == standardized.path
        }) {
            if unavailableFolderIDs.contains(existing.id) {
                removeAuthorization(id: existing.id)
            } else {
                return existing
            }
        }

        let (bookmarkData, scoped) = try makeBookmark(for: standardized)
        let folder = AuthorizedFolder(
            displayName: FileManager.default.displayName(atPath: standardized.path),
            originalPath: standardized.path,
            bookmarkData: bookmarkData,
            isSecurityScoped: scoped
        )

        if scoped, standardized.startAccessingSecurityScopedResource() {
            activeScopedURLs[folder.id] = standardized
        }

        authorizedFolders.append(folder)
        resolvedURLs[folder.id] = standardized
        unavailableFolderIDs.remove(folder.id)
        persist()
        return folder
    }

    public func removeAuthorization(id: UUID) {
        if let active = activeScopedURLs.removeValue(forKey: id) {
            active.stopAccessingSecurityScopedResource()
        }
        resolvedURLs.removeValue(forKey: id)
        unavailableFolderIDs.remove(id)
        authorizedFolders.removeAll { $0.id == id }
        persist()
    }

    public func url(for folder: AuthorizedFolder) -> URL? {
        resolvedURLs[folder.id]
    }

    public func isAuthorized(url: URL) -> Bool {
        if !isSandboxed {
            return FileManager.default.isReadableFile(atPath: url.path)
        }
        let target = url.standardizedFileURL.path
        for root in authorizedRootURLs {
            let rootPath = root.standardizedFileURL.path
            if target == rootPath || target.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") {
                return true
            }
        }
        return false
    }

    /// Sendable token that holds active security-scoped resource access across threads (e.g. background file I/O).
    public final class ScopeAccessToken: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL]

        fileprivate init(urls: [URL]) {
            self.urls = urls
        }

        public func endAccess() {
            lock.lock()
            let toStop = urls
            urls.removeAll()
            lock.unlock()
            for url in toStop {
                url.stopAccessingSecurityScopedResource()
            }
        }

        deinit {
            endAccess()
        }
    }

    /// Acquires security-scoped access for any URLs not already covered by an active persistent root.
    /// Call `endAccess()` (or let the token deallocate) when background work finishes.
    public func beginAccess(to urls: [URL]) -> ScopeAccessToken {
        var started: [URL] = []
        var seenPaths = Set<String>()
        for rawURL in urls {
            let standardized = rawURL.standardizedFileURL
            guard seenPaths.insert(standardized.path).inserted else { continue }
            if isCoveredByActiveRoot(standardized) {
                continue
            }
            if standardized.startAccessingSecurityScopedResource() {
                started.append(standardized)
            }
        }
        return ScopeAccessToken(urls: started)
    }

    /// Unified access entry point for reading/writing a single URL under sandbox or non-sandbox runs.
    public func withAccess<T>(to url: URL, perform: (URL) throws -> T) rethrows -> T {
        let standardized = url.standardizedFileURL
        let token = beginAccess(to: [standardized])
        defer { token.endAccess() }
        return try perform(standardized)
    }

    /// Unified access entry point for operations spanning multiple source/destination URLs.
    public func withAccess<T>(to urls: [URL], perform: ([URL]) throws -> T) rethrows -> T {
        let standardized = urls.map(\.standardizedFileURL)
        let token = beginAccess(to: standardized)
        defer { token.endAccess() }
        return try perform(standardized)
    }

    private func isCoveredByActiveRoot(_ standardized: URL) -> Bool {
        authorizedFolders.contains { folder in
            guard let root = resolvedURLs[folder.id] else { return false }
            let rootPath = root.path
            return standardized.path == rootPath || standardized.path.hasPrefix(rootPath == "/" ? "/" : rootPath + "/")
        }
    }

    @discardableResult
    public func requestFolderAuthorization(
        prompt: String = "授权访问",
        message: String = "选择要授权给 Filo 的文件夹。授权信息仅保存在本机，用于重启后恢复访问。",
        startingDirectory: URL? = nil
    ) -> AuthorizedFolder? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        panel.message = message
        panel.directoryURL = startingDirectory ?? FileManager.default.homeDirectoryForCurrentUser

        guard panel.runModal() == .OK, let selectedURL = panel.url else {
            return nil
        }

        return try? addAuthorization(url: selectedURL)
    }

    public func stopAllActiveScopes() {
        for (_, url) in activeScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeScopedURLs.removeAll()
    }

    private func makeBookmark(for url: URL) throws -> (Data, Bool) {
        do {
            let data = try url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            return (data, true)
        } catch {
            // Non-sandboxed or unentitled local builds fall back gracefully to minimal bookmarks.
            let fallback = try url.bookmarkData(
                options: [.minimalBookmark],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            return (fallback, false)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(authorizedFolders) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
