import AppKit
import FiloCore
import SwiftUI

struct FolderCompareSheet: View {
    @State var leftURL: URL?
    @State var rightURL: URL?
    let onCompleted: (String) -> Void
    let onClose: () -> Void

    @State private var entries: [FolderDiffEntry] = []
    @State private var scheme: FolderSyncScheme = .bidirectionalNewest
    @State private var showIdentical: Bool = false
    @State private var isScanning = false
    @State private var errorMessage: String?

    private var visibleEntries: [FolderDiffEntry] {
        showIdentical ? entries : entries.filter { $0.status != .identical }
    }

    private var plannedActions: [FolderSyncAction] {
        guard let l = leftURL, let r = rightURL else { return [] }
        return FolderCompareEngine.planSync(entries: entries, leftRoot: l, rightRoot: r, scheme: scheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("文件夹对比与同步", systemImage: "arrow.left.arrow.right.square")
                    .font(.headline)
                Spacer()
                Toggle("显示一致项", isOn: $showIdentical)
                    .controlSize(.small)
            }
            .padding(14)

            Divider()

            HStack(spacing: 12) {
                folderPickerCard(title: "左侧文件夹", url: $leftURL)
                Image(systemName: "arrow.left.arrow.right")
                    .foregroundStyle(.secondary)
                folderPickerCard(title: "右侧文件夹", url: $rightURL)
            }
            .padding(12)

            HStack(spacing: 10) {
                Picker("同步方案", selection: $scheme) {
                    ForEach(FolderSyncScheme.allCases) { s in Text(s.title).tag(s) }
                }
                .frame(maxWidth: 420)

                Spacer()

                Button("重新对比") { runCompare() }
                    .disabled(leftURL == nil || rightURL == nil || isScanning)
                    .filoGlassButton()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider()

            if isScanning {
                ProgressView("正在对比目录差异…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleEntries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: leftURL != nil && rightURL != nil ? "checkmark.circle" : "folder.badge.questionmark")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(leftURL != nil && rightURL != nil ? "两个文件夹没有差异" : "请选择左右两个文件夹开始对比")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(visibleEntries) { entry in
                    HStack(spacing: 10) {
                        Text(entry.status.label)
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(badgeColor(entry.status).opacity(0.18)))
                            .foregroundStyle(badgeColor(entry.status))
                            .frame(width: 66)

                        Text(entry.relativePath)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer()

                        Text("左 \(FileFormatting.formatSize(entry.leftSize)) · 右 \(FileFormatting.formatSize(entry.rightSize))")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.inset)
            }

            Divider()

            HStack {
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                } else {
                    Text("将执行 \(plannedActions.count) 项同步操作（覆盖或清理文件均移至废纸篓，安全可恢复）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭", action: onClose).filoGlassButton()
                Button("执行同步（\(plannedActions.count) 项）") {
                    executeSync()
                }
                .disabled(plannedActions.isEmpty || isScanning)
                .keyboardShortcut(.defaultAction)
                .filoGlassButton(prominent: true)
            }
            .padding(12)
        }
        .frame(width: 800, height: 540)
        .onAppear { runCompare() }
        .onChange(of: leftURL) { _, _ in runCompare() }
        .onChange(of: rightURL) { _, _ in runCompare() }
    }

    private func folderPickerCard(title: String, url: Binding<URL?>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(url.wrappedValue?.path ?? "未选择")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("选择…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false
                if panel.runModal() == .OK { url.wrappedValue = panel.url }
            }
            .controlSize(.small)
            .filoGlassButton()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }

    private func badgeColor(_ status: FolderDiffStatus) -> Color {
        switch status {
        case .leftOnly: return .blue
        case .rightOnly: return .purple
        case .leftNewer: return .green
        case .rightNewer: return .orange
        case .differentSize: return .red
        case .identical: return .secondary
        }
    }

    private func runCompare() {
        guard let l = leftURL, let r = rightURL else { entries = []; return }
        isScanning = true
        errorMessage = nil
        Task.detached(priority: .userInitiated) {
            let diff = FolderCompareEngine.compare(leftRoot: l, rightRoot: r)
            await MainActor.run {
                entries = diff
                isScanning = false
            }
        }
    }

    private func executeSync() {
        let todo = plannedActions
        isScanning = true
        Task.detached(priority: .userInitiated) {
            do {
                let done = try FolderCompareEngine.executeSync(actions: todo)
                await MainActor.run {
                    isScanning = false
                    onCompleted("文件夹同步完成（执行 \(done) 项）")
                    runCompare()
                }
            } catch {
                await MainActor.run {
                    isScanning = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
