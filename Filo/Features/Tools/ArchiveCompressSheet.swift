import AppKit
import FiloCore
import SwiftUI

struct ArchiveCompressSheet: View {
    let urls: [URL]
    let onCompleted: (String) -> Void
    let onClose: () -> Void

    private let hasSevenZip = ArchiveCompressor.isSevenZipAvailable

    @State private var format: ArchiveFormat
    @State private var compressionLevel: ArchiveCompressionLevel = .normal
    @State private var archiveName: String
    @State private var enableEncryption: Bool = false
    @State private var encryptHeaders: Bool = true
    @State private var zipUseAES256: Bool = true
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var isProcessing = false
    @State private var errorMessage: String?

    init(urls: [URL], onCompleted: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.urls = urls
        self.onCompleted = onCompleted
        self.onClose = onClose
        let initialFormat: ArchiveFormat = ArchiveCompressor.isSevenZipAvailable ? .sevenZ : .zip
        let stem: String
        if urls.count == 1, let first = urls.first {
            stem = ArchiveFormat.strippingArchiveExtension(from: first.lastPathComponent)
        } else {
            stem = "归档"
        }
        self._format = State(initialValue: initialFormat)
        self._archiveName = State(initialValue: "\(stem).\(initialFormat.fileExtension)")
    }

    private var availableFormats: [ArchiveFormat] {
        ArchiveFormat.allCases.filter { !$0.requiresSevenZip || hasSevenZip }
    }

    private var canSubmit: Bool {
        guard !urls.isEmpty && !archiveName.trimmingCharacters(in: .whitespaces).isEmpty && !isProcessing else {
            return false
        }
        if enableEncryption && format.supportsEncryption {
            return !password.isEmpty
                && password == confirmPassword
                && !password.contains("\n")
                && !password.contains("\r")
                && !password.contains("\0")
                && password.utf8.count <= 512
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("压缩工具箱（已选 \(urls.count) 项）", systemImage: "doc.zipper")
                    .font(.headline)
                Spacer()
            }
            .padding(14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Format & Name Card
                    VStack(alignment: .leading, spacing: 10) {
                        Text("归档格式与名称")
                            .font(.system(size: 12, weight: .semibold))

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                Text("格式")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 48, alignment: .leading)
                                Picker("", selection: $format) {
                                    ForEach(availableFormats) { fmt in
                                        Text(fmt.displayName).tag(fmt)
                                    }
                                }
                                .labelsHidden()
                                .onChange(of: format) { _, next in
                                    let stem = ArchiveFormat.strippingArchiveExtension(from: archiveName.trimmingCharacters(in: .whitespaces))
                                    archiveName = "\(stem.isEmpty ? "归档" : stem).\(next.fileExtension)"
                                    if !next.supportsEncryption {
                                        enableEncryption = false
                                    }
                                }
                            }

                            if format.supportsCompressionLevel {
                                HStack(spacing: 10) {
                                    Text("等级")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 48, alignment: .leading)
                                    Picker("", selection: $compressionLevel) {
                                        ForEach(ArchiveCompressionLevel.allCases) { lvl in
                                            Text(lvl.title).tag(lvl)
                                        }
                                    }
                                    .labelsHidden()
                                }
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("压缩包文件名")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                TextField("输入归档名称", text: $archiveName)
                                    .textFieldStyle(.roundedBorder)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                    }

                    // Encryption Card
                    if format.supportsEncryption {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("加密选项")
                                .font(.system(size: 12, weight: .semibold))

                            VStack(alignment: .leading, spacing: 8) {
                                Toggle("启用密码加密", isOn: $enableEncryption)

                                if enableEncryption {
                                    SecureField("设置密码", text: $password)
                                        .textFieldStyle(.roundedBorder)
                                    SecureField("确认密码", text: $confirmPassword)
                                        .textFieldStyle(.roundedBorder)

                                    if !confirmPassword.isEmpty && password != confirmPassword {
                                        Text("两次输入的密码不一致")
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                    }

                                    if format == .sevenZ {
                                        Toggle("加密文件名列表（AES-256，-mhe）", isOn: $encryptHeaders)
                                            .font(.system(size: 12))
                                        Text("7-Zip 使用 AES-256 高强度加密，密码通过标准输入管道传递，不会出现在命令行参数中。")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    } else if format == .zip {
                                        if hasSevenZip {
                                            Toggle("使用 AES-256 加密（否则使用兼容访达的 ZipCrypto）", isOn: $zipUseAES256)
                                                .font(.system(size: 12))
                                        }
                                        Text(hasSevenZip && zipUseAES256
                                             ? "提示：AES-256 加密安全性高，需使用 7-Zip / Keka / The Unarchiver 解压。"
                                             : "提示：系统内置 ZipCrypto 加密兼容访达解压，高敏感文件建议使用 7Z（AES-256）。密码通过伪终端交互传递。")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                        }
                    }

                    // Included Items Card
                    VStack(alignment: .leading, spacing: 8) {
                        Text("包含项目")
                            .font(.system(size: 12, weight: .semibold))

                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(urls.prefix(6), id: \.self) { url in
                                HStack(spacing: 8) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                        .resizable()
                                        .frame(width: 16, height: 16)
                                    Text(url.lastPathComponent)
                                        .font(.system(size: 12))
                                        .lineLimit(1)
                                    Spacer()
                                }
                            }
                            if urls.count > 6 {
                                Text("以及另外 \(urls.count - 6) 个项目…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                    }
                }
                .padding(16)
            }

            Divider()

            HStack(spacing: 8) {
                if isProcessing { ProgressView().controlSize(.small) }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                Spacer()
                Button("取消", action: onClose).filoGlassButton()
                Button(enableEncryption && format.supportsEncryption
                       ? "加密创建 \(format.shortLabel)…"
                       : "创建 \(format.shortLabel)…") {
                    compress()
                }
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)
                .filoGlassButton(prominent: true)
            }
            .padding(12)
        }
        .frame(width: 500, height: 500)
    }

    private func compress() {
        guard let baseDir = urls.first?.deletingLastPathComponent() else { return }
        var name = archiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ".\(format.fileExtension)"
        if !name.lowercased().hasSuffix(suffix) {
            let stem = ArchiveFormat.strippingArchiveExtension(from: name)
            name = "\(stem.isEmpty ? "归档" : stem)\(suffix)"
        }

        let panel = NSSavePanel()
        panel.directoryURL = baseDir
        panel.allowsOtherFileTypes = true
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, var dest = panel.url else { return }
        if !dest.lastPathComponent.lowercased().hasSuffix(suffix) {
            dest = dest.deletingLastPathComponent().appendingPathComponent(dest.lastPathComponent + suffix)
        }

        isProcessing = true
        errorMessage = nil
        let sources = urls
        let selectedFormat = format
        let selectedLevel = compressionLevel
        let pwd = (enableEncryption && selectedFormat.supportsEncryption) ? password : nil
        let encHeaders = encryptHeaders
        let useAES = hasSevenZip && zipUseAES256
        let scopeToken = SecurityScopeManager.shared.beginAccess(to: sources + [baseDir, dest.deletingLastPathComponent()])

        Task.detached(priority: .userInitiated) {
            defer { scopeToken.endAccess() }
            do {
                try ArchiveCompressor.compress(
                    sources: sources,
                    baseDirectory: baseDir,
                    destination: dest,
                    format: selectedFormat,
                    level: selectedLevel,
                    password: pwd,
                    encryptHeaders: encHeaders,
                    zipUseAES256: useAES
                )
                await MainActor.run {
                    LocalFileIndex.shared.upsert(urls: [dest])
                    isProcessing = false
                    onCompleted("已创建压缩包：\(dest.lastPathComponent)")
                    onClose()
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
