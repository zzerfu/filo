import Foundation

public enum BrowserLocation: Hashable, Codable, Sendable {
    case directory(URL)
    case archive(archiveURL: URL, innerPath: String)
    case tag(FinderTag)

    public static func == (lhs: BrowserLocation, rhs: BrowserLocation) -> Bool {
        switch (lhs, rhs) {
        case (.directory(let a), .directory(let b)):
            return a.standardizedFileURL.path == b.standardizedFileURL.path
        case (.archive(let aURL, let aInner), .archive(let bURL, let bInner)):
            return aURL.standardizedFileURL.path == bURL.standardizedFileURL.path
                && normalizedArchivePath(aInner) == normalizedArchivePath(bInner)
        case (.tag(let a), .tag(let b)):
            return a == b
        default:
            return false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .directory(let url):
            hasher.combine(0)
            hasher.combine(url.standardizedFileURL.path)
        case .archive(let archiveURL, let innerPath):
            hasher.combine(1)
            hasher.combine(archiveURL.standardizedFileURL.path)
            hasher.combine(Self.normalizedArchivePath(innerPath))
        case .tag(let tag):
            hasher.combine(2)
            hasher.combine(tag)
        }
    }

    public static func normalizedArchivePath(_ raw: String) -> String {
        let trimmed = raw
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .filter { !$0.isEmpty && $0 != "." }
            .joined(separator: "/")
        return trimmed
    }

    public static let iCloudDriveURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
            .standardizedFileURL
    }()

    public var displayName: String {
        switch self {
        case .directory(let url):
            let cleanPath = url.standardizedFileURL.path
            if cleanPath == "/" {
                return FileManager.default.displayName(atPath: "/")
            }
            if cleanPath == Self.iCloudDriveURL.path {
                return "iCloud 云盘"
            }
            if cleanPath == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path {
                return url.lastPathComponent
            }
            return FileManager.default.displayName(atPath: url.path)
        case .archive(let archiveURL, let innerPath):
            let normalized = Self.normalizedArchivePath(innerPath)
            if normalized.isEmpty {
                return archiveURL.lastPathComponent
            }
            return (normalized as NSString).lastPathComponent
        case .tag(let tag):
            return "标签：\(tag.displayName)"
        }
    }

    public var directoryURL: URL? {
        if case .directory(let url) = self {
            return url
        }
        return nil
    }

    public var archiveInfo: (archiveURL: URL, innerPath: String)? {
        if case .archive(let url, let innerPath) = self {
            return (url, Self.normalizedArchivePath(innerPath))
        }
        return nil
    }

    public var isArchive: Bool {
        if case .archive = self { return true }
        return false
    }

    public var isDirectory: Bool {
        if case .directory = self { return true }
        return false
    }

    public var isTag: Bool {
        if case .tag = self { return true }
        return false
    }

    public var parent: BrowserLocation? {
        switch self {
        case .directory(let url):
            let standardized = url.standardizedFileURL
            if standardized.path == "/" { return nil }
            let parentURL = standardized.deletingLastPathComponent()
            if parentURL.path == standardized.path { return nil }
            return .directory(parentURL)
        case .archive(let archiveURL, let innerPath):
            let normalized = Self.normalizedArchivePath(innerPath)
            if normalized.isEmpty {
                return .directory(archiveURL.deletingLastPathComponent())
            }
            let components = normalized.split(separator: "/").dropLast()
            let parentInner = components.joined(separator: "/")
            return .archive(archiveURL: archiveURL, innerPath: parentInner)
        case .tag:
            return nil
        }
    }

    public var canonicalPath: String {
        switch self {
        case .directory(let url):
            return url.standardizedFileURL.path
        case .archive(let archiveURL, let innerPath):
            let normalized = Self.normalizedArchivePath(innerPath)
            if normalized.isEmpty {
                return archiveURL.standardizedFileURL.path
            }
            return "\(archiveURL.standardizedFileURL.path) :: /\(normalized)"
        case .tag(let tag):
            return "tag://\(tag.rawValue)"
        }
    }

    public var systemImageName: String {
        switch self {
        case .directory(let url):
            let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
            let path = url.standardizedFileURL.path
            if path == "/" { return "internaldrive" }
            if path == home { return "house" }
            if path == home + "/Desktop" { return "menubar.dock.rectangle" }
            if path == home + "/Downloads" { return "arrow.down.circle" }
            if path == home + "/Documents" { return "doc" }
            if path == home + "/Pictures" { return "photo" }
            if path == home + "/Movies" { return "film" }
            if path == home + "/Music" { return "music.note" }
            if path == "/Applications" { return "square.grid.2x2" }
            return "folder"
        case .archive:
            return "doc.zipper"
        case .tag:
            return "tag.fill"
        }
    }

    /// Breadcrumb segments for archive navigation (ZIP root + subdirectories).
    public var archivePathSegments: [(title: String, location: BrowserLocation)] {
        guard case .archive(let archiveURL, let innerPath) = self else { return [] }
        var segments: [(String, BrowserLocation)] = [
            (archiveURL.lastPathComponent, .archive(archiveURL: archiveURL, innerPath: ""))
        ]
        let parts = Self.normalizedArchivePath(innerPath).split(separator: "/").map(String.init)
        var running = ""
        for part in parts {
            running = running.isEmpty ? part : "\(running)/\(part)"
            segments.append((part, .archive(archiveURL: archiveURL, innerPath: running)))
        }
        return segments
    }
}
