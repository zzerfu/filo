import Foundation
import PDFKit
import UniformTypeIdentifiers

public enum LightningFileCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case folder
    case image
    case pdf
    case document
    case code
    case archive
    case media

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "全部"
        case .folder: return "文件夹"
        case .image: return "图片"
        case .pdf: return "PDF"
        case .document: return "文档"
        case .code: return "代码"
        case .archive: return "压缩包"
        case .media: return "音视频"
        }
    }

    public static func classify(ext: String, isDirectory: Bool) -> LightningFileCategory {
        if isDirectory { return .folder }
        let lower = ext.lowercased()
        if lower == "pdf" { return .pdf }
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp", "svg", "ico", "raw"].contains(lower) {
            return .image
        }
        if ["zip", "cbz", "tar", "gz", "tgz", "7z", "rar", "bz2", "xz", "dmg"].contains(lower) {
            return .archive
        }
        if ["mp4", "mov", "mkv", "avi", "m4v", "mp3", "m4a", "wav", "flac", "aac", "ogg", "webm"].contains(lower) {
            return .media
        }
        if ["swift", "py", "js", "ts", "tsx", "jsx", "rs", "go", "c", "h", "cpp", "hpp", "m", "mm", "java", "kt", "rb", "sh", "zsh", "json", "yaml", "yml", "toml", "xml", "html", "css", "sql"].contains(lower) {
            return .code
        }
        if ["md", "markdown", "txt", "rtf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "csv"].contains(lower) {
            return .document
        }
        return .all
    }
}

public struct ParsedLightningQuery: Sendable {
    public var freeTerms: [String] = []
    public var extensions: Set<String> = []
    public var pathFilters: [String] = []
    public var tagFilters: [String] = []
    public var contentTerms: [String] = []
    public var minBytes: Int64?
    public var maxBytes: Int64?

    public var isEmpty: Bool {
        freeTerms.isEmpty && extensions.isEmpty && pathFilters.isEmpty && tagFilters.isEmpty
            && contentTerms.isEmpty && minBytes == nil && maxBytes == nil
    }

    public static func parse(_ raw: String) -> ParsedLightningQuery {
        var result = ParsedLightningQuery()
        let tokens = raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for token in tokens {
            let lower = token.lowercased()
            if lower.hasPrefix("ext:") {
                let val = String(lower.dropFirst(4))
                for part in val.split(separator: ",") where !part.isEmpty {
                    result.extensions.insert(String(part).trimmingCharacters(in: CharacterSet(charactersIn: ".")))
                }
            } else if lower.hasPrefix("in:") {
                let val = String(token.dropFirst(3))
                if !val.isEmpty { result.pathFilters.append(val) }
            } else if lower.hasPrefix("tag:") {
                let val = String(token.dropFirst(4))
                if !val.isEmpty { result.tagFilters.append(val) }
            } else if lower.hasPrefix("content:") {
                let val = String(token.dropFirst(8))
                if !val.isEmpty { result.contentTerms.append(val) }
            } else if lower.hasPrefix("size:>") {
                result.minBytes = parseSizeBytes(String(lower.dropFirst(6)))
            } else if lower.hasPrefix("size:<") {
                result.maxBytes = parseSizeBytes(String(lower.dropFirst(6)))
            } else {
                result.freeTerms.append(token)
            }
        }
        return result
    }

    public static func parseSizeBytes(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        let multiplier: Double
        let numPart: String
        if trimmed.hasSuffix("gb") { multiplier = 1024 * 1024 * 1024; numPart = String(trimmed.dropLast(2)) }
        else if trimmed.hasSuffix("g") { multiplier = 1024 * 1024 * 1024; numPart = String(trimmed.dropLast(1)) }
        else if trimmed.hasSuffix("mb") { multiplier = 1024 * 1024; numPart = String(trimmed.dropLast(2)) }
        else if trimmed.hasSuffix("m") { multiplier = 1024 * 1024; numPart = String(trimmed.dropLast(1)) }
        else if trimmed.hasSuffix("kb") { multiplier = 1024; numPart = String(trimmed.dropLast(2)) }
        else if trimmed.hasSuffix("k") { multiplier = 1024; numPart = String(trimmed.dropLast(1)) }
        else if trimmed.hasSuffix("b") { multiplier = 1; numPart = String(trimmed.dropLast(1)) }
        else { multiplier = 1; numPart = trimmed }
        guard let value = Double(numPart) else { return nil }
        return Int64(value * multiplier)
    }
}

public struct IndexedFileEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let path: String
    public let ext: String
    public let isDirectory: Bool
    public let fileSize: Int64
    public let modificationDate: Date?
    public let tagNames: [String]
    public let category: LightningFileCategory

    public init(
        id: String,
        url: URL,
        name: String,
        path: String,
        ext: String,
        isDirectory: Bool,
        fileSize: Int64,
        modificationDate: Date?,
        tagNames: [String],
        category: LightningFileCategory
    ) {
        self.id = id
        self.url = url
        self.name = name
        self.path = path
        self.ext = ext
        self.isDirectory = isDirectory
        self.fileSize = fileSize
        self.modificationDate = modificationDate
        self.tagNames = tagNames
        self.category = category
    }
}

public struct LightningSearchHit: Identifiable, Hashable, Sendable {
    public let id: String
    public let entry: IndexedFileEntry
    public let snippet: String?

    public init(id: String, entry: IndexedFileEntry, snippet: String?) {
        self.id = id
        self.entry = entry
        self.snippet = snippet
    }
}

@MainActor
public final class LocalFileIndex: ObservableObject {
    public static let shared = LocalFileIndex()

    @Published public private(set) var entries: [IndexedFileEntry] = []
    @Published public private(set) var isIndexing: Bool = false
    @Published public private(set) var lastIndexedDate: Date?

    private var indexTask: Task<Void, Never>?
    private var rebuildEpoch: Int = 0
    private var mutationSeq: Int = 0
    private var inFlightUpsertCount: Int = 0
    private var pendingInvalidations: [(seq: Int, exact: Set<String>, prefixes: [String])] = []
    nonisolated private static let skippedDirs: Set<String> = [
        ".git", "node_modules", ".Trash", ".build", "DerivedData", "Library", ".Spotlight-V100", ".fseventsd"
    ]

    public init() {}

    public func defaultIndexRoots(scopeManager: SecurityScopeManager) -> [URL] {
        let auth = scopeManager.authorizedRootURLs
        if !auth.isEmpty { return auth }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let defaults = ["Desktop", "Downloads", "Documents", "Pictures", "Movies", "Music"]
            .map { home.appendingPathComponent($0) }
            .filter { fm.isReadableFile(atPath: $0.path) }
        return defaults.isEmpty ? [home] : defaults
    }

    public func rebuildIndex(roots: [URL], maxEntries: Int = 25_000, maxDepth: Int = 7) {
        indexTask?.cancel()
        rebuildEpoch &+= 1
        let epoch = rebuildEpoch
        pendingInvalidations.removeAll()
        isIndexing = true

        indexTask = Task { [weak self] in
            let built: [IndexedFileEntry] = await Task.detached(priority: .utility) {
                var results: [IndexedFileEntry] = []
                results.reserveCapacity(2000)
                var seen = Set<String>()
                let fm = FileManager.default
                let keys: [URLResourceKey] = [
                    .nameKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
                    .fileSizeKey, .contentModificationDateKey, .tagNamesKey
                ]

                func walk(_ dir: URL, depth: Int) {
                    if Task.isCancelled || results.count >= maxEntries || depth > maxDepth { return }
                    guard let children = try? fm.contentsOfDirectory(
                        at: dir,
                        includingPropertiesForKeys: keys,
                        options: [.skipsHiddenFiles]
                    ) else { return }

                    var subdirs: [URL] = []
                    for child in children {
                        if Task.isCancelled || results.count >= maxEntries { return }
                        let clean = child.standardizedFileURL
                        guard seen.insert(clean.path).inserted else { continue }
                        let vals = try? clean.resourceValues(forKeys: Set(keys))
                        let name = vals?.name ?? clean.lastPathComponent
                        let isDir = (vals?.isDirectory ?? false) && !(vals?.isPackage ?? false)
                        let ext = isDir ? "" : (name as NSString).pathExtension.lowercased()
                        let entry = IndexedFileEntry(
                            id: clean.path,
                            url: clean,
                            name: name,
                            path: clean.path,
                            ext: ext,
                            isDirectory: isDir,
                            fileSize: Int64(vals?.fileSize ?? 0),
                            modificationDate: vals?.contentModificationDate,
                            tagNames: vals?.tagNames ?? [],
                            category: LightningFileCategory.classify(ext: ext, isDirectory: isDir)
                        )
                        results.append(entry)

                        if isDir && vals?.isSymbolicLink != true && !Self.skippedDirs.contains(name) {
                            subdirs.append(clean)
                        }
                    }

                    for sub in subdirs {
                        if Task.isCancelled || results.count >= maxEntries { return }
                        walk(sub, depth: depth + 1)
                    }
                }

                for root in roots {
                    if Task.isCancelled || results.count >= maxEntries { break }
                    walk(root.standardizedFileURL, depth: 0)
                }
                return results
            }.value

            guard !Task.isCancelled, let self, self.rebuildEpoch == epoch else { return }
            self.entries = built
            self.isIndexing = false
            self.lastIndexedDate = Date()
        }
    }

    // MARK: - Incremental Updates

    /// Incrementally inserts or refreshes entries for newly created, copied, or modified URLs.
    @discardableResult
    public func upsert(urls: [URL]) -> Task<Void, Never> {
        guard !urls.isEmpty else { return Task {} }
        let cleanURLs = urls.map(\.standardizedFileURL)
        let startEpoch = rebuildEpoch
        let startSeq = mutationSeq
        inFlightUpsertCount += 1

        return Task { [weak self] in
            let updated: [IndexedFileEntry] = await Task.detached(priority: .utility) {
                let fm = FileManager.default
                let keys: Set<URLResourceKey> = [
                    .nameKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
                    .fileSizeKey, .contentModificationDateKey, .tagNamesKey
                ]
                var built: [IndexedFileEntry] = []
                for url in cleanURLs where fm.fileExists(atPath: url.path) {
                    if let entry = Self.makeEntry(for: url, keys: keys) {
                        built.append(entry)
                    }
                }
                return built
            }.value

            guard let self else { return }
            let invalidations = self.pendingInvalidations.filter { $0.seq > startSeq }
            self.inFlightUpsertCount = max(0, self.inFlightUpsertCount - 1)
            if self.inFlightUpsertCount == 0 {
                self.pendingInvalidations.removeAll()
            }

            // Discard stale updates if a full rebuild occurred while reading disk metadata.
            guard self.rebuildEpoch == startEpoch, !updated.isEmpty else { return }

            let fresh = updated.filter { entry in
                !invalidations.contains { inv in
                    inv.exact.contains(entry.path) || inv.prefixes.contains { entry.path.hasPrefix($0) }
                }
            }
            guard !fresh.isEmpty else { return }

            // Use uniquingKeysWith so unexpected duplicate IDs never trap.
            var indexByID = Dictionary(
                self.entries.enumerated().map { ($0.element.id, $0.offset) },
                uniquingKeysWith: { _, last in last }
            )
            for entry in fresh {
                if let idx = indexByID[entry.id] {
                    self.entries[idx] = entry
                } else {
                    indexByID[entry.id] = self.entries.count
                    self.entries.append(entry)
                }
            }
            self.lastIndexedDate = Date()
        }
    }

    /// Incrementally removes deleted or trashed URLs (and any indexed descendants of removed directories).
    public func remove(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let removedPaths = urls.map { $0.standardizedFileURL.path }
        let prefixes = removedPaths.map { $0 == "/" ? "/" : $0 + "/" }
        let exactSet = Set(removedPaths)
        recordInvalidation(exact: exactSet, prefixes: prefixes)

        guard !entries.isEmpty else { return }
        entries.removeAll { entry in
            if exactSet.contains(entry.path) { return true }
            return prefixes.contains { entry.path.hasPrefix($0) }
        }
        lastIndexedDate = Date()
    }

    /// Incrementally updates paths when items are renamed or moved in a single pass
    /// (avoiding chained double-rewrites and duplicate IDs).
    public func move(pairs: [(from: URL, to: URL)]) {
        guard !pairs.isEmpty else { return }
        let normalized = pairs
            .map { (from: $0.from.standardizedFileURL, to: $0.to.standardizedFileURL) }
            .filter { $0.from.path != $0.to.path }
        guard !normalized.isEmpty else { return }

        let oldExact = Set(normalized.map(\.from.path))
        let oldPrefixes = normalized.map { p -> String in
            let path = p.from.path
            return path == "/" ? "/" : path + "/"
        }
        recordInvalidation(exact: oldExact, prefixes: oldPrefixes)

        // Build lookup rules: prefer longest matching prefix for nested moves.
        let rules = normalized
            .map { (oldPath: $0.from.path, oldPrefix: $0.from.path == "/" ? "/" : $0.from.path + "/", newURL: $0.to, newPath: $0.to.path) }
            .sorted { $0.oldPath.count > $1.oldPath.count }

        var matchedExactOldPaths = Set<String>()
        var updatedEntries: [IndexedFileEntry] = []
        updatedEntries.reserveCapacity(entries.count)
        var positionByID: [String: Int] = [:]

        for current in entries {
            let rewritten: IndexedFileEntry
            if let rule = rules.first(where: { current.path == $0.oldPath }) {
                matchedExactOldPaths.insert(rule.oldPath)
                let newName = rule.newURL.lastPathComponent
                let newExt = current.isDirectory ? "" : (newName as NSString).pathExtension.lowercased()
                rewritten = IndexedFileEntry(
                    id: rule.newPath,
                    url: rule.newURL,
                    name: newName,
                    path: rule.newPath,
                    ext: newExt,
                    isDirectory: current.isDirectory,
                    fileSize: current.fileSize,
                    modificationDate: current.modificationDate,
                    tagNames: current.tagNames,
                    category: LightningFileCategory.classify(ext: newExt, isDirectory: current.isDirectory)
                )
            } else if let rule = rules.first(where: { current.path.hasPrefix($0.oldPrefix) }) {
                let suffix = String(current.path.dropFirst(rule.oldPrefix.count))
                let childNewPath = (rule.newPath as NSString).appendingPathComponent(suffix)
                let childNewURL = URL(fileURLWithPath: childNewPath)
                rewritten = IndexedFileEntry(
                    id: childNewPath,
                    url: childNewURL,
                    name: current.name,
                    path: childNewPath,
                    ext: current.ext,
                    isDirectory: current.isDirectory,
                    fileSize: current.fileSize,
                    modificationDate: current.modificationDate,
                    tagNames: current.tagNames,
                    category: current.category
                )
            } else {
                rewritten = current
            }

            if let existingIdx = positionByID[rewritten.id] {
                // Keep moved/newer entry over a stale entry occupying the same destination path.
                if rewritten.path != current.path {
                    updatedEntries[existingIdx] = rewritten
                }
            } else {
                positionByID[rewritten.id] = updatedEntries.count
                updatedEntries.append(rewritten)
            }
        }

        entries = updatedEntries
        let missingTargets = rules
            .filter { !matchedExactOldPaths.contains($0.oldPath) }
            .map(\.newURL)
        if !missingTargets.isEmpty {
            upsert(urls: missingTargets)
        }
        lastIndexedDate = Date()
    }

    private func recordInvalidation(exact: Set<String>, prefixes: [String]) {
        mutationSeq &+= 1
        if inFlightUpsertCount > 0 {
            pendingInvalidations.append((seq: mutationSeq, exact: exact, prefixes: prefixes))
        }
    }

    nonisolated private static func makeEntry(for url: URL, keys: Set<URLResourceKey>) -> IndexedFileEntry? {
        let clean = url.standardizedFileURL
        let vals = try? clean.resourceValues(forKeys: keys)
        let name = vals?.name ?? clean.lastPathComponent
        let isDir = (vals?.isDirectory ?? false) && !(vals?.isPackage ?? false)
        let ext = isDir ? "" : (name as NSString).pathExtension.lowercased()
        return IndexedFileEntry(
            id: clean.path,
            url: clean,
            name: name,
            path: clean.path,
            ext: ext,
            isDirectory: isDir,
            fileSize: Int64(vals?.fileSize ?? 0),
            modificationDate: vals?.contentModificationDate,
            tagNames: vals?.tagNames ?? [],
            category: LightningFileCategory.classify(ext: ext, isDirectory: isDir)
        )
    }

    nonisolated public static func filter(
        entries: [IndexedFileEntry],
        rawQuery: String,
        category: LightningFileCategory,
        searchContent: Bool,
        maxResults: Int = 150
    ) -> [LightningSearchHit] {
        let parsed = ParsedLightningQuery.parse(rawQuery)
        let wantContent = searchContent || !parsed.contentTerms.isEmpty
        let contentNeedles = !parsed.contentTerms.isEmpty ? parsed.contentTerms : (searchContent ? parsed.freeTerms : [])

        var hits: [LightningSearchHit] = []
        hits.reserveCapacity(min(maxResults, 64))

        for entry in entries {
            if Task.isCancelled || hits.count >= maxResults { break }

            if category != .all && entry.category != category { continue }
            if !parsed.extensions.isEmpty && !parsed.extensions.contains(entry.ext) { continue }
            if let minB = parsed.minBytes, entry.fileSize < minB { continue }
            if let maxB = parsed.maxBytes, entry.fileSize > maxB { continue }

            var pathOK = true
            for pf in parsed.pathFilters {
                if !entry.path.localizedCaseInsensitiveContains(pf) { pathOK = false; break }
            }
            if !pathOK { continue }

            var tagOK = true
            for tf in parsed.tagFilters {
                let targetTag = FinderTag.from(tagName: tf)
                let matched = entry.tagNames.contains { name in
                    if let targetTag {
                        return targetTag.matchNames.contains(name)
                    }
                    return name.localizedCaseInsensitiveContains(tf)
                }
                if !matched { tagOK = false; break }
            }
            if !tagOK { continue }

            // Filename / path free-term match
            var nameMatched = true
            for term in parsed.freeTerms {
                if !entry.name.localizedCaseInsensitiveContains(term) &&
                   !entry.path.localizedCaseInsensitiveContains(term) {
                    nameMatched = false
                    break
                }
            }

            if nameMatched && parsed.contentTerms.isEmpty {
                hits.append(LightningSearchHit(id: entry.id, entry: entry, snippet: nil))
                continue
            }

            if wantContent && !contentNeedles.isEmpty && !entry.isDirectory {
                if let snippet = searchFileContent(entry: entry, needles: contentNeedles) {
                    hits.append(LightningSearchHit(id: entry.id, entry: entry, snippet: snippet))
                }
            }
        }

        // Prioritize exact prefix/name matches first
        if !parsed.freeTerms.isEmpty {
            let lead = parsed.freeTerms[0].lowercased()
            hits.sort { a, b in
                let aStarts = a.entry.name.lowercased().hasPrefix(lead)
                let bStarts = b.entry.name.lowercased().hasPrefix(lead)
                if aStarts != bStarts { return aStarts }
                let aContains = a.entry.name.lowercased().contains(lead)
                let bContains = b.entry.name.lowercased().contains(lead)
                if aContains != bContains { return aContains }
                return (a.entry.modificationDate ?? .distantPast) > (b.entry.modificationDate ?? .distantPast)
            }
        }

        return hits
    }

    nonisolated private static let searchableTextExts: Set<String> = [
        "txt", "md", "markdown", "json", "yaml", "yml", "xml", "html", "htm", "css", "csv", "log",
        "swift", "py", "js", "ts", "tsx", "jsx", "rs", "go", "c", "h", "cpp", "java", "kt", "sh", "sql", "toml", "ini"
    ]

    nonisolated private static func searchFileContent(entry: IndexedFileEntry, needles: [String]) -> String? {
        guard entry.fileSize > 0 && entry.fileSize <= 10 * 1024 * 1024 else { return nil }
        let text: String?
        if entry.ext == "pdf" {
            text = PDFDocument(url: entry.url)?.string
        } else if searchableTextExts.contains(entry.ext) {
            if let handle = try? FileHandle(forReadingFrom: entry.url) {
                defer { try? handle.close() }
                if let data = try? handle.read(upToCount: 512 * 1024) {
                    text = String(data: data, encoding: .utf8)
                } else {
                    text = nil
                }
            } else {
                text = nil
            }
        } else {
            return nil
        }

        guard let body = text else { return nil }
        for needle in needles {
            if !body.localizedCaseInsensitiveContains(needle) {
                return nil
            }
        }
        if let first = needles.first,
           let range = body.range(of: first, options: .caseInsensitive) {
            let start = body.index(range.lowerBound, offsetBy: -24, limitedBy: body.startIndex) ?? body.startIndex
            let end = body.index(range.upperBound, offsetBy: 48, limitedBy: body.endIndex) ?? body.endIndex
            let excerpt = body[start..<end].replacingOccurrences(of: "\n", with: " ")
            return "…\(excerpt)…"
        }
        return nil
    }
}
