import Foundation

public struct MountedDmgInfo: Hashable, Sendable {
    public let dmgURL: URL
    public let mountPoint: URL
    public let deviceNode: String?

    public init(dmgURL: URL, mountPoint: URL, deviceNode: String? = nil) {
        self.dmgURL = dmgURL
        self.mountPoint = mountPoint
        self.deviceNode = deviceNode
    }
}

public enum DmgMountError: LocalizedError, Sendable {
    case passwordRequired
    case wrongPassword
    case mountFailed(String)
    case detachFailed(String)
    case timeout

    public var errorDescription: String? {
        switch self {
        case .passwordRequired:
            return "此 DMG 映像已加密，需要输入密码才能挂载"
        case .wrongPassword:
            return "DMG 密码不正确，请重试"
        case .mountFailed(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "无法挂载 DMG 映像" : "无法挂载 DMG 映像：\(trimmed)"
        case .detachFailed(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "无法推出 DMG 映像" : "无法推出 DMG 映像：\(trimmed)"
        case .timeout:
            return "DMG 操作超时，已中止"
        }
    }
}

/// Native macOS DMG mounter using `/usr/bin/hdiutil` (`-nobrowse -readonly -noautoopen -plist`).
/// Passwords for encrypted DMGs are passed solely via `-stdinpass` pipe, never in command-line arguments.
/// Tracks mounted volumes and detaches cleanly on app exit.
public final class DmgMounter: @unchecked Sendable {
    public static let shared = DmgMounter()

    private static let hdiutilExecutable = "/usr/bin/hdiutil"
    private let lock = NSLock()
    private var mountedByDmgPath: [String: MountedDmgInfo] = [:]

    public init() {}

    public func activeMounts() -> [MountedDmgInfo] {
        lock.lock()
        defer { lock.unlock() }
        return Array(mountedByDmgPath.values)
    }

    public func isMountedByFilo(mountPoint: URL) -> MountedDmgInfo? {
        let targetPath = mountPoint.standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        return mountedByDmgPath.values.first { info in
            let mp = info.mountPoint.standardizedFileURL.path
            return targetPath == mp || targetPath.hasPrefix(mp + "/")
        }
    }

    public func mount(
        dmgURL: URL,
        password: String? = nil,
        timeoutSeconds: TimeInterval = 45
    ) throws -> MountedDmgInfo {
        let cleanURL = dmgURL.standardizedFileURL
        let key = cleanURL.path

        lock.lock()
        if let existing = mountedByDmgPath[key] {
            lock.unlock()
            if FileManager.default.fileExists(atPath: existing.mountPoint.path) {
                return existing
            }
            lock.lock()
            mountedByDmgPath.removeValue(forKey: key)
            lock.unlock()
        } else {
            lock.unlock()
        }

        var args = ["attach", "-nobrowse", "-readonly", "-noautoopen", "-plist"]
        var stdinData: Data?
        if let password {
            args.append("-stdinpass")
            stdinData = Data((password + "\0").utf8)
        } else {
            args.append("-stdinpass")
            stdinData = Data([0])
        }
        args.append(cleanURL.path)

        let (status, stdoutData, stderrText) = try runHdiutil(
            arguments: args,
            stdinData: stdinData,
            timeoutSeconds: timeoutSeconds
        )

        guard status == 0 else {
            let cleanErr = sanitize(stderrText, redacting: password)
            let lower = cleanErr.lowercased()
            if lower.contains("authentication error")
                || lower.contains("passphrase")
                || lower.contains("encrypted")
                || lower.contains("-5341") {
                throw (password?.isEmpty == false) ? DmgMountError.wrongPassword : DmgMountError.passwordRequired
            }
            throw DmgMountError.mountFailed(cleanErr)
        }

        // Parse stdout ONLY as plist (hdiutil writes deprecation warnings to stderr).
        guard let plist = try? PropertyListSerialization.propertyList(from: stdoutData, options: [], format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            throw DmgMountError.mountFailed("未能解析 hdiutil 返回的挂载信息")
        }

        guard let mountEntity = entities.first(where: { ($0["mount-point"] as? String)?.isEmpty == false }),
              let mountPath = mountEntity["mount-point"] as? String else {
            throw DmgMountError.mountFailed("DMG 映像中未找到可挂载的卷")
        }

        let devEntry = mountEntity["dev-entry"] as? String
        let info = MountedDmgInfo(
            dmgURL: cleanURL,
            mountPoint: URL(fileURLWithPath: mountPath).standardizedFileURL,
            deviceNode: devEntry
        )

        lock.lock()
        mountedByDmgPath[key] = info
        lock.unlock()

        return info
    }

    public func detach(dmgURL: URL, timeoutSeconds: TimeInterval = 20) throws {
        let key = dmgURL.standardizedFileURL.path
        lock.lock()
        let info = mountedByDmgPath[key]
        lock.unlock()
        guard let info else { return }
        try detach(info: info, timeoutSeconds: timeoutSeconds)
    }

    public func detach(mountPoint: URL, timeoutSeconds: TimeInterval = 20) throws {
        let targetPath = mountPoint.standardizedFileURL.path
        lock.lock()
        let info = mountedByDmgPath.values.first { $0.mountPoint.standardizedFileURL.path == targetPath }
        lock.unlock()
        let target = info ?? MountedDmgInfo(dmgURL: mountPoint, mountPoint: mountPoint.standardizedFileURL)
        try detach(info: target, timeoutSeconds: timeoutSeconds)
    }

    public func detachAll() {
        let snapshot = activeMounts()
        for info in snapshot {
            try? detach(info: info, timeoutSeconds: 8)
        }
    }

    private func detach(info: MountedDmgInfo, timeoutSeconds: TimeInterval) throws {
        let target = info.deviceNode ?? info.mountPoint.path
        let (status, _, stderrText) = try runHdiutil(
            arguments: ["detach", target],
            stdinData: nil,
            timeoutSeconds: timeoutSeconds
        )
        if status != 0 {
            let (forceStatus, _, forceErr) = try runHdiutil(
                arguments: ["detach", "-force", target],
                stdinData: nil,
                timeoutSeconds: timeoutSeconds
            )
            guard forceStatus == 0 || !FileManager.default.fileExists(atPath: info.mountPoint.path) else {
                throw DmgMountError.detachFailed(forceErr.isEmpty ? stderrText : forceErr)
            }
        }

        lock.lock()
        mountedByDmgPath.removeValue(forKey: info.dmgURL.standardizedFileURL.path)
        lock.unlock()
    }

    private func sanitize(_ output: String, redacting password: String?) -> String {
        guard let password, !password.isEmpty else { return output }
        return output.replacingOccurrences(of: password, with: "••••")
    }

    private func runHdiutil(
        arguments: [String],
        stdinData: Data?,
        timeoutSeconds: TimeInterval
    ) throws -> (Int32, Data, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: Self.hdiutilExecutable)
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
            if Task.isCancelled {
                proc.terminate()
                _ = group.wait(timeout: .now() + 2)
                throw CancellationError()
            }
            if Date() >= deadline {
                proc.terminate()
                _ = group.wait(timeout: .now() + 2)
                throw DmgMountError.timeout
            }
            usleep(20_000)
        }

        proc.waitUntilExit()
        group.wait()

        return (proc.terminationStatus, outData, String(decoding: errData, as: UTF8.self))
    }
}
