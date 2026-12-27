import AppKit
import FiloCore
import SwiftUI

struct NetworkConnectSheet: View {
    @ObservedObject var settings: AppSettings
    let onConnected: (String) -> Void
    let onClose: () -> Void

    @State private var address: String = "smb://"
    @State private var labelName: String = ""
    @State private var errorMessage: String?

    private let protocolPresets = [
        ("SMB", "smb://"),
        ("AFP", "afp://"),
        ("NFS", "nfs://"),
        ("WebDAV", "https://"),
        ("FTP（只读）", "ftp://")
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("连接网络位置", systemImage: "externaldrive.connected.to.line.below")
                    .font(FiloFont.title)
                Spacer()
            }
            .padding(14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("服务器地址（通过 macOS 系统挂载）")
                            .font(FiloFont.label)
                            .foregroundStyle(FiloTheme.textPrimary)

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 6) {
                                ForEach(protocolPresets, id: \.0) { title, prefix in
                                    Button(title) { address = prefix }
                                        .controlSize(.mini)
                                        .filoButton()
                                }
                                Spacer()
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("服务器地址")
                                    .font(FiloFont.label)
                                    .foregroundStyle(FiloTheme.textSecondary)
                                TextField("例如：smb://192.168.1.10/Share 或 ftp://host", text: $address)
                                    .textFieldStyle(.roundedBorder)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("收藏备注名（可选）")
                                    .font(FiloFont.label)
                                    .foregroundStyle(FiloTheme.textSecondary)
                                TextField("例如：家庭 NAS / 办公室共享盘", text: $labelName)
                                    .textFieldStyle(.roundedBorder)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity)
                            }

                            Text("支持 SMB / AFP / NFS / WebDAV 读写挂载，FTP 为只读浏览；认证由 macOS 钥匙串安全处理。")
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.textSecondary)
                        }
                        .padding(12)
                        .filoCard(cornerRadius: FiloTheme.radiusCard)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("已收藏服务器")
                            .font(FiloFont.label)
                            .foregroundStyle(FiloTheme.textPrimary)

                        VStack(alignment: .leading, spacing: 8) {
                            if settings.savedServers.isEmpty {
                                Text("暂无已保存的网络位置")
                                    .font(FiloFont.caption)
                                    .foregroundStyle(FiloTheme.textSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                ForEach(settings.savedServers) { server in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(server.name).font(FiloFont.body)
                                            Text(server.address).font(.system(size: 11, design: .monospaced)).foregroundStyle(FiloTheme.textSecondary)
                                        }
                                        Spacer()
                                        Button("连接") { connect(urlString: server.address) }
                                            .controlSize(.small)
                                            .filoButton()
                                        Button {
                                            settings.savedServers.removeAll { $0.id == server.id }
                                        } label: {
                                            Image(systemName: "trash").font(FiloFont.caption).foregroundStyle(FiloTheme.textSecondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .filoCard(cornerRadius: FiloTheme.radiusCard)
                    }
                }
                .padding(16)
            }

            Divider()

            HStack {
                if let errorMessage {
                    Text(errorMessage).font(FiloFont.caption).foregroundStyle(FiloTheme.statusFailed)
                }
                Spacer()
                Button("收藏地址") { saveCurrent() }
                    .disabled(address.trimmingCharacters(in: .whitespaces).count < 7)
                    .filoButton()
                Button("取消", action: onClose).filoButton()
                Button("连接") { connect(urlString: address) }
                    .keyboardShortcut(.defaultAction)
                    .filoButton(prominent: true)
            }
            .padding(12)
        }
        .frame(width: 520, height: 420)
        .background(FiloTheme.canvas)
    }

    private func saveCurrent() {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let name = labelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let bookmark = NetworkServerBookmark(name: name.isEmpty ? trimmed : name, address: trimmed)
        if !settings.savedServers.contains(where: { $0.address == trimmed }) {
            settings.savedServers.append(bookmark)
        }
    }

    private func connect(urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              ["smb", "afp", "nfs", "http", "https", "ftp", "ftps", "webdav", "webdavs"].contains(scheme) else {
            errorMessage = "请输入有效的 smb://、afp://、nfs://、http(s):// 或 ftp:// 地址"
            return
        }
        errorMessage = nil
        saveCurrent()
        NSWorkspace.shared.open(url)
        onConnected("已调用系统连接 \(trimmed)，挂载后将显示在侧栏「位置」中")
        onClose()
    }
}
