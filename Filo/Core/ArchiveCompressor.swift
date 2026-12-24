import Darwin
import Foundation

public enum ArchiveFormat: String, CaseIterable, Identifiable, Sendable {
    case sevenZ = "7z"
    case zip = "zip"
    case tarGz = "tar.gz"
    case tarXz = "tar.xz"
    case tarBz2 = "tar.bz2"
    case tar = "tar"
    case wim = "wim"

    public var id: String { rawValue }
    public var fileExtension: String { rawValue }

    public var displayName: String {
        switch self {
        case .sevenZ: return "7Z（高压缩比）"
        case .zip: return "ZIP（通用兼容）"
        case .tarGz: return "TAR.GZ（gzip）"
        case .tarXz: return "TAR.XZ（极限压缩）"
        case .tarBz2: return "TAR.BZ2（bzip2）"
        case .tar: return "TAR（仅打包）"
        case .wim: return "WIM（镜像归档）"
        }
    }

    public var shortLabel: String {
        rawValue.uppercased()
    }

    public var supportsEncryption: Bool {
        self == .sevenZ || self == .zip
    }

    public var supportsCompressionLevel: Bool {
        self == .sevenZ || self == .zip
    }

    public var requiresSevenZip: Bool {
        self == .sevenZ || self == .wim
    }

    /// Strips any known archive extension (including multi-part `.tar.gz`, `.tar.xz`, `.tar.bz2`, `.tar.zst`, `.cpio.*`, `.partN.rar`, `.7z.001`).
    public static func strippingArchiveExtension(from fileName: String) -> String {
        let lower = fileName.lowercased()
        if let regex = try? NSRegularExpression(pattern: #"\.part\d+\.rar$"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: fileName, range: NSRange(fileName.startIndex..., in: fileName)),
           let range = Range(match.range, in: fileName) {
            return String(fileName[..<range.lowerBound])
        }
        if let regex = try? NSRegularExpression(pattern: #"\.7z\.\d{3}$"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: fileName, range: NSRange(fileName.startIndex..., in: fileName)),
           let range = Range(match.range, in: fileName) {
            return String(fileName[..<range.lowerBound])
        }
        let suffixes = [
            ".tar.gz", ".tar.xz", ".tar.bz2", ".tar.zst",
            ".cpio.gz", ".cpio.xz",
            ".tgz", ".tbz2", ".tbz", ".txz", ".tzst",
            ".7z", ".zip", ".rar", ".tar", ".wim",
            ".iso", ".dmg", ".img", ".vhd", ".vhdx", ".vmdk", ".qcow2", ".vdi", ".sparseimage",
            ".epub", ".cbz", ".cb7", ".cbr", ".cbt",
            ".deb", ".udeb", ".rpm", ".pkg", ".xip", ".cab", ".msi", ".lzh", ".lha", ".arj", ".chm",
            ".zst", ".lzma", ".gz", ".bz2", ".xz", ".z", ".cpio", ".pmd"
        ]
        for ext in suffixes where lower.hasSuffix(ext) {
            return String(fileName.dropLast(ext.count))
        }
        return fileName
    }
}

public enum ArchiveCompressionLevel: Int, CaseIterable, Identifiable, Sendable {
    case store = 0
    case fast = 1
    case normal = 5
    case high = 7
    case ultra = 9

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .store: return "仅存储（最快）"
        case .fast: return "快速"
        case .normal: return "标准"
        case .high: return "较高"
        case .ultra: return "极限（最小体积）"
        }
    }
}

public enum ArchiveCompressError: LocalizedError {
    case invalidPassword(String)
    case ptyFailure(Int32, String)
    case processFailed(Int32, String)
    case sevenZipUnavailable(ArchiveFormat)
    case timeout
    case noInputs

    public var errorDescription: String? {
        switch self {
        case .invalidPassword(let msg):
            return msg
        case .ptyFailure(_, let msg):
            return msg
        case .processFailed(let status, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "压缩工具退出码 \(status)" : trimmed
        case .sevenZipUnavailable(let format):
            return "未检测到 7-Zip（7zz），无法创建 .\(format.fileExtension) 格式压缩包"
        case .timeout:
            return "压缩超时，已中止操作"
        case .noInputs:
            return "没有可压缩的文件或文件夹"
        }
    }
}

/// Multi-format local archive compressor integrating 7-Zip (`7zz`) with native macOS `zip` / `tar` fallbacks.
/// Passwords are never placed in command-line arguments: `7zz` reads via stdin pipe and `/usr/bin/zip` via `forkpty`.
public enum ArchiveCompressor {
    private static let zipExecutable = "/usr/bin/zip"
    private static let tarExecutable = "/usr/bin/tar"
    private static let maxPasswordUTF8Bytes = 512

    public static func sevenZipExecutableURL() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        // 1. Embedded helper inside Filo.app bundle (preferred zero-setup path).
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/7zz"))
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("7zz"))
        }

        // 2. Standard Homebrew & system locations (prefer libexec Mach-O over shell wrappers).
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/opt/sevenzip/libexec/7zz"))
        candidates.append(URL(fileURLWithPath: "/usr/local/opt/sevenzip/libexec/7zz"))
        if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty {
            candidates.append(URL(fileURLWithPath: home).appendingPathComponent(".homebrew/opt/sevenzip/libexec/7zz"))
            candidates.append(URL(fileURLWithPath: home).appendingPathComponent(".homebrew/bin/7zz"))
        }
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/7zz"))
        candidates.append(URL(fileURLWithPath: "/usr/local/bin/7zz"))

        // 3. PATH lookup.
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                for name in ["7zz", "7z"] {
                    candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent(name))
                }
            }
        }

        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    public static var isSevenZipAvailable: Bool {
        sevenZipExecutableURL() != nil
    }

    public static func compress(
        sources: [URL],
        baseDirectory: URL,
        destination: URL,
        format: ArchiveFormat = .zip,
        level: ArchiveCompressionLevel = .normal,
        password: String?,
        encryptHeaders: Bool = true,
        zipUseAES256: Bool = false,
        timeoutSeconds: TimeInterval = 300
    ) throws {
        guard !sources.isEmpty else {
            throw ArchiveCompressError.noInputs
        }

        let effectivePassword = (password?.isEmpty == false && format.supportsEncryption) ? password : nil
        if let effectivePassword {
            if effectivePassword.contains("\n") || effectivePassword.contains("\r") || effectivePassword.contains("\0") {
                throw ArchiveCompressError.invalidPassword("密码不能包含换行或空字符")
            }
            if effectivePassword.utf8.count > maxPasswordUTF8Bytes {
                throw ArchiveCompressError.invalidPassword("密码过长（最多 \(maxPasswordUTF8Bytes) 字节）")
            }
        }

        let fm = FileManager.default
        let cleanBase = baseDirectory.standardizedFileURL
        let cleanDest = destination.standardizedFileURL
        let destDir = cleanDest.deletingLastPathComponent()

        // Temp filename must retain the target extension so 7zz/zip never append another suffix.
        let tempURL = destDir.appendingPathComponent(".filo-tmp-\(UUID().uuidString).\(format.fileExtension)")
        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }

        let relativeArgs = sources.map { src -> String in
            let cleanSrc = src.standardizedFileURL
            if cleanSrc.deletingLastPathComponent().path == cleanBase.path {
                return cleanSrc.lastPathComponent
            }
            return cleanSrc.path
        }

        let result: (Int32, String)
        switch format {
        case .sevenZ, .wim:
            guard let sevenZipURL = sevenZipExecutableURL() else {
                throw ArchiveCompressError.sevenZipUnavailable(format)
            }
            var args = ["a", "-t\(format.rawValue)", "-y"]
            if format == .sevenZ {
                args.append("-mx=\(level.rawValue)")
                if effectivePassword != nil {
                    if encryptHeaders { args.append("-mhe=on") }
                    args.append("-p")
                }
            }
            args.append(tempURL.path)
            args.append("--")
            args.append(contentsOf: relativeArgs)
            result = try runProcess(
                executableURL: sevenZipURL,
                arguments: args,
                currentDirectory: cleanBase,
                stdinData: effectivePassword.map { Data("\($0)\n".utf8) },
                timeoutSeconds: timeoutSeconds
            )

        case .zip:
            if zipUseAES256, let sevenZipURL = sevenZipExecutableURL() {
                var args = ["a", "-tzip", "-mx=\(level.rawValue)", "-y"]
                if effectivePassword != nil {
                    args.append("-mem=AES256")
                    args.append("-p")
                }
                args.append(tempURL.path)
                args.append("--")
                args.append(contentsOf: relativeArgs)
                result = try runProcess(
                    executableURL: sevenZipURL,
                    arguments: args,
                    currentDirectory: cleanBase,
                    stdinData: effectivePassword.map { Data("\($0)\n".utf8) },
                    timeoutSeconds: timeoutSeconds
                )
            } else {
                var args: [String] = ["-r", "-q", "-\(level.rawValue)"]
                if effectivePassword != nil {
                    args.append("-e")
                }
                args.append(tempURL.path)
                args.append("--")
                args.append(contentsOf: relativeArgs)
                result = try runZip(
                    arguments: args,
                    currentDirectory: cleanBase,
                    password: effectivePassword,
                    timeoutSeconds: timeoutSeconds
                )
            }

        case .tar, .tarGz, .tarBz2, .tarXz:
            let flag: String
            switch format {
            case .tar: flag = "-cf"
            case .tarGz: flag = "-czf"
            case .tarBz2: flag = "-cjf"
            case .tarXz: flag = "-cJf"
            default: flag = "-cf"
            }
            var args: [String] = [flag, tempURL.path, "--"]
            args.append(contentsOf: relativeArgs)
            result = try runProcess(
                executableURL: URL(fileURLWithPath: tarExecutable),
                arguments: args,
                currentDirectory: cleanBase,
                stdinData: nil,
                timeoutSeconds: timeoutSeconds
            )
        }

        let (status, output) = result
        guard status == 0, fm.fileExists(atPath: tempURL.path) else {
            let sanitized = sanitize(output, redacting: effectivePassword)
            throw ArchiveCompressError.processFailed(status, sanitized)
        }

        if fm.fileExists(atPath: cleanDest.path) {
            _ = try fm.replaceItemAt(cleanDest, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: cleanDest)
        }
    }

    private static func sanitize(_ output: String, redacting password: String?) -> String {
        guard let password, !password.isEmpty else { return output }
        return output.replacingOccurrences(of: password, with: "••••")
    }

    private static func runProcess(
        executableURL: URL,
        arguments: [String],
        currentDirectory: URL,
        stdinData: Data?,
        timeoutSeconds: TimeInterval
    ) throws -> (Int32, String) {
        let proc = Process()
        proc.executableURL = executableURL
        proc.currentDirectoryURL = currentDirectory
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
            inPipe.fileHandleForWriting.write(stdinData)
            try? inPipe.fileHandleForWriting.close()
        }

        // Drain both pipes concurrently so neither buffer can block the child process.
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
                throw ArchiveCompressError.timeout
            }
            usleep(20_000)
        }

        proc.waitUntilExit()
        group.wait()

        let errText = String(data: errData, encoding: .utf8) ?? ""
        if !errText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (proc.terminationStatus, errText)
        }
        return (proc.terminationStatus, String(data: outData, encoding: .utf8) ?? "")
    }

    private static func runZip(
        arguments: [String],
        currentDirectory: URL,
        password: String?,
        timeoutSeconds: TimeInterval
    ) throws -> (Int32, String) {
        if let password {
            return try runZipWithPTY(
                arguments: arguments,
                currentDirectory: currentDirectory,
                password: password,
                timeoutSeconds: timeoutSeconds
            )
        }

        return try runProcess(
            executableURL: URL(fileURLWithPath: zipExecutable),
            arguments: arguments,
            currentDirectory: currentDirectory,
            stdinData: nil,
            timeoutSeconds: timeoutSeconds
        )
    }

    /// Uses `forkpty` so the child gets a real controlling TTY (`setsid` + `TIOCSCTTY`),
    /// which macOS `/usr/bin/zip -e` requires to prompt and disable echo on stdin/stderr.
    private static func runZipWithPTY(
        arguments: [String],
        currentDirectory: URL,
        password: String,
        timeoutSeconds: TimeInterval
    ) throws -> (Int32, String) {
        // Pre-allocate all C strings before forkpty so the child only executes async-signal-safe calls.
        let execPtr = strdup(zipExecutable)
        let cwdPtr = strdup(currentDirectory.path)
        var argv: [UnsafeMutablePointer<CChar>?] = [execPtr]
        argv.reserveCapacity(arguments.count + 2)
        for arg in arguments {
            argv.append(strdup(arg))
        }
        argv.append(nil)

        defer {
            for ptr in argv {
                if let ptr { free(ptr) }
            }
            if let cwdPtr { free(cwdPtr) }
        }

        var masterFD: Int32 = -1
        let pid = forkpty(&masterFD, nil, nil, nil)
        if pid < 0 {
            throw ArchiveCompressError.ptyFailure(errno, "无法创建伪终端以安全传递压缩密码")
        }

        if pid == 0 {
            // Child process: async-signal-safe calls only.
            if let cwdPtr, chdir(cwdPtr) != 0 {
                _exit(126)
            }
            if let execPtr {
                argv.withUnsafeMutableBufferPointer { buf in
                    _ = execv(execPtr, buf.baseAddress)
                }
            }
            _exit(127)
        }

        // Parent process: single-threaded poll/read/write loop owns masterFD until closed.
        defer {
            if masterFD >= 0 {
                close(masterFD)
            }
        }

        // Switch master to non-blocking so read/write never stall the poll loop.
        let flags = fcntl(masterFD, F_GETFL)
        if flags >= 0 {
            _ = fcntl(masterFD, F_SETFL, flags | O_NONBLOCK)
        }

        let passwordBytes = Array("\(password)\n".utf8)
        var pendingWrite = Data()
        var promptStage = 0 // 0: waiting Enter password, 1: waiting Verify password, 2: both sent
        var ptyOutput = Data()
        var rollingTail = ""
        var buffer = [UInt8](repeating: 0, count: 2048)
        var timedOut = false
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        var masterClosedByPeer = false
        var childStatus: Int32 = 0
        var childReaped = false

        while !masterClosedByPeer || !pendingWrite.isEmpty {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                timedOut = true
                kill(pid, SIGTERM)
                break
            }

            var events: Int16 = Int16(POLLIN)
            if !pendingWrite.isEmpty {
                events |= Int16(POLLOUT)
            }
            var pfd = pollfd(fd: masterFD, events: events, revents: 0)
            let waitMs = Int32(min(200, max(10, remaining * 1000)))
            let ready = poll(&pfd, 1, waitMs)

            if ready > 0 {
                if (pfd.revents & Int16(POLLOUT)) != 0 && !pendingWrite.isEmpty {
                    let written: Int = pendingWrite.withUnsafeBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return 0 }
                        return Darwin.write(masterFD, base, pendingWrite.count)
                    }
                    if written > 0 {
                        pendingWrite.removeFirst(written)
                    } else if written < 0 && errno != EAGAIN && errno != EINTR {
                        pendingWrite.removeAll()
                    }
                }

                if (pfd.revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                    var readDone = false
                    while !readDone {
                        let n = Darwin.read(masterFD, &buffer, buffer.count)
                        if n > 0 {
                            let chunk = Data(buffer[0..<n])
                            ptyOutput.append(chunk)
                            let text = String(decoding: chunk, as: UTF8.self)
                            rollingTail.append(text)
                            if rollingTail.count > 256 {
                                rollingTail = String(rollingTail.suffix(256))
                            }

                            if promptStage == 0 && rollingTail.contains("Enter password:") {
                                pendingWrite.append(contentsOf: passwordBytes)
                                promptStage = 1
                                rollingTail = ""
                            } else if promptStage == 1 && rollingTail.contains("Verify password:") {
                                pendingWrite.append(contentsOf: passwordBytes)
                                promptStage = 2
                                rollingTail = ""
                            }
                        } else if n == 0 {
                            masterClosedByPeer = true
                            pendingWrite.removeAll()
                            readDone = true
                        } else if errno == EAGAIN || errno == EINTR {
                            readDone = true
                        } else {
                            // EIO is normal on macOS PTYs once the slave side closes.
                            masterClosedByPeer = true
                            pendingWrite.removeAll()
                            readDone = true
                        }
                    }
                }
            }

            if !childReaped {
                let waited = waitpid(pid, &childStatus, WNOHANG)
                if waited == pid {
                    childReaped = true
                }
            }

            if childReaped && masterClosedByPeer {
                break
            }
        }

        if !childReaped {
            var waited = waitpid(pid, &childStatus, 0)
            while waited < 0 && errno == EINTR {
                waited = waitpid(pid, &childStatus, 0)
            }
        }

        if timedOut {
            throw ArchiveCompressError.timeout
        }

        let exitCode: Int32
        if (childStatus & 0x7f) == 0 {
            exitCode = (childStatus >> 8) & 0xff
        } else {
            exitCode = 128 + (childStatus & 0x7f)
        }

        let outputText = String(decoding: ptyOutput, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
        return (exitCode, outputText)
    }
}
