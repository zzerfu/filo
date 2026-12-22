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
                    .font(.headline)
                Spacer()
            }
            .padding(14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("服务器地址（通过 macOS 系统挂载）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 6) {
                                ForEach(protocolPresets, id: \.0) { title, prefix in
                                    Button(title) { address = prefix }
                                        .controlSize(.mini)
                                        .filoGlassButton()
                                }
                                Spacer()
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("服务器地址")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                TextField("例如：smb://192.168.1.10/Share 或 ftp://host", text: $address)
                                    .textFieldStyle(.roundedBorder)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("收藏备注名（可选）")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                TextField("例如：家庭 NAS / 办公室共享盘", text: $labelName)
                                    .textFieldStyle(.roundedBorder)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity)
                            }

                            Text("支持 SMB / AFP / NFS / WebDAV 读写挂载，FTP 为只读浏览；认证由 macOS 钥匙串安全处理。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("已收藏服务器")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)

                        VStack(alignment: .leading, spacing: 8) {
                            if settings.savedServers.isEmpty {
                                Text("暂无已保存的网络位置")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                ForEach(settings.savedServers) { server in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(server.name).font(.system(size: 12.5, weight: .medium))
                                            Text(server.address).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("连接") { connect(urlString: server.address) }
                                            .controlSize(.small)
                                            .filoGlassButton()
                                        Button {
                                            settings.savedServers.removeAll { $0.id == server.id }
                                        } label: {
                                            Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
                    }
                }
                .padding(16)
            }

            Divider()

            HStack {
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
                Spacer()
                Button("收藏地址") { saveCurrent() }
                    .disabled(address.trimmingCharacters(in: .whitespaces).count < 7)
                    .filoGlassButton()
                Button("取消", action: onClose).filoGlassButton()
                Button("连接") { connect(urlString: address) }
                    .keyboardShortcut(.defaultAction)
                    .filoGlassButton(prominent: true)
            }
            .padding(12)
        }
        .frame(width: 520, height: 420)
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
