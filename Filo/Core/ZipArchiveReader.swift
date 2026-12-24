import Foundation
import UniformTypeIdentifiers
import zlib

public struct ZipEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let path: String
    public let isDirectory: Bool
    public let compressionMethod: UInt16
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    public let localHeaderOffset: UInt64
    public let crc32: UInt32
    public let modificationDate: Date?
    public let isEncrypted: Bool

    public var name: String {
        (path as NSString).lastPathComponent
    }
}

public struct ZipEntryDataLocation: Sendable {
    public let entry: ZipEntry
    public let dataOffset: UInt64

    public init(entry: ZipEntry, dataOffset: UInt64) {
        self.entry = entry
        self.dataOffset = dataOffset
    }
}

public struct ZipSummary: Sendable {
    public let archiveURL: URL
    public let fileCount: Int
    public let directoryCount: Int
    public let totalUncompressedSize: UInt64
    public let totalCompressedSize: UInt64
    public let hasEncryptedEntries: Bool
    public let previewNames: [String]
}

public enum ZipReaderError: LocalizedError {
    case fileNotReadable(String)
    case invalidArchive(String)
    case entryNotFound(String)
    case encryptedEntry(String)
    case unsupportedCompression(UInt16)
    case decompressionFailed(String)
    case entryTooLarge(UInt64)

    public var errorDescription: String? {
        switch self {
        case .fileNotReadable(let path):
            return "无法读取压缩包：\(path)"
        case .invalidArchive(let reason):
            return "无法解析压缩包：\(reason)"
        case .entryNotFound(let name):
            return "压缩包中找不到条目：\(name)"
        case .encryptedEntry(let name):
            return "条目「\(name)」已加密，当前版本暂不支持预览加密内容"
        case .unsupportedCompression(let method):
            return "暂不支持的压缩算法（方法编号 \(method)）"
        case .decompressionFailed(let reason):
            return "解压内容失败：\(reason)"
        case .entryTooLarge(let bytes):
            return "文件过大（\(FileFormatting.formatUnsignedSize(bytes))），暂不直接加载到内存预览"
        }
    }
}

public final class ZipArchiveReader: ArchiveBackend, @unchecked Sendable {
    public static let shared = ZipArchiveReader()

    private static let eocdSignature: UInt32 = 0x06054b50
    private static let zip64LocatorSignature: UInt32 = 0x07064b50
    private static let zip64EOCDSignature: UInt32 = 0x06064b50
    private static let centralDirSignature: UInt32 = 0x02014b50
    private static let localHeaderSignature: UInt32 = 0x04034b50

    private static let maxPreviewMemoryBytes: UInt64 = 128 * 1024 * 1024

    private struct CacheKey: Hashable {
        let path: String
        let modDate: Date?
        let fileSize: Int64?
        let forceGBK: Bool
    }

    private let lock = NSLock()
    private var entryCache: [CacheKey: [ZipEntry]] = [:]

    public init() {}

    public func readEntries(from archiveURL: URL, forceGBK: Bool = false) throws -> [ZipEntry] {
        let attrs = try? FileManager.default.attributesOfItem(atPath: archiveURL.path)
        let modDate = attrs?[.modificationDate] as? Date
        let size = (attrs?[.size] as? NSNumber)?.int64Value
        let key = CacheKey(path: archiveURL.standardizedFileURL.path, modDate: modDate, fileSize: size, forceGBK: forceGBK)

        lock.lock()
        if let cached = entryCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let entries = try parseCentralDirectory(archiveURL: archiveURL, forceGBK: forceGBK)

        lock.lock()
        if entryCache.count > 24 {
            entryCache.removeAll()
        }
        entryCache[key] = entries
        lock.unlock()

        return entries
    }

    public func listDirectory(
        archiveURL: URL,
        innerPath: String,
        showHidden: Bool
    ) throws -> [FileItem] {
        try listDirectory(archiveURL: archiveURL, innerPath: innerPath, showHidden: showHidden, password: nil, forceGBK: false)
    }

    public func listDirectory(
        archiveURL: URL,
        innerPath: String,
        showHidden: Bool,
        password: String?,
        forceGBK: Bool
    ) throws -> [FileItem] {
        let entries = try readEntries(from: archiveURL, forceGBK: forceGBK)
        let prefixPath = BrowserLocation.normalizedArchivePath(innerPath)
        let prefixWithSlash = prefixPath.isEmpty ? "" : prefixPath + "/"

        var directFiles: [String: FileItem] = [:]
        var directDirs: [String: FileItem] = [:]

        for entry in entries {
            let entryPath = entry.path
            if !prefixWithSlash.isEmpty && !entryPath.hasPrefix(prefixWithSlash) {
                continue
            }

            let remainder = prefixWithSlash.isEmpty
                ? entryPath
                : String(entryPath.dropFirst(prefixWithSlash.count))
            guard !remainder.isEmpty else { continue }

            let components = remainder.split(separator: "/").map(String.init)
            guard let childName = components.first else { continue }

            let isHidden = childName.hasPrefix(".") || childName == "__MACOSX"
            if isHidden && !showHidden {
                continue
            }

            let childFullPath = prefixWithSlash + childName

            if components.count > 1 || entry.isDirectory {
                if directDirs[childName] == nil {
                    let modDate = components.count == 1 ? entry.modificationDate : nil
                    directDirs[childName] = FileItem(
                        id: "zip:\(archiveURL.standardizedFileURL.path)::\(childFullPath)",
                        source: .archiveEntry(
                            archiveURL: archiveURL.standardizedFileURL,
                            innerPath: childFullPath,
                            compressedSize: components.count == 1 ? entry.compressedSize : 0,
                            uncompressedSize: components.count == 1 ? entry.uncompressedSize : 0,
                            isEncrypted: false
                        ),
                        name: childName,
                        displayName: childName,
                        isDirectory: true,
                        isPackage: false,
                        isHidden: isHidden,
                        fileSize: nil,
                        modificationDate: modDate,
                        creationDate: modDate,
                        kindDescription: "文件夹",
                        contentTypeIdentifier: UTType.folder.identifier,
                        tagNames: [],
                        parentPath: prefixPath.isEmpty ? archiveURL.lastPathComponent : prefixPath
                    )
                }
            } else {
                let ext = (childName as NSString).pathExtension.lowercased()
                let utType = UTType(filenameExtension: ext)
                let kind = utType?.localizedDescription ?? (ext.isEmpty ? "文稿" : "\(ext.uppercased()) 文件")
                directFiles[childName] = FileItem(
                    id: "zip:\(archiveURL.standardizedFileURL.path)::\(childFullPath)",
                    source: .archiveEntry(
                        archiveURL: archiveURL.standardizedFileURL,
                        innerPath: childFullPath,
                        compressedSize: entry.compressedSize,
                        uncompressedSize: entry.uncompressedSize,
                        isEncrypted: entry.isEncrypted
                    ),
                    name: childName,
                    displayName: childName,
                    isDirectory: false,
                    isPackage: false,
                    isHidden: isHidden,
                    fileSize: Int64(min(entry.uncompressedSize, UInt64(Int64.max))),
                    modificationDate: entry.modificationDate,
                    creationDate: entry.modificationDate,
                    kindDescription: kind,
                    contentTypeIdentifier: utType?.identifier,
                    tagNames: [],
                    parentPath: prefixPath.isEmpty ? archiveURL.lastPathComponent : prefixPath
                )
            }
        }

        // Prefer directory record if both exist with same name
        var combined = Array(directDirs.values)
        for (name, file) in directFiles where directDirs[name] == nil {
            combined.append(file)
        }
        return combined
    }

    public func summary(from archiveURL: URL) throws -> ZipSummary {
        try summary(from: archiveURL, forceGBK: false)
    }

    public func summary(from archiveURL: URL, forceGBK: Bool) throws -> ZipSummary {
        let entries = try readEntries(from: archiveURL, forceGBK: forceGBK)
        let visible = entries.filter { !$0.path.hasPrefix("__MACOSX/") && $0.path != "__MACOSX" }
        var fileCount = 0
        var dirCount = 0
        var totalUncompressed: UInt64 = 0
        var totalCompressed: UInt64 = 0
        var hasEncrypted = false
        var previewNames: [String] = []

        for entry in visible {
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

        return ZipSummary(
            archiveURL: archiveURL,
            fileCount: fileCount,
            directoryCount: dirCount,
            totalUncompressedSize: totalUncompressed,
            totalCompressedSize: totalCompressed,
            hasEncryptedEntries: hasEncrypted,
            previewNames: previewNames
        )
    }

    public func summary(from archiveURL: URL, password: String?, forceGBK: Bool) throws -> ArchiveSummary {
        let z = try summary(from: archiveURL, forceGBK: forceGBK)
        let fmt = ArchiveFormatRegistry.shared.descriptor(forFileName: archiveURL.lastPathComponent)?.displayName ?? "ZIP 归档"
        return ArchiveSummary(
            archiveURL: z.archiveURL,
            fileCount: z.fileCount,
            directoryCount: z.directoryCount,
            totalUncompressedSize: z.totalUncompressedSize,
            totalCompressedSize: z.totalCompressedSize,
            hasEncryptedEntries: z.hasEncryptedEntries,
            previewNames: z.previewNames,
            formatDisplayName: fmt
        )
    }

    /// Locates the byte offset of an entry's payload data inside the ZIP file (past its local header).
    public func locateEntryData(
        archiveURL: URL,
        innerPath: String,
        forceGBK: Bool = false
    ) throws -> ZipEntryDataLocation {
        let normalized = BrowserLocation.normalizedArchivePath(innerPath)
        let entries = try readEntries(from: archiveURL, forceGBK: forceGBK)
        guard let entry = entries.first(where: { $0.path == normalized && !$0.isDirectory }) else {
            throw ZipReaderError.entryNotFound(normalized)
        }
        guard let handle = try? FileHandle(forReadingFrom: archiveURL) else {
            throw ZipReaderError.fileNotReadable(archiveURL.path)
        }
        defer { try? handle.close() }

        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let localHeader = try handle.read(upToCount: 30), localHeader.count == 30 else {
            throw ZipReaderError.invalidArchive("本地文件头损坏")
        }
        let sig = localHeader.readUInt32LE(at: 0)
        guard sig == Self.localHeaderSignature else {
            throw ZipReaderError.invalidArchive("本地文件头签名不匹配")
        }
        let nameLen = Int(localHeader.readUInt16LE(at: 26))
        let extraLen = Int(localHeader.readUInt16LE(at: 28))
        let dataOffset = entry.localHeaderOffset + 30 + UInt64(nameLen) + UInt64(extraLen)
        return ZipEntryDataLocation(entry: entry, dataOffset: dataOffset)
    }

    public func readEntryData(
        archiveURL: URL,
        innerPath: String,
        maxBytes: Int? = nil
    ) throws -> Data {
        try readEntryData(archiveURL: archiveURL, innerPath: innerPath, maxBytes: maxBytes, password: nil, forceGBK: false)
    }

    public func readEntryData(
        archiveURL: URL,
        innerPath: String,
        maxBytes: Int?,
        password: String?,
        forceGBK: Bool
    ) throws -> Data {
        let location = try locateEntryData(archiveURL: archiveURL, innerPath: innerPath, forceGBK: forceGBK)
        let entry = location.entry
        if entry.isEncrypted {
            if let password, !password.isEmpty, ArchiveCompressor.isSevenZipAvailable {
                return try SevenZipBackend.shared.readEntryData(
                    archiveURL: archiveURL,
                    innerPath: innerPath,
                    maxBytes: maxBytes,
                    password: password,
                    forceGBK: forceGBK
                )
            }
            throw ArchiveBackendError.passwordRequired
        }
        if maxBytes == nil && entry.uncompressedSize > Self.maxPreviewMemoryBytes {
            throw ZipReaderError.entryTooLarge(entry.uncompressedSize)
        }

        guard let handle = try? FileHandle(forReadingFrom: archiveURL) else {
            throw ZipReaderError.fileNotReadable(archiveURL.path)
        }
        defer { try? handle.close() }

        try handle.seek(toOffset: location.dataOffset)

        let targetLimit = maxBytes ?? Int(min(entry.uncompressedSize, Self.maxPreviewMemoryBytes))

        switch entry.compressionMethod {
        case 0: // Stored
            let bytesToRead: Int
            if let maxBytes {
                bytesToRead = min(maxBytes, Int(min(entry.compressedSize, UInt64(Int.max))))
            } else {
                bytesToRead = Int(min(entry.compressedSize, Self.maxPreviewMemoryBytes))
            }
            return (try handle.read(upToCount: bytesToRead)) ?? Data()

        case 8: // Deflate
            return try inflateStream(
                from: handle,
                compressedLength: entry.compressedSize,
                expectedMaxOutput: targetLimit,
                stopAtMaxOutput: maxBytes != nil
            )

        default:
            throw ZipReaderError.unsupportedCompression(entry.compressionMethod)
        }
    }

    public func extractEntry(
        archiveURL: URL,
        innerPath: String,
        to destinationURL: URL
    ) throws {
        try extractEntry(archiveURL: archiveURL, innerPath: innerPath, to: destinationURL, password: nil, forceGBK: false)
    }

    public func extractEntry(
        archiveURL: URL,
        innerPath: String,
        to destinationURL: URL,
        password: String?,
        forceGBK: Bool
    ) throws {
        let data = try readEntryData(archiveURL: archiveURL, innerPath: innerPath, maxBytes: nil, password: password, forceGBK: forceGBK)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: destinationURL, options: .atomic)
    }

    public func searchEntries(
        archiveURL: URL,
        innerRoot: String,
        query: String,
        showHidden: Bool,
        maxResults: Int,
        password: String?,
        forceGBK: Bool
    ) throws -> [FileItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let tokens = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }

        let entries = try readEntries(from: archiveURL, forceGBK: forceGBK)
        let prefix = BrowserLocation.normalizedArchivePath(innerRoot)
        let prefixWithSlash = prefix.isEmpty ? "" : prefix + "/"

        var results: [FileItem] = []
        for entry in entries {
            if Task.isCancelled || results.count >= maxResults { break }
            if !prefixWithSlash.isEmpty && !entry.path.hasPrefix(prefixWithSlash) { continue }
            if !showHidden && (entry.path.hasPrefix("__MACOSX/") || entry.name.hasPrefix(".")) { continue }
            let haystack = "\(entry.name.lowercased()) \(entry.path.lowercased())"
            if tokens.allSatisfy({ haystack.contains($0) }) {
                let parent = (entry.path as NSString).deletingLastPathComponent
                let ext = (entry.name as NSString).pathExtension.lowercased()
                let kind = entry.isDirectory ? "文件夹" : (ArchiveFormatRegistry.shared.descriptor(forFileName: entry.name)?.displayName ?? (ext.isEmpty ? "文稿" : "\(ext.uppercased()) 文件"))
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

    // MARK: - Central Directory Parsing

    private func parseCentralDirectory(archiveURL: URL, forceGBK: Bool) throws -> [ZipEntry] {
        guard let handle = try? FileHandle(forReadingFrom: archiveURL) else {
            throw ZipReaderError.fileNotReadable(archiveURL.path)
        }
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else {
            throw ZipReaderError.invalidArchive("文件过小，不是有效的 ZIP 文件")
        }

        let tailSize = Int(min(fileSize, UInt64(65535 + 22)))
        let tailOffset = fileSize - UInt64(tailSize)
        try handle.seek(toOffset: tailOffset)
        guard let tailData = try handle.read(upToCount: tailSize), tailData.count >= 22 else {
            throw ZipReaderError.invalidArchive("无法读取文件尾部目录")
        }

        guard let eocdLocalIndex = findEOCD(in: tailData) else {
            throw ZipReaderError.invalidArchive("未找到 ZIP 中央目录记录")
        }

        var totalEntries = UInt64(tailData.readUInt16LE(at: eocdLocalIndex + 10))
        var centralDirSize = UInt64(tailData.readUInt32LE(at: eocdLocalIndex + 12))
        var centralDirOffset = UInt64(tailData.readUInt32LE(at: eocdLocalIndex + 16))

        // Check ZIP64 locator immediately before EOCD
        if eocdLocalIndex >= 20 {
            let locatorIndex = eocdLocalIndex - 20
            if tailData.readUInt32LE(at: locatorIndex) == Self.zip64LocatorSignature {
                let zip64EOCDOffset = tailData.readUInt64LE(at: locatorIndex + 8)
                if zip64EOCDOffset + 56 <= fileSize {
                    try handle.seek(toOffset: zip64EOCDOffset)
                    if let z64 = try handle.read(upToCount: 56), z64.count == 56,
                       z64.readUInt32LE(at: 0) == Self.zip64EOCDSignature {
                        totalEntries = z64.readUInt64LE(at: 32)
                        centralDirSize = z64.readUInt64LE(at: 40)
                        centralDirOffset = z64.readUInt64LE(at: 48)
                    }
                }
            }
        }

        guard centralDirOffset <= fileSize else {
            throw ZipReaderError.invalidArchive("中央目录偏移量超出文件大小")
        }

        let safeCDSize = Int(min(centralDirSize, fileSize - centralDirOffset))
        try handle.seek(toOffset: centralDirOffset)
        guard let cdData = try handle.read(upToCount: safeCDSize) else {
            throw ZipReaderError.invalidArchive("无法读取中央目录内容")
        }

        var entries: [ZipEntry] = []
        entries.reserveCapacity(Int(min(totalEntries, 5000)))
        var cursor = 0

        while cursor + 46 <= cdData.count {
            guard cdData.readUInt32LE(at: cursor) == Self.centralDirSignature else {
                break
            }

            let flags = cdData.readUInt16LE(at: cursor + 8)
            let method = cdData.readUInt16LE(at: cursor + 10)
            let dosTime = cdData.readUInt16LE(at: cursor + 12)
            let dosDate = cdData.readUInt16LE(at: cursor + 14)
            let crc = cdData.readUInt32LE(at: cursor + 16)
            var compressedSize = UInt64(cdData.readUInt32LE(at: cursor + 20))
            var uncompressedSize = UInt64(cdData.readUInt32LE(at: cursor + 24))
            let nameLen = Int(cdData.readUInt16LE(at: cursor + 28))
            let extraLen = Int(cdData.readUInt16LE(at: cursor + 30))
            let commentLen = Int(cdData.readUInt16LE(at: cursor + 32))
            var localHeaderOffset = UInt64(cdData.readUInt32LE(at: cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let nextEntry = extraStart + extraLen + commentLen
            guard nextEntry <= cdData.count else { break }

            let nameBytes = cdData.subdata(in: nameStart..<extraStart)
            let rawName = Self.decodeEntryName(nameBytes, isUTF8: (flags & 0x0800) != 0, forceGBK: forceGBK)
            let isDirectory = rawName.hasSuffix("/") || rawName.hasSuffix("\\")

            // Parse ZIP64 extra field (0x0001) if any 32-bit field is sentinel 0xFFFFFFFF
            if extraLen > 0 {
                let extraData = cdData.subdata(in: extraStart..<(extraStart + extraLen))
                var exCursor = 0
                while exCursor + 4 <= extraData.count {
                    let headerID = extraData.readUInt16LE(at: exCursor)
                    let dataSize = Int(extraData.readUInt16LE(at: exCursor + 2))
                    let fieldStart = exCursor + 4
                    guard fieldStart + dataSize <= extraData.count else { break }
                    if headerID == 0x0001 {
                        var zCursor = fieldStart
                        if uncompressedSize == 0xFFFFFFFF && zCursor + 8 <= fieldStart + dataSize {
                            uncompressedSize = extraData.readUInt64LE(at: zCursor)
                            zCursor += 8
                        }
                        if compressedSize == 0xFFFFFFFF && zCursor + 8 <= fieldStart + dataSize {
                            compressedSize = extraData.readUInt64LE(at: zCursor)
                            zCursor += 8
                        }
                        if localHeaderOffset == 0xFFFFFFFF && zCursor + 8 <= fieldStart + dataSize {
                            localHeaderOffset = extraData.readUInt64LE(at: zCursor)
                        }
                        break
                    }
                    exCursor = fieldStart + dataSize
                }
            }

            let sanitized = BrowserLocation.normalizedArchivePath(rawName)
            if !sanitized.isEmpty && !sanitized.split(separator: "/").contains("..") {
                let entry = ZipEntry(
                    id: sanitized,
                    path: sanitized,
                    isDirectory: isDirectory,
                    compressionMethod: method,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localHeaderOffset,
                    crc32: crc,
                    modificationDate: Self.dosDateToDate(date: dosDate, time: dosTime),
                    isEncrypted: (flags & 0x0001) != 0
                )
                entries.append(entry)
            }

            cursor = nextEntry
        }

        return entries
    }

    private func findEOCD(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        var idx = data.count - 22
        while idx >= 0 {
            if data.readUInt32LE(at: idx) == Self.eocdSignature {
                let commentLen = Int(data.readUInt16LE(at: idx + 20))
                if idx + 22 + commentLen == data.count {
                    return idx
                }
            }
            if idx == 0 { break }
            idx -= 1
        }
        return nil
    }

    private func inflateStream(
        from handle: FileHandle,
        compressedLength: UInt64,
        expectedMaxOutput: Int,
        stopAtMaxOutput: Bool
    ) throws -> Data {
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw ZipReaderError.decompressionFailed("无法初始化 zlib（\(initStatus)）")
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let outChunkSize = 64 * 1024
        var outBuffer = [UInt8](repeating: 0, count: outChunkSize)
        var remaining = compressedLength
        let inChunkSize: UInt64 = 64 * 1024

        while true {
            let toRead = Int(min(remaining, inChunkSize))
            let chunk: Data
            if toRead > 0 {
                guard let readData = try handle.read(upToCount: toRead), !readData.isEmpty else {
                    break
                }
                chunk = readData
                remaining -= UInt64(readData.count)
            } else {
                chunk = Data()
            }

            let finished = try chunk.withUnsafeBytes { rawIn -> Bool in
                let inPtr = rawIn.bindMemory(to: Bytef.self)
                stream.next_in = UnsafeMutablePointer(mutating: inPtr.baseAddress)
                stream.avail_in = uInt(chunk.count)

                repeat {
                    let remainingOut = stopAtMaxOutput ? max(0, expectedMaxOutput - output.count) : outChunkSize
                    let writable = min(outChunkSize, stopAtMaxOutput ? remainingOut : outChunkSize)
                    if stopAtMaxOutput && writable == 0 {
                        return true
                    }

                    let status: Int32 = outBuffer.withUnsafeMutableBytes { rawOut in
                        stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                        stream.avail_out = uInt(writable)
                        return inflate(&stream, Z_NO_FLUSH)
                    }

                    let produced = writable - Int(stream.avail_out)
                    if produced > 0 {
                        output.append(outBuffer, count: produced)
                    }

                    if status == Z_STREAM_END {
                        return true
                    }
                    if status != Z_OK && status != Z_BUF_ERROR {
                        throw ZipReaderError.decompressionFailed("zlib 错误码 \(status)")
                    }
                    if output.count >= Int(Self.maxPreviewMemoryBytes) {
                        throw ZipReaderError.entryTooLarge(UInt64(output.count))
                    }
                } while stream.avail_in > 0 || stream.avail_out == 0

                return remaining == 0 && chunk.isEmpty
            }

            if finished {
                break
            }
        }

        return output
    }

    private static func decodeEntryName(_ data: Data, isUTF8: Bool, forceGBK: Bool = false) -> String {
        let gbEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if forceGBK && !isUTF8, let str = String(data: data, encoding: String.Encoding(rawValue: gbEncoding)) {
            return str
        }
        if isUTF8, let str = String(data: data, encoding: .utf8) {
            return str
        }
        if let str = String(data: data, encoding: .utf8) {
            return str
        }
        if let str = String(data: data, encoding: String.Encoding(rawValue: gbEncoding)) {
            return str
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func dosDateToDate(date: UInt16, time: UInt16) -> Date? {
        guard date != 0 else { return nil }
        var comps = DateComponents()
        comps.year = Int((date >> 9) & 0x7F) + 1980
        comps.month = Int((date >> 5) & 0x0F)
        comps.day = Int(date & 0x1F)
        comps.hour = Int((time >> 11) & 0x1F)
        comps.minute = Int((time >> 5) & 0x3F)
        comps.second = Int((time & 0x1F) * 2)
        return Calendar.current.date(from: comps)
    }
}

private extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        let start = startIndex + offset
        return UInt16(self[start]) | (UInt16(self[start + 1]) << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        let start = startIndex + offset
        return UInt32(self[start])
            | (UInt32(self[start + 1]) << 8)
            | (UInt32(self[start + 2]) << 16)
            | (UInt32(self[start + 3]) << 24)
    }

    func readUInt64LE(at offset: Int) -> UInt64 {
        let low = UInt64(readUInt32LE(at: offset))
        let high = UInt64(readUInt32LE(at: offset + 4))
        return low | (high << 32)
    }
}
