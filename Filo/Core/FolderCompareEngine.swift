import Foundation

public enum FolderDiffStatus: String, Sendable {
    case leftOnly
    case rightOnly
    case leftNewer
    case rightNewer
    case differentSize
    case identical

    public var label: String {
        switch self {
        case .leftOnly: return "仅左侧"
        case .rightOnly: return "仅右侧"
        case .leftNewer: return "左侧较新"
        case .rightNewer: return "右侧较新"
        case .differentSize: return "大小不同"
        case .identical: return "一致"
        }
    }
}

public enum FolderSyncScheme: String, CaseIterable, Identifiable, Sendable {
    case mirrorLeftToRight
    case mirrorRightToLeft
    case bidirectionalNewest
    case copyMissingBothWays

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mirrorLeftToRight: return "左 → 右镜像（覆盖并清理右侧多余）"
        case .mirrorRightToLeft: return "右 → 左镜像（覆盖并清理左侧多余）"
        case .bidirectionalNewest: return "双向同步（保留较新版本）"
        case .copyMissingBothWays: return "双向补齐（仅复制缺失文件，不覆盖）"
        }
    }
}

public struct FolderDiffEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let relativePath: String
    public let leftURL: URL?
    public let rightURL: URL?
    public let leftSize: Int64?
    public let rightSize: Int64?
    public let leftDate: Date?
    public let rightDate: Date?
    public let status: FolderDiffStatus
}

public struct FolderSyncAction: Identifiable, Sendable {
    public enum Operation: Sendable {
        case copyToRight(source: URL, destination: URL)
        case copyToLeft(source: URL, destination: URL)
        case trashRight(URL)
        case trashLeft(URL)
    }

    public let id = UUID()
    public let relativePath: String
    public let operation: Operation

    public var summary: String {
        switch operation {
        case .copyToRight: return "复制左 → 右"
        case .copyToLeft: return "复制右 → 左"
        case .trashRight: return "移到废纸篓（右侧）"
        case .trashLeft: return "移到废纸篓（左侧）"
        }
    }
}

public enum FolderCompareEngine {
    public static func compare(leftRoot: URL, rightRoot: URL, includeHidden: Bool = false) -> [FolderDiffEntry] {
        let leftMap = scanFiles(root: leftRoot, includeHidden: includeHidden)
        let rightMap = scanFiles(root: rightRoot, includeHidden: includeHidden)
        let allPaths = Set(leftMap.keys).union(rightMap.keys).sorted()

        return allPaths.map { rel in
            let l = leftMap[rel]
            let r = rightMap[rel]
            let status: FolderDiffStatus
            switch (l, r) {
            case (.some, .none):
                status = .leftOnly
            case (.none, .some):
                status = .rightOnly
            case (.some(let lm), .some(let rm)):
                if lm.size == rm.size && abs((lm.date?.timeIntervalSince1970 ?? 0) - (rm.date?.timeIntervalSince1970 ?? 0)) < 2.0 {
                    status = .identical
                } else if let ld = lm.date, let rd = rm.date, abs(ld.timeIntervalSince(rd)) >= 2.0 {
                    status = ld > rd ? .leftNewer : .rightNewer
                } else if lm.size != rm.size {
                    status = .differentSize
                } else {
                    status = .identical
                }
            case (.none, .none):
                status = .identical
            }

            return FolderDiffEntry(
                id: rel,
                relativePath: rel,
                leftURL: l?.url,
                rightURL: r?.url,
                leftSize: l?.size,
                rightSize: r?.size,
                leftDate: l?.date,
                rightDate: r?.date,
                status: status
            )
        }
    }

    public static func planSync(
        entries: [FolderDiffEntry],
        leftRoot: URL,
        rightRoot: URL,
        scheme: FolderSyncScheme
    ) -> [FolderSyncAction] {
        var actions: [FolderSyncAction] = []
        for entry in entries {
            let leftTarget = leftRoot.appendingPathComponent(entry.relativePath)
            let rightTarget = rightRoot.appendingPathComponent(entry.relativePath)

            switch scheme {
            case .mirrorLeftToRight:
                switch entry.status {
                case .leftOnly, .leftNewer, .rightNewer, .differentSize:
                    if let src = entry.leftURL {
                        actions.append(FolderSyncAction(relativePath: entry.relativePath, operation: .copyToRight(source: src, destination: rightTarget)))
                    }
                case .rightOnly:
                    if let rm = entry.rightURL {
                        actions.append(FolderSyncAction(relativePath: entry.relativePath, operation: .trashRight(rm)))
                    }
                case .identical: break
                }

            case .mirrorRightToLeft:
                switch entry.status {
                case .rightOnly, .rightNewer, .leftNewer, .differentSize:
                    if let src = entry.rightURL {
                        actions.append(FolderSyncAction(relativePath: entry.relativePath, operation: .copyToLeft(source: src, destination: leftTarget)))
                    }
                case .leftOnly:
                    if let rm = entry.leftURL {
                        actions.append(FolderSyncAction(relativePath: entry.relativePath, operation: .trashLeft(rm)))
                    }
                case .identical: break
                }

            case .bidirectionalNewest:
                switch entry.status {
                case .leftOnly, .leftNewer:
                    if let src = entry.leftURL {
                        actions.append(FolderSyncAction(relativePath: entry.relativePath, operation: .copyToRight(source: src, destination: rightTarget)))
                    }
                case .rightOnly, .rightNewer:
                    if let src = entry.rightURL {
                        actions.append(FolderSyncAction(relativePath: entry.relativePath, operation: .copyToLeft(source: src, destination: leftTarget)))
                    }
                case .differentSize, .identical: break
                }

            case .copyMissingBothWays:
                if entry.status == .leftOnly, let src = entry.leftURL {
                    actions.append(FolderSyncAction(relativePath: entry.relativePath, operation: .copyToRight(source: src, destination: rightTarget)))
                } else if entry.status == .rightOnly, let src = entry.rightURL {
                    actions.append(FolderSyncAction(relativePath: entry.relativePath, operation: .copyToLeft(source: src, destination: leftTarget)))
                }
            }
        }
        return actions
    }

    public static func executeSync(actions: [FolderSyncAction]) throws -> Int {
        let fm = FileManager.default
        var completed = 0
        for action in actions {
            switch action.operation {
            case .copyToRight(let src, let dst), .copyToLeft(let src, let dst):
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dst.path) {
                    try fm.trashItem(at: dst, resultingItemURL: nil)
                }
                try fm.copyItem(at: src, to: dst)
                completed += 1
            case .trashRight(let url), .trashLeft(let url):
                if fm.fileExists(atPath: url.path) {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                    completed += 1
                }
            }
        }
        return completed
    }

    private struct ScannedFile {
        let url: URL
        let size: Int64
        let date: Date?
    }

    private static func scanFiles(root: URL, includeHidden: Bool) -> [String: ScannedFile] {
        let fm = FileManager.default
        let cleanRoot = root.standardizedFileURL
        let rootPrefix = cleanRoot.path.hasSuffix("/") ? cleanRoot.path : cleanRoot.path + "/"
        var map: [String: ScannedFile] = [:]
        let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]

        guard let enumerator = fm.enumerator(
            at: cleanRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey],
            options: options
        ) else {
            return map
        }

        for case let url as URL in enumerator {
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey])
            if vals?.isDirectory == true && vals?.isPackage != true {
                continue
            }
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(rootPrefix) else { continue }
            let rel = String(full.dropFirst(rootPrefix.count))
            map[rel] = ScannedFile(
                url: url.standardizedFileURL,
                size: Int64(vals?.fileSize ?? 0),
                date: vals?.contentModificationDate
            )
        }
        return map
    }
}
