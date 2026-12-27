import AppKit
import Foundation

public enum FileOperationError: LocalizedError {
    case invalidName(String)
    case destinationExists(String)
    case cannotMoveIntoSelf(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidName(let msg):
            return msg
        case .destinationExists(let name):
            return "已存在名为「\(name)」的项目"
        case .cannotMoveIntoSelf(let name):
            return "无法将「\(name)」移动到其自身或子文件夹中"
        case .failed(let msg):
            return msg
        }
    }
}

/// How copy/move resolves a name collision at the destination.
public enum NameConflictPolicy: Sendable {
    /// Finder-style "keep both": auto-rename to 「名称 2」/「名称 拷贝」.
    case keepBoth
    /// Finder-style "replace": existing item is moved to Trash first (recoverable), then the new item takes its exact name.
    case replace
}

public enum FileOperations {
    private static let fm = FileManager.default

    public static func listDirectory(url: URL, showHidden: Bool) throws -> [FileItem] {
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        let keys = Array(FileItem.diskResourceKeys)
        let urls = try fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: options
        )
        return urls.map { childURL in
            let values = try? childURL.resourceValues(forKeys: FileItem.diskResourceKeys)
            return FileItem.fromDiskURL(childURL, values: values)
        }
    }

    public static func createNewFolder(
        in directoryURL: URL,
        baseName: String = "未命名文件夹"
    ) throws -> URL {
        let target = uniqueURL(in: directoryURL, preferredName: baseName, isCopy: false)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        return target
    }

    public static func createNewFile(
        in directoryURL: URL,
        preferredName: String = "未命名文件.txt",
        contents: String = ""
    ) throws -> URL {
        let target = uniqueURL(in: directoryURL, preferredName: preferredName, isCopy: false)
        guard let data = contents.data(using: .utf8) else {
            throw FileOperationError.failed("无法编码文件内容")
        }
        let ok = fm.createFile(atPath: target.path, contents: data)
        if !ok {
            throw FileOperationError.failed("无法在此位置创建文件「\(target.lastPathComponent)」")
        }
        return target
    }

    public static func renameItem(at url: URL, to newName: String) throws -> URL {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FileOperationError.invalidName("名称不能为空")
        }
        guard !trimmed.contains("/") && !trimmed.contains(":") else {
            throw FileOperationError.invalidName("名称不能包含 “/” 或 “:”")
        }
        let parent = url.deletingLastPathComponent()
        let destination = parent.appendingPathComponent(trimmed)
        if url.standardizedFileURL.path == destination.standardizedFileURL.path {
            return url
        }
        // Allow case-only rename on case-insensitive APFS
        let isCaseOnly = url.lastPathComponent.lowercased() == trimmed.lowercased()
        if !isCaseOnly && fm.fileExists(atPath: destination.path) {
            throw FileOperationError.destinationExists(trimmed)
        }
        try fm.moveItem(at: url, to: destination)
        return destination
    }

    @discardableResult
    public static func copyItems(
        _ urls: [URL],
        to destinationDirectory: URL,
        conflictPolicy: NameConflictPolicy = .keepBoth,
        onItemCompleted: (@Sendable (URL) -> Void)? = nil,
        onProgress: (@Sendable (_ completed: Int, _ total: Int, _ currentName: String) -> Void)? = nil
    ) throws -> [URL] {
        var results: [URL] = []
        let cleanDestDir = resolveDestinationDirectory(destinationDirectory)
        let total = urls.count
        for (index, source) in urls.enumerated() {
            try Task.checkCancellation()
            let cleanSource = source.standardizedFileURL
            onProgress?(index, total, cleanSource.lastPathComponent)
            if cleanSource.path == cleanDestDir.path || isDescendant(cleanDestDir, of: cleanSource) {
                continue
            }
            let prepared = try prepareDestination(for: cleanSource, in: cleanDestDir, isCopy: true, conflictPolicy: conflictPolicy)
            do {
                try fm.copyItem(at: cleanSource, to: prepared.target)
            } catch {
                if let backupURL = prepared.trashedBackup {
                    try? fm.moveItem(at: backupURL, to: prepared.target)
                }
                throw error
            }
            results.append(prepared.target)
            onItemCompleted?(prepared.target)
        }
        onProgress?(total, total, "")
        return results
    }

    @discardableResult
    public static func moveItems(
        _ urls: [URL],
        to destinationDirectory: URL,
        conflictPolicy: NameConflictPolicy = .keepBoth,
        onProgress: (@Sendable (_ completed: Int, _ total: Int, _ currentName: String) -> Void)? = nil
    ) throws -> [URL] {
        try moveItemsTrackingPairs(urls, to: destinationDirectory, conflictPolicy: conflictPolicy, onProgress: onProgress).map(\.to)
    }

    /// Moves items and returns exact (from, to) pairs for Undo support.
    @discardableResult
    public static func moveItemsTrackingPairs(
        _ urls: [URL],
        to destinationDirectory: URL,
        conflictPolicy: NameConflictPolicy = .keepBoth,
        onItemCompleted: (@Sendable (_ from: URL, _ to: URL) -> Void)? = nil,
        onProgress: (@Sendable (_ completed: Int, _ total: Int, _ currentName: String) -> Void)? = nil
    ) throws -> [(from: URL, to: URL)] {
        var pairs: [(from: URL, to: URL)] = []
        let cleanDestDir = resolveDestinationDirectory(destinationDirectory)
        let total = urls.count
        for (index, source) in urls.enumerated() {
            try Task.checkCancellation()
            let cleanSource = source.standardizedFileURL
            onProgress?(index, total, cleanSource.lastPathComponent)
            let resolvedParent = cleanSource.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            if resolvedParent.path == cleanDestDir.path {
                continue
            }
            if cleanSource.path == cleanDestDir.path || isDescendant(cleanDestDir, of: cleanSource) {
                continue
            }
            let prepared = try prepareDestination(for: cleanSource, in: cleanDestDir, isCopy: false, conflictPolicy: conflictPolicy)
            do {
                try fm.moveItem(at: cleanSource, to: prepared.target)
            } catch {
                if let backupURL = prepared.trashedBackup {
                    try? fm.moveItem(at: backupURL, to: prepared.target)
                }
                throw error
            }
            pairs.append((from: cleanSource, to: prepared.target))
            onItemCompleted?(cleanSource, prepared.target)
        }
        onProgress?(total, total, "")
        return pairs
    }

    /// Names that would collide at the destination, mirroring the skip rules of copy/move.
    /// Used by the UI to ask the user once (replace / keep both / cancel) before a batch starts.
    public static func conflictingNames(for urls: [URL], in destinationDirectory: URL, isMove: Bool) -> [String] {
        _ = isMove
        let cleanDestDir = resolveDestinationDirectory(destinationDirectory)
        var names: [String] = []
        for source in urls {
            let cleanSource = source.standardizedFileURL
            let resolvedParent = cleanSource.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            if resolvedParent.path == cleanDestDir.path {
                continue
            }
            if cleanSource.path == cleanDestDir.path || isDescendant(cleanDestDir, of: cleanSource) {
                continue
            }
            let target = cleanDestDir.appendingPathComponent(cleanSource.lastPathComponent)
            if itemExists(at: target) {
                names.append(cleanSource.lastPathComponent)
            }
        }
        return names
    }

    /// Resolves POSIX symlinks and Finder alias files pointing to a directory destination.
    public static func resolveDestinationDirectory(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if let vals = try? standardized.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey, .isDirectoryKey]),
           (vals.isAliasFile ?? false),
           !(vals.isSymbolicLink ?? false),
           !(vals.isDirectory ?? false),
           let aliasTarget = try? URL(resolvingAliasFileAt: standardized, options: [.withoutUI, .withoutMounting]) {
            return aliasTarget.resolvingSymlinksInPath().standardizedFileURL
        }
        return standardized.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Returns true when `directory` points to `/Applications` or `~/Applications`.
    public static func isApplicationsDirectory(_ directory: URL) -> Bool {
        let resolvedPath = resolveDestinationDirectory(directory).path
        let userAppsPath = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications")
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        return resolvedPath == "/Applications" || resolvedPath == userAppsPath
    }

    /// Returns true only when `url` is an actual `.app` directory bundle.
    public static func isApplicationBundle(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "app" else { return false }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: resolved.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Filters URLs to items that are NOT `.app` application bundles (e.g. DMGs, archives, files, folders).
    public static func nonApplicationItems(in urls: [URL]) -> [URL] {
        urls.filter { !isApplicationBundle($0) }
    }

    private static func itemExists(at url: URL) -> Bool {
        fm.fileExists(atPath: url.path) || (try? fm.attributesOfItem(atPath: url.path)) != nil
    }

    /// Resolves the final destination URL for one item under the given conflict policy.
    /// `.replace` trashes the existing item first (returning its Trash URL so callers can roll back on failure).
    private static func prepareDestination(
        for cleanSource: URL,
        in cleanDestDir: URL,
        isCopy: Bool,
        conflictPolicy: NameConflictPolicy
    ) throws -> (target: URL, trashedBackup: URL?) {
        switch conflictPolicy {
        case .keepBoth:
            return (uniqueURL(in: cleanDestDir, preferredName: cleanSource.lastPathComponent, isCopy: isCopy), nil)
        case .replace:
            let resolvedParent = cleanSource.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            if isCopy && resolvedParent.path == cleanDestDir.path {
                return (uniqueURL(in: cleanDestDir, preferredName: cleanSource.lastPathComponent, isCopy: true), nil)
            }
            let target = cleanDestDir.appendingPathComponent(cleanSource.lastPathComponent)
            var backupURL: URL?
            if itemExists(at: target) {
                var resulting: NSURL?
                try fm.trashItem(at: target, resultingItemURL: &resulting)
                backupURL = resulting as URL?
            }
            return (target, backupURL)
        }
    }

    /// Moves items back to exact target URLs (used for Undo/Redo).
    @discardableResult
    public static func movePairs(
        _ pairs: [(from: URL, to: URL)],
        onItemCompleted: (@Sendable (_ from: URL, _ to: URL) -> Void)? = nil,
        onProgress: (@Sendable (_ completed: Int, _ total: Int, _ currentName: String) -> Void)? = nil
    ) throws -> [(from: URL, to: URL)] {
        var moved: [(from: URL, to: URL)] = []
        let total = pairs.count
        for (index, pair) in pairs.enumerated() {
            try Task.checkCancellation()
            let src = pair.from.standardizedFileURL
            let intendedDest = pair.to.standardizedFileURL
            onProgress?(index, total, src.lastPathComponent)
            if src.path == intendedDest.path {
                continue
            }
            guard fm.fileExists(atPath: src.path) else { continue }
            let destDir = intendedDest.deletingLastPathComponent()
            let dest = fm.fileExists(atPath: intendedDest.path)
                ? uniqueURL(in: destDir, preferredName: intendedDest.lastPathComponent, isCopy: false)
                : intendedDest
            try fm.moveItem(at: src, to: dest)
            moved.append((from: src, to: dest))
            onItemCompleted?(src, dest)
        }
        onProgress?(total, total, "")
        return moved
    }

    public static func duplicateItems(
        _ urls: [URL],
        onItemCompleted: (@Sendable (URL) -> Void)? = nil,
        onProgress: (@Sendable (_ completed: Int, _ total: Int, _ currentName: String) -> Void)? = nil
    ) throws -> [URL] {
        var results: [URL] = []
        let total = urls.count
        for (index, source) in urls.enumerated() {
            try Task.checkCancellation()
            onProgress?(index, total, source.lastPathComponent)
            let target = uniqueURL(
                in: source.deletingLastPathComponent(),
                preferredName: source.lastPathComponent,
                isCopy: true
            )
            try fm.copyItem(at: source, to: target)
            results.append(target)
            onItemCompleted?(target)
        }
        onProgress?(total, total, "")
        return results
    }

    public static func trashItems(_ urls: [URL]) throws {
        _ = try trashItemsReturningLocations(urls)
    }

    /// Moves items to Trash and returns (original, trashed) pairs so Undo can restore them.
    /// `onItemTrashed` is always invoked for every trashed item even if `resultingItemURL` is nil.
    @discardableResult
    public static func trashItemsReturningLocations(
        _ urls: [URL],
        onItemTrashed: (@Sendable (_ original: URL, _ trashed: URL?) -> Void)? = nil,
        onProgress: (@Sendable (_ completed: Int, _ total: Int, _ currentName: String) -> Void)? = nil
    ) throws -> [(original: URL, trashed: URL)] {
        var pairs: [(original: URL, trashed: URL)] = []
        let total = urls.count
        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            let clean = url.standardizedFileURL
            onProgress?(index, total, clean.lastPathComponent)
            var resulting: NSURL?
            try fm.trashItem(at: clean, resultingItemURL: &resulting)
            let trashedURL = (resulting as URL?)?.standardizedFileURL
            if let trashedURL {
                pairs.append((original: clean, trashed: trashedURL))
            }
            onItemTrashed?(clean, trashedURL)
        }
        onProgress?(total, total, "")
        return pairs
    }

    public static func setTagNames(_ tags: [String], on url: URL) throws {
        let nsURL = url as NSURL
        try nsURL.setResourceValue(tags, forKey: .tagNamesKey)
    }

    public static func toggleTag(_ tag: FinderTag, on urls: [URL]) throws {
        let allHaveTag = urls.allSatisfy { url in
            let names = (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
            return names.contains(where: { tag.matchNames.contains($0) })
        }

        for url in urls {
            var names = (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
            if allHaveTag {
                names.removeAll(where: { tag.matchNames.contains($0) })
            } else if !names.contains(where: { tag.matchNames.contains($0) }) {
                names.append(tag.displayName)
            }
            try setTagNames(names, on: url)
        }
    }

    public static func openItem(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    public static func revealInFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    public static func availableCapacity(for url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage {
            return important
        }
        if let regular = values?.volumeAvailableCapacity {
            return Int64(regular)
        }
        return nil
    }

    public static func countDirectChildren(in directoryURL: URL, showHidden: Bool = false) -> Int? {
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        return try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil, options: options).count
    }

    public static func posixPermissionsString(for url: URL) -> String {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let number = attrs[.posixPermissions] as? NSNumber else {
            return "--"
        }
        let mode = number.uint16Value
        let chars: [(UInt16, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x")
        ]
        return String(chars.map { (mode & $0.0) != 0 ? $0.1 : "-" })
    }

    public static func uniqueURL(in directory: URL, preferredName: String, isCopy: Bool) -> URL {
        let candidate = directory.appendingPathComponent(preferredName)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        let ext = (preferredName as NSString).pathExtension
        let stem = (preferredName as NSString).deletingPathExtension

        if isCopy {
            let firstCopy = ext.isEmpty ? "\(stem) 拷贝" : "\(stem) 拷贝.\(ext)"
            let firstURL = directory.appendingPathComponent(firstCopy)
            if !fm.fileExists(atPath: firstURL.path) {
                return firstURL
            }
            var index = 2
            while true {
                let name = ext.isEmpty ? "\(stem) 拷贝 \(index)" : "\(stem) 拷贝 \(index).\(ext)"
                let url = directory.appendingPathComponent(name)
                if !fm.fileExists(atPath: url.path) {
                    return url
                }
                index += 1
            }
        } else {
            var index = 2
            while true {
                let name = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
                let url = directory.appendingPathComponent(name)
                if !fm.fileExists(atPath: url.path) {
                    return url
                }
                index += 1
            }
        }
    }

    public static func isDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
        let candidatePath = candidate.standardizedFileURL.path
        let ancestorPath = ancestor.standardizedFileURL.path
        guard ancestorPath != "/" else { return candidatePath != "/" }
        return candidatePath.hasPrefix(ancestorPath + "/")
    }
}
