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
    public static func copyItems(_ urls: [URL], to destinationDirectory: URL) throws -> [URL] {
        var results: [URL] = []
        let cleanDestDir = destinationDirectory.standardizedFileURL
        for source in urls {
            let cleanSource = source.standardizedFileURL
            if cleanSource.path == cleanDestDir.path || isDescendant(cleanDestDir, of: cleanSource) {
                continue
            }
            let target = uniqueURL(in: cleanDestDir, preferredName: cleanSource.lastPathComponent, isCopy: true)
            try fm.copyItem(at: cleanSource, to: target)
            results.append(target)
        }
        return results
    }

    @discardableResult
    public static func moveItems(_ urls: [URL], to destinationDirectory: URL) throws -> [URL] {
        var results: [URL] = []
        let cleanDestDir = destinationDirectory.standardizedFileURL
        for source in urls {
            let cleanSource = source.standardizedFileURL
            if cleanSource.deletingLastPathComponent().path == cleanDestDir.path {
                continue
            }
            if cleanSource.path == cleanDestDir.path || isDescendant(cleanDestDir, of: cleanSource) {
                continue
            }
            let target = uniqueURL(in: cleanDestDir, preferredName: cleanSource.lastPathComponent, isCopy: false)
            try fm.moveItem(at: cleanSource, to: target)
            results.append(target)
        }
        return results
    }

    public static func duplicateItems(_ urls: [URL]) throws -> [URL] {
        var results: [URL] = []
        for source in urls {
            let target = uniqueURL(
                in: source.deletingLastPathComponent(),
                preferredName: source.lastPathComponent,
                isCopy: true
            )
            try fm.copyItem(at: source, to: target)
            results.append(target)
        }
        return results
    }

    public static func trashItems(_ urls: [URL]) throws {
        for url in urls {
            try fm.trashItem(at: url, resultingItemURL: nil)
        }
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
