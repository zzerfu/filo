import Foundation

public struct ArchiveRootInspection: Sendable {
    public let topLevelNames: [String]
    public let isEncrypted: Bool

    public init(topLevelNames: [String], isEncrypted: Bool) {
        self.topLevelNames = topLevelNames
        self.isEncrypted = isEncrypted
    }

    public var hasMultipleTopLevelItems: Bool {
        topLevelNames.count > 1
    }
}

public enum ArchiveExtractError: LocalizedError {
    case passwordRequired
    case wrongPassword
    case sevenZipUnavailable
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
        case .failed(let status, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "解压失败（退出码 \(status)）" : trimmed
        case .timeout:
            return "解压超时，已中止操作"
        }
    }
}

/// Local archive inspector and extractor powered by embedded 7-Zip (`7zz`) with system `tar` / `unzip` fallbacks.
/// Passwords are always delivered through standard input pipes, never command-line arguments.
public enum ArchiveExtractor {
    private static let tarExecutable = "/usr/bin/tar"
    private static let unzipExecutable = "/usr/bin/unzip"

    private static let ignoredMetadataNames: Set<String> = ["__MACOSX", ".DS_Store"]

    public static func isTarCompoundOrPlain(_ archiveURL: URL) -> Bool {
        let lower = archiveURL.lastPathComponent.lowercased()
        return [".tar", ".tar.gz", ".tgz", ".tar.bz2", ".tbz", ".tbz2", ".tar.xz", ".txz"].contains {
            lower.hasSuffix($0)
        }
    }

    /// Inspects top-level entries (ignoring `__MACOSX` and `.DS_Store`) and whether the archive is encrypted.
    public static func inspectRoot(archiveURL: URL, password: String? = nil) throws -> ArchiveRootInspection {
        let cleanURL = archiveURL.standardizedFileURL

        if isTarCompoundOrPlain(cleanURL) {
            let (status, output) = try runProcess(
                executableURL: URL(fileURLWithPath: tarExecutable),
                arguments: ["-tf", cleanURL.path],
                stdinData: nil,
                timeoutSeconds: 30
            )
            guard status == 0 else {
                throw ArchiveExtractError.failed(status, output)
            }
            let names = collectTopLevelNames(fromPaths: output.split(separator: "\n").map(String.init))
            return ArchiveRootInspection(topLevelNames: names, isEncrypted: false)
        }

        if let sevenZip = ArchiveCompressor.sevenZipExecutableURL() {
            // Note: omit bare `-p` on `7zz l`, otherwise 7zz treats it as an empty password instead of reading stdin.
            let args = ["l", "-slt", "-y", "--", cleanURL.path]
            let stdinData = Data("\((password ?? ""))\n".utf8)

            let (status, output) = try runProcess(
                executableURL: sevenZip,
                arguments: args,
                stdinData: stdinData,
                timeoutSeconds: 30
            )

            if status != 0 {
                if looksLikePasswordError(output) {
                    if password?.isEmpty == false {
                        throw ArchiveExtractError.wrongPassword
                    }
                    return ArchiveRootInspection(topLevelNames: [], isEncrypted: true)
                }
                throw ArchiveExtractError.failed(status, sanitize(output, redacting: password))
            }

            let (paths, hasEncryptedEntry) = parseSevenZipSLT(output)
            let topLevel = collectTopLevelNames(fromPaths: paths)
            return ArchiveRootInspection(topLevelNames: topLevel, isEncrypted: hasEncryptedEntry)
        }

        // Fallback without 7zz for ZIP/CBZ archives.
        let ext = cleanURL.pathExtension.lowercased()
        if FileItem.browseableZipExtensions.contains(ext) {
            let items = try ZipArchiveReader.shared.listDirectory(archiveURL: cleanURL, innerPath: "", showHidden: true)
            let topLevel = collectTopLevelNames(fromPaths: items.map(\.name))
            let encrypted = items.contains { $0.isEncryptedArchiveEntry }
            return ArchiveRootInspection(topLevelNames: topLevel, isEncrypted: encrypted)
        }

        throw ArchiveExtractError.sevenZipUnavailable
    }

    /// Extracts `archiveURL` into `destinationDirectory` (or a unique subfolder named after the archive).
    /// Returns the directory URL containing the extracted output.
    @discardableResult
    public static func extract(
        archiveURL: URL,
        to destinationDirectory: URL,
        wrapInSubfolder: Bool,
        password: String? = nil,
        timeoutSeconds: TimeInterval = 300
    ) throws -> URL {
        let fm = FileManager.default
        let cleanArchive = archiveURL.standardizedFileURL
        let cleanDest = destinationDirectory.standardizedFileURL

        let targetDir: URL
        var createdSubfolder = false
        if wrapInSubfolder {
            let stem = ArchiveFormat.strippingArchiveExtension(from: cleanArchive.lastPathComponent)
            let folderName = stem.isEmpty ? "解压文件" : stem
            targetDir = FileOperations.uniqueURL(in: cleanDest, preferredName: folderName, isCopy: false)
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            createdSubfolder = true
        } else {
            targetDir = cleanDest
            if !fm.fileExists(atPath: targetDir.path) {
                try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            }
        }

        var succeeded = false
        defer {
            if !succeeded && createdSubfolder {
                try? fm.removeItem(at: targetDir)
            }
        }

        let result: (Int32, String)
        if isTarCompoundOrPlain(cleanArchive) {
            result = try runProcess(
                executableURL: URL(fileURLWithPath: tarExecutable),
                arguments: ["-xf", cleanArchive.path, "-C", targetDir.path],
                stdinData: nil,
                timeoutSeconds: timeoutSeconds
            )
        } else if let sevenZip = ArchiveCompressor.sevenZipExecutableURL() {
            // Omit bare `-p` so 7zz prompts stdin for the password instead of treating it as empty.
            let args = ["x", "-y", "-o\(targetDir.path)", "--", cleanArchive.path]
            let stdinData = Data("\((password ?? ""))\n".utf8)

            result = try runProcess(
                executableURL: sevenZip,
                arguments: args,
                stdinData: stdinData,
                timeoutSeconds: timeoutSeconds
            )
        } else if FileItem.browseableZipExtensions.contains(cleanArchive.pathExtension.lowercased()) {
            if password?.isEmpty == false {
                throw ArchiveExtractError.sevenZipUnavailable
            }
            result = try runProcess(
                executableURL: URL(fileURLWithPath: unzipExecutable),
                arguments: ["-q", "-o", cleanArchive.path, "-d", targetDir.path],
                stdinData: nil,
                timeoutSeconds: timeoutSeconds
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

        succeeded = true
        return targetDir
    }

    private static func parseSevenZipSLT(_ output: String) -> (paths: [String], hasEncrypted: Bool) {
        var paths: [String] = []
        var hasEncrypted = false
        var inEntries = false

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line == "----------" {
                inEntries = true
                continue
            }
            guard inEntries else { continue }
            if line.hasPrefix("Path = ") {
                paths.append(String(line.dropFirst("Path = ".count)))
            } else if line == "Encrypted = +" {
                hasEncrypted = true
            }
        }
        return (paths, hasEncrypted)
    }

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

    private static func looksLikePasswordError(_ output: String) -> Bool {
        let lower = output.lowercased()
        return lower.contains("wrong password")
            || lower.contains("cannot open encrypted archive")
            || lower.contains("can not open encrypted archive")
            || lower.contains("data error in encrypted file")
            || lower.contains("incorrect password")
    }

    private static func sanitize(_ output: String, redacting password: String?) -> String {
        guard let password, !password.isEmpty else { return output }
        return output.replacingOccurrences(of: password, with: "••••")
    }

    private static func runProcess(
        executableURL: URL,
        arguments: [String],
        stdinData: Data?,
        timeoutSeconds: TimeInterval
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
            try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
            try? inPipe.fileHandleForWriting.close()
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
        while proc.isRunning {
            if Date() >= deadline {
                proc.terminate()
                _ = group.wait(timeout: .now() + 2)
                throw ArchiveExtractError.timeout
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
