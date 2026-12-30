import AppKit
import FiloCore
import SwiftUI

struct FileInfoPanel: View {
    let item: FileItem
    let onRename: (String) -> Void
    let onToggleTag: (FinderTag) -> Void
    var onAnalyzeDisk: ((URL) -> Void)? = nil
    let onClose: () -> Void

    @State private var editedName: String = ""
    @State private var childCount: Int?
    @State private var folderSize: FolderSizeSnapshot?
    @State private var sizeTask: Task<Void, Never>?
    @State private var archiveSummary: ArchiveSummary?
    @State private var permissions: String = "--"

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(nsImage: item.icon(size: 48))
                    .resizable()
                    .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 4) {
                    if item.url != nil {
                        TextField("名称", text: $editedName, onCommit: {
                            let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty && trimmed != item.name {
                                onRename(trimmed)
                            }
                        })
                        .textFieldStyle(.roundedBorder)
                        .font(FiloFont.title)
                    } else {
                        Text(item.displayName)
                            .font(FiloFont.title)
                            .lineLimit(2)
                    }

                    FiloMetric(value: sizeValue, label: sizeLabel, compact: true)
                }

                Spacer()
            }
            .padding(16)

            Form {
                Section("通用") {
                    infoRow("种类", item.kindDescription)
                    infoRow("位置", item.parentPath, monospaced: false)
                    if let archiveSummary {
                        infoRow("归档内容", "\(archiveSummary.fileCount) 个文件，\(archiveSummary.directoryCount) 个文件夹")
                        infoRow("解压后大小", FileFormatting.formatUnsignedSize(archiveSummary.totalUncompressedSize))
                        infoRow("压缩后大小", FileFormatting.formatUnsignedSize(archiveSummary.totalCompressedSize))
                    } else if let info = item.archiveInfo, !item.isDirectory {
                        infoRow("解压后大小", FileFormatting.formatUnsignedSize(info.uncompressedSize))
                        infoRow("压缩后大小", FileFormatting.formatUnsignedSize(info.compressedSize))
                        infoRow("加密状态", info.isEncrypted ? "已加密" : "未加密")
                    } else if item.isDirectory {
                        if let folderSize {
                            let sizeText = FileFormatting.formatSize(folderSize.sizeBytes)
                            infoRow("总大小", folderSize.isPartial ? "正在计算 \(sizeText)…" : sizeText)
                            if abs(folderSize.allocatedBytes - folderSize.logicalBytes) > 4096 {
                                infoRow("磁盘占用", FileFormatting.formatSize(folderSize.allocatedBytes))
                                infoRow("逻辑大小", FileFormatting.formatSize(folderSize.logicalBytes))
                            }
                            infoRow("包含内容", "\(folderSize.fileCount) 个文件，\(folderSize.folderCount) 个子文件夹")
                        } else {
                            infoRow("总大小", "正在计算…")
                        }
                        if let childCount, item.isNavigableFolder {
                            infoRow("直接子项", "\(childCount) 项")
                        }
                    } else {
                        infoRow("大小", FileFormatting.formatSize(item.fileSize))
                    }
                    infoRow("创建时间", FileFormatting.formatFullDate(item.creationDate))
                    infoRow("修改时间", FileFormatting.formatFullDate(item.modificationDate))
                }

                if item.url != nil {
                    Section("标签") {
                        HStack(spacing: 8) {
                            ForEach(FinderTag.allCases) { tag in
                                let active = item.finderTags.contains(tag)
                                Button {
                                    onToggleTag(tag)
                                } label: {
                                    Circle()
                                        .fill(tag.color)
                                        .frame(width: 18, height: 18)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(active ? FiloTheme.textSecondary : FiloTheme.hairlineStrong, lineWidth: active ? 2 : 0.6)
                                        )
                                        .overlay {
                                            if active {
                                                Circle()
                                                    .fill(.white)
                                                    .frame(width: 6, height: 6)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .help(tag.displayName)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 2)
                    }

                    Section("权限与路径") {
                        infoRow("POSIX 权限", permissions, monospaced: true)
                        HStack(alignment: .top) {
                            Text("完整路径")
                                .font(FiloFont.body)
                                .foregroundStyle(FiloTheme.textSecondary)
                                .frame(width: 78, alignment: .trailing)
                            Text(item.fullPath)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(3)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .filoScrollEdgeSoft()

            HStack {
                if let url = item.url {
                    Button("在访达中显示") {
                        FileOperations.revealInFinder([url])
                    }
                    .filoButton()
                    if item.isDirectory, let onAnalyzeDisk {
                        Button("磁盘分析…") {
                            onClose()
                            onAnalyzeDisk(url)
                        }
                        .filoButton()
                    }
                }
                Button("拷贝路径") {
                    FileClipboard.shared.copyText(item.fullPath)
                }
                .filoButton()
                Spacer()
                Button("完成") {
                    let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if item.url != nil && !trimmed.isEmpty && trimmed != item.name {
                        onRename(trimmed)
                    }
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
                .filoButton(prominent: true)
            }
            .padding(14)
        }
        .frame(width: 390, height: 470)
        .tint(FiloTheme.accent)
        .background(FiloTheme.canvas)
        .onAppear {
            editedName = item.name
            loadExtraDetails()
        }
        .onDisappear {
            sizeTask?.cancel()
        }
    }

    private var sizeValue: String {
        if let archiveSummary {
            return FileFormatting.formatUnsignedSize(archiveSummary.totalCompressedSize)
        }
        if item.isDirectory {
            if let folderSize {
                let formatted = FileFormatting.formatSize(folderSize.sizeBytes)
                return folderSize.isPartial ? "\(formatted)…" : formatted
            }
            return "计算中…"
        }
        return FileFormatting.formatSize(item.fileSize)
    }

    private var sizeLabel: String {
        if let archiveSummary {
            return "\(archiveSummary.fileCount) 个文件 · 归档"
        }
        if item.isDirectory {
            if let folderSize {
                return "\(folderSize.fileCount) 个文件 · \(item.kindDescription)"
            }
            if let childCount {
                return "\(childCount) 项 · \(item.kindDescription)"
            }
        }
        return item.kindDescription
    }

    private func infoRow(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(FiloFont.body)
                .foregroundStyle(FiloTheme.textSecondary)
                .frame(width: 78, alignment: .trailing)
            Text(value)
                .font(monospaced ? .system(size: 11.5, design: .monospaced) : FiloFont.body)
                .foregroundStyle(FiloTheme.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func loadExtraDetails() {
        guard let url = item.url else { return }
        permissions = FileOperations.posixPermissionsString(for: url)
        if item.isDirectory {
            sizeTask?.cancel()
            sizeTask = FolderSizeService.shared.calculatePriority(
                url: url,
                scopeManager: SecurityScopeManager.shared
            ) { snapshot in
                self.folderSize = snapshot
            }
            if item.isNavigableFolder {
                Task.detached {
                    let count = FileOperations.countDirectChildren(in: url)
                    await MainActor.run {
                        self.childCount = count
                    }
                }
            }
        } else if item.isBrowseableArchive && !item.isDmg {
            Task.detached {
                let summary = try? ArchiveBackendManager.shared.summary(from: url)
                await MainActor.run {
                    self.archiveSummary = summary
                }
            }
        }
    }
}
