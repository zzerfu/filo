import AppKit
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

struct ArchiveCompressSheet: View {
    let urls: [URL]
    let onCompleted: (String) -> Void
    let onClose: () -> Void

    @State private var archiveName: String
    @State private var enableEncryption: Bool = false
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var isProcessing = false
    @State private var errorMessage: String?

    init(urls: [URL], onCompleted: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.urls = urls
        self.onCompleted = onCompleted
        self.onClose = onClose
        let defaultName: String
        if urls.count == 1, let first = urls.first {
            let stem = (first.lastPathComponent as NSString).deletingPathExtension
            defaultName = "\(stem).zip"
        } else {
            defaultName = "归档.zip"
        }
        self._archiveName = State(initialValue: defaultName)
    }

    private var canSubmit: Bool {
        guard !urls.isEmpty && !archiveName.trimmingCharacters(in: .whitespaces).isEmpty && !isProcessing else {
            return false
        }
        if enableEncryption {
            return !password.isEmpty && password == confirmPassword
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("压缩归档（已选 \(urls.count) 项）", systemImage: "doc.zipper")
                    .font(.headline)
                Spacer()
            }
            .padding(14)

            Divider()

            Form {
                Section("归档设置") {
                    TextField("压缩包文件名", text: $archiveName)
                    Toggle("启用密码加密（ZIP 加密）", isOn: $enableEncryption)
                    if enableEncryption {
                        SecureField("设置密码", text: $password)
                        SecureField("确认密码", text: $confirmPassword)
                        if !confirmPassword.isEmpty && password != confirmPassword {
                            Text("两次输入的密码不一致")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }

                Section("包含项目") {
                    ForEach(urls.prefix(8), id: \.self) { url in
                        HStack {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                .resizable()
                                .frame(width: 16, height: 16)
                            Text(url.lastPathComponent)
                                .lineLimit(1)
                        }
                    }
                    if urls.count > 8 {
                        Text("以及另外 \(urls.count - 8) 个项目…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if isProcessing { ProgressView().controlSize(.small) }
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
                Spacer()
                Button("取消", action: onClose).filoGlassButton()
                Button(enableEncryption ? "加密压缩…" : "创建 ZIP…") {
                    compress()
                }
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)
                .filoGlassButton(prominent: true)
            }
            .padding(12)
        }
        .frame(width: 460, height: 390)
    }

    private func compress() {
        guard let baseDir = urls.first?.deletingLastPathComponent() else { return }
        var name = archiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.lowercased().hasSuffix(".zip") { name += ".zip" }

        let panel = NSSavePanel()
        panel.directoryURL = baseDir
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        isProcessing = true
        errorMessage = nil
        let sources = urls
        let pwd = enableEncryption ? password : nil

        Task.detached(priority: .userInitiated) {
            do {
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                proc.currentDirectoryURL = baseDir

                var args: [String] = ["-r", "-q"]
                if let pwd, !pwd.isEmpty {
                    args.append(contentsOf: ["-P", pwd])
                }
                args.append(dest.path)
                for src in sources {
                    if src.deletingLastPathComponent().standardizedFileURL.path == baseDir.standardizedFileURL.path {
                        args.append(src.lastPathComponent)
                    } else {
                        args.append(src.path)
                    }
                }
                proc.arguments = args
                let errPipe = Pipe()
                proc.standardError = errPipe
                try proc.run()
                proc.waitUntilExit()

                if proc.terminationStatus == 0 {
                    await MainActor.run {
                        isProcessing = false
                        onCompleted("已创建压缩包：\(dest.lastPathComponent)")
                        onClose()
                    }
                } else {
                    let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "zip 退出码 \(proc.terminationStatus)"
                    await MainActor.run {
                        isProcessing = false
                        errorMessage = errStr
                    }
                }
            } catch {
                await MainActor.run {
                    isProcessing = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
