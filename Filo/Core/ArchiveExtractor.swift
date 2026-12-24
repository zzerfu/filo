import Foundation

public struct ArchiveRootInspection: Sendable {
    public let topLevelNames: [String]
    public let isEncrypted: Bool
    public let totalUncompressedBytes: UInt64
    public let totalCompressedBytes: UInt64
    public let entryCount: Int
    public let formatDisplayName: String?

    public init(
        topLevelNames: [String],
        isEncrypted: Bool,
        totalUncompressedBytes: UInt64 = 0,
        totalCompressedBytes: UInt64 = 0,
        entryCount: Int = 0,
        formatDisplayName: String? = nil
    ) {
        self.topLevelNames = topLevelNames
        self.isEncrypted = isEncrypted
        self.totalUncompressedBytes = totalUncompressedBytes
        self.totalCompressedBytes = totalCompressedBytes
        self.entryCount = entryCount
        self.formatDisplayName = formatDisplayName
    }

    public var hasMultipleTopLevelItems: Bool {
        topLevelNames.count > 1
    }
}

public struct ArchiveExtractionOutcome: Sendable {
    public let outputDirectory: URL
    public let createdURLs: [URL]

    public init(outputDirectory: URL, createdURLs: [URL]) {
        self.outputDirectory = outputDirectory
        self.createdURLs = createdURLs
    }
}

public enum ArchiveExtractError: LocalizedError, Sendable {
    case passwordRequired
    case wrongPassword
    case sevenZipUnavailable
    case missingSplitVolume([String])
    case unsafeEntryPath(String)
    case unsafeSymlinkEscape(entry: String, target: String)
    case zipBombSuspected(compressedBytes: UInt64, uncompressedBytes: UInt64, entryCount: Int, ratio: Double)
    case tooManyEntries(Int)
    case insufficientDiskSpace(requiredBytes: UInt64, availableBytes: UInt64)
    case failed(Int32, String)
    case timeout

    public var errorDescription: String? {
        switch self {
        case .passwordRequired:
            return "此压缩包已加密，需要输入密码才能解压"
        case .wrongPassword:
            return "解压密码不正确，请重试"
        case .sevenZipUnavailable:
            return "未检测到 7-Zip（7zz），暂不支持解压此格式"
        case .missingSplitVolume(let missing):
            return "缺少分卷文件：\(missing.joined(separator: "、"))"
        case .unsafeEntryPath(let path):
            return "检测到不安全的归档路径（可能存在路径穿越或绝对路径）：\(path)"
        case .unsafeSymlinkEscape(let entry, let target):
            return "检测到不安全的符号链接逃逸：\(entry) -> \(target)"
        case .zipBombSuspected(let compressed, let uncompressed, let count, let ratio):
            let ratioText = String(format: "%.0f:1", ratio)
            return "检测到异常高压缩比归档（\(FileFormatting.formatUnsignedSize(compressed)) → \(FileFormatting.formatUnsignedSize(uncompressed))，约 \(ratioText)，共 \(count) 项），可能为解压炸弹。"
        case .tooManyEntries(let count):
            return "归档条目数过多（\(count) 项，超过安全上限 1,000,000），已拒绝解压"
        case .insufficientDiskSpace(let required, let available):
            return "目标磁盘剩余空间不足：预计需要 \(FileFormatting.formatUnsignedSize(required))，当前可用 \(FileFormatting.formatUnsignedSize(available))"
        case .failed(let status, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "解压失败（退出码 \(status)）" : trimmed
        case .timeout:
            return "解压超时，已中止操作"
        }
    }
}

/// Hardened local archive inspector and extractor powered by embedded 7-Zip (`7zz`) with system `tar` / `unzip` fallbacks.
/// - Passwords are delivered strictly through stdin pipes (never command-line argv).
/// - Validates path traversal, absolute paths, symlink/hardlink escapes, zip bombs, entry limits, and free disk space.
/// - Extracts into an isolated staging folder under `temporaryDirectory`, verifies realpaths, then commits atomically.
public enum ArchiveExtractor {
    private static let tarExecutable = "/usr/bin/tar"
    private static let unzipExecutable = "/usr/bin/unzip"

    private static let ignoredMetadataNames: Set<String> = ["__MACOSX", ".DS_Store"]
    private static let maxAllowedEntries = 1_000_000
    private static let bombRatioThreshold: Double = 1000.0
    private static let bombMinUncompressedBytes: UInt64 = 64 * 1024 * 1024

    public static var stagingRootDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("FiloTemp/ExtractStaging", isDirectory: true)
    }

    public static func cleanupStagingDirectory() {
        try? FileManager.default.removeItem(at: stagingRootDirectory)
    }

    public static func isTarCompoundOrPlain(_ archiveURL: URL) -> Bool {
        let lower = archiveURL.lastPathComponent.lowercased()
        return [".tar", ".tar.gz", ".tgz", ".tar.bz2", ".tbz", ".tbz2", ".tar.xz", ".txz"].contains {
            lower.hasSuffix($0)
        }
    }

    /// Inspects top-level entries, encryption status, and basic size/count metadata.
    public static func inspectRoot(
        archiveURL: URL,
        password: String? = nil,
        forceGBK: Bool = false
    ) throws -> ArchiveRootInspection {
        let cleanURL = archiveURL.standardizedFileURL
        let split = ArchiveFormatRegistry.shared.resolveSplitVolume(for: cleanURL)
        if split.hasMissingVolumes {
            throw ArchiveExtractError.missingSplitVolume(split.missingVolumeNames)
        }
        let targetURL = split.firstVolumeURL
        let archiveSize = fileSize(at: targetURL)
        let listTimeout: TimeInterval = archiveSize >= 500 * 1024 * 1024 ? 30 : 10
        let formatName = ArchiveFormatRegistry.shared.descriptor(forFileName: targetURL.lastPathComponent)?.displayName

        if isTarCompoundOrPlain(targetURL) {
            let entries = try inspectTarEntries(archiveURL: targetURL, timeoutSeconds: listTimeout)
            let topLevel = collectTopLevelNames(fromPaths: entries.map(\.path))
            let totalSize = entries.reduce(UInt64(0)) { $0 &+ $1.uncompressedSize }
            return ArchiveRootInspection(
                topLevelNames: topLevel,
                isEncrypted: false,
                totalUncompressedBytes: totalSize,
                totalCompressedBytes: archiveSize,
                entryCount: entries.count,
                formatDisplayName: formatName
            )
        }

        if let sevenZip = ArchiveCompressor.sevenZipExecutableURL() {
            let (entries, hasEncrypted, errOutput, status) = try scanSevenZipEntries(
                sevenZipURL: sevenZip,
                archiveURL: targetURL,
                password: password,
                forceGBK: forceGBK,
                timeoutSeconds: listTimeout
            )

            if status != 0 {
                if looksLikePasswordError(errOutput) {
                    if password?.isEmpty == false {
                        throw ArchiveExtractError.wrongPassword
                    }
                    return ArchiveRootInspection(
                        topLevelNames: [],
                        isEncrypted: true,
                        totalUncompressedBytes: 0,
                        totalCompressedBytes: archiveSize,
                        entryCount: 0,
                        formatDisplayName: formatName
                    )
                }
                throw ArchiveExtractError.failed(status, sanitize(errOutput, redacting: password))
            }

            let topLevel = collectTopLevelNames(fromPaths: entries.map(\.path))
            let totalSize = entries.reduce(UInt64(0)) { $0 &+ $1.uncompressedSize }
            return ArchiveRootInspection(
                topLevelNames: topLevel,
                isEncrypted: hasEncrypted,
                totalUncompressedBytes: totalSize,
                totalCompressedBytes: archiveSize,
                entryCount: entries.count,
                formatDisplayName: formatName
            )
        }

        // Fallback without 7zz for ZIP/CBZ/EPUB archives.
        if ArchiveFormatRegistry.shared.isZipContainerExtension(targetURL.pathExtension) {
            let entries = try ZipArchiveReader.shared.readEntries(from: targetURL, forceGBK: forceGBK)
            let topLevel = collectTopLevelNames(fromPaths: entries.map(\.path))
            let encrypted = entries.contains(where: \.isEncrypted)
            let totalSize = entries.reduce(UInt64(0)) { $0 &+ $1.uncompressedSize }
            return ArchiveRootInspection(
                topLevelNames: topLevel,
                isEncrypted: encrypted,
                totalUncompressedBytes: totalSize,
                totalCompressedBytes: archiveSize,
                entryCount: entries.count,
                formatDisplayName: formatName
            )
        }

        throw ArchiveExtractError.sevenZipUnavailable
    }

    /// Backward-compatible extract wrapper returning the output directory URL.
    @discardableResult
    public static func extract(
        archiveURL: URL,
        to destinationDirectory: URL,
        wrapInSubfolder: Bool,
        password: String? = nil,
        timeoutSeconds: TimeInterval? = nil,
        allowLargeOrHighRatio: Bool = false,
        forceGBK: Bool = false
    ) throws -> URL {
        try extractDetailed(
            archiveURL: archiveURL,
            to: destinationDirectory,
            wrapInSubfolder: wrapInSubfolder,
            password: password,
            timeoutSeconds: timeoutSeconds,
            allowLargeOrHighRatio: allowLargeOrHighRatio,
            forceGBK: forceGBK
        ).outputDirectory
    }

    /// Extracts safely via isolated staging, pre-flight security/bomb/disk checks, and post-extract realpath verification.
    @discardableResult
    public static func extractDetailed(
        archiveURL: URL,
        to destinationDirectory: URL,
        wrapInSubfolder: Bool,
        password: String? = nil,
        timeoutSeconds: TimeInterval? = nil,
        allowLargeOrHighRatio: Bool = false,
        forceGBK: Bool = false
    ) throws -> ArchiveExtractionOutcome {
        let fm = FileManager.default
        let cleanArchive = archiveURL.standardizedFileURL
        let cleanDest = destinationDirectory.standardizedFileURL

        let split = ArchiveFormatRegistry.shared.resolveSplitVolume(for: cleanArchive)
        if split.hasMissingVolumes {
            throw ArchiveExtractError.missingSplitVolume(split.missingVolumeNames)
        }
        let targetArchive = split.firstVolumeURL
        let archiveBytes = split.allPresentVolumes.reduce(UInt64(0)) { $0 &+ fileSize(at: $1) }
        let listTimeout: TimeInterval = archiveBytes >= 500 * 1024 * 1024 ? 30 : 10
        let extractTimeout = timeoutSeconds ?? max(300.0, Double(archiveBytes) / Double(20 * 1024 * 1024))

        if !fm.fileExists(atPath: cleanDest.path) {
            try fm.createDirectory(at: cleanDest, withIntermediateDirectories: true)
        }

        // Pre-flight inspection for security, zip-bomb ratio, entry count, and disk space.
        let useTar = isTarCompoundOrPlain(targetArchive)
        let sevenZipURL = ArchiveCompressor.sevenZipExecutableURL()
        var declaredUncompressed: UInt64 = 0
        var inspectedEntries: [ScannedEntry] = []

        if useTar {
            inspectedEntries = try inspectTarEntries(archiveURL: targetArchive, timeoutSeconds: listTimeout)
            declaredUncompressed = inspectedEntries.reduce(UInt64(0)) { $0 &+ $1.uncompressedSize }
        } else if let sevenZipURL {
            let (entries, _, errOutput, status) = try scanSevenZipEntries(
                sevenZipURL: sevenZipURL,
                archiveURL: targetArchive,
                password: password,
                forceGBK: forceGBK,
                timeoutSeconds: listTimeout
            )
            if status != 0 {
                if looksLikePasswordError(errOutput) {
                    throw (password?.isEmpty == false) ? ArchiveExtractError.wrongPassword : ArchiveExtractError.passwordRequired
                }
                throw ArchiveExtractError.failed(status, sanitize(errOutput, redacting: password))
            }
            inspectedEntries = entries
            declaredUncompressed = entries.reduce(UInt64(0)) { $0 &+ $1.uncompressedSize }
        } else if ArchiveFormatRegistry.shared.isZipContainerExtension(targetArchive.pathExtension) {
            if password?.isEmpty == false {
                throw ArchiveExtractError.sevenZipUnavailable
            }
            let zipEntries = try ZipArchiveReader.shared.readEntries(from: targetArchive, forceGBK: forceGBK)
            inspectedEntries = zipEntries.map {
                ScannedEntry(path: $0.path, uncompressedSize: $0.uncompressedSize, linkTarget: nil)
            }
            declaredUncompressed = inspectedEntries.reduce(UInt64(0)) { $0 &+ $1.uncompressedSize }
        } else {
            throw ArchiveExtractError.sevenZipUnavailable
        }

        try validateEntries(inspectedEntries)
        try validateBombAndDiskLimits(
            entryCount: inspectedEntries.count,
            compressedBytes: archiveBytes,
            uncompressedBytes: declaredUncompressed,
            destinationDirectory: cleanDest,
            allowLargeOrHighRatio: allowLargeOrHighRatio
        )

        // Create isolated staging directory.
        let stagingDir = stagingRootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        var stagingMoved = false
        defer {
            if !stagingMoved {
                try? fm.removeItem(at: stagingDir)
            }
        }

        let initialAvailable = availableCapacityBytes(for: cleanDest) ?? 0
        let monitorStreamingDisk = (declaredUncompressed == 0)

        let result: (Int32, String)
        if useTar {
            result = try runProcess(
                executableURL: URL(fileURLWithPath: tarExecutable),
                arguments: ["-xf", targetArchive.path, "-C", stagingDir.path],
                stdinData: nil,
                timeoutSeconds: extractTimeout,
                stagingForDiskCheck: monitorStreamingDisk ? stagingDir : nil,
                maxWritableBytes: monitorStreamingDisk ? UInt64(Double(initialAvailable) * 0.90) : nil
            )
        } else if let sevenZipURL {
            // Omit bare `-p` so 7zz reads password from stdin; `-snl- -snh-` disables symlink/hardlink creation.
            var args = ["x", "-y", "-snl-", "-snh-"]
            if forceGBK { args.append("-mcp=936") }
            args.append("-o\(stagingDir.path)")
            args.append("--")
            args.append(targetArchive.path)

            result = try runProcess(
                executableURL: sevenZipURL,
                arguments: args,
                stdinData: Data("\((password ?? ""))\n".utf8),
                timeoutSeconds: extractTimeout,
                stagingForDiskCheck: monitorStreamingDisk ? stagingDir : nil,
                maxWritableBytes: monitorStreamingDisk ? UInt64(Double(initialAvailable) * 0.90) : nil
            )
        } else if ArchiveFormatRegistry.shared.isZipContainerExtension(targetArchive.pathExtension) {
            result = try runProcess(
                executableURL: URL(fileURLWithPath: unzipExecutable),
                arguments: ["-q", "-o", targetArchive.path, "-d", stagingDir.path],
                stdinData: nil,
                timeoutSeconds: extractTimeout,
                stagingForDiskCheck: monitorStreamingDisk ? stagingDir : nil,
                maxWritableBytes: monitorStreamingDisk ? UInt64(Double(initialAvailable) * 0.90) : nil
            )
        } else {
            throw ArchiveExtractError.sevenZipUnavailable
        }

        let (status, output) = result
        guard status == 0 else {
            if looksLikePasswordError(output) {
                throw (password?.isEmpty == false) ? ArchiveExtractError.wrongPassword : ArchiveExtractError.passwordRequired
            }
            throw ArchiveExtractError.failed(status, sanitize(output, redacting: password))
        }

        // Post-extract realpath containment check (C4).
        try verifyStagingContainment(stagingDir)

        // Commit atomically into destinationDirectory (C9).
        if wrapInSubfolder {
            let stem = ArchiveFormat.strippingArchiveExtension(from: targetArchive.lastPathComponent)
            let folderName = stem.isEmpty ? "解压文件" : stem
            let finalFolder = FileOperations.uniqueURL(in: cleanDest, preferredName: folderName, isCopy: false)
            try moveAcrossVolumesIfNeeded(from: stagingDir, to: finalFolder)
            stagingMoved = true
            return ArchiveExtractionOutcome(outputDirectory: finalFolder, createdURLs: [finalFolder])
        } else {
            let topItems = (try? fm.contentsOfDirectory(
                at: stagingDir,
                includingPropertiesForKeys: nil,
                options: []
            )) ?? []
            var created: [URL] = []
            for itemURL in topItems {
                let target = FileOperations.uniqueURL(in: cleanDest, preferredName: itemURL.lastPathComponent, isCopy: false)
                try moveAcrossVolumesIfNeeded(from: itemURL, to: target)
                created.append(target)
            }
            return ArchiveExtractionOutcome(outputDirectory: cleanDest, createdURLs: created)
        }
    }

    // MARK: - Security & Limit Validation

    private struct ScannedEntry {
        let path: String
        let uncompressedSize: UInt64
        let linkTarget: String?
    }

    private static func validateEntries(_ entries: [ScannedEntry]) throws {
        if entries.count > maxAllowedEntries {
            throw ArchiveExtractError.tooManyEntries(entries.count)
        }

        for entry in entries {
            let raw = entry.path.replacingOccurrences(of: "\\", with: "/")
            if raw.hasPrefix("/") {
                throw ArchiveExtractError.unsafeEntryPath(entry.path)
            }
            let components = raw.split(separator: "/").map(String.init)
            if components.contains("..") {
                throw ArchiveExtractError.unsafeEntryPath(entry.path)
            }

            if let target = entry.linkTarget, !target.isEmpty {
                let normalizedTarget = target.replacingOccurrences(of: "\\", with: "/")
                if normalizedTarget.hasPrefix("/") {
                    throw ArchiveExtractError.unsafeSymlinkEscape(entry: entry.path, target: target)
                }
                // Check whether relative symlink target escapes archive root.
                var depth = max(0, components.count - 1)
                for seg in normalizedTarget.split(separator: "/") {
                    if seg == "." || seg.isEmpty { continue }
                    if seg == ".." {
                        depth -= 1
                        if depth < 0 {
                            throw ArchiveExtractError.unsafeSymlinkEscape(entry: entry.path, target: target)
                        }
                    } else {
                        depth += 1
                    }
                }
            }
        }
    }

    private static func validateBombAndDiskLimits(
        entryCount: Int,
        compressedBytes: UInt64,
        uncompressedBytes: UInt64,
        destinationDirectory: URL,
        allowLargeOrHighRatio: Bool
    ) throws {
        if entryCount > maxAllowedEntries {
            throw ArchiveExtractError.tooManyEntries(entryCount)
        }

        if !allowLargeOrHighRatio, uncompressedBytes >= bombMinUncompressedBytes, compressedBytes > 0 {
            let ratio = Double(uncompressedBytes) / Double(compressedBytes)
            if ratio > bombRatioThreshold {
                throw ArchiveExtractError.zipBombSuspected(
                    compressedBytes: compressedBytes,
                    uncompressedBytes: uncompressedBytes,
                    entryCount: entryCount,
                    ratio: ratio
                )
            }
        }

        if uncompressedBytes > 0, let available = availableCapacityBytes(for: destinationDirectory) {
            let threshold = Double(available) * 0.90
            if Double(uncompressedBytes) > threshold {
                throw ArchiveExtractError.insufficientDiskSpace(
                    requiredBytes: uncompressedBytes,
                    availableBytes: available
                )
            }
        }
    }

    private static func verifyStagingContainment(_ stagingDir: URL) throws {
        let fm = FileManager.default
        let rootReal = stagingDir.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = rootReal.hasSuffix("/") ? rootReal : rootReal + "/"

        guard let enumerator = fm.enumerator(
            at: stagingDir,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else { return }

        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                let dest = (try? fm.destinationOfSymbolicLink(atPath: url.path)) ?? ""
                if dest.hasPrefix("/") {
                    throw ArchiveExtractError.unsafeSymlinkEscape(entry: url.lastPathComponent, target: dest)
                }
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
                if resolved != rootReal && !resolved.hasPrefix(rootPrefix) {
                    throw ArchiveExtractError.unsafeSymlinkEscape(entry: url.lastPathComponent, target: dest)
                }
            } else {
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
                if resolved != rootReal && !resolved.hasPrefix(rootPrefix) {
                    throw ArchiveExtractError.unsafeEntryPath(url.lastPathComponent)
                }
            }
        }
    }

    // MARK: - Streaming Scanners

    private static func inspectTarEntries(archiveURL: URL, timeoutSeconds: TimeInterval) throws -> [ScannedEntry] {
        var entries: [ScannedEntry] = []
        var lineBuffer = Data()

        func parseTarLine(_ rawLine: String) {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            guard !line.isEmpty else { return }
            // Typical macOS bsdtar `-tvf`: `lrwxr-xr-x  0 user staff  0 Dec 23 23:38 name -> target`
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 9 else {
                entries.append(ScannedEntry(path: line, uncompressedSize: 0, linkTarget: nil))
                return
            }
            let size = UInt64(parts[4]) ?? 0
            // Extract substring starting from the 9th token to preserve spaces in filenames.
            let mode = String(parts[0])
            let afterDateStart = parts[8].startIndex
            let remainder = String(line[afterDateStart...])
            if mode.hasPrefix("l"), let arrow = remainder.range(of: " -> ") {
                let name = String(remainder[..<arrow.lowerBound])
                let target = String(remainder[arrow.upperBound...])
                entries.append(ScannedEntry(path: name, uncompressedSize: size, linkTarget: target))
            } else if mode.hasPrefix("h"), let linkTo = remainder.range(of: " link to ") {
                let name = String(remainder[..<linkTo.lowerBound])
                let target = String(remainder[linkTo.upperBound...])
                entries.append(ScannedEntry(path: name, uncompressedSize: size, linkTarget: target))
            } else {
                entries.append(ScannedEntry(path: remainder, uncompressedSize: size, linkTarget: nil))
            }
        }

        let (status, errOutput) = try runStreamingProcess(
            executableURL: URL(fileURLWithPath: tarExecutable),
            arguments: ["-tvf", archiveURL.path],
            stdinData: nil,
            timeoutSeconds: timeoutSeconds,
            onStdoutChunk: { chunk in
                lineBuffer.append(chunk)
                while let nl = lineBuffer.firstIndex(of: 0x0A) {
                    let slice = lineBuffer[lineBuffer.startIndex..<nl]
                    parseTarLine(String(decoding: slice, as: UTF8.self))
                    lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
                    if entries.count > maxAllowedEntries {
                        throw ArchiveExtractError.tooManyEntries(entries.count)
                    }
                }
            }
        )
        if !lineBuffer.isEmpty {
            parseTarLine(String(decoding: lineBuffer, as: UTF8.self))
        }
        guard status == 0 else {
            throw ArchiveExtractError.failed(status, errOutput)
        }
        return entries
    }

    private static func scanSevenZipEntries(
        sevenZipURL: URL,
        archiveURL: URL,
        password: String?,
        forceGBK: Bool,
        timeoutSeconds: TimeInterval
    ) throws -> (entries: [ScannedEntry], hasEncrypted: Bool, errorOutput: String, status: Int32) {
        // Omit bare `-p` on `7zz l`, otherwise 7zz treats it as an empty password instead of reading stdin.
        var args = ["l", "-slt", "-y"]
        if forceGBK { args.append("-mcp=936") }
        args.append("--")
        args.append(archiveURL.path)

        var entries: [ScannedEntry] = []
        var hasEncrypted = false
        var inEntries = false
        var lineBuffer = Data()

        var curPath: String?
        var curSize: UInt64 = 0
        var curLink: String?

        func flushEntry() {
            guard let p = curPath else { return }
            entries.append(ScannedEntry(path: p, uncompressedSize: curSize, linkTarget: curLink))
            curPath = nil
            curSize = 0
            curLink = nil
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
                flushEntry()
                return
            }
            if line.hasPrefix("Path = ") {
                if curPath != nil { flushEntry() }
                curPath = String(line.dropFirst("Path = ".count))
            } else if line.hasPrefix("Size = ") {
                curSize = UInt64(String(line.dropFirst("Size = ".count)).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("Encrypted = ") {
                if String(line.dropFirst("Encrypted = ".count)).trimmingCharacters(in: .whitespaces) == "+" {
                    hasEncrypted = true
                }
            } else if line.hasPrefix("Symbolic Link = ") {
                let target = String(line.dropFirst("Symbolic Link = ".count))
                if !target.isEmpty { curLink = target }
            } else if line.hasPrefix("Hard Link = ") {
                let target = String(line.dropFirst("Hard Link = ".count))
                if !target.isEmpty { curLink = target }
            }
        }

        let (status, errOutput) = try runStreamingProcess(
            executableURL: sevenZipURL,
            arguments: args,
            stdinData: Data("\((password ?? ""))\n".utf8),
            timeoutSeconds: timeoutSeconds,
            onStdoutChunk: { chunk in
                lineBuffer.append(chunk)
                while let nl = lineBuffer.firstIndex(of: 0x0A) {
                    let slice = lineBuffer[lineBuffer.startIndex..<nl]
                    consumeLine(String(decoding: slice, as: UTF8.self))
                    lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
                    if entries.count > maxAllowedEntries {
                        throw ArchiveExtractError.tooManyEntries(entries.count)
                    }
                }
            }
        )
        if !lineBuffer.isEmpty {
            consumeLine(String(decoding: lineBuffer, as: UTF8.self))
        }
        flushEntry()

        return (entries, hasEncrypted, errOutput, status)
    }

    // MARK: - Helpers

    private static func collectTopLevelNames(fromPaths paths: [String]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []

        for raw in paths {
            var normalized = raw.replacingOccurrences(of: "\\", with: "/")
            while normalized.hasPrefix("./") {
                normalized = String(normalized.dropFirst(2))
            }
            while normalized.hasPrefix("/") {
                normalized = String(normalized.dropFirst(1))
            }
            guard let first = normalized.split(separator: "/").first.map(String.init),
                  !first.isEmpty,
                  first != ".",
                  !ignoredMetadataNames.contains(first) else {
                continue
            }
            if seen.insert(first).inserted {
                ordered.append(first)
            }
        }
        return ordered
    }

    private static func fileSize(at url: URL) -> UInt64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
    }

    private static func availableCapacityBytes(for url: URL) -> UInt64? {
        let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = vals?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return UInt64(important)
        }
        if let basic = vals?.volumeAvailableCapacity, basic > 0 {
            return UInt64(basic)
        }
        return nil
    }

    private static func moveAcrossVolumesIfNeeded(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        do {
            try fm.moveItem(at: source, to: destination)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
            _ = try fm.replaceItemAt(destination, withItemAt: source)
        } catch {
            // Fallback when temporaryDirectory sits on a different volume from destinationDirectory.
            try fm.copyItem(at: source, to: destination)
            try? fm.removeItem(at: source)
        }
    }

    private static func directoryAllocatedSize(at url: URL) -> UInt64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: []) else {
            return 0
        }
        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            if let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0 {
                total &+= UInt64(size)
            }
        }
        return total
    }

    private static func looksLikePasswordError(_ output: String) -> Bool {
        SevenZipBackend.looksLikePasswordError(output)
    }

    private static func sanitize(_ output: String, redacting password: String?) -> String {
        SevenZipBackend.sanitize(output, redacting: password)
    }

    private static func runStreamingProcess(
        executableURL: URL,
        arguments: [String],
        stdinData: Data?,
        timeoutSeconds: TimeInterval,
        onStdoutChunk: (Data) throws -> Void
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

        let errGroup = DispatchGroup()
        var errData = Data()
        errGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            errGroup.leave()
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let readHandle = outPipe.fileHandleForReading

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
                    throw ArchiveExtractError.timeout
                }
                let chunk = readHandle.availableData
                if chunk.isEmpty {
                    break
                }
                try onStdoutChunk(chunk)
            }
        } catch {
            if proc.isRunning { proc.terminate() }
            _ = errGroup.wait(timeout: .now() + 2)
            throw error
        }

        proc.waitUntilExit()
        errGroup.wait()

        return (proc.terminationStatus, String(decoding: errData, as: UTF8.self))
    }

    private static func runProcess(
        executableURL: URL,
        arguments: [String],
        stdinData: Data?,
        timeoutSeconds: TimeInterval,
        stagingForDiskCheck: URL? = nil,
        maxWritableBytes: UInt64? = nil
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

        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var lastDiskCheck = Date()

        while proc.isRunning {
            if Task.isCancelled {
                proc.terminate()
                _ = group.wait(timeout: .now() + 2)
                throw CancellationError()
            }
            if Date() >= deadline {
                proc.terminate()
                _ = group.wait(timeout: .now() + 2)
                throw ArchiveExtractError.timeout
            }
            if let stagingForDiskCheck, let maxWritableBytes, maxWritableBytes > 0,
               Date().timeIntervalSince(lastDiskCheck) >= 0.5 {
                lastDiskCheck = Date()
                let written = directoryAllocatedSize(at: stagingForDiskCheck)
                if written > maxWritableBytes {
                    proc.terminate()
                    _ = group.wait(timeout: .now() + 2)
                    throw ArchiveExtractError.insufficientDiskSpace(
                        requiredBytes: written,
                        availableBytes: maxWritableBytes
                    )
                }
            }
            usleep(20_000)
        }

        proc.waitUntilExit()
        group.wait()

        let outText = String(decoding: outData, as: UTF8.self)
        let errText = String(decoding: errData, as: UTF8.self)
        let combined = errText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? outText
            : (outText.isEmpty ? errText : "\(errText)\n\(outText)")
        return (proc.terminationStatus, combined)
    }
}
