import AppKit
import Foundation
import UniformTypeIdentifiers

public enum SortField: String, CaseIterable, Codable, Identifiable, Sendable {
    case name
    case dateModified
    case size
    case kind
    case dateCreated

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .name: return "名称"
        case .dateModified: return "修改日期"
        case .size: return "大小"
        case .kind: return "种类"
        case .dateCreated: return "创建日期"
        }
    }
}

public enum FileSortOrder: String, Codable, Sendable {
    case ascending
    case descending

    public mutating func toggle() {
        self = (self == .ascending) ? .descending : .ascending
    }
}

public enum ViewMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case list
    case icon

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .list: return "列表"
        case .icon: return "图标"
        }
    }

    public var systemImage: String {
        switch self {
        case .list: return "list.bullet"
        case .icon: return "square.grid.2x2"
        }
    }
}

public enum SearchScope: String, CaseIterable, Codable, Identifiable, Sendable {
    case currentFolder
    case authorizedFolders

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .currentFolder: return "此文件夹"
        case .authorizedFolders: return "已授权位置"
        }
    }
}

public struct FileItem: Identifiable, Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        case disk(URL)
        case archiveEntry(
            archiveURL: URL,
            innerPath: String,
            compressedSize: UInt64,
            uncompressedSize: UInt64,
            isEncrypted: Bool
        )
    }

    // Kept solely as the compatibility definition; callers should query `ArchiveFormatRegistry.shared` / `isBrowseableArchive`.
    public static let browseableZipExtensions: Set<String> = ["zip", "cbz", "epub"]
    public static var extractableArchiveExtensions: Set<String> {
        ArchiveFormatRegistry.shared.extractableExtensions
    }

    public let id: String
    public let source: Source
    public let name: String
    public let displayName: String
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isHidden: Bool
    public let isSymbolicLink: Bool
    /// When this item is a POSIX symlink or Finder alias pointing to a browsable folder,
    /// holds the resolved target directory URL so navigation and drops work seamlessly.
    public let resolvedTargetDirectoryURL: URL?
    public let fileSize: Int64?
    public let modificationDate: Date?
    public let creationDate: Date?
    public let kindDescription: String
    public let contentTypeIdentifier: String?
    public let tagNames: [String]
    public let parentPath: String

    public init(
        id: String,
        source: Source,
        name: String,
        displayName: String,
        isDirectory: Bool,
        isPackage: Bool = false,
        isHidden: Bool = false,
        isSymbolicLink: Bool = false,
        resolvedTargetDirectoryURL: URL? = nil,
        fileSize: Int64?,
        modificationDate: Date?,
        creationDate: Date?,
        kindDescription: String,
        contentTypeIdentifier: String?,
        tagNames: [String] = [],
        parentPath: String
    ) {
        self.id = id
        self.source = source
        self.name = name
        self.displayName = displayName
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.isSymbolicLink = isSymbolicLink
        self.resolvedTargetDirectoryURL = resolvedTargetDirectoryURL
        self.fileSize = fileSize
        self.modificationDate = modificationDate
        self.creationDate = creationDate
        self.kindDescription = kindDescription
        self.contentTypeIdentifier = contentTypeIdentifier
        self.tagNames = tagNames
        self.parentPath = parentPath
    }

    public var url: URL? {
        if case .disk(let url) = source {
            return url
        }
        return nil
    }

    public var isArchiveEntry: Bool {
        if case .archiveEntry = source { return true }
        return false
    }

    public var archiveInfo: (archiveURL: URL, innerPath: String, compressedSize: UInt64, uncompressedSize: UInt64, isEncrypted: Bool)? {
        if case .archiveEntry(let archiveURL, let innerPath, let compressed, let uncompressed, let encrypted) = source {
            return (archiveURL, innerPath, compressed, uncompressed, encrypted)
        }
        return nil
    }

    public var pathExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    public var fullPath: String {
        switch source {
        case .disk(let url):
            return url.standardizedFileURL.path
        case .archiveEntry(let archiveURL, let innerPath, _, _, _):
            return "\(archiveURL.standardizedFileURL.path) :: /\(innerPath)"
        }
    }

    public var isBrowseableZip: Bool {
        guard !isDirectory else { return false }
        return ArchiveFormatRegistry.shared.isZipContainerExtension(pathExtension)
    }

    public var isBrowseableArchive: Bool {
        guard !isDirectory else { return false }
        return ArchiveFormatRegistry.shared.isBrowseableFileName(name)
    }

    public var isDiskImage: Bool {
        guard !isDirectory else { return false }
        return ArchiveFormatRegistry.shared.descriptor(forFileName: name)?.isDiskImage ?? false
    }

    public var isDmg: Bool {
        guard !isDirectory else { return false }
        return ArchiveFormatRegistry.shared.descriptor(forFileName: name)?.isDmg ?? false
    }

    public var isPayloadBinName: Bool {
        !isDirectory && name.lowercased() == "payload.bin"
    }

    public func isPayloadFileOnDisk() -> Bool {
        guard !isDirectory, let url else { return false }
        guard isPayloadBinName || pathExtension == "bin" else { return false }
        return PayloadParser.hasCrAUMagic(at: url)
    }

    public var isExtractableArchive: Bool {
        guard !isDirectory, url != nil else { return false }
        return ArchiveFormatRegistry.shared.isExtractableFileName(name)
    }

    public var isNavigableFolder: Bool {
        isDirectory && !isPackage
    }

    public var contentType: UTType? {
        if let contentTypeIdentifier, let type = UTType(contentTypeIdentifier) {
            return type
        }
        if isDirectory {
            return .folder
        }
        return UTType(filenameExtension: pathExtension)
    }

    public var finderTags: [FinderTag] {
        FinderTag.resolveTags(from: tagNames)
    }

    public var isEncryptedArchiveEntry: Bool {
        if case .archiveEntry(_, _, _, _, let encrypted) = source {
            return encrypted
        }
        return false
    }

    public func icon(size: CGFloat = 32) -> NSImage {
        switch source {
        case .disk(let url):
            let img = NSWorkspace.shared.icon(forFile: url.path)
            img.size = NSSize(width: size, height: size)
            return img
        case .archiveEntry:
            let img: NSImage
            if isDirectory {
                img = NSWorkspace.shared.icon(for: .folder)
            } else if let ut = contentType {
                img = NSWorkspace.shared.icon(for: ut)
            } else {
                img = NSWorkspace.shared.icon(for: .data)
            }
            img.size = NSSize(width: size, height: size)
            return img
        }
    }

    public static let diskResourceKeys: Set<URLResourceKey> = [
        .nameKey,
        .localizedNameKey,
        .isDirectoryKey,
        .isPackageKey,
        .isHiddenKey,
        .isSymbolicLinkKey,
        .isAliasFileKey,
        .fileSizeKey,
        .totalFileSizeKey,
        .contentModificationDateKey,
        .creationDateKey,
        .localizedTypeDescriptionKey,
        .contentTypeKey,
        .tagNamesKey
    ]

    public static func fromDiskURL(_ url: URL, values preloaded: URLResourceValues? = nil) -> FileItem {
        let values = preloaded ?? (try? url.resourceValues(forKeys: diskResourceKeys))
        let name = values?.name ?? url.lastPathComponent
        let displayName = values?.localizedName ?? name
        var isDirectory = values?.isDirectory ?? false
        var isPackage = values?.isPackage ?? false
        let isHidden = (values?.isHidden ?? false) || name.hasPrefix(".")
        let isSymLink = values?.isSymbolicLink ?? false
        let isAlias = values?.isAliasFile ?? false
        var resolvedDirURL: URL?
        // POSIX symlinks (e.g. DMG's Applications -> /Applications) and Finder aliases report
        // isDirectory == false; resolve them so folder navigation and drop targets work natively.
        if !isDirectory && (isSymLink || isAlias) {
            let resolved: URL?
            if isSymLink {
                resolved = url.resolvingSymlinksInPath().standardizedFileURL
            } else {
                resolved = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]).standardizedFileURL
            }
            if let resolved,
               let rVals = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
               (rVals.isDirectory ?? false),
               !(rVals.isPackage ?? false) {
                isDirectory = true
                isPackage = false
                resolvedDirURL = resolved
            }
        }
        let size: Int64?
        if isDirectory && !isPackage {
            size = nil
        } else if let fileSize = values?.fileSize {
            size = Int64(fileSize)
        } else if let total = values?.totalFileSize {
            size = Int64(total)
        } else {
            size = nil
        }

        let contentType = values?.contentType
        let genericKinds: Set<String> = ["文稿", "Document", "Data", "Binary File", "Unix Executable File", "磁盘映像"]
        let kind: String
        if let localized = values?.localizedTypeDescription, !localized.isEmpty,
           !genericKinds.contains(localized) {
            kind = localized
        } else if isDirectory {
            kind = "文件夹"
        } else if let customKind = ArchiveFormatRegistry.shared.descriptor(forFileName: name)?.displayName {
            kind = customKind
        } else if let localized = values?.localizedTypeDescription, !localized.isEmpty {
            kind = localized
        } else if let desc = contentType?.localizedDescription, !desc.isEmpty {
            kind = desc
        } else {
            kind = "文稿"
        }

        return FileItem(
            id: url.standardizedFileURL.path,
            source: .disk(url.standardizedFileURL),
            name: name,
            displayName: displayName,
            isDirectory: isDirectory,
            isPackage: isPackage,
            isHidden: isHidden,
            isSymbolicLink: isSymLink,
            resolvedTargetDirectoryURL: resolvedDirURL,
            fileSize: size,
            modificationDate: values?.contentModificationDate,
            creationDate: values?.creationDate,
            kindDescription: kind,
            contentTypeIdentifier: contentType?.identifier,
            tagNames: values?.tagNames ?? [],
            parentPath: url.standardizedFileURL.deletingLastPathComponent().path
        )
    }

    public static func sort(
        _ items: [FileItem],
        by field: SortField,
        order: FileSortOrder,
        foldersFirst: Bool = true,
        sizeOverride: ((FileItem) -> Int64?)? = nil
    ) -> [FileItem] {
        items.sorted { lhs, rhs in
            if foldersFirst && lhs.isNavigableFolder != rhs.isNavigableFolder {
                return lhs.isNavigableFolder
            }

            let comparison: ComparisonResult
            switch field {
            case .name:
                comparison = lhs.displayName.localizedStandardCompare(rhs.displayName)
            case .dateModified:
                let ld = lhs.modificationDate ?? .distantPast
                let rd = rhs.modificationDate ?? .distantPast
                comparison = ld.compare(rd)
            case .dateCreated:
                let ld = lhs.creationDate ?? .distantPast
                let rd = rhs.creationDate ?? .distantPast
                comparison = ld.compare(rd)
            case .size:
                let ls = sizeOverride?(lhs) ?? lhs.fileSize ?? -1
                let rs = sizeOverride?(rhs) ?? rhs.fileSize ?? -1
                if ls == rs {
                    comparison = .orderedSame
                } else {
                    comparison = ls < rs ? .orderedAscending : .orderedDescending
                }
            case .kind:
                comparison = lhs.kindDescription.localizedStandardCompare(rhs.kindDescription)
            }

            if comparison == .orderedSame {
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
            return order == .ascending ? (comparison == .orderedAscending) : (comparison == .orderedDescending)
        }
    }
}

public enum FileFormatting {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    private static let fullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .long
        f.timeStyle = .medium
        return f
    }()

    public static func formatSize(_ bytes: Int64?) -> String {
        guard let bytes else { return "--" }
        return byteFormatter.string(fromByteCount: bytes)
    }

    public static func formatUnsignedSize(_ bytes: UInt64) -> String {
        byteFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
    }

    public static func formatDate(_ date: Date?) -> String {
        guard let date else { return "--" }
        return dateFormatter.string(from: date)
    }

    public static func formatFullDate(_ date: Date?) -> String {
        guard let date else { return "--" }
        return fullDateFormatter.string(from: date)
    }
}

/// Shared thread-safe bounded icon cache keyed by item ID + point size bucket so tab switches
/// hit RAM instead of synchronous LaunchServices disk-icon lookups on the main thread.
public final class FileIconCache: @unchecked Sendable {
    public static let shared = FileIconCache()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 2000
        return c
    }()

    public func icon(for item: FileItem, size: CGFloat) -> NSImage {
        let bucket = Int(size.rounded())
        let key = "\(item.id)#\(bucket)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let img = item.icon(size: size)
        cache.setObject(img, forKey: key)
        return img
    }

    public func prewarm(items: [FileItem], size: CGFloat = 18, limit: Int = 40) {
        for item in items.prefix(limit) {
            _ = icon(for: item, size: size)
        }
    }
}
