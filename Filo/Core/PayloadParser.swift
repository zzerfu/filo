import Compression
import CryptoKit
import Foundation

@_silgen_name("BZ2_bzBuffToBuffDecompress")
private func c_BZ2_bzBuffToBuffDecompress(
    _ dest: UnsafeMutablePointer<CChar>,
    _ destLen: UnsafeMutablePointer<UInt32>,
    _ source: UnsafeMutablePointer<CChar>,
    _ sourceLen: UInt32,
    _ small: Int32,
    _ verbosity: Int32
) -> Int32

public enum PayloadError: LocalizedError, Sendable {
    case invalidMagic
    case unsupportedVersion(UInt64)
    case corruptManifest(String)
    case payloadNotFoundInZip
    case compressedZipEntryNotSupported(String)
    case incrementalOperationUnsupported(partition: String, opName: String)
    case decompressionFailed(partition: String, opName: String, detail: String)
    case hashMismatch(partition: String, expected: String, actual: String)
    case partitionNotFound(String)
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidMagic:
            return "文件头不是有效的 Android OTA Payload（缺少 CrAU 魔数）"
        case .unsupportedVersion(let version):
            return "不支持的 Payload 版本：v\(version)（目前仅支持 v2）"
        case .corruptManifest(let reason):
            return "Payload 清单解析失败：\(reason)"
        case .payloadNotFoundInZip:
            return "压缩包内未找到 payload.bin"
        case .compressedZipEntryNotSupported(let entryPath):
            return "ZIP 内的「\(entryPath)」为压缩存储，无法直接零拷贝解析；请先右键「快速解压」后再解析"
        case .incrementalOperationUnsupported(let partition, let opName):
            return "分区「\(partition)」包含增量更新操作（\(opName)），需要旧版系统镜像作为基准，暂不支持直接提取"
        case .decompressionFailed(let partition, let opName, let detail):
            return "解压分区「\(partition)」（\(opName)）失败：\(detail)"
        case .hashMismatch(let partition, let expected, let actual):
            let expShort = String(expected.prefix(12))
            let actShort = String(actual.prefix(12))
            return "分区「\(partition)」SHA-256 校验不匹配（期望 \(expShort)…，实际 \(actShort)…）"
        case .partitionNotFound(let name):
            return "找不到分区：\(name)"
        case .ioError(let reason):
            return "读写文件失败：\(reason)"
        }
    }
}

public enum PayloadOperationType: UInt32, Hashable, Sendable {
    case replace = 0
    case replaceBZ = 1
    case move = 2
    case bsdiff = 3
    case sourceCopy = 4
    case sourceBsdiff = 5
    case zero = 6
    case discard = 7
    case replaceXZ = 8
    case puffdiff = 9
    case brotliBsdiff = 10
    case lz4diffBsdiff = 11
    case lz4diffPuffdiff = 12
    case zucchini = 13
    case replaceZstd = 14

    public var isFullOperation: Bool {
        switch self {
        case .replace, .replaceBZ, .zero, .discard, .replaceXZ, .replaceZstd:
            return true
        case .move, .bsdiff, .sourceCopy, .sourceBsdiff, .puffdiff, .brotliBsdiff, .lz4diffBsdiff, .lz4diffPuffdiff, .zucchini:
            return false
        }
    }

    public var displayLabel: String {
        switch self {
        case .replace: return "RAW"
        case .replaceBZ: return "BZ2"
        case .move: return "MOVE"
        case .bsdiff: return "BSDIFF"
        case .sourceCopy: return "SOURCE_COPY"
        case .sourceBsdiff: return "SOURCE_BSDIFF"
        case .zero: return "ZERO"
        case .discard: return "DISCARD"
        case .replaceXZ: return "XZ"
        case .puffdiff: return "PUFFDIFF"
        case .brotliBsdiff: return "BROTLI_BSDIFF"
        case .lz4diffBsdiff: return "LZ4DIFF_BSDIFF"
        case .lz4diffPuffdiff: return "LZ4DIFF_PUFFDIFF"
        case .zucchini: return "ZUCCHINI"
        case .replaceZstd: return "ZSTD"
        }
    }
}

public struct PayloadExtent: Hashable, Sendable {
    public let startBlock: UInt64
    public let numBlocks: UInt64

    public init(startBlock: UInt64, numBlocks: UInt64) {
        self.startBlock = startBlock
        self.numBlocks = numBlocks
    }
}

public struct PayloadInstallOperation: Hashable, Sendable {
    public let type: PayloadOperationType?
    public let rawTypeValue: UInt32
    public let dataOffset: UInt64
    public let dataLength: UInt64
    public let dstExtents: [PayloadExtent]
    public let dataSHA256Hash: Data

    public init(
        type: PayloadOperationType?,
        rawTypeValue: UInt32,
        dataOffset: UInt64,
        dataLength: UInt64,
        dstExtents: [PayloadExtent],
        dataSHA256Hash: Data
    ) {
        self.type = type
        self.rawTypeValue = rawTypeValue
        self.dataOffset = dataOffset
        self.dataLength = dataLength
        self.dstExtents = dstExtents
        self.dataSHA256Hash = dataSHA256Hash
    }

    public var isFullOperation: Bool {
        type?.isFullOperation ?? false
    }

    public var displayLabel: String {
        type?.displayLabel ?? "OP_\(rawTypeValue)"
    }
}

public struct PayloadPartition: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let size: UInt64
    public let sha256Hash: Data
    public let sha256Hex: String
    public let operations: [PayloadInstallOperation]
    public let version: String?
    public let filesystemType: String?
    public let isIncrementalOnly: Bool
    public let compressionTags: [String]

    public init(
        name: String,
        size: UInt64,
        sha256Hash: Data,
        operations: [PayloadInstallOperation],
        version: String? = nil,
        filesystemType: String? = nil
    ) {
        self.name = name
        self.size = size
        self.sha256Hash = sha256Hash
        self.sha256Hex = sha256Hash.map { String(format: "%02x", $0) }.joined()
        self.operations = operations
        self.version = version
        self.filesystemType = filesystemType
        self.isIncrementalOnly = operations.contains { !$0.isFullOperation }

        var seen = Set<String>()
        var tags: [String] = []
        for op in operations {
            let label = op.displayLabel
            if seen.insert(label).inserted {
                tags.append(label)
            }
        }
        self.compressionTags = tags
    }
}

public enum PayloadSource: Hashable, Sendable {
    case payloadFile(URL)
    case otaZip(archiveURL: URL, entryPath: String, payloadOffset: UInt64, payloadSize: UInt64, compressionMethod: UInt16)

    public var displayFileURL: URL {
        switch self {
        case .payloadFile(let url):
            return url
        case .otaZip(let archiveURL, _, _, _, _):
            return archiveURL
        }
    }

    public var sourceLabel: String {
        switch self {
        case .payloadFile(let url):
            return url.lastPathComponent
        case .otaZip(let archiveURL, let entryPath, _, _, _):
            return "\(archiveURL.lastPathComponent) › \(entryPath)"
        }
    }

    public var payloadByteOffset: UInt64 {
        switch self {
        case .payloadFile:
            return 0
        case .otaZip(_, _, let offset, _, _):
            return offset
        }
    }

    public var payloadByteSize: UInt64 {
        switch self {
        case .payloadFile(let url):
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value
            return size ?? 0
        case .otaZip(_, _, _, let size, _):
            return size
        }
    }
}

public struct PayloadManifest: Sendable {
    public let source: PayloadSource
    public let version: UInt64
    public let blockSize: UInt64
    public let minorVersion: UInt32
    public let maxTimestamp: Int64?
    public let securityPatchLevel: String?
    public let isPartialUpdate: Bool
    public let dataBaseOffset: UInt64
    public let partitions: [PayloadPartition]

    public var totalExtractedSize: UInt64 {
        partitions.reduce(0) { $0 &+ $1.size }
    }

    public var isIncremental: Bool {
        minorVersion > 0 || partitions.contains(where: \.isIncrementalOnly)
    }

    public var extractablePartitions: [PayloadPartition] {
        partitions.filter { !$0.isIncrementalOnly }
    }
}

public struct PayloadExtractionProgress: Sendable {
    public let completedPartitions: Int
    public let totalPartitions: Int
    public let currentPartitionName: String
    public let currentPartitionBytes: UInt64
    public let currentPartitionTotalBytes: UInt64
    public let overallBytes: UInt64
    public let overallTotalBytes: UInt64
    public let stage: String
}

public struct PayloadExtractionResult: Sendable {
    public let outputDirectory: URL
    public let extractedFiles: [URL]
    public let verifiedCount: Int
}

/// Pure-Swift parser and partition extractor for Android OTA `payload.bin` (`CrAU` v2 format).
/// Supports standalone `payload.bin` files as well as zero-copy extraction from STORED `payload.bin` inside OTA `.zip` files.
public enum PayloadParser {
    public static let magicBytes: [UInt8] = [0x43, 0x72, 0x41, 0x55] // "CrAU"
    public static let commonBootPartitionNames: Set<String> = [
        "boot", "init_boot", "vendor_boot", "dtbo",
        "vbmeta", "vbmeta_system", "vbmeta_vendor",
        "recovery", "vendor_kernel_boot"
    ]

    private static let maxManifestBytes: UInt64 = 128 * 1024 * 1024
    private static let zeroChunkSize = 256 * 1024
    private static let hashChunkSize = 1024 * 1024
    private static let progressThrottleInterval: TimeInterval = 0.064
    private static let bzOutBufferFull: Int32 = -8

    public static func hasCrAUMagic(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4), header.count == 4 else { return false }
        return Array(header) == magicBytes
    }

    public static func findPayloadEntryInZip(archiveURL: URL) -> ZipEntry? {
        guard let entries = try? ZipArchiveReader.shared.readEntries(from: archiveURL) else { return nil }
        if let rootPayload = entries.first(where: { !$0.isDirectory && $0.path.lowercased() == "payload.bin" }) {
            return rootPayload
        }
        return entries.first(where: { !$0.isDirectory && $0.name.lowercased() == "payload.bin" })
    }

    public static func inspect(url: URL) throws -> PayloadManifest {
        let cleanURL = url.standardizedFileURL
        let ext = cleanURL.pathExtension.lowercased()
        let source: PayloadSource

        if ArchiveFormatRegistry.shared.isZipContainerExtension(ext) {
            guard let entry = findPayloadEntryInZip(archiveURL: cleanURL) else {
                throw PayloadError.payloadNotFoundInZip
            }
            let location = try ZipArchiveReader.shared.locateEntryData(archiveURL: cleanURL, innerPath: entry.path)
            if entry.compressionMethod != 0 {
                throw PayloadError.compressedZipEntryNotSupported(entry.path)
            }
            source = .otaZip(
                archiveURL: cleanURL,
                entryPath: entry.path,
                payloadOffset: location.dataOffset,
                payloadSize: entry.uncompressedSize,
                compressionMethod: entry.compressionMethod
            )
        } else {
            let attrs = try? FileManager.default.attributesOfItem(atPath: cleanURL.path)
            let fileSize = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
            source = .payloadFile(cleanURL)
            if fileSize < 24 {
                throw PayloadError.invalidMagic
            }
        }

        let payloadByteOffset = source.payloadByteOffset
        let payloadByteSize = source.payloadByteSize
        guard payloadByteSize >= 24 else {
            throw PayloadError.invalidMagic
        }

        guard let handle = try? FileHandle(forReadingFrom: cleanURL) else {
            throw PayloadError.ioError("无法打开文件：\(cleanURL.path)")
        }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: payloadByteOffset)
        } catch {
            throw PayloadError.ioError(error.localizedDescription)
        }

        guard let headerData = try handle.read(upToCount: 24), headerData.count == 24 else {
            throw PayloadError.invalidMagic
        }

        let magic = Array(headerData[headerData.startIndex..<(headerData.startIndex + 4)])
        guard magic == magicBytes else {
            throw PayloadError.invalidMagic
        }

        let version = headerData.readUInt64BE(at: 4)
        guard version == 2 else {
            throw PayloadError.unsupportedVersion(version)
        }

        let manifestSize = headerData.readUInt64BE(at: 12)
        let metadataSignatureSize = headerData.readUInt32BE(at: 20)

        guard manifestSize > 0, manifestSize <= maxManifestBytes else {
            throw PayloadError.corruptManifest("清单大小异常（\(manifestSize) 字节）")
        }
        guard 24 &+ manifestSize <= payloadByteSize, manifestSize <= UInt64(Int.max) else {
            throw PayloadError.corruptManifest("清单超出文件边界")
        }

        guard let manifestData = try handle.read(upToCount: Int(manifestSize)),
              UInt64(manifestData.count) == manifestSize else {
            throw PayloadError.corruptManifest("无法完整读取清单数据")
        }

        let decoded = try decodeDeltaArchiveManifest(manifestData)
        let dataBaseOffset = 24 + manifestSize + UInt64(metadataSignatureSize)

        return PayloadManifest(
            source: source,
            version: version,
            blockSize: decoded.blockSize,
            minorVersion: decoded.minorVersion,
            maxTimestamp: decoded.maxTimestamp,
            securityPatchLevel: decoded.securityPatchLevel,
            isPartialUpdate: decoded.isPartialUpdate,
            dataBaseOffset: dataBaseOffset,
            partitions: decoded.partitions
        )
    }

    public static func extract(
        manifest: PayloadManifest,
        partitionNames: [String],
        to outputDirectory: URL,
        verifyHash: Bool = true,
        onProgress: (@Sendable (PayloadExtractionProgress) -> Void)? = nil
    ) throws -> PayloadExtractionResult {
        let nameSet = Set(partitionNames)
        var selected: [PayloadPartition] = []
        selected.reserveCapacity(nameSet.count)
        for part in manifest.partitions where nameSet.contains(part.name) {
            selected.append(part)
        }

        for requested in partitionNames {
            if !selected.contains(where: { $0.name == requested }) {
                throw PayloadError.partitionNotFound(requested)
            }
        }

        // Reject incremental partitions upfront before writing anything to disk.
        for partition in selected where partition.isIncrementalOnly {
            let unsupportedOp = partition.operations.first(where: { !$0.isFullOperation })?.displayLabel ?? "DELTA"
            throw PayloadError.incrementalOperationUnsupported(partition: partition.name, opName: unsupportedOp)
        }

        let cleanOutDir = outputDirectory.standardizedFileURL
        do {
            try FileManager.default.createDirectory(at: cleanOutDir, withIntermediateDirectories: true)
        } catch {
            throw PayloadError.ioError("无法创建输出目录：\(error.localizedDescription)")
        }

        let sourceURL = manifest.source.displayFileURL
        guard let sourceHandle = try? FileHandle(forReadingFrom: sourceURL) else {
            throw PayloadError.ioError("无法读取源文件：\(sourceURL.path)")
        }
        defer { try? sourceHandle.close() }

        let blockSize = manifest.blockSize > 0 ? manifest.blockSize : 4096
        let absoluteDataBase = manifest.source.payloadByteOffset + manifest.dataBaseOffset
        let overallTotalBytes = selected.reduce(UInt64(0)) { $0 &+ $1.size }
        let zeroBuffer = Data(count: zeroChunkSize)
        let fm = FileManager.default

        var extractedFiles: [URL] = []
        var verifiedCount = 0
        var overallCompletedBytes: UInt64 = 0
        var lastProgressEmit = Date.distantPast

        func emitProgress(
            completedPartitions: Int,
            partitionName: String,
            partitionBytes: UInt64,
            partitionTotal: UInt64,
            overallBytes: UInt64,
            stage: String,
            force: Bool = false
        ) {
            guard let onProgress else { return }
            let now = Date()
            if force || now.timeIntervalSince(lastProgressEmit) >= progressThrottleInterval {
                lastProgressEmit = now
                onProgress(PayloadExtractionProgress(
                    completedPartitions: completedPartitions,
                    totalPartitions: selected.count,
                    currentPartitionName: partitionName,
                    currentPartitionBytes: min(partitionBytes, partitionTotal),
                    currentPartitionTotalBytes: partitionTotal,
                    overallBytes: min(overallBytes, overallTotalBytes),
                    overallTotalBytes: overallTotalBytes,
                    stage: stage
                ))
            }
        }

        for (index, partition) in selected.enumerated() {
            try Task.checkCancellation()

            let safeFileName = sanitizedImageFileName(for: partition.name)
            let finalURL = cleanOutDir.appendingPathComponent(safeFileName)
            let tempURL = cleanOutDir.appendingPathComponent(".\(safeFileName).filo-tmp-\(UUID().uuidString)")
            var didFinalize = false
            defer {
                if !didFinalize {
                    try? fm.removeItem(at: tempURL)
                }
            }

            guard fm.createFile(atPath: tempURL.path, contents: nil),
                  let outHandle = try? FileHandle(forWritingTo: tempURL) else {
                throw PayloadError.ioError("无法创建临时输出文件：\(tempURL.path)")
            }

            var partBytesWritten: UInt64 = 0
            do {
                try outHandle.truncate(atOffset: partition.size)

                emitProgress(
                    completedPartitions: index,
                    partitionName: partition.name,
                    partitionBytes: 0,
                    partitionTotal: partition.size,
                    overallBytes: overallCompletedBytes,
                    stage: "正在提取 \(safeFileName)…",
                    force: true
                )

                for (opIndex, op) in partition.operations.enumerated() {
                    try Task.checkCancellation()

                    guard let opType = op.type, opType.isFullOperation else {
                        throw PayloadError.incrementalOperationUnsupported(partition: partition.name, opName: op.displayLabel)
                    }

                    let expectedBytes = op.dstExtents.reduce(UInt64(0)) { $0 &+ ($1.numBlocks &* blockSize) }

                    switch opType {
                    case .zero, .discard:
                        for extent in op.dstExtents {
                            let startOffset = extent.startBlock &* blockSize
                            guard startOffset < partition.size else { continue }
                            let maxLen = min(extent.numBlocks &* blockSize, partition.size - startOffset)
                            try outHandle.seek(toOffset: startOffset)
                            var remaining = maxLen
                            while remaining > 0 {
                                try Task.checkCancellation()
                                let chunkLen = Int(min(remaining, UInt64(zeroChunkSize)))
                                if chunkLen == zeroChunkSize {
                                    try outHandle.write(contentsOf: zeroBuffer)
                                } else {
                                    try outHandle.write(contentsOf: zeroBuffer.prefix(chunkLen))
                                }
                                remaining -= UInt64(chunkLen)
                            }
                            partBytesWritten &+= maxLen
                        }

                    case .replace, .replaceBZ, .replaceXZ, .replaceZstd:
                        guard op.dataLength <= UInt64(Int.max) else {
                            throw PayloadError.corruptManifest("操作数据块过大（\(op.dataLength) 字节）")
                        }
                        let blobOffset = absoluteDataBase + op.dataOffset
                        try sourceHandle.seek(toOffset: blobOffset)
                        let rawBlob: Data
                        if op.dataLength == 0 {
                            rawBlob = Data()
                        } else {
                            guard let readData = try sourceHandle.read(upToCount: Int(op.dataLength)),
                                  UInt64(readData.count) == op.dataLength else {
                                throw PayloadError.ioError("读取分区「\(partition.name)」数据块失败（偏移 \(op.dataOffset)）")
                            }
                            rawBlob = readData
                        }

                        if verifyHash && !op.dataSHA256Hash.isEmpty {
                            let actualHash = Data(SHA256.hash(data: rawBlob))
                            if actualHash != op.dataSHA256Hash {
                                let expHex = op.dataSHA256Hash.map { String(format: "%02x", $0) }.joined()
                                let actHex = actualHash.map { String(format: "%02x", $0) }.joined()
                                throw PayloadError.hashMismatch(partition: "\(partition.name)#\(opIndex)", expected: expHex, actual: actHex)
                            }
                        }

                        let decoded: Data
                        switch opType {
                        case .replace:
                            decoded = rawBlob
                        case .replaceBZ:
                            decoded = try decompressBZip2(rawBlob, expectedSize: expectedBytes, partition: partition.name)
                        case .replaceXZ:
                            decoded = try decompressXZ(rawBlob, expectedSize: expectedBytes, partition: partition.name)
                        case .replaceZstd:
                            decoded = try decompressZstd(rawBlob, partition: partition.name)
                        default:
                            decoded = rawBlob
                        }

                        var cursor = 0
                        for extent in op.dstExtents {
                            let extentLen = extent.numBlocks &* blockSize
                            let startOffset = extent.startBlock &* blockSize
                            if startOffset < partition.size && cursor < decoded.count {
                                let maxWrite = min(extentLen, partition.size - startOffset)
                                let available = decoded.count - cursor
                                let writeLen = Int(min(maxWrite, UInt64(available)))
                                if writeLen > 0 {
                                    let lower = decoded.startIndex + cursor
                                    let upper = lower + writeLen
                                    try outHandle.seek(toOffset: startOffset)
                                    try outHandle.write(contentsOf: decoded[lower..<upper])
                                    partBytesWritten &+= UInt64(writeLen)
                                }
                            }
                            cursor += Int(min(extentLen, UInt64(Int.max - cursor)))
                        }

                    default:
                        throw PayloadError.incrementalOperationUnsupported(partition: partition.name, opName: op.displayLabel)
                    }

                    let isLastOp = (opIndex == partition.operations.count - 1)
                    emitProgress(
                        completedPartitions: index,
                        partitionName: partition.name,
                        partitionBytes: partBytesWritten,
                        partitionTotal: partition.size,
                        overallBytes: overallCompletedBytes &+ min(partBytesWritten, partition.size),
                        stage: "正在提取 \(safeFileName)…",
                        force: isLastOp
                    )
                }

                try outHandle.close()

                if verifyHash && !partition.sha256Hash.isEmpty {
                    emitProgress(
                        completedPartitions: index,
                        partitionName: partition.name,
                        partitionBytes: partition.size,
                        partitionTotal: partition.size,
                        overallBytes: overallCompletedBytes &+ partition.size,
                        stage: "正在校验 \(safeFileName) SHA-256…",
                        force: true
                    )
                    let actualDigest = try sha256OfFile(at: tempURL)
                    if actualDigest != partition.sha256Hash {
                        let actualHex = actualDigest.map { String(format: "%02x", $0) }.joined()
                        throw PayloadError.hashMismatch(
                            partition: partition.name,
                            expected: partition.sha256Hex,
                            actual: actualHex
                        )
                    }
                    verifiedCount += 1
                }

                if fm.fileExists(atPath: finalURL.path) {
                    _ = try fm.replaceItemAt(finalURL, withItemAt: tempURL)
                } else {
                    try fm.moveItem(at: tempURL, to: finalURL)
                }
                didFinalize = true
                extractedFiles.append(finalURL)
                overallCompletedBytes &+= partition.size

                emitProgress(
                    completedPartitions: index + 1,
                    partitionName: partition.name,
                    partitionBytes: partition.size,
                    partitionTotal: partition.size,
                    overallBytes: overallCompletedBytes,
                    stage: "已完成 \(safeFileName)",
                    force: true
                )
            } catch {
                try? outHandle.close()
                throw error
            }
        }

        return PayloadExtractionResult(
            outputDirectory: cleanOutDir,
            extractedFiles: extractedFiles,
            verifiedCount: verifiedCount
        )
    }

    // MARK: - Helpers

    private static func sanitizedImageFileName(for partitionName: String) -> String {
        let base = partitionName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "..", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalBase = base.isEmpty ? "partition" : base
        return finalBase.hasSuffix(".img") ? finalBase : "\(finalBase).img"
    }

    private static func sha256OfFile(at url: URL) throws -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw PayloadError.ioError("无法读取临时文件进行校验：\(url.path)")
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: hashChunkSize), !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
    }

    // MARK: - Decompressors

    private static func decompressBZip2(_ compressed: Data, expectedSize: UInt64, partition: String) throws -> Data {
        guard !compressed.isEmpty else { return Data() }
        guard compressed.count <= Int(UInt32.max) else {
            throw PayloadError.decompressionFailed(partition: partition, opName: "BZ2", detail: "压缩块超出 libbz2 大小上限")
        }

        var capacity = max(Int(min(expectedSize, UInt64(Int.max / 2))), 64 * 1024)
        let maxCapacity = 512 * 1024 * 1024

        while true {
            var output = [CChar](repeating: 0, count: capacity)
            var outLen = UInt32(min(capacity, Int(UInt32.max)))
            let rc: Int32 = compressed.withUnsafeBytes { rawSrc in
                guard let base = rawSrc.bindMemory(to: CChar.self).baseAddress else { return -1 }
                let mutableSrc = UnsafeMutablePointer<CChar>(mutating: base)
                return output.withUnsafeMutableBufferPointer { dstBuf in
                    c_BZ2_bzBuffToBuffDecompress(
                        dstBuf.baseAddress!,
                        &outLen,
                        mutableSrc,
                        UInt32(compressed.count),
                        0,
                        0
                    )
                }
            }

            if rc == 0 {
                return output.withUnsafeBytes { Data($0.prefix(Int(outLen))) }
            }
            if rc == bzOutBufferFull && capacity < maxCapacity {
                capacity = min(capacity * 2, maxCapacity)
                continue
            }
            throw PayloadError.decompressionFailed(partition: partition, opName: "BZ2", detail: "libbz2 错误码 \(rc)")
        }
    }

    private static func decompressXZ(_ compressed: Data, expectedSize: UInt64, partition: String) throws -> Data {
        guard !compressed.isEmpty else { return Data() }

        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummy.deallocate() }
        var stream = compression_stream(dst_ptr: dummy, dst_size: 0, src_ptr: UnsafePointer(dummy), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else {
            throw PayloadError.decompressionFailed(partition: partition, opName: "XZ", detail: "无法初始化 XZ 解码器")
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 256 * 1024
        var scratch = [UInt8](repeating: 0, count: chunkSize)
        var output = Data()
        if expectedSize > 0 && expectedSize <= 256 * 1024 * 1024 {
            output.reserveCapacity(Int(expectedSize))
        }

        try compressed.withUnsafeBytes { rawSrc in
            guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.src_ptr = srcBase
            stream.src_size = compressed.count

            while true {
                try Task.checkCancellation()
                let status: compression_status = scratch.withUnsafeMutableBufferPointer { dstBuf in
                    stream.dst_ptr = dstBuf.baseAddress!
                    stream.dst_size = chunkSize
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }

                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    output.append(scratch, count: produced)
                }

                switch status {
                case COMPRESSION_STATUS_OK:
                    continue
                case COMPRESSION_STATUS_END:
                    return
                default:
                    throw PayloadError.decompressionFailed(partition: partition, opName: "XZ", detail: "数据流损坏（状态码 \(status.rawValue)）")
                }
            }
        }

        return output
    }

    private static func decompressZstd(_ compressed: Data, partition: String) throws -> Data {
        guard let sevenZip = ArchiveCompressor.sevenZipExecutableURL() else {
            throw PayloadError.decompressionFailed(
                partition: partition,
                opName: "ZSTD",
                detail: "未检测到内置 7-Zip（7zz），无法解压 ZSTD 数据块"
            )
        }

        let process = Process()
        process.executableURL = sevenZip
        process.arguments = ["e", "-tzstd", "-si", "-so"]

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw PayloadError.decompressionFailed(partition: partition, opName: "ZSTD", detail: error.localizedDescription)
        }

        // Write stdin asynchronously and close immediately so large (>64 KB) blobs never deadlock the pipe.
        let writeHandle = stdinPipe.fileHandleForWriting
        DispatchQueue.global(qos: .userInitiated).async {
            try? writeHandle.write(contentsOf: compressed)
            try? writeHandle.close()
        }

        let decoded = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw PayloadError.decompressionFailed(
                partition: partition,
                opName: "ZSTD",
                detail: errText.isEmpty ? "7zz 退出码 \(process.terminationStatus)" : errText
            )
        }

        return decoded
    }

    // MARK: - Protobuf Wire Decoding (AOSP update_metadata.proto)

    private struct DecodedManifest {
        var blockSize: UInt64 = 4096
        var minorVersion: UInt32 = 0
        var partitions: [PayloadPartition] = []
        var maxTimestamp: Int64?
        var isPartialUpdate: Bool = false
        var securityPatchLevel: String?
    }

    private static func decodeDeltaArchiveManifest(_ data: Data) throws -> DecodedManifest {
        var reader = ProtobufWireReader(data: data)
        var result = DecodedManifest()
        var rawPartitions: [RawPartition] = []

        while !reader.isAtEnd {
            let (field, wireType) = try reader.readTag()
            switch field {
            case 3: // optional uint32 block_size
                let value = try reader.readVarint()
                if value > 0 { result.blockSize = value }
            case 12: // optional uint32 minor_version
                result.minorVersion = UInt32(truncatingIfNeeded: try reader.readVarint())
            case 13: // repeated PartitionUpdate partitions
                let slice = try reader.readLengthDelimited()
                rawPartitions.append(try decodePartitionUpdate(slice))
            case 14: // optional int64 max_timestamp
                result.maxTimestamp = Int64(bitPattern: try reader.readVarint())
            case 16: // optional bool partial_update
                result.isPartialUpdate = (try reader.readVarint()) != 0
            case 18: // optional string security_patch_level
                let strData = try reader.readLengthDelimited()
                if let str = String(data: strData, encoding: .utf8), !str.isEmpty {
                    result.securityPatchLevel = str
                }
            default:
                try reader.skip(wireType: wireType)
            }
        }

        let blockSize = result.blockSize
        result.partitions = rawPartitions.map { raw in
            var size = raw.size
            if size == 0 {
                let maxBlock = raw.operations
                    .flatMap(\.dstExtents)
                    .reduce(UInt64(0)) { max($0, $1.startBlock &+ $1.numBlocks) }
                size = maxBlock &* blockSize
            }
            return PayloadPartition(
                name: raw.name,
                size: size,
                sha256Hash: raw.hash,
                operations: raw.operations,
                version: raw.version,
                filesystemType: raw.filesystemType
            )
        }
        return result
    }

    private struct RawPartition {
        var name: String = ""
        var filesystemType: String?
        var size: UInt64 = 0
        var hash: Data = Data()
        var operations: [PayloadInstallOperation] = []
        var version: String?
    }

    private static func decodePartitionUpdate(_ data: Data) throws -> RawPartition {
        var reader = ProtobufWireReader(data: data)
        var raw = RawPartition()

        while !reader.isAtEnd {
            let (field, wireType) = try reader.readTag()
            switch field {
            case 1: // required string partition_name
                let bytes = try reader.readLengthDelimited()
                raw.name = String(data: bytes, encoding: .utf8) ?? ""
            case 4: // optional string filesystem_type
                let bytes = try reader.readLengthDelimited()
                if let str = String(data: bytes, encoding: .utf8), !str.isEmpty {
                    raw.filesystemType = str
                }
            case 7: // optional PartitionInfo new_partition_info
                let infoData = try reader.readLengthDelimited()
                let info = try decodePartitionInfo(infoData)
                raw.size = info.size
                raw.hash = info.hash
            case 8: // repeated InstallOperation operations
                let opData = try reader.readLengthDelimited()
                raw.operations.append(try decodeInstallOperation(opData))
            case 17: // optional string version
                let bytes = try reader.readLengthDelimited()
                if let str = String(data: bytes, encoding: .utf8), !str.isEmpty {
                    raw.version = str
                }
            default:
                try reader.skip(wireType: wireType)
            }
        }
        return raw
    }

    private static func decodePartitionInfo(_ data: Data) throws -> (size: UInt64, hash: Data) {
        var reader = ProtobufWireReader(data: data)
        var size: UInt64 = 0
        var hash = Data()

        while !reader.isAtEnd {
            let (field, wireType) = try reader.readTag()
            switch field {
            case 1: // optional uint64 size
                size = try reader.readVarint()
            case 2: // optional bytes hash
                hash = try reader.readLengthDelimited()
            default:
                try reader.skip(wireType: wireType)
            }
        }
        return (size, hash)
    }

    private static func decodeInstallOperation(_ data: Data) throws -> PayloadInstallOperation {
        var reader = ProtobufWireReader(data: data)
        var rawType: UInt32 = 0
        var dataOffset: UInt64 = 0
        var dataLength: UInt64 = 0
        var dstExtents: [PayloadExtent] = []
        var dataHash = Data()

        while !reader.isAtEnd {
            let (field, wireType) = try reader.readTag()
            switch field {
            case 1: // required Type type
                rawType = UInt32(truncatingIfNeeded: try reader.readVarint())
            case 2: // optional uint64 data_offset
                dataOffset = try reader.readVarint()
            case 3: // optional uint64 data_length
                dataLength = try reader.readVarint()
            case 6: // repeated Extent dst_extents
                let extData = try reader.readLengthDelimited()
                dstExtents.append(try decodeExtent(extData))
            case 8: // optional bytes data_sha256_hash
                dataHash = try reader.readLengthDelimited()
            default:
                try reader.skip(wireType: wireType)
            }
        }

        return PayloadInstallOperation(
            type: PayloadOperationType(rawValue: rawType),
            rawTypeValue: rawType,
            dataOffset: dataOffset,
            dataLength: dataLength,
            dstExtents: dstExtents,
            dataSHA256Hash: dataHash
        )
    }

    private static func decodeExtent(_ data: Data) throws -> PayloadExtent {
        var reader = ProtobufWireReader(data: data)
        var startBlock: UInt64 = 0
        var numBlocks: UInt64 = 0

        while !reader.isAtEnd {
            let (field, wireType) = try reader.readTag()
            switch field {
            case 1: // optional uint64 start_block
                startBlock = try reader.readVarint()
            case 2: // optional uint64 num_blocks
                numBlocks = try reader.readVarint()
            default:
                try reader.skip(wireType: wireType)
            }
        }
        return PayloadExtent(startBlock: startBlock, numBlocks: numBlocks)
    }

    private struct ProtobufWireReader {
        private let bytes: [UInt8]
        private var cursor: Int = 0

        init(data: Data) {
            self.bytes = Array(data)
        }

        var isAtEnd: Bool {
            cursor >= bytes.count
        }

        mutating func readTag() throws -> (field: UInt64, wireType: UInt64) {
            let tag = try readVarint()
            let field = tag >> 3
            let wireType = tag & 0x07
            guard field > 0 else {
                throw PayloadError.corruptManifest("无效的 Protobuf 字段编号 0")
            }
            return (field, wireType)
        }

        mutating func readVarint() throws -> UInt64 {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while cursor < bytes.count {
                let byte = bytes[cursor]
                cursor += 1
                value |= UInt64(byte & 0x7F) << shift
                if (byte & 0x80) == 0 {
                    return value
                }
                shift += 7
                if shift >= 70 {
                    throw PayloadError.corruptManifest("Protobuf varint 溢出")
                }
            }
            throw PayloadError.corruptManifest("Protobuf varint 意外截断")
        }

        mutating func readLengthDelimited() throws -> Data {
            let len = try readVarint()
            guard len <= UInt64(bytes.count - cursor) else {
                throw PayloadError.corruptManifest("Protobuf 数据字段越界")
            }
            let end = cursor + Int(len)
            let slice = Data(bytes[cursor..<end])
            cursor = end
            return slice
        }

        mutating func skip(wireType: UInt64) throws {
            switch wireType {
            case 0:
                _ = try readVarint()
            case 1:
                guard cursor + 8 <= bytes.count else {
                    throw PayloadError.corruptManifest("Protobuf 64 位字段越界")
                }
                cursor += 8
            case 2:
                let len = try readVarint()
                guard len <= UInt64(bytes.count - cursor) else {
                    throw PayloadError.corruptManifest("Protobuf 变长字段越界")
                }
                cursor += Int(len)
            case 5:
                guard cursor + 4 <= bytes.count else {
                    throw PayloadError.corruptManifest("Protobuf 32 位字段越界")
                }
                cursor += 4
            default:
                throw PayloadError.corruptManifest("不支持的 Protobuf wire type：\(wireType)")
            }
        }
    }
}

private extension Data {
    func readUInt32BE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        let s = startIndex + offset
        return (UInt32(self[s]) << 24)
            | (UInt32(self[s + 1]) << 16)
            | (UInt32(self[s + 2]) << 8)
            | UInt32(self[s + 3])
    }

    func readUInt64BE(at offset: Int) -> UInt64 {
        let high = UInt64(readUInt32BE(at: offset))
        let low = UInt64(readUInt32BE(at: offset + 4))
        return (high << 32) | low
    }
}
