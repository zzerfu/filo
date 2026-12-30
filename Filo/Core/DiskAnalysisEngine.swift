import CFiloDiskRust
import Darwin
import Foundation

// MARK: - File Category & Volume Models

public enum DiskFileCategory: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case video
    case archiveAndImage
    case application
    case image
    case audio
    case documentAndCode
    case cacheAndBuild
    case other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .video: return "视频"
        case .archiveAndImage: return "归档与镜像"
        case .application: return "应用程序"
        case .image: return "图像"
        case .audio: return "音频"
        case .documentAndCode: return "文档与代码"
        case .cacheAndBuild: return "缓存与构建"
        case .other: return "其他"
        }
    }

    public var systemImage: String {
        switch self {
        case .video: return "film"
        case .archiveAndImage: return "doc.zipper"
        case .application: return "app.badge"
        case .image: return "photo"
        case .audio: return "music.note"
        case .documentAndCode: return "doc.text"
        case .cacheAndBuild: return "shippingbox"
        case .other: return "doc"
        }
    }

    init(rustCategoryID: UInt8) {
        switch rustCategoryID {
        case 0: self = .video
        case 1: self = .archiveAndImage
        case 2: self = .application
        case 3: self = .image
        case 4: self = .audio
        case 5: self = .documentAndCode
        case 6: self = .cacheAndBuild
        default: self = .other
        }
    }

    private static let videoExts: Set<String> = [
        "mp4", "mov", "mkv", "avi", "webm", "m4v", "flv", "m2ts", "wmv", "mpg", "mpeg", "rmvb", "3gp"
    ]
    private static let archiveExts: Set<String> = [
        "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz2", "xz", "txz", "zst", "lz4",
        "dmg", "iso", "img", "pkg", "xip", "ipsw", "ova", "vmdk", "qcow2", "raw", "bin", "apk", "ipa", "wim", "cab"
    ]
    private static let appExts: Set<String> = [
        "app", "framework", "dylib", "kext", "plugin", "prefpane", "xpc", "bundle", "appex", "so"
    ]
    private static let imageExts: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tiff", "tif", "bmp", "svg",
        "psd", "ai", "cr2", "cr3", "nef", "arw", "dng", "ico", "icns", "avif", "exr", "tga"
    ]
    private static let audioExts: Set<String> = [
        "mp3", "flac", "wav", "m4a", "aac", "ogg", "opus", "aiff", "aif", "alac", "wma", "mid", "midi", "caf"
    ]
    private static let documentExts: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
        "txt", "md", "markdown", "rtf", "csv", "tsv", "json", "xml", "yaml", "yml", "toml",
        "swift", "py", "js", "ts", "tsx", "jsx", "rs", "go", "c", "cpp", "cc", "h", "hpp", "m", "mm",
        "java", "kt", "kts", "html", "htm", "css", "scss", "sql", "sh", "zsh", "bash", "epub", "sketch", "fig"
    ]
    private static let cacheExts: Set<String> = [
        "log", "cache", "tmp", "temp", "o", "a", "pch", "dsym", "xcuserstate", "pyc", "class", "map", "bak"
    ]
    public static let cacheFolderNames: Set<String> = [
        "caches", "cache", ".cache", "deriveddata", "node_modules", ".build", "target",
        "__pycache__", ".gradle", "pods", "logs", ".next", ".nuxt", "dist", "build", ".npm", ".yarn", ".pnpm-store"
    ]

    public static func classify(fileName: String, insideCacheDirectory: Bool, insideAppBundle: Bool) -> DiskFileCategory {
        if insideAppBundle { return .application }
        if insideCacheDirectory { return .cacheAndBuild }
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext.isEmpty { return .other }
        if videoExts.contains(ext) { return .video }
        if archiveExts.contains(ext) { return .archiveAndImage }
        if appExts.contains(ext) { return .application }
        if imageExts.contains(ext) { return .image }
        if audioExts.contains(ext) { return .audio }
        if documentExts.contains(ext) { return .documentAndCode }
        if cacheExts.contains(ext) { return .cacheAndBuild }
        return .other
    }
}

public struct DiskVolumeInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let totalBytes: Int64
    public let availableBytes: Int64
    public let isInternal: Bool
    public let isRemovable: Bool
    public let isLocal: Bool

    public var usedBytes: Int64 {
        max(0, totalBytes - availableBytes)
    }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    public var isRootVolume: Bool {
        url.standardizedFileURL.path == "/"
    }

    public init(
        url: URL,
        name: String,
        totalBytes: Int64,
        availableBytes: Int64,
        isInternal: Bool,
        isRemovable: Bool,
        isLocal: Bool
    ) {
        let clean = url.standardizedFileURL
        self.id = clean.path
        self.url = clean
        self.name = name
        self.totalBytes = max(0, totalBytes)
        self.availableBytes = max(0, availableBytes)
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isLocal = isLocal
    }

    public static func discoverVolumes() -> [DiskVolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeIsInternalKey,
            .volumeIsRemovableKey,
            .volumeIsLocalKey
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }

        var seen = Set<String>()
        var volumes: [DiskVolumeInfo] = []
        for url in urls {
            let clean = url.standardizedFileURL
            guard seen.insert(clean.path).inserted else { continue }
            guard let vals = try? clean.resourceValues(forKeys: Set(keys)) else { continue }
            let total = Int64(vals.volumeTotalCapacity ?? 0)
            let available: Int64
            if let important = vals.volumeAvailableCapacityForImportantUsage {
                available = important
            } else if let plain = vals.volumeAvailableCapacity {
                available = Int64(plain)
            } else {
                available = 0
            }
            let name = vals.volumeName ?? clean.lastPathComponent
            volumes.append(
                DiskVolumeInfo(
                    url: clean,
                    name: name.isEmpty ? "Macintosh HD" : name,
                    totalBytes: total,
                    availableBytes: available,
                    isInternal: vals.volumeIsInternal ?? (clean.path == "/"),
                    isRemovable: vals.volumeIsRemovable ?? false,
                    isLocal: vals.volumeIsLocal ?? true
                )
            )
        }

        return volumes.sorted { lhs, rhs in
            if lhs.isRootVolume != rhs.isRootVolume { return lhs.isRootVolume }
            if lhs.isInternal != rhs.isInternal { return lhs.isInternal }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public static func volumeInfo(for url: URL) -> DiskVolumeInfo? {
        let clean = url.standardizedFileURL
        let keys: Set<URLResourceKey> = [
            .volumeURLKey,
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeIsInternalKey,
            .volumeIsRemovableKey,
            .volumeIsLocalKey
        ]
        guard let vals = try? clean.resourceValues(forKeys: keys) else { return nil }
        let rootURL = vals.volume ?? URL(fileURLWithPath: "/")
        let total = Int64(vals.volumeTotalCapacity ?? 0)
        let available: Int64
        if let important = vals.volumeAvailableCapacityForImportantUsage {
            available = important
        } else if let plain = vals.volumeAvailableCapacity {
            available = Int64(plain)
        } else {
            available = 0
        }
        let name = vals.volumeName ?? rootURL.lastPathComponent
        return DiskVolumeInfo(
            url: rootURL,
            name: name.isEmpty ? "Macintosh HD" : name,
            totalBytes: total,
            availableBytes: available,
            isInternal: vals.volumeIsInternal ?? (rootURL.path == "/"),
            isRemovable: vals.volumeIsRemovable ?? false,
            isLocal: vals.volumeIsLocal ?? true
        )
    }
}

// MARK: - Folder Size Snapshot & Disk Analysis Tree

public struct FolderSizeSnapshot: Equatable, Hashable, Sendable {
    public let sizeBytes: Int64
    public let allocatedBytes: Int64
    public let logicalBytes: Int64
    public let fileCount: Int
    public let folderCount: Int
    public let isPartial: Bool
    public let updatedAt: Date

    public init(
        sizeBytes: Int64,
        allocatedBytes: Int64,
        logicalBytes: Int64,
        fileCount: Int,
        folderCount: Int,
        isPartial: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.sizeBytes = max(0, sizeBytes)
        self.allocatedBytes = max(0, allocatedBytes)
        self.logicalBytes = max(0, logicalBytes)
        self.fileCount = max(0, fileCount)
        self.folderCount = max(0, folderCount)
        self.isPartial = isPartial
        self.updatedAt = updatedAt
    }

    public var totalItemCount: Int {
        fileCount + folderCount
    }
}

public struct DiskAnalysisNode: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isSyntheticGroup: Bool
    public let sizeBytes: Int64
    public let allocatedBytes: Int64
    public let logicalBytes: Int64
    public let fileCount: Int
    public let folderCount: Int
    public let modificationDate: Date?
    public let category: DiskFileCategory
    public let children: [DiskAnalysisNode]

    /// Lazily materializes a `URL` on demand so decoding tens of thousands of nodes avoids `CFURL` overhead.
    public var url: URL? {
        isSyntheticGroup ? nil : URL(fileURLWithPath: id)
    }

    public init(
        id: String,
        url: URL? = nil,
        name: String,
        isDirectory: Bool,
        isPackage: Bool = false,
        isSyntheticGroup: Bool = false,
        sizeBytes: Int64,
        allocatedBytes: Int64,
        logicalBytes: Int64,
        fileCount: Int,
        folderCount: Int,
        modificationDate: Date? = nil,
        category: DiskFileCategory = .other,
        children: [DiskAnalysisNode] = []
    ) {
        self.id = isSyntheticGroup ? id : (url?.standardizedFileURL.path ?? id)
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isSyntheticGroup = isSyntheticGroup
        self.sizeBytes = max(0, sizeBytes)
        self.allocatedBytes = max(0, allocatedBytes)
        self.logicalBytes = max(0, logicalBytes)
        self.fileCount = max(0, fileCount)
        self.folderCount = max(0, folderCount)
        self.modificationDate = modificationDate
        self.category = category
        self.children = children
    }

    public var canDrillDown: Bool {
        isDirectory && !isSyntheticGroup && !children.isEmpty
    }

    public func node(forID targetID: String) -> DiskAnalysisNode? {
        if id == targetID { return self }
        for child in children {
            if child.id == targetID { return child }
            if child.isDirectory && !child.isSyntheticGroup, let found = child.node(forID: targetID) {
                return found
            }
        }
        return nil
    }

    public func breadcrumbPath(to targetID: String) -> [DiskAnalysisNode]? {
        if id == targetID { return [self] }
        for child in children {
            if child.id == targetID {
                return [self, child]
            }
            if child.isDirectory && !child.isSyntheticGroup,
               let sub = child.breadcrumbPath(to: targetID) {
                return [self] + sub
            }
        }
        return nil
    }

    /// Removes a trashed descendant node and deducts its size & counts from every ancestor in O(depth).
    public func removingNode(id targetID: String) -> (updated: DiskAnalysisNode, removed: DiskAnalysisNode?) {
        if let directIdx = children.firstIndex(where: { $0.id == targetID }) {
            let removed = children[directIdx]
            var nextChildren = children
            nextChildren.remove(at: directIdx)
            let removedFolderDelta = removed.isDirectory ? (removed.folderCount + 1) : 0
            let updated = DiskAnalysisNode(
                id: id,
                name: name,
                isDirectory: isDirectory,
                isPackage: isPackage,
                isSyntheticGroup: isSyntheticGroup,
                sizeBytes: max(0, sizeBytes - removed.sizeBytes),
                allocatedBytes: max(0, allocatedBytes - removed.allocatedBytes),
                logicalBytes: max(0, logicalBytes - removed.logicalBytes),
                fileCount: max(0, fileCount - removed.fileCount),
                folderCount: max(0, folderCount - removedFolderDelta),
                modificationDate: modificationDate,
                category: category,
                children: nextChildren
            )
            return (updated, removed)
        }

        for idx in children.indices {
            let child = children[idx]
            guard child.isDirectory && !child.isSyntheticGroup else { continue }
            let result = child.removingNode(id: targetID)
            if let removed = result.removed {
                var nextChildren = children
                nextChildren[idx] = result.updated
                nextChildren.sort { lhs, rhs in
                    if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
                let removedFolderDelta = removed.isDirectory ? (removed.folderCount + 1) : 0
                let updated = DiskAnalysisNode(
                    id: id,
                    name: name,
                    isDirectory: isDirectory,
                    isPackage: isPackage,
                    isSyntheticGroup: isSyntheticGroup,
                    sizeBytes: max(0, sizeBytes - removed.sizeBytes),
                    allocatedBytes: max(0, allocatedBytes - removed.allocatedBytes),
                    logicalBytes: max(0, logicalBytes - removed.logicalBytes),
                    fileCount: max(0, fileCount - removed.fileCount),
                    folderCount: max(0, folderCount - removedFolderDelta),
                    modificationDate: modificationDate,
                    category: category,
                    children: nextChildren
                )
                return (updated, removed)
            }
        }

        return (self, nil)
    }
}

public struct DiskFileEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let parentPath: String
    public let sizeBytes: Int64
    public let allocatedBytes: Int64
    public let logicalBytes: Int64
    public let modificationDate: Date?
    public let category: DiskFileCategory

    public init(
        url: URL,
        sizeBytes: Int64,
        allocatedBytes: Int64,
        logicalBytes: Int64,
        modificationDate: Date?,
        category: DiskFileCategory
    ) {
        let clean = url.standardizedFileURL
        self.id = clean.path
        self.url = clean
        self.name = clean.lastPathComponent
        self.parentPath = clean.deletingLastPathComponent().path
        self.sizeBytes = max(0, sizeBytes)
        self.allocatedBytes = max(0, allocatedBytes)
        self.logicalBytes = max(0, logicalBytes)
        self.modificationDate = modificationDate
        self.category = category
    }
}

public struct DiskCategoryStats: Identifiable, Hashable, Sendable {
    public var id: DiskFileCategory { category }
    public let category: DiskFileCategory
    public let sizeBytes: Int64
    public let fileCount: Int

    public init(category: DiskFileCategory, sizeBytes: Int64, fileCount: Int) {
        self.category = category
        self.sizeBytes = max(0, sizeBytes)
        self.fileCount = max(0, fileCount)
    }
}

public struct DiskScanProgress: Sendable {
    public let scannedBytes: Int64
    public let fileCount: Int
    public let folderCount: Int
    public let currentPath: String
    public let topPreviewChildren: [DiskAnalysisNode]
    public let elapsedSeconds: TimeInterval

    public init(
        scannedBytes: Int64,
        fileCount: Int,
        folderCount: Int,
        currentPath: String,
        topPreviewChildren: [DiskAnalysisNode],
        elapsedSeconds: TimeInterval
    ) {
        self.scannedBytes = scannedBytes
        self.fileCount = fileCount
        self.folderCount = folderCount
        self.currentPath = currentPath
        self.topPreviewChildren = topPreviewChildren
        self.elapsedSeconds = elapsedSeconds
    }
}

public struct DiskAnalysisResult: Sendable {
    public let rootURL: URL
    public let rootNode: DiskAnalysisNode
    public let largestFiles: [DiskFileEntry]
    public let categoryBreakdown: [DiskCategoryStats]
    public let skippedCount: Int
    public let wasCancelled: Bool
    public let durationSeconds: TimeInterval
    public let completedAt: Date

    public init(
        rootURL: URL,
        rootNode: DiskAnalysisNode,
        largestFiles: [DiskFileEntry],
        categoryBreakdown: [DiskCategoryStats],
        skippedCount: Int,
        wasCancelled: Bool,
        durationSeconds: TimeInterval,
        completedAt: Date = Date()
    ) {
        self.rootURL = rootURL
        self.rootNode = rootNode
        self.largestFiles = largestFiles
        self.categoryBreakdown = categoryBreakdown
        self.skippedCount = skippedCount
        self.wasCancelled = wasCancelled
        self.durationSeconds = durationSeconds
        self.completedAt = completedAt
    }

    public func removingNode(id targetID: String) -> DiskAnalysisResult {
        let (updatedRoot, removed) = rootNode.removingNode(id: targetID)
        guard let removed else { return self }

        let removedPrefix = targetID.hasSuffix("/") ? targetID : (targetID + "/")
        let nextLargest = largestFiles.filter { entry in
            entry.id != targetID && !entry.id.hasPrefix(removedPrefix)
        }

        var nextCategories = categoryBreakdown
        if !removed.isDirectory {
            if let idx = nextCategories.firstIndex(where: { $0.category == removed.category }) {
                let current = nextCategories[idx]
                let newBytes = max(0, current.sizeBytes - removed.sizeBytes)
                let newCount = max(0, current.fileCount - 1)
                if newBytes == 0 && newCount == 0 {
                    nextCategories.remove(at: idx)
                } else {
                    nextCategories[idx] = DiskCategoryStats(
                        category: current.category,
                        sizeBytes: newBytes,
                        fileCount: newCount
                    )
                }
                nextCategories.sort { $0.sizeBytes > $1.sizeBytes }
            }
        } else {
            var totals: [DiskFileCategory: (bytes: Int64, count: Int)] = [:]
            func accumulate(_ node: DiskAnalysisNode) {
                if !node.isDirectory {
                    var cur = totals[node.category] ?? (0, 0)
                    cur.bytes += node.sizeBytes
                    cur.count += max(1, node.fileCount)
                    totals[node.category] = cur
                    return
                }
                for child in node.children {
                    accumulate(child)
                }
            }
            accumulate(updatedRoot)
            if !totals.isEmpty {
                nextCategories = totals
                    .map { DiskCategoryStats(category: $0.key, sizeBytes: $0.value.bytes, fileCount: $0.value.count) }
                    .filter { $0.sizeBytes > 0 }
                    .sorted { $0.sizeBytes > $1.sizeBytes }
            }
        }

        return DiskAnalysisResult(
            rootURL: rootURL,
            rootNode: updatedRoot,
            largestFiles: nextLargest,
            categoryBreakdown: nextCategories,
            skippedCount: skippedCount,
            wasCancelled: wasCancelled,
            durationSeconds: durationSeconds,
            completedAt: completedAt
        )
    }
}

// MARK: - Rust Multi-Threaded getattrlistbulk Engine Bridge

private final class RustCancelHandle: @unchecked Sendable {
    let raw: OpaquePointer

    init() {
        self.raw = filo_cancel_token_new()!
    }

    func cancel() {
        filo_cancel_token_cancel(raw)
    }

    deinit {
        filo_cancel_token_free(raw)
    }
}

private final class FolderSizeCallbackBox {
    let callback: @Sendable (FolderSizeSnapshot) -> Void
    init(_ callback: @escaping @Sendable (FolderSizeSnapshot) -> Void) {
        self.callback = callback
    }
}

private final class DiskScanCallbackBox {
    let callback: @Sendable (DiskScanProgress) -> Void
    init(_ callback: @escaping @Sendable (DiskScanProgress) -> Void) {
        self.callback = callback
    }
}

private let folderSizeCTrampoline: @convention(c) (
    UnsafePointer<FiloFolderSizeResult>?,
    UnsafeMutableRawPointer?
) -> Void = { snapPtr, ctx in
    guard let snapPtr, let ctx else { return }
    let box = Unmanaged<FolderSizeCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
    let raw = snapPtr.pointee
    box.callback(
        FolderSizeSnapshot(
            sizeBytes: raw.size_bytes,
            allocatedBytes: raw.allocated_bytes,
            logicalBytes: raw.logical_bytes,
            fileCount: Int(raw.file_count),
            folderCount: Int(raw.folder_count),
            isPartial: raw.is_partial != 0
        )
    )
}

private let diskScanCTrampoline: @convention(c) (
    UnsafePointer<FiloScanProgress>?,
    UnsafeMutableRawPointer?
) -> Void = { progPtr, ctx in
    guard let progPtr, let ctx else { return }
    let box = Unmanaged<DiskScanCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
    let raw = progPtr.pointee
    let currentPath = raw.current_path.map { String(cString: $0) } ?? ""
    var preview: [DiskAnalysisNode] = []
    if let arr = raw.top_children, raw.top_children_count > 0 {
        preview.reserveCapacity(raw.top_children_count)
        for i in 0..<raw.top_children_count {
            let item = arr[i]
            let name = item.name.map { String(cString: $0) } ?? ""
            let path = item.path.map { String(cString: $0) } ?? ""
            preview.append(
                DiskAnalysisNode(
                    id: path,
                    name: name,
                    isDirectory: item.is_directory != 0,
                    isPackage: item.is_package != 0,
                    sizeBytes: item.size_bytes,
                    allocatedBytes: item.size_bytes,
                    logicalBytes: item.size_bytes,
                    fileCount: Int(item.file_count),
                    folderCount: Int(item.folder_count),
                    category: DiskFileCategory(rustCategoryID: item.category_id)
                )
            )
        }
    }
    box.callback(
        DiskScanProgress(
            scannedBytes: raw.scanned_bytes,
            fileCount: Int(raw.file_count),
            folderCount: Int(raw.folder_count),
            currentPath: currentPath,
            topPreviewChildren: preview,
            elapsedSeconds: raw.elapsed_seconds
        )
    )
}

/// High-speed multi-threaded macOS disk usage & folder size engine backed by Rust (`filo-disk-rs`)
/// using Darwin `getattrlistbulk(2)` bulk kernel syscalls with automatic `read_dir` fallback.
public enum DiskAnalysisEngine {
    private static let binaryMagic: UInt32 = 0x4144_4C46
    private static let binaryVersion: UInt32 = 1

    /// Multi-threaded Rust folder size calculation (synchronous).
    public static func computeFolderSize(
        at url: URL,
        maxThreads: Int = 4,
        progressInterval: TimeInterval = 0.12,
        onProgress: (@Sendable (FolderSizeSnapshot) -> Void)? = nil
    ) throws -> FolderSizeSnapshot {
        try Task.checkCancellation()
        let cancelHandle = RustCancelHandle()
        let res = computeFolderSizeInternal(
            at: url,
            maxThreads: maxThreads,
            progressInterval: progressInterval,
            cancelHandle: cancelHandle,
            onProgress: onProgress
        )
        if res.wasCancelled || Task.isCancelled {
            throw CancellationError()
        }
        return res.snapshot
    }

    /// Cooperative async folder size calculation that immediately cancels Rust worker threads on Swift Task cancel.
    public static func computeFolderSizeAsync(
        at url: URL,
        maxThreads: Int = 2,
        progressInterval: TimeInterval = 0.14,
        priority: TaskPriority = .utility,
        onProgress: (@Sendable (FolderSizeSnapshot) -> Void)? = nil
    ) async -> FolderSizeSnapshot? {
        let cancelHandle = RustCancelHandle()
        let detached = Task.detached(priority: priority) { () -> FolderSizeSnapshot? in
            let res = computeFolderSizeInternal(
                at: url,
                maxThreads: maxThreads,
                progressInterval: progressInterval,
                cancelHandle: cancelHandle,
                onProgress: onProgress
            )
            return res.wasCancelled ? nil : res.snapshot
        }
        return await withTaskCancellationHandler {
            await detached.value
        } onCancel: {
            cancelHandle.cancel()
            detached.cancel()
        }
    }

    private static func computeFolderSizeInternal(
        at url: URL,
        maxThreads: Int,
        progressInterval: TimeInterval,
        cancelHandle: RustCancelHandle,
        onProgress: (@Sendable (FolderSizeSnapshot) -> Void)?
    ) -> (snapshot: FolderSizeSnapshot, wasCancelled: Bool) {
        let path = url.standardizedFileURL.path
        let intervalMs = UInt32(max(0, Int((progressInterval * 1000).rounded())))
        let threads = UInt32(max(1, min(16, maxThreads)))

        let raw: FiloFolderSizeResult
        if let onProgress {
            let box = FolderSizeCallbackBox(onProgress)
            raw = withExtendedLifetime(box) {
                path.withCString { cPath in
                    filo_compute_folder_size(
                        cPath,
                        threads,
                        intervalMs,
                        cancelHandle.raw,
                        folderSizeCTrampoline,
                        Unmanaged.passUnretained(box).toOpaque()
                    )
                }
            }
        } else {
            raw = path.withCString { cPath in
                filo_compute_folder_size(cPath, threads, 0, cancelHandle.raw, nil, nil)
            }
        }

        let snap = FolderSizeSnapshot(
            sizeBytes: raw.size_bytes,
            allocatedBytes: raw.allocated_bytes,
            logicalBytes: raw.logical_bytes,
            fileCount: Int(raw.file_count),
            folderCount: Int(raw.folder_count),
            isPartial: false
        )
        return (snap, raw.was_cancelled != 0)
    }

    /// Multi-threaded hierarchical disk scan powered by Rust `getattrlistbulk` (synchronous).
    public static func scan(
        rootURL: URL,
        maxLargestFiles: Int = 300,
        maxDirectFilesPerFolder: Int = 180,
        progressInterval: TimeInterval = 0.14,
        onProgress: (@Sendable (DiskScanProgress) -> Void)? = nil
    ) -> DiskAnalysisResult {
        let cancelHandle = RustCancelHandle()
        return scanInternal(
            rootURL: rootURL,
            maxLargestFiles: maxLargestFiles,
            maxDirectFilesPerFolder: maxDirectFilesPerFolder,
            progressInterval: progressInterval,
            cancelHandle: cancelHandle,
            onProgress: onProgress
        )
    }

    /// Cooperative async hierarchical disk scan whose cancellation instantly halts all Rust worker threads.
    public static func scanAsync(
        rootURL: URL,
        maxLargestFiles: Int = 300,
        maxDirectFilesPerFolder: Int = 180,
        progressInterval: TimeInterval = 0.12,
        onProgress: (@Sendable (DiskScanProgress) -> Void)? = nil
    ) async -> DiskAnalysisResult {
        let cancelHandle = RustCancelHandle()
        let detached = Task.detached(priority: .userInitiated) {
            scanInternal(
                rootURL: rootURL,
                maxLargestFiles: maxLargestFiles,
                maxDirectFilesPerFolder: maxDirectFilesPerFolder,
                progressInterval: progressInterval,
                cancelHandle: cancelHandle,
                onProgress: onProgress
            )
        }
        return await withTaskCancellationHandler {
            await detached.value
        } onCancel: {
            cancelHandle.cancel()
            detached.cancel()
        }
    }

    private static func scanInternal(
        rootURL: URL,
        maxLargestFiles: Int,
        maxDirectFilesPerFolder: Int,
        progressInterval: TimeInterval,
        cancelHandle: RustCancelHandle,
        onProgress: (@Sendable (DiskScanProgress) -> Void)?
    ) -> DiskAnalysisResult {
        let cleanRoot = rootURL.standardizedFileURL
        let rootPath = cleanRoot.path
        let displayName = rootPath == "/"
            ? (DiskVolumeInfo.volumeInfo(for: cleanRoot)?.name ?? "Macintosh HD")
            : cleanRoot.lastPathComponent
        let intervalMs = UInt32(max(0, Int((progressInterval * 1000).rounded())))

        let rawBuf: FiloBinaryBuffer
        if let onProgress {
            let box = DiskScanCallbackBox(onProgress)
            rawBuf = withExtendedLifetime(box) {
                rootPath.withCString { cPath in
                    displayName.withCString { cName in
                        filo_scan_disk(
                            cPath,
                            cName,
                            UInt32(max(10, maxLargestFiles)),
                            UInt32(max(16, maxDirectFilesPerFolder)),
                            intervalMs,
                            cancelHandle.raw,
                            diskScanCTrampoline,
                            Unmanaged.passUnretained(box).toOpaque()
                        )
                    }
                }
            }
        } else {
            rawBuf = rootPath.withCString { cPath in
                displayName.withCString { cName in
                    filo_scan_disk(
                        cPath,
                        cName,
                        UInt32(max(10, maxLargestFiles)),
                        UInt32(max(16, maxDirectFilesPerFolder)),
                        0,
                        cancelHandle.raw,
                        nil,
                        nil
                    )
                }
            }
        }
        defer { filo_binary_buffer_free(rawBuf) }

        if let ptr = rawBuf.ptr, rawBuf.len > 0,
           let decoded = decodeBinaryResult(
               buffer: UnsafeBufferPointer(start: ptr, count: rawBuf.len),
               fallbackRootURL: cleanRoot
           ) {
            return decoded
        }

        let empty = DiskAnalysisNode(
            id: rootPath,
            name: displayName,
            isDirectory: true,
            sizeBytes: 0,
            allocatedBytes: 0,
            logicalBytes: 0,
            fileCount: 0,
            folderCount: 0
        )
        return DiskAnalysisResult(
            rootURL: cleanRoot,
            rootNode: empty,
            largestFiles: [],
            categoryBreakdown: [],
            skippedCount: 0,
            wasCancelled: false,
            durationSeconds: 0
        )
    }

    // MARK: - Compact Little-Endian Binary Decoder

    private struct BinaryReader {
        let ptr: UnsafePointer<UInt8>
        let count: Int
        var offset: Int = 0

        @inline(__always)
        mutating func readU8() -> UInt8? {
            guard offset + 1 <= count else { return nil }
            let v = ptr[offset]
            offset += 1
            return v
        }

        @inline(__always)
        mutating func readU32() -> UInt32? {
            guard offset + 4 <= count else { return nil }
            var v: UInt32 = 0
            withUnsafeMutableBytes(of: &v) { dst in
                dst.copyMemory(from: UnsafeRawBufferPointer(start: ptr.advanced(by: offset), count: 4))
            }
            offset += 4
            return UInt32(littleEndian: v)
        }

        @inline(__always)
        mutating func readI32() -> Int32? {
            readU32().map { Int32(bitPattern: $0) }
        }

        @inline(__always)
        mutating func readU64() -> UInt64? {
            guard offset + 8 <= count else { return nil }
            var v: UInt64 = 0
            withUnsafeMutableBytes(of: &v) { dst in
                dst.copyMemory(from: UnsafeRawBufferPointer(start: ptr.advanced(by: offset), count: 8))
            }
            offset += 8
            return UInt64(littleEndian: v)
        }

        @inline(__always)
        mutating func readI64() -> Int64? {
            readU64().map { Int64(bitPattern: $0) }
        }

        @inline(__always)
        mutating func readF64() -> Double? {
            readU64().map { Double(bitPattern: $0) }
        }

        @inline(__always)
        mutating func readString() -> String? {
            guard let lenU32 = readU32() else { return nil }
            let len = Int(lenU32)
            guard offset + len <= count else { return nil }
            let slice = UnsafeBufferPointer(start: ptr.advanced(by: offset), count: len)
            offset += len
            return String(decoding: slice, as: UTF8.self)
        }
    }

    private struct FlatDecodedNode {
        let id: String
        let name: String
        let parentIdx: Int
        let isDirectory: Bool
        let isPackage: Bool
        let isSynthetic: Bool
        let category: DiskFileCategory
        let sizeBytes: Int64
        let allocatedBytes: Int64
        let logicalBytes: Int64
        let fileCount: Int
        let folderCount: Int
        let modificationDate: Date?
    }

    private static func decodeBinaryResult(
        buffer: UnsafeBufferPointer<UInt8>,
        fallbackRootURL: URL
    ) -> DiskAnalysisResult? {
        guard let base = buffer.baseAddress else { return nil }
        var r = BinaryReader(ptr: base, count: buffer.count)

        guard let magic = r.readU32(), magic == binaryMagic,
              let version = r.readU32(), version == binaryVersion,
              let wasCancelledByte = r.readU8(),
              let skippedU64 = r.readU64(),
              let duration = r.readF64(),
              let rootPath = r.readString() else {
            return nil
        }

        guard let catCountU32 = r.readU32() else { return nil }
        let catCount = Int(catCountU32)
        var categories: [DiskCategoryStats] = []
        categories.reserveCapacity(catCount)
        for _ in 0..<catCount {
            guard let catID = r.readU8(),
                  let sizeBytes = r.readI64(),
                  let fileCount = r.readI64() else { return nil }
            categories.append(
                DiskCategoryStats(
                    category: DiskFileCategory(rustCategoryID: catID),
                    sizeBytes: sizeBytes,
                    fileCount: Int(fileCount)
                )
            )
        }

        guard let largestCountU32 = r.readU32() else { return nil }
        let largestCount = Int(largestCountU32)
        var largestFiles: [DiskFileEntry] = []
        largestFiles.reserveCapacity(largestCount)
        for _ in 0..<largestCount {
            guard let path = r.readString(),
                  let sizeBytes = r.readI64(),
                  let allocBytes = r.readI64(),
                  let logicalBytes = r.readI64(),
                  let mtimeSec = r.readI64(),
                  let catID = r.readU8() else { return nil }
            largestFiles.append(
                DiskFileEntry(
                    url: URL(fileURLWithPath: path),
                    sizeBytes: sizeBytes,
                    allocatedBytes: allocBytes,
                    logicalBytes: logicalBytes,
                    modificationDate: mtimeSec > 0 ? Date(timeIntervalSince1970: TimeInterval(mtimeSec)) : nil,
                    category: DiskFileCategory(rustCategoryID: catID)
                )
            )
        }

        guard let nodeCountU32 = r.readU32(), nodeCountU32 > 0 else { return nil }
        let nodeCount = Int(nodeCountU32)
        var flatNodes: [FlatDecodedNode] = []
        flatNodes.reserveCapacity(nodeCount)

        for i in 0..<nodeCount {
            guard let flags = r.readU8(),
                  let catID = r.readU8(),
                  let parentI32 = r.readI32(),
                  let name = r.readString(),
                  let sizeBytes = r.readI64(),
                  let allocBytes = r.readI64(),
                  let logicalBytes = r.readI64(),
                  let fileCountU64 = r.readU64(),
                  let folderCountU64 = r.readU64(),
                  let mtimeSec = r.readI64() else { return nil }

            let isDir = (flags & (1 << 0)) != 0
            let isPkg = (flags & (1 << 1)) != 0
            let isSyn = (flags & (1 << 2)) != 0
            let hasMtime = (flags & (1 << 3)) != 0
            let parentIdx = Int(parentI32)

            let nodeID: String
            if i == 0 || parentIdx < 0 || parentIdx >= flatNodes.count {
                nodeID = rootPath
            } else {
                let parentPath = flatNodes[parentIdx].id
                if isSyn {
                    nodeID = "__other__::\(parentPath)"
                } else if parentPath == "/" {
                    nodeID = "/\(name)"
                } else {
                    nodeID = "\(parentPath)/\(name)"
                }
            }

            flatNodes.append(
                FlatDecodedNode(
                    id: nodeID,
                    name: name,
                    parentIdx: parentIdx,
                    isDirectory: isDir,
                    isPackage: isPkg,
                    isSynthetic: isSyn,
                    category: DiskFileCategory(rustCategoryID: catID),
                    sizeBytes: sizeBytes,
                    allocatedBytes: allocBytes,
                    logicalBytes: logicalBytes,
                    fileCount: Int(min(fileCountU64, UInt64(Int.max))),
                    folderCount: Int(min(folderCountU64, UInt64(Int.max))),
                    modificationDate: hasMtime ? Date(timeIntervalSince1970: TimeInterval(mtimeSec)) : nil
                )
            )
        }

        // Single reverse pass builds immutable DiskAnalysisNode tree with zero HashMap lookups or URL allocations!
        var childrenBuckets = Array(repeating: [DiskAnalysisNode](), count: nodeCount)
        var builtRoot: DiskAnalysisNode?

        for i in stride(from: nodeCount - 1, through: 0, by: -1) {
            let f = flatNodes[i]
            var kids = childrenBuckets[i]
            childrenBuckets[i] = []
            if kids.count > 1 {
                kids.sort { lhs, rhs in
                    if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            }
            let node = DiskAnalysisNode(
                id: f.id,
                name: f.name,
                isDirectory: f.isDirectory,
                isPackage: f.isPackage,
                isSyntheticGroup: f.isSynthetic,
                sizeBytes: f.sizeBytes,
                allocatedBytes: f.allocatedBytes,
                logicalBytes: f.logicalBytes,
                fileCount: f.fileCount,
                folderCount: f.folderCount,
                modificationDate: f.modificationDate,
                category: f.category,
                children: kids
            )
            if i == 0 {
                builtRoot = node
            } else if f.parentIdx >= 0 && f.parentIdx < i {
                childrenBuckets[f.parentIdx].append(node)
            }
        }

        guard let rootNode = builtRoot else { return nil }
        return DiskAnalysisResult(
            rootURL: URL(fileURLWithPath: rootPath).standardizedFileURL,
            rootNode: rootNode,
            largestFiles: largestFiles,
            categoryBreakdown: categories,
            skippedCount: Int(min(skippedU64, UInt64(Int.max))),
            wasCancelled: wasCancelledByte != 0,
            durationSeconds: duration
        )
    }
}

// MARK: - Squarified Treemap Layout Engine (Pure Geometry)

public struct TreemapRect: Identifiable, Equatable, Sendable {
    public let id: String
    public let rect: CGRect
    public let value: Int64

    public init(id: String, rect: CGRect, value: Int64) {
        self.id = id
        self.rect = rect
        self.value = value
    }
}

public enum TreemapLayoutEngine {
    /// Computes a deterministic squarified treemap layout (Bruls-Huizing-van Wijk) so tiles stay well-proportioned.
    public static func squarify(
        items: [(id: String, value: Int64)],
        in bounds: CGRect
    ) -> [TreemapRect] {
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        let positive = items
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
        let totalValue = positive.reduce(Int64(0)) { $0 + $1.value }
        guard totalValue > 0 else { return [] }

        let totalArea = Double(bounds.width * bounds.height)
        let scale = totalArea / Double(totalValue)
        var remaining = positive.map { (id: $0.id, value: $0.value, area: Double($0.value) * scale) }

        var output: [TreemapRect] = []
        output.reserveCapacity(remaining.count)
        var canvas = bounds

        while !remaining.isEmpty && canvas.width > 0.5 && canvas.height > 0.5 {
            let shortSide = Double(min(canvas.width, canvas.height))
            var row: [(id: String, value: Int64, area: Double)] = []
            var rowArea: Double = 0

            row.append(remaining.removeFirst())
            rowArea = row[0].area

            while let next = remaining.first {
                let currentWorst = worstAspectRatio(areas: row.map(\.area), totalArea: rowArea, side: shortSide)
                let candidateWorst = worstAspectRatio(
                    areas: row.map(\.area) + [next.area],
                    totalArea: rowArea + next.area,
                    side: shortSide
                )
                if candidateWorst <= currentWorst {
                    row.append(remaining.removeFirst())
                    rowArea += next.area
                } else {
                    break
                }
            }

            if canvas.width >= canvas.height {
                let stripWidth = rowArea / Double(canvas.height)
                var cursorY = Double(canvas.minY)
                for item in row {
                    let h = stripWidth > 0 ? (item.area / stripWidth) : 0
                    let r = CGRect(x: Double(canvas.minX), y: cursorY, width: stripWidth, height: h)
                    output.append(TreemapRect(id: item.id, rect: r, value: item.value))
                    cursorY += h
                }
                canvas = CGRect(
                    x: canvas.minX + CGFloat(stripWidth),
                    y: canvas.minY,
                    width: max(0, canvas.width - CGFloat(stripWidth)),
                    height: canvas.height
                )
            } else {
                let stripHeight = rowArea / Double(canvas.width)
                var cursorX = Double(canvas.minX)
                for item in row {
                    let w = stripHeight > 0 ? (item.area / stripHeight) : 0
                    let r = CGRect(x: cursorX, y: Double(canvas.minY), width: w, height: stripHeight)
                    output.append(TreemapRect(id: item.id, rect: r, value: item.value))
                    cursorX += w
                }
                canvas = CGRect(
                    x: canvas.minX,
                    y: canvas.minY + CGFloat(stripHeight),
                    width: canvas.width,
                    height: max(0, canvas.height - CGFloat(stripHeight))
                )
            }
        }

        return output
    }

    private static func worstAspectRatio(areas: [Double], totalArea: Double, side: Double) -> Double {
        guard side > 0, totalArea > 0, let maxArea = areas.max(), let minArea = areas.min(), minArea > 0 else {
            return .infinity
        }
        let s2 = side * side
        let a2 = totalArea * totalArea
        return max((s2 * maxArea) / a2, a2 / (s2 * minArea))
    }
}

// MARK: - Bounded Real-Time Folder Size Service

private actor ConcurrencyLimiter {
    private let maxConcurrent: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func acquire() async {
        if active < maxConcurrent {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            active = max(0, active - 1)
        }
    }
}

/// Centralized, bounded-cache, cancellable real-time folder size calculator powered by `filo-disk-rs`,
/// shared across Browser tabs, Preview Inspector, Get Info panel, and Disk Space Analyzer.
@MainActor
public final class FolderSizeService: ObservableObject {
    public static let shared = FolderSizeService()

    @Published public private(set) var invalidationCounter: UInt64 = 0

    private let maxCacheEntries = 4000
    private var cache: [String: FolderSizeSnapshot] = [:]
    private var cacheOrder: [String] = []
    private var activeBatchTasks: [UUID: Task<Void, Never>] = [:]
    private var batchGenerations: [UUID: UInt64] = [:]
    private var priorityTasks: [String: Task<Void, Never>] = [:]
    private let limiter = ConcurrencyLimiter(maxConcurrent: 3)

    public init() {}

    public func cachedSize(for url: URL) -> FolderSizeSnapshot? {
        cache[url.standardizedFileURL.path]
    }

    public func cachedSize(forPath path: String) -> FolderSizeSnapshot? {
        cache[URL(fileURLWithPath: path).standardizedFileURL.path]
    }

    public func store(_ snapshot: FolderSizeSnapshot, forPath path: String) {
        let key = URL(fileURLWithPath: path).standardizedFileURL.path
        if cache[key] == nil {
            cacheOrder.append(key)
            if cacheOrder.count > maxCacheEntries {
                let overflow = cacheOrder.count - maxCacheEntries
                let evicted = cacheOrder.prefix(overflow)
                for old in evicted {
                    cache.removeValue(forKey: old)
                }
                cacheOrder.removeFirst(overflow)
            }
        }
        cache[key] = snapshot
    }

    /// Seeds the folder size cache from a completed Disk Analysis tree so subsequent browsing is instantaneous.
    public func seed(from rootNode: DiskAnalysisNode) {
        var queue: [DiskAnalysisNode] = [rootNode]
        var seeded = 0
        let budget = maxCacheEntries / 2
        while !queue.isEmpty && seeded < budget {
            let node = queue.removeFirst()
            if node.isDirectory && !node.isSyntheticGroup {
                let snap = FolderSizeSnapshot(
                    sizeBytes: node.sizeBytes,
                    allocatedBytes: node.allocatedBytes,
                    logicalBytes: node.logicalBytes,
                    fileCount: node.fileCount,
                    folderCount: node.folderCount,
                    isPartial: false
                )
                store(snap, forPath: node.id)
                seeded += 1
                for child in node.children where child.isDirectory && !child.isSyntheticGroup {
                    queue.append(child)
                }
            }
        }
    }

    /// Invalidates cached sizes for the affected URLs and all of their ancestor directories up to `/`.
    public func invalidate(ancestorsOf urls: [URL]) {
        guard !urls.isEmpty else { return }
        var removedAny = false
        for url in urls {
            var current = url.standardizedFileURL
            while true {
                let path = current.path
                if cache.removeValue(forKey: path) != nil {
                    removedAny = true
                }
                let parent = current.deletingLastPathComponent().standardizedFileURL
                if parent.path == path || path == "/" {
                    break
                }
                current = parent
            }
        }
        if removedAny {
            cacheOrder.removeAll { cache[$0] == nil }
            invalidationCounter &+= 1
        }
    }

    public func clearCache() {
        cache.removeAll()
        cacheOrder.removeAll()
        invalidationCounter &+= 1
    }

    public func cancelBatch(token: UUID) {
        batchGenerations[token, default: 0] &+= 1
        activeBatchTasks.removeValue(forKey: token)?.cancel()
    }

    /// Returns whether a directory is safe to auto-size in the background (local volume, non-virtual mount).
    public static func shouldAutoCalculate(url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if path == "/" || path == "/dev" || path == "/Volumes" || path.hasPrefix("/System/Volumes") {
            return false
        }
        if let vals = try? url.resourceValues(forKeys: [.volumeIsLocalKey]), vals.volumeIsLocal == false {
            return false
        }
        return true
    }

    /// Schedules real-time Rust parallel size calculation for a batch of folders/packages belonging to a browser tab.
    public func scheduleBatch(
        urls: [URL],
        token: UUID,
        scopeManager: SecurityScopeManager?,
        onUpdate: @escaping @MainActor (_ path: String, _ snapshot: FolderSizeSnapshot) -> Void
    ) {
        cancelBatch(token: token)
        guard !urls.isEmpty else { return }

        var pending: [URL] = []
        for rawURL in urls {
            let clean = rawURL.standardizedFileURL
            let path = clean.path
            if let cached = cache[path], !cached.isPartial {
                onUpdate(path, cached)
                continue
            }
            guard Self.shouldAutoCalculate(url: clean) else { continue }
            pending.append(clean)
        }

        guard !pending.isEmpty else { return }

        let generation = (batchGenerations[token] ?? 0) &+ 1
        batchGenerations[token] = generation

        let limiter = self.limiter
        let emitPartial: @Sendable (String, FolderSizeSnapshot) -> Void = { [weak self] folderPath, partial in
            guard let service = self else { return }
            Task { @MainActor in
                guard service.batchGenerations[token] == generation else { return }
                onUpdate(folderPath, partial)
            }
        }
        let emitFinal: @Sendable (String, FolderSizeSnapshot) -> Void = { [weak self] folderPath, finalSnapshot in
            guard let service = self else { return }
            Task { @MainActor in
                guard service.batchGenerations[token] == generation else { return }
                service.store(finalSnapshot, forPath: folderPath)
                onUpdate(folderPath, finalSnapshot)
            }
        }

        let batchTask = Task {
            let maxInFlight = 3
            var nextIndex = 0
            await withTaskGroup(of: Void.self) { group in
                func enqueueNext() {
                    guard nextIndex < pending.count, !Task.isCancelled else { return }
                    let folderURL = pending[nextIndex]
                    nextIndex += 1
                    let folderPath = folderURL.path
                    group.addTask {
                        await limiter.acquire()
                        defer {
                            Task { await limiter.release() }
                        }
                        if Task.isCancelled { return }
                        let scopeToken = await MainActor.run {
                            scopeManager?.beginAccess(to: [folderURL])
                        }
                        defer { scopeToken?.endAccess() }
                        let finalSnapshot = await DiskAnalysisEngine.computeFolderSizeAsync(
                            at: folderURL,
                            maxThreads: 2,
                            progressInterval: 0.14,
                            priority: .utility
                        ) { partial in
                            emitPartial(folderPath, partial)
                        }

                        guard !Task.isCancelled, let finalSnapshot else { return }
                        emitFinal(folderPath, finalSnapshot)
                    }
                }

                for _ in 0..<min(maxInFlight, pending.count) {
                    enqueueNext()
                }
                while await group.next() != nil {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    enqueueNext()
                }
            }
        }
        activeBatchTasks[token] = batchTask
    }

    /// Prioritized single-folder size calculation (for Preview Inspector and Get Info), bypassing auto-size toggle.
    @discardableResult
    public func calculatePriority(
        url: URL,
        forceRefresh: Bool = false,
        scopeManager: SecurityScopeManager?,
        onUpdate: @escaping @MainActor (FolderSizeSnapshot) -> Void
    ) -> Task<Void, Never> {
        let clean = url.standardizedFileURL
        let path = clean.path
        if !forceRefresh, let cached = cache[path], !cached.isPartial {
            onUpdate(cached)
            return Task {}
        }

        priorityTasks[path]?.cancel()
        let task = Task { [weak self] in
            let scopeToken = scopeManager?.beginAccess(to: [clean])
            defer { scopeToken?.endAccess() }
            let result = await DiskAnalysisEngine.computeFolderSizeAsync(
                at: clean,
                maxThreads: 4,
                progressInterval: 0.10,
                priority: .userInitiated
            ) { partial in
                Task { @MainActor in
                    onUpdate(partial)
                }
            }

            guard !Task.isCancelled, let result else { return }
            self?.store(result, forPath: path)
            onUpdate(result)
            self?.priorityTasks.removeValue(forKey: path)
        }
        priorityTasks[path] = task
        return task
    }
}
