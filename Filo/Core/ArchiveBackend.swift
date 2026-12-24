import Foundation
import UniformTypeIdentifiers

public struct ArchiveEntryInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let path: String
    public let isDirectory: Bool
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    public let modificationDate: Date?
    public let isEncrypted: Bool
    public let isSymlink: Bool
    public let linkTarget: String?

    public var name: String {
        (path as NSString).lastPathComponent
    }

    public init(
        id: String,
        path: String,
        isDirectory: Bool,
        compressedSize: UInt64,
        uncompressedSize: UInt64,
        modificationDate: Date?,
        isEncrypted: Bool,
        isSymlink: Bool = false,
        linkTarget: String? = nil
    ) {
        self.id = id
        self.path = path
        self.isDirectory = isDirectory
        self.compressedSize = compressedSize
        self.uncompressedSize = uncompressedSize
        self.modificationDate = modificationDate
        self.isEncrypted = isEncrypted
        self.isSymlink = isSymlink
        self.linkTarget = linkTarget
    }
}

public struct ArchiveSummary: Sendable {
    public let archiveURL: URL
    public let fileCount: Int
    public let directoryCount: Int
    public let totalUncompressedSize: UInt64
    public let totalCompressedSize: UInt64
    public let hasEncryptedEntries: Bool
    public let previewNames: [String]
    public let formatDisplayName: String

    public init(
        archiveURL: URL,
        fileCount: Int,
        directoryCount: Int,
        totalUncompressedSize: UInt64,
        totalCompressedSize: UInt64,
        hasEncryptedEntries: Bool,
        previewNames: [String],
        formatDisplayName: String
    ) {
        self.archiveURL = archiveURL
        self.fileCount = fileCount
        self.directoryCount = directoryCount
        self.totalUncompressedSize = totalUncompressedSize
        self.totalCompressedSize = totalCompressedSize
        self.hasEncryptedEntries = hasEncryptedEntries
        self.previewNames = previewNames
        self.formatDisplayName = formatDisplayName
    }
}

public enum ArchiveBackendError: LocalizedError, Sendable {
    case passwordRequired
    case wrongPassword
    case entryNotFound(String)
    case entryTooLarge(UInt64)
    case missingSplitVolume([String])
    case sevenZipUnavailable
    case timeout
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .passwordRequired:
            return "此归档已加密，需要输入密码才能浏览或读取"
        case .wrongPassword:
            return "密码不正确，请重试"
        case .entryNotFound(let path):
            return "归档内找不到条目：\(path)"
        case .entryTooLarge(let bytes):
            return "条目过大（\(FileFormatting.formatUnsignedSize(bytes))），暂不直接加载到内存预览"
        case .missingSplitVolume(let missing):
            return "缺少分卷文件：\(missing.joined(separator: "、"))"
        case .sevenZipUnavailable:
            return "未检测到内置 7-Zip（7zz），无法浏览此格式"
        case .timeout:
            return "读取归档超时，已中止操作"
        case .failed(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "读取归档失败" : trimmed
        }
    }
}

public protocol ArchiveBackend: Sendable {
    func listDirectory(
        archiveURL: URL,
        innerPath: String,
        showHidden: Bool,
        password: String?,
        forceGBK: Bool
    ) throws -> [FileItem]

    func summary(
        from archiveURL: URL,
        password: String?,
        forceGBK: Bool
    ) throws -> ArchiveSummary

    func readEntryData(
        archiveURL: URL,
        innerPath: String,
        maxBytes: Int?,
        password: String?,
        forceGBK: Bool
    ) throws -> Data

    func extractEntry(
        archiveURL: URL,
        innerPath: String,
        to destinationURL: URL,
        password: String?,
        forceGBK: Bool
    ) throws

    func searchEntries(
        archiveURL: URL,
        innerRoot: String,
        query: String,
        showHidden: Bool,
        maxResults: Int,
        password: String?,
        forceGBK: Bool
    ) throws -> [FileItem]
}

/// Unified `7zz` browsing backend using streaming `-slt` output parsing, cached virtual directory trees,
/// split-volume resolution, `-mcp=936` GBK fallback, and streaming single-entry extraction via `-so`.
public final class SevenZipBackend: ArchiveBackend, @unchecked Sendable {
    public static let shared = SevenZipBackend()

    private static let maxPreviewMemoryBytes: UInt64 = 128 * 1024 * 1024
    private static let singleEntryTimeout: TimeInterval = 30
    private static let maxCachedArchives = 16

    private struct CacheKey: Hashable {
        let path: String
        let modDate: Date?
        let fileSize: Int64?
        let forceGBK: Bool
        let passwordHash: Int
    }

    private struct VirtualTree {
        let allEntries: [ArchiveEntryInfo]
        let childrenByParent: [String: [ArchiveEntryInfo]]
        let exactPathMap: [String: String] // normalized -> raw 7zz Path
        let lastAccess: Date
    }

    private let lock = NSLock()
    private var cache: [CacheKey: VirtualTree] = [:]

    public init() {}

    public func readEntries(
        from archiveURL: URL,
        password: String? = nil,
        forceGBK: Bool = false
    ) throws -> [ArchiveEntryInfo] {
        try loadTree(archiveURL: archiveURL, password: password, forceGBK: forceGBK).allEntries
    }

    public func listDirectory(
        archiveURL: URL,
        innerPath: String,
        showHidden: Bool,
        password: String? = nil,
        forceGBK: Bool = false
    ) throws -> [FileItem] {
        let cleanURL = archiveURL.standardizedFileURL
        let tree = try loadTree(archiveURL: cleanURL, password: password, forceGBK: forceGBK)
        let prefix = BrowserLocation.normalizedArchivePath(innerPath)
        let children = tree.childrenByParent[prefix] ?? []

        var items: [FileItem] = []
        items.reserveCapacity(children.count)
        for entry in children {
            let isHidden = entry.name.hasPrefix(".") || entry.name == "__MACOSX"
            if isHidden && !showHidden { continue }
            items.append(makeFileItem(from: entry, archiveURL: cleanURL, parentPrefix: prefix))
        }
        return items
    }

    public func summary(
        from archiveURL: URL,
        password: String? = nil,
        forceGBK: Bool = false
    ) throws -> ArchiveSummary {
        let cleanURL = archiveURL.standardizedFileURL
        let tree = try loadTree(archiveURL: cleanURL, password: password, forceGBK: forceGBK)
        var fileCount = 0
        var dirCount = 0
        var totalUncompressed: UInt64 = 0
        var totalCompressed: UInt64 = 0
        var hasEncrypted = false
        var previewNames: [String] = []

        for entry in tree.allEntries {
            if entry.path.hasPrefix("__MACOSX/") || entry.path == "__MACOSX" { continue }
            if entry.isEncrypted { hasEncrypted = true }
            if entry.isDirectory {
                dirCount += 1
            } else {
                fileCount += 1
                totalUncompressed &+= entry.uncompressedSize
                totalCompressed &+= entry.compressedSize
                if previewNames.count < 8 {
                    previewNames.append(entry.path)
                }
            }
        }

        let formatName = ArchiveFormatRegistry.shared.descriptor(forFileName: cleanURL.lastPathComponent)?.displayName ?? "归档文件"
        return ArchiveSummary(
            archiveURL: cleanURL,
            fileCount: fileCount,
            directoryCount: dirCount,
            totalUncompressedSize: totalUncompressed,
            totalCompressedSize: totalCompressed,
            hasEncryptedEntries: hasEncrypted,
            previewNames: previewNames,
            formatDisplayName: formatName
        )
    }

    public func readEntryData(
        archiveURL: URL,
        innerPath: String,
        maxBytes: Int? = nil,
        password: String? = nil,
        forceGBK: Bool = false
    ) throws -> Data {
        guard let sevenZip = ArchiveCompressor.sevenZipExecutableURL() else {
            throw ArchiveBackendError.sevenZipUnavailable
        }
        let cleanURL = archiveURL.standardizedFileURL
        let split = ArchiveFormatRegistry.shared.resolveSplitVolume(for: cleanURL)
        if split.hasMissingVolumes {
            throw ArchiveBackendError.missingSplitVolume(split.missingVolumeNames)
        }

        let normalized = BrowserLocation.normalizedArchivePath(innerPath)
        let tree = try loadTree(archiveURL: cleanURL, password: password, forceGBK: forceGBK)
        let rawPath = tree.exactPathMap[normalized] ?? normalized
        let cap = maxBytes ?? Int(Self.maxPreviewMemoryBytes)

        var args = ["e", "-so", "-y"]
        if forceGBK { args.append("-mcp=936") }
        args.append(split.firstVolumeURL.path)
        args.append("--")
        args.append(rawPath)

        var output = Data()
        let (status, errText) = try streamSevenZip(
            executableURL: sevenZip,
            arguments: args,
            stdinData: Data("\((password ?? ""))\n".utf8),
            timeoutSeconds: Self.singleEntryTimeout,
            onChunk: { chunk in
                if maxBytes != nil {
                    let remaining = cap - output.count
                    if remaining <= 0 { return false }
                    output.append(chunk.prefix(remaining))
                    return output.count < cap
                }
                if output.count + chunk.count > cap {
                    throw ArchiveBackendError.entryTooLarge(UInt64(output.count + chunk.count))
                }
                output.append(chunk)
                return true
            }
        )

        if status != 0 && !(maxBytes != nil && output.count >= cap) {
            if Self.looksLikePasswordError(errText) {
                throw (password?.isEmpty == false) ? ArchiveBackendError.wrongPassword : ArchiveBackendError.passwordRequired
            }
            throw ArchiveBackendError.failed(Self.sanitize(errText, redacting: password))
        }
        return output
    }

    public func extractEntry(
        archiveURL: URL,
        innerPath: String,
        to destinationURL: URL,
        password: String? = nil,
        forceGBK: Bool = false
    ) throws {
        guard let sevenZip = ArchiveCompressor.sevenZipExecutableURL() else {
            throw ArchiveBackendError.sevenZipUnavailable
        }
        let cleanURL = archiveURL.standardizedFileURL
        let split = ArchiveFormatRegistry.shared.resolveSplitVolume(for: cleanURL)
        if split.hasMissingVolumes {
            throw ArchiveBackendError.missingSplitVolume(split.missingVolumeNames)
        }

        let normalized = BrowserLocation.normalizedArchivePath(innerPath)
        let tree = try loadTree(archiveURL: cleanURL, password: password, forceGBK: forceGBK)
        let rawPath = tree.exactPathMap[normalized] ?? normalized

        let fm = FileManager.default
        let destDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let tempURL = destDir.appendingPathComponent(".\(destinationURL.lastPathComponent).filo-tmp-\(UUID().uuidString)")
        var didMove = false
        defer {
            if !didMove { try? fm.removeItem(at: tempURL) }
        }
        guard fm.createFile(atPath: tempURL.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: tempURL) else {
            throw ArchiveBackendError.failed("无法创建临时文件：\(tempURL.path)")
        }

        var args = ["e", "-so", "-y"]
        if forceGBK { args.append("-mcp=936") }
        args.append(split.firstVolumeURL.path)
        args.append("--")
        args.append(rawPath)

        let (status, errText): (Int32, String)
        do {
            (status, errText) = try streamSevenZip(
                executableURL: sevenZip,
                arguments: args,
                stdinData: Data("\((password ?? ""))\n".utf8),
                timeoutSeconds: Self.singleEntryTimeout,
                onChunk: { chunk in
                    try handle.write(contentsOf: chunk)
                    return true
                }
            )
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        guard status == 0 else {
            if Self.looksLikePasswordError(errText) {
                throw (password?.isEmpty == false) ? ArchiveBackendError.wrongPassword : ArchiveBackendError.passwordRequired
            }
            throw ArchiveBackendError.failed(Self.sanitize(errText, redacting: password))
        }

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destinationURL)
        }
        didMove = true
    }

    public func searchEntries(
        archiveURL: URL,
        innerRoot: String,
        query: String,
        showHidden: Bool,
        maxResults: Int,
        password: String? = nil,
        forceGBK: Bool = false
    ) throws -> [FileItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let tokens = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }

        let cleanURL = archiveURL.standardizedFileURL
        let tree = try loadTree(archiveURL: cleanURL, password: password, forceGBK: forceGBK)
        let prefix = BrowserLocation.normalizedArchivePath(innerRoot)
        let prefixWithSlash = prefix.isEmpty ? "" : prefix + "/"

        var results: [FileItem] = []
        for entry in tree.allEntries {
            if Task.isCancelled || results.count >= maxResults { break }
            if !prefixWithSlash.isEmpty && !entry.path.hasPrefix(prefixWithSlash) { continue }
            if !showHidden && (entry.path.hasPrefix("__MACOSX/") || entry.name.hasPrefix(".")) { continue }
            let haystack = "\(entry.name.lowercased()) \(entry.path.lowercased())"
            if tokens.allSatisfy({ haystack.contains($0) }) {
                let parent = (entry.path as NSString).deletingLastPathComponent
                results.append(makeFileItem(from: entry, archiveURL: cleanURL, parentPrefix: parent))
            }
        }
        return results
    }

    public func invalidateCache(for archiveURL: URL? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let archiveURL {
            let target = archiveURL.standardizedFileURL.path
            cache = cache.filter { $0.key.path != target }
        } else {
            cache.removeAll()
        }
    }

    // MARK: - Streaming `-slt` Loader & Virtual Tree Builder

    private func loadTree(
        archiveURL: URL,
        password: String?,
        forceGBK: Bool
    ) throws -> VirtualTree {
        guard let sevenZip = ArchiveCompressor.sevenZipExecutableURL() else {
            throw ArchiveBackendError.sevenZipUnavailable
        }

        let cleanURL = archiveURL.standardizedFileURL
        let split = ArchiveFormatRegistry.shared.resolveSplitVolume(for: cleanURL)
        if split.hasMissingVolumes {
            throw ArchiveBackendError.missingSplitVolume(split.missingVolumeNames)
        }
        let targetURL = split.firstVolumeURL
        let attrs = try? FileManager.default.attributesOfItem(atPath: targetURL.path)
        let modDate = attrs?[.modificationDate] as? Date
        let size = (attrs?[.size] as? NSNumber)?.int64Value
        let key = CacheKey(
            path: targetURL.path,
            modDate: modDate,
            fileSize: size,
            forceGBK: forceGBK,
            passwordHash: (password ?? "").hashValue
        )

        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        // Tiered listing timeout (C3): 10s for <500MB, 30s for >=500MB.
        let listTimeout: TimeInterval = (size ?? 0) >= 500 * 1024 * 1024 ? 30 : 10
        var args = ["l", "-slt", "-y"]
        if forceGBK { args.append("-mcp=936") }
        args.append("--")
        args.append(targetURL.path)

        var parsedEntries: [ArchiveEntryInfo] = []
        var exactPathMap: [String: String] = [:]
        var inEntries = false
        var lineBuffer = Data()

        var curRawPath: String?
        var curIsFolder = false
        var curSize: UInt64 = 0
        var curPacked: UInt64 = 0
        var curMod: Date?
        var curEncrypted = false
        var curSymlink: String?
        var curHardlink: String?
        var curMode: String?
        var curAttrs: String?

        func flushCurrentEntry() {
            guard let raw = curRawPath else { return }
            defer {
                curRawPath = nil
                curIsFolder = false
                curSize = 0
                curPacked = 0
                curMod = nil
                curEncrypted = false
                curSymlink = nil
                curHardlink = nil
                curMode = nil
                curAttrs = nil
            }
            let normalized = BrowserLocation.normalizedArchivePath(raw)
            guard !normalized.isEmpty, normalized != "." else { return }
            exactPathMap[normalized] = raw
            let isLink = (curSymlink?.isEmpty == false)
                || (curHardlink?.isEmpty == false)
                || (curMode?.hasPrefix("l") == true)
            let isDirByMeta = curIsFolder
                || (curAttrs?.hasPrefix("D") == true)
                || (curMode?.hasPrefix("d") == true)
                || raw.hasSuffix("/")
            let target = (curSymlink?.isEmpty == false) ? curSymlink : ((curHardlink?.isEmpty == false) ? curHardlink : nil)
            parsedEntries.append(ArchiveEntryInfo(
                id: normalized,
                path: normalized,
                isDirectory: isDirByMeta && !isLink,
                compressedSize: curPacked,
                uncompressedSize: curSize,
                modificationDate: curMod,
                isEncrypted: curEncrypted,
                isSymlink: isLink,
                linkTarget: target
            ))
        }

        func consumeLine(_ rawLine: String) {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if !inEntries {
                if line.trimmingCharacters(in: .whitespaces) == "----------" {
                    inEntries = true
                }
                return
            }
            if line.isEmpty {
                flushCurrentEntry()
                return
            }
            // Slice directly after `"Path = "` so filenames containing `=` stay intact.
            if line.hasPrefix("Path = ") {
                if curRawPath != nil { flushCurrentEntry() }
                curRawPath = String(line.dropFirst("Path = ".count))
            } else if line.hasPrefix("Folder = ") {
                curIsFolder = String(line.dropFirst("Folder = ".count)).trimmingCharacters(in: .whitespaces) == "+"
            } else if line.hasPrefix("Size = ") {
                curSize = UInt64(String(line.dropFirst("Size = ".count)).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("Packed Size = ") {
                curPacked = UInt64(String(line.dropFirst("Packed Size = ".count)).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("Modified = ") {
                curMod = Self.parseDate(String(line.dropFirst("Modified = ".count)).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("Encrypted = ") {
                curEncrypted = String(line.dropFirst("Encrypted = ".count)).trimmingCharacters(in: .whitespaces) == "+"
            } else if line.hasPrefix("Symbolic Link = ") {
                curSymlink = String(line.dropFirst("Symbolic Link = ".count))
            } else if line.hasPrefix("Hard Link = ") {
                curHardlink = String(line.dropFirst("Hard Link = ".count))
            } else if line.hasPrefix("Mode = ") {
                curMode = String(line.dropFirst("Mode = ".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Attributes = ") {
                curAttrs = String(line.dropFirst("Attributes = ".count)).trimmingCharacters(in: .whitespaces)
            }
        }

        let (status, errText) = try streamSevenZip(
            executableURL: sevenZip,
            arguments: args,
            stdinData: Data("\((password ?? ""))\n".utf8),
            timeoutSeconds: listTimeout,
            onChunk: { chunk in
                lineBuffer.append(chunk)
                while let newlineIdx = lineBuffer.firstIndex(of: 0x0A) {
                    let slice = lineBuffer[lineBuffer.startIndex..<newlineIdx]
                    consumeLine(String(decoding: slice, as: UTF8.self))
                    lineBuffer.removeSubrange(lineBuffer.startIndex...newlineIdx)
                }
                return true
            }
        )
        if !lineBuffer.isEmpty {
            consumeLine(String(decoding: lineBuffer, as: UTF8.self))
        }
        flushCurrentEntry()

        guard status == 0 else {
            if Self.looksLikePasswordError(errText) {
                throw (password?.isEmpty == false) ? ArchiveBackendError.wrongPassword : ArchiveBackendError.passwordRequired
            }
            throw ArchiveBackendError.failed(Self.sanitize(errText, redacting: password))
        }

        // Build virtual directory index once for O(1) folder navigation.
        var childrenByParent: [String: [ArchiveEntryInfo]] = [:]
        var knownDirs = Set<String>()
        var childSeenByParent: [String: Set<String>] = [:]

        func ensureVirtualDir(_ dirPath: String) {
            guard !dirPath.isEmpty, !knownDirs.contains(dirPath) else { return }
            knownDirs.insert(dirPath)
            let parent = (dirPath as NSString).deletingLastPathComponent
            let normParent = parent == "." ? "" : parent
            ensureVirtualDir(normParent)
            var seen = childSeenByParent[normParent] ?? []
            if seen.insert(dirPath).inserted {
                childSeenByParent[normParent] = seen
                childrenByParent[normParent, default: []].append(ArchiveEntryInfo(
                    id: dirPath,
                    path: dirPath,
                    isDirectory: true,
                    compressedSize: 0,
                    uncompressedSize: 0,
                    modificationDate: nil,
                    isEncrypted: false
                ))
            }
        }

        for entry in parsedEntries {
            let parent = (entry.path as NSString).deletingLastPathComponent
            let normParent = parent == "." ? "" : parent
            ensureVirtualDir(normParent)
            if entry.isDirectory {
                knownDirs.insert(entry.path)
            }
            var seen = childSeenByParent[normParent] ?? []
            if seen.insert(entry.path).inserted {
                childSeenByParent[normParent] = seen
                childrenByParent[normParent, default: []].append(entry)
            }
        }

        let tree = VirtualTree(
            allEntries: parsedEntries,
            childrenByParent: childrenByParent,
            exactPathMap: exactPathMap,
            lastAccess: Date()
        )

        lock.lock()
        if cache.count >= Self.maxCachedArchives {
            if let oldest = cache.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key {
                cache.removeValue(forKey: oldest)
            }
        }
        cache[key] = tree
        lock.unlock()

        return tree
    }

    private func streamSevenZip(
        executableURL: URL,
        arguments: [String],
        stdinData: Data?,
        timeoutSeconds: TimeInterval,
        onChunk: (Data) throws -> Bool
    ) throws -> (Int32, String) {
        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe = stdinData != nil ? Pipe() : nil
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        if let inPipe {
            proc.standardInput = inPipe
        }

        try proc.run()

        if let inPipe, let stdinData {
            DispatchQueue.global(qos: .userInitiated).async {
                try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
                try? inPipe.fileHandleForWriting.close()
            }
        }

        // Drain stderr concurrently so it can never block stdout streaming.
        let errGroup = DispatchGroup()
        var errData = Data()
        errGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            errGroup.leave()
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let readHandle = outPipe.fileHandleForReading
        var stoppedEarly = false

        do {
            while true {
                if Task.isCancelled {
                    proc.terminate()
                    _ = errGroup.wait(timeout: .now() + 2)
                    throw CancellationError()
                }
                if Date() >= deadline {
                    proc.terminate()
                    _ = errGroup.wait(timeout: .now() + 2)
                    throw ArchiveBackendError.timeout
                }
                let chunk = readHandle.availableData
                if chunk.isEmpty {
                    break
                }
                if try !onChunk(chunk) {
                    stoppedEarly = true
                    proc.terminate()
                    break
                }
            }
        } catch {
            if proc.isRunning { proc.terminate() }
            _ = errGroup.wait(timeout: .now() + 2)
            throw error
        }

        proc.waitUntilExit()
        errGroup.wait()

        let errText = String(decoding: errData, as: UTF8.self)
        return (stoppedEarly ? 0 : proc.terminationStatus, errText)
    }

    private func makeFileItem(from entry: ArchiveEntryInfo, archiveURL: URL, parentPrefix: String) -> FileItem {
        let isHidden = entry.name.hasPrefix(".") || entry.name == "__MACOSX"
        let ext = (entry.name as NSString).pathExtension.lowercased()
        let utType = entry.isDirectory ? UTType.folder : UTType(filenameExtension: ext)
        let kind: String
        if entry.isDirectory {
            kind = "文件夹"
        } else if let custom = ArchiveFormatRegistry.shared.descriptor(forFileName: entry.name)?.displayName {
            kind = custom
        } else if let desc = utType?.localizedDescription, !desc.isEmpty {
            kind = desc
        } else {
            kind = ext.isEmpty ? "文稿" : "\(ext.uppercased()) 文件"
        }

        return FileItem(
            id: "arc:\(archiveURL.standardizedFileURL.path)::\(entry.path)",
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
            isPackage: false,
            isHidden: isHidden,
            isSymbolicLink: entry.isSymlink,
            fileSize: entry.isDirectory ? nil : Int64(min(entry.uncompressedSize, UInt64(Int64.max))),
            modificationDate: entry.modificationDate,
            creationDate: entry.modificationDate,
            kindDescription: kind,
            contentTypeIdentifier: utType?.identifier,
            tagNames: [],
            parentPath: parentPrefix.isEmpty ? archiveURL.lastPathComponent : parentPrefix
        )
    }

    private static let sltDateFormatterFull: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSS"
        return f
    }()

    private static let sltDateFormatterSimple: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private static func parseDate(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        let prefix = String(raw.prefix(19))
        return sltDateFormatterSimple.date(from: prefix) ?? sltDateFormatterFull.date(from: raw)
    }

    static func looksLikePasswordError(_ output: String) -> Bool {
        let lower = output.lowercased()
        return lower.contains("wrong password")
            || lower.contains("cannot open encrypted archive")
            || lower.contains("can not open encrypted archive")
            || lower.contains("data error in encrypted file")
            || lower.contains("incorrect password")
    }

    static func sanitize(_ output: String, redacting password: String?) -> String {
        guard let password, !password.isEmpty else { return output }
        return output.replacingOccurrences(of: password, with: "••••")
    }
}

/// Routes archive operations to `ZipArchiveReader` (fast in-process) or `SevenZipBackend` (universal 7zz).
/// Holds in-memory session passwords & GBK decoding flags per archive (never persisted to disk).
public final class ArchiveBackendManager: @unchecked Sendable {
    public static let shared = ArchiveBackendManager()

    private let lock = NSLock()
    private var sessionPasswords: [String: String] = [:]
    private var forceGBKPaths: Set<String> = []

    public init() {}

    public func setSessionPassword(_ password: String?, for archiveURL: URL) {
        let key = archiveURL.standardizedFileURL.path
        lock.lock()
        if let password, !password.isEmpty {
            sessionPasswords[key] = password
        } else {
            sessionPasswords.removeValue(forKey: key)
        }
        lock.unlock()
    }

    public func sessionPassword(for archiveURL: URL) -> String? {
        let key = archiveURL.standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        return sessionPasswords[key]
    }

    public func setForceGBK(_ enabled: Bool, for archiveURL: URL) {
        let key = archiveURL.standardizedFileURL.path
        lock.lock()
        if enabled {
            forceGBKPaths.insert(key)
        } else {
            forceGBKPaths.remove(key)
        }
        lock.unlock()
    }

    public func isForceGBK(for archiveURL: URL) -> Bool {
        let key = archiveURL.standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        return forceGBKPaths.contains(key)
    }

    public func clearSessionCredentials() {
        lock.lock()
        sessionPasswords.removeAll()
        forceGBKPaths.removeAll()
        lock.unlock()
    }

    private func backend(for archiveURL: URL, password: String?) -> ArchiveBackend {
        let ext = archiveURL.pathExtension.lowercased()
        let isZip = ArchiveFormatRegistry.shared.isZipContainerExtension(ext)
        if isZip && password == nil {
            return ZipArchiveReader.shared
        }
        if isZip && password != nil && ArchiveCompressor.isSevenZipAvailable {
            return SevenZipBackend.shared
        }
        return SevenZipBackend.shared
    }

    public func listDirectory(
        archiveURL: URL,
        innerPath: String,
        showHidden: Bool,
        password: String? = nil,
        forceGBK: Bool? = nil
    ) throws -> [FileItem] {
        let pwd = password ?? sessionPassword(for: archiveURL)
        let gbk = forceGBK ?? isForceGBK(for: archiveURL)
        return try backend(for: archiveURL, password: pwd).listDirectory(
            archiveURL: archiveURL,
            innerPath: innerPath,
            showHidden: showHidden,
            password: pwd,
            forceGBK: gbk
        )
    }

    public func summary(
        from archiveURL: URL,
        password: String? = nil,
        forceGBK: Bool? = nil
    ) throws -> ArchiveSummary {
        let pwd = password ?? sessionPassword(for: archiveURL)
        let gbk = forceGBK ?? isForceGBK(for: archiveURL)
        return try backend(for: archiveURL, password: pwd).summary(
            from: archiveURL,
            password: pwd,
            forceGBK: gbk
        )
    }

    public func readEntryData(
        archiveURL: URL,
        innerPath: String,
        maxBytes: Int? = nil,
        password: String? = nil,
        forceGBK: Bool? = nil
    ) throws -> Data {
        let pwd = password ?? sessionPassword(for: archiveURL)
        let gbk = forceGBK ?? isForceGBK(for: archiveURL)
        return try backend(for: archiveURL, password: pwd).readEntryData(
            archiveURL: archiveURL,
            innerPath: innerPath,
            maxBytes: maxBytes,
            password: pwd,
            forceGBK: gbk
        )
    }

    public func extractEntry(
        archiveURL: URL,
        innerPath: String,
        to destinationURL: URL,
        password: String? = nil,
        forceGBK: Bool? = nil
    ) throws {
        let pwd = password ?? sessionPassword(for: archiveURL)
        let gbk = forceGBK ?? isForceGBK(for: archiveURL)
        try backend(for: archiveURL, password: pwd).extractEntry(
            archiveURL: archiveURL,
            innerPath: innerPath,
            to: destinationURL,
            password: pwd,
            forceGBK: gbk
        )
    }

    public func searchEntries(
        archiveURL: URL,
        innerRoot: String,
        query: String,
        showHidden: Bool,
        maxResults: Int = 250,
        password: String? = nil,
        forceGBK: Bool? = nil
    ) throws -> [FileItem] {
        let pwd = password ?? sessionPassword(for: archiveURL)
        let gbk = forceGBK ?? isForceGBK(for: archiveURL)
        return try backend(for: archiveURL, password: pwd).searchEntries(
            archiveURL: archiveURL,
            innerRoot: innerRoot,
            query: query,
            showHidden: showHidden,
            maxResults: maxResults,
            password: pwd,
            forceGBK: gbk
        )
    }
}
