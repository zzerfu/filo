import Darwin
import Foundation

public enum ArchiveCompressError: LocalizedError {
    case invalidPassword(String)
    case ptyFailure(Int32, String)
    case processFailed(Int32, String)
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
            return trimmed.isEmpty ? "zip 退出码 \(status)" : trimmed
        case .timeout:
            return "压缩超时，已中止操作"
        case .noInputs:
            return "没有可压缩的文件或文件夹"
        }
    }
}

/// Runs `/usr/bin/zip` safely with atomic temp-file replacement and controlling-TTY password input.
public enum ArchiveCompressor {
    private static let zipExecutable = "/usr/bin/zip"
    private static let maxPasswordUTF8Bytes = 512

    public static func compress(
        sources: [URL],
        baseDirectory: URL,
        destination: URL,
        password: String?,
        timeoutSeconds: TimeInterval = 300
    ) throws {
        guard !sources.isEmpty else {
            throw ArchiveCompressError.noInputs
        }

        if let password, !password.isEmpty {
            if password.contains("\n") || password.contains("\r") || password.contains("\0") {
                throw ArchiveCompressError.invalidPassword("密码不能包含换行或空字符")
            }
            if password.utf8.count > maxPasswordUTF8Bytes {
                throw ArchiveCompressError.invalidPassword("密码过长（最多 \(maxPasswordUTF8Bytes) 字节）")
            }
        }

        let fm = FileManager.default
        let cleanBase = baseDirectory.standardizedFileURL
        let cleanDest = destination.standardizedFileURL
        let destDir = cleanDest.deletingLastPathComponent()

        // Must end with `.zip`, otherwise Info-ZIP appends `.zip` automatically.
        let tempURL = destDir.appendingPathComponent(".filo-tmp-\(UUID().uuidString).zip")
        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }

        var args: [String] = ["-r", "-q"]
        if let password, !password.isEmpty {
            args.append("-e")
        }
        args.append(tempURL.path)
        args.append("--")

        for src in sources {
            let cleanSrc = src.standardizedFileURL
            if cleanSrc.deletingLastPathComponent().path == cleanBase.path {
                args.append(cleanSrc.lastPathComponent)
            } else {
                args.append(cleanSrc.path)
            }
        }

        let effectivePassword = (password?.isEmpty == false) ? password : nil
        let (status, output) = try runZip(
            arguments: args,
            currentDirectory: cleanBase,
            password: effectivePassword,
            timeoutSeconds: timeoutSeconds
        )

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

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: zipExecutable)
        proc.currentDirectoryURL = currentDirectory
        proc.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()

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
