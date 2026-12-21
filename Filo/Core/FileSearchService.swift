import Foundation

public enum FileSearchService {
    public static let maxResultsDefault = 400
    public static let maxDepthDefault = 8
    private static let skippedDirectoryNames: Set<String> = [
        ".git", "node_modules", ".Trash", ".Spotlight-V100", ".fseventsd", "DerivedData", ".build"
    ]

    public static func matches(name: String, path: String, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for token in tokens {
            let hitName = name.localizedCaseInsensitiveContains(token)
            let hitPath = path.localizedCaseInsensitiveContains(token)
            if !hitName && !hitPath {
                return false
            }
        }
        return true
    }

    public static func searchDirectories(
        roots: [URL],
        query: String,
        showHidden: Bool,
        maxResults: Int = maxResultsDefault,
        maxDepth: Int = maxDepthDefault,
        onBatch: @escaping @Sendable ([FileItem]) -> Void
    ) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var seenPaths = Set<String>()
        var totalFound = 0
        var pendingBatch: [FileItem] = []
        let fm = FileManager.default
        let keys = Array(FileItem.diskResourceKeys)

        func flushBatch() {
            if !pendingBatch.isEmpty {
                let batch = pendingBatch
                pendingBatch.removeAll(keepingCapacity: true)
                onBatch(batch)
            }
        }

        func walk(_ directory: URL, depth: Int) {
            if Task.isCancelled || totalFound >= maxResults || depth > maxDepth {
                return
            }
            let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
            guard let children = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: options
            ) else {
                return
            }

            var subdirs: [URL] = []
            for child in children {
                if Task.isCancelled || totalFound >= maxResults {
                    return
                }
                let standardized = child.standardizedFileURL
                let path = standardized.path
                guard seenPaths.insert(path).inserted else { continue }

                let values = try? standardized.resourceValues(forKeys: FileItem.diskResourceKeys)
                let name = values?.name ?? standardized.lastPathComponent
                let displayName = values?.localizedName ?? name
                let isDirectory = values?.isDirectory ?? false
                let isPackage = values?.isPackage ?? false

                if matches(name: displayName, path: path, query: trimmed) ||
                   matches(name: name, path: path, query: trimmed) {
                    let item = FileItem.fromDiskURL(standardized, values: values)
                    pendingBatch.append(item)
                    totalFound += 1
                    if pendingBatch.count >= 25 {
                        flushBatch()
                    }
                }

                if isDirectory && !isPackage {
                    if !showHidden && skippedDirectoryNames.contains(name) {
                        continue
                    }
                    // Avoid descending into symlinks to prevent cycles.
                    if values?.isSymbolicLink == true {
                        continue
                    }
                    subdirs.append(standardized)
                }
            }

            for subdir in subdirs {
                if Task.isCancelled || totalFound >= maxResults {
                    return
                }
                walk(subdir, depth: depth + 1)
            }
        }

        for root in roots {
            if Task.isCancelled || totalFound >= maxResults { break }
            walk(root.standardizedFileURL, depth: 0)
        }
        flushBatch()
    }

    public static func searchArchive(
        archiveURL: URL,
        innerRoot: String,
        query: String,
        showHidden: Bool,
        maxResults: Int = maxResultsDefault
    ) throws -> [FileItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let entries = try ZipArchiveReader.shared.readEntries(from: archiveURL)
        let prefix = BrowserLocation.normalizedArchivePath(innerRoot)
        let prefixWithSlash = prefix.isEmpty ? "" : prefix + "/"

        var results: [FileItem] = []
        for entry in entries {
            if Task.isCancelled || results.count >= maxResults { break }
            if !prefixWithSlash.isEmpty && !entry.path.hasPrefix(prefixWithSlash) {
                continue
            }
            if !showHidden && (entry.path.hasPrefix("__MACOSX/") || entry.name.hasPrefix(".")) {
                continue
            }
            if matches(name: entry.name, path: entry.path, query: trimmed) {
                let parent = (entry.path as NSString).deletingLastPathComponent
                let ext = (entry.name as NSString).pathExtension.lowercased()
                let kind = entry.isDirectory ? "文件夹" : (ext.isEmpty ? "文稿" : "\(ext.uppercased()) 文件")
                results.append(FileItem(
                    id: "zip:\(archiveURL.standardizedFileURL.path)::\(entry.path)",
                    source: .archiveEntry(
                        archiveURL: archiveURL.standardizedFileURL,
                        innerPath: entry.path,
                        compressedSize: entry.compressedSize,
                        uncompressedSize: entry.uncompressedSize,
                        isEncrypted: entry.isEncrypted
                    ),
                    name: entry.name,
                    displayName: entry.name,
                    isDirectory: entry.isDirectory,
                    isHidden: entry.name.hasPrefix("."),
                    fileSize: entry.isDirectory ? nil : Int64(min(entry.uncompressedSize, UInt64(Int64.max))),
                    modificationDate: entry.modificationDate,
                    creationDate: entry.modificationDate,
                    kindDescription: kind,
                    contentTypeIdentifier: nil,
                    tagNames: [],
                    parentPath: parent.isEmpty ? archiveURL.lastPathComponent : parent
                ))
            }
        }
        return results
    }

    public static func searchByTag(
        tag: FinderTag,
        roots: [URL],
        maxResults: Int = 250,
        maxDepth: Int = 5,
        onBatch: @escaping @Sendable ([FileItem]) -> Void
    ) {
        var seen = Set<String>()
        var total = 0
        var batch: [FileItem] = []
        let fm = FileManager.default
        let keys: [URLResourceKey] = Array(FileItem.diskResourceKeys)

        func flush() {
            if !batch.isEmpty {
                let out = batch
                batch.removeAll(keepingCapacity: true)
                onBatch(out)
            }
        }

        func walk(_ dir: URL, depth: Int) {
            if Task.isCancelled || total >= maxResults || depth > maxDepth { return }
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else { return }

            var subdirs: [URL] = []
            for child in children {
                if Task.isCancelled || total >= maxResults { return }
                let clean = child.standardizedFileURL
                guard seen.insert(clean.path).inserted else { continue }
                let values = try? clean.resourceValues(forKeys: FileItem.diskResourceKeys)
                let names = values?.tagNames ?? []
                if names.contains(where: { tag.matchNames.contains($0) }) {
                    batch.append(FileItem.fromDiskURL(clean, values: values))
                    total += 1
                    if batch.count >= 20 { flush() }
                }
                if values?.isDirectory == true && values?.isPackage != true && values?.isSymbolicLink != true {
                    let name = values?.name ?? clean.lastPathComponent
                    if !skippedDirectoryNames.contains(name) {
                        subdirs.append(clean)
                    }
                }
            }
            for sub in subdirs {
                if Task.isCancelled || total >= maxResults { return }
                walk(sub, depth: depth + 1)
            }
        }

        for root in roots {
            if Task.isCancelled || total >= maxResults { break }
            walk(root.standardizedFileURL, depth: 0)
        }
        flush()
    }
}
