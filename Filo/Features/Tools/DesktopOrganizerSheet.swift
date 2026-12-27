import AppKit
import FiloCore
import SwiftUI

struct DesktopOrganizerSheet: View {
    @ObservedObject var settings: AppSettings
    let onCompleted: (String) -> Void
    let onClose: () -> Void

    @State private var desktopItems: [FileItem] = []
    @State private var selectedIDs: Set<String> = []
    @State private var isLoading = false
    @State private var showingAddBin = false
    @State private var newBinName = ""
    @State private var newBinExts = ""
    @State private var newBinColor: FinderTag = .purple
    @State private var errorMessage: String?

    private let desktopURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")

    private struct CategoryBin: Identifiable {
        let id: String
        let title: String
        let icon: String
        let tint: Color
        let items: [FileItem]
        let customBinID: UUID?
    }

    private var bins: [CategoryBin] {
        var remaining = desktopItems
        var result: [CategoryBin] = []

        // Custom user bins first
        for custom in settings.desktopCustomBins {
            let exts = Set(custom.extensions.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) })
            let matched = remaining.filter { exts.contains($0.pathExtension) }
            remaining.removeAll { item in matched.contains(where: { $0.id == item.id }) }
            result.append(CategoryBin(
                id: "custom-\(custom.id.uuidString)",
                title: custom.name,
                icon: "tray.full.fill",
                tint: custom.color.color,
                items: matched,
                customBinID: custom.id
            ))
        }

        // Standard categories
        let folders = remaining.filter { $0.isNavigableFolder }
        let images = remaining.filter { !$0.isNavigableFolder && LightningFileCategory.classify(ext: $0.pathExtension, isDirectory: false) == .image }
        let docs = remaining.filter {
            !$0.isNavigableFolder && [.document, .pdf, .code].contains(LightningFileCategory.classify(ext: $0.pathExtension, isDirectory: false))
        }
        let archives = remaining.filter { !$0.isNavigableFolder && LightningFileCategory.classify(ext: $0.pathExtension, isDirectory: false) == .archive }
        let media = remaining.filter { !$0.isNavigableFolder && LightningFileCategory.classify(ext: $0.pathExtension, isDirectory: false) == .media }
        let taken = Set((folders + images + docs + archives + media).map(\.id))
        let others = remaining.filter { !taken.contains($0.id) }

        result.append(contentsOf: [
            CategoryBin(id: "folders", title: "文件夹", icon: "folder.fill", tint: FiloTheme.accent, items: folders, customBinID: nil),
            CategoryBin(id: "images", title: "图片", icon: "photo.fill", tint: FiloTheme.statusGood, items: images, customBinID: nil),
            CategoryBin(id: "docs", title: "文档与代码", icon: "doc.text.fill", tint: FiloTheme.statusIdle, items: docs, customBinID: nil),
            CategoryBin(id: "archives", title: "压缩包", icon: "doc.zipper", tint: FiloTheme.accent, items: archives, customBinID: nil),
            CategoryBin(id: "media", title: "音视频", icon: "film.fill", tint: FiloTheme.statusGood, items: media, customBinID: nil),
            CategoryBin(id: "others", title: "其他文件", icon: "square.grid.2x2.fill", tint: FiloTheme.textTertiary, items: others, customBinID: nil)
        ])
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("桌面收纳（共 \(desktopItems.count) 项）", systemImage: "square.grid.3x3.topleft.filled")
                    .font(FiloFont.title)
                Spacer()
                Button("新建自定义收纳格", systemImage: "plus") {
                    newBinName = ""; newBinExts = ""; showingAddBin = true
                }
                .controlSize(.small)
                .filoButton()

                Button("刷新", systemImage: "arrow.clockwise") { loadDesktop() }
                    .controlSize(.small)
                    .filoButton()
            }
            .padding(14)

            Divider()

            if isLoading {
                ProgressView("正在读取桌面文件…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12)], spacing: 12) {
                        ForEach(bins) { bin in
                            binCard(bin)
                        }
                    }
                    .padding(14)
                }
                .filoScrollEdgeSoft()
            }

            Divider()

            HStack {
                if let errorMessage {
                    Text(errorMessage).font(FiloFont.caption).foregroundStyle(FiloTheme.statusFailed)
                } else if !selectedIDs.isEmpty {
                    Text("已选中 \(selectedIDs.count) 项").font(FiloFont.caption).foregroundStyle(FiloTheme.textSecondary)
                } else {
                    Text("勾选文件后可一键收纳进新文件夹，或按分类整格收纳")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                Spacer()
                if !selectedIDs.isEmpty {
                    Button("收纳选中项进新文件夹") {
                        let items = desktopItems.filter { selectedIDs.contains($0.id) }
                        packItemsIntoFolder(items: items, folderName: "桌面整理_\(todayString())")
                    }
                    .filoButton(prominent: true)
                }
                Button("关闭", action: onClose).filoButton()
            }
            .padding(12)
        }
        .frame(width: 820, height: 560)
        .background(FiloTheme.canvas)
        .onAppear { loadDesktop() }
        .sheet(isPresented: $showingAddBin) {
            VStack(alignment: .leading, spacing: 12) {
                Text("新建自定义收纳格").font(FiloFont.title)
                TextField("收纳格名称（如：设计源文件）", text: $newBinName).textFieldStyle(.roundedBorder)
                TextField("匹配扩展名（逗号分隔，如 psd,fig,sketch,ai）", text: $newBinExts).textFieldStyle(.roundedBorder)
                HStack(spacing: 8) {
                    Text("颜色").font(FiloFont.caption).foregroundStyle(FiloTheme.textSecondary)
                    ForEach(FinderTag.allCases) { tag in
                        Button { newBinColor = tag } label: {
                            Circle().fill(tag.color).frame(width: 16, height: 16)
                                .overlay(Circle().strokeBorder(newBinColor == tag ? Color.primary : Color.clear, lineWidth: 2))
                        }.buttonStyle(.plain)
                    }
                }
                HStack {
                    Spacer()
                    Button("取消") { showingAddBin = false }.filoButton()
                    Button("添加") {
                        let exts = newBinExts.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        let name = newBinName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty && !exts.isEmpty {
                            settings.desktopCustomBins.append(DesktopCustomBin(name: name, extensions: exts, color: newBinColor))
                        }
                        showingAddBin = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .filoButton(prominent: true)
                }
            }
            .padding(18)
            .frame(width: 360)
        }
    }

    private func binCard(_ bin: CategoryBin) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: bin.icon)
                    .foregroundStyle(bin.tint)
                Text(bin.title)
                    .font(FiloFont.label)
                Text("\(bin.items.count)")
                    .font(FiloFont.label)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(FiloTheme.surfaceSubtle))
                Spacer()
                if !bin.items.isEmpty && bin.id != "folders" {
                    Button("一键收纳") {
                        packItemsIntoFolder(items: bin.items, folderName: bin.title)
                    }
                    .controlSize(.mini)
                    .filoButton()
                }
                if let customID = bin.customBinID {
                    Button {
                        settings.desktopCustomBins.removeAll { $0.id == customID }
                    } label: {
                        Image(systemName: "xmark").font(FiloFont.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(FiloTheme.textSecondary)
                }
            }

            Divider().opacity(0.4)

            if bin.items.isEmpty {
                Text("暂无匹配文件")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 70, alignment: .center)
            } else {
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(bin.items) { item in
                            let selected = selectedIDs.contains(item.id)
                            HStack(spacing: 6) {
                                Button {
                                    if selected { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) }
                                } label: {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(FiloFont.body)
                                        .foregroundStyle(selected ? FiloTheme.accent : .secondary)
                                }
                                .buttonStyle(.plain)

                                Image(nsImage: item.icon(size: 16))
                                    .resizable()
                                    .frame(width: 16, height: 16)

                                Text(item.displayName)
                                    .font(FiloFont.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer()

                                Button {
                                    QuickLookController.shared.showPreview(for: [item])
                                } label: {
                                    Image(systemName: "eye")
                                        .font(FiloFont.caption)
                                        .foregroundStyle(FiloTheme.textSecondary)
                                }
                                .buttonStyle(.plain)
                                .help("快速查看")
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                if let u = item.url { FileOperations.openItem(u) }
                            }
                        }
                    }
                }
                .frame(height: 120)
            }
        }
        .padding(12)
        .filoCard(cornerRadius: FiloTheme.radiusCard, stroke: bin.tint.opacity(0.25))
    }

    private func loadDesktop() {
        isLoading = true
        errorMessage = nil
        let url = desktopURL
        Task.detached(priority: .userInitiated) {
            do {
                let list = try FileOperations.listDirectory(url: url, showHidden: false)
                let sorted = FileItem.sort(list, by: .name, order: .ascending, foldersFirst: true)
                await MainActor.run {
                    desktopItems = sorted
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = "读取桌面失败：\(error.localizedDescription)"
                    isLoading = false
                }
            }
        }
    }

    private func packItemsIntoFolder(items: [FileItem], folderName: String) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        do {
            let folder = try FileOperations.createNewFolder(in: desktopURL, baseName: folderName)
            let moved = try FileOperations.moveItems(urls, to: folder)
            if !moved.isEmpty {
                SystemSoundFeedback.playTransferComplete()
            }
            selectedIDs.removeAll()
            loadDesktop()
            onCompleted("已将 \(urls.count) 项收纳至「\(folder.lastPathComponent)」")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func todayString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        return f.string(from: Date())
    }
}
