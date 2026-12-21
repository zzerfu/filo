import AppKit
import AVFoundation
import AVKit
import FiloCore
import PDFKit
import Quartz
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers
import WebKit

private enum LoadedPreviewContent {
    case loading
    case image(NSImage, dimensions: String)
    case pdf(PDFDocument, pageCount: Int)
    case web(htmlOrSVG: String, fileURL: URL?, baseURL: URL?, isSVG: Bool)
    case text(String, isMarkdown: Bool, isTruncated: Bool)
    case media(URL)
    case quickLookView(URL)
    case archiveSummary(ZipSummary)
    case folderSummary(childCount: Int, sampleNames: [String])
    case thumbnail(NSImage)
    case encryptedArchive
    case error(String)
}

struct PreviewInspectorView: View {
    @ObservedObject var tab: BrowserTab
    let actions: BrowserActions

    @State private var loadedContent: LoadedPreviewContent = .loading
    @State private var showMarkdownSource = false
    @State private var loadTask: Task<Void, Never>?

    private var selectedItems: [FileItem] {
        tab.selectedItems
    }

    private var currentLocation: BrowserLocation {
        tab.location
    }

    private var activeItem: FileItem? {
        selectedItems.count == 1 ? selectedItems.first : nil
    }

    var body: some View {
        Group {
            if let item = activeItem {
                singleItemPreview(item)
            } else if selectedItems.count > 1 {
                multiSelectionPreview(selectedItems)
            } else {
                emptySelectionPreview
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: activeItem?.id) { _, _ in
            reloadPreview()
        }
        .onChange(of: activeItem?.modificationDate) { _, _ in
            reloadPreview()
        }
        .onChange(of: tab.location) { _, _ in
            reloadPreview()
        }
        .onAppear {
            reloadPreview()
        }
        .onDisappear {
            loadTask?.cancel()
        }
    }

    @ViewBuilder
    private func singleItemPreview(_ item: FileItem) -> some View {
        if let containerLocation = inspectableContainerLocation(for: item) {
            containerInspectorView(item: item, rootLocation: containerLocation)
        } else {
            standardFilePreview(item)
        }
    }

    private func inspectableContainerLocation(for item: FileItem) -> BrowserLocation? {
        if item.isNavigableFolder {
            if let url = item.url {
                return .directory(url)
            }
            if let info = item.archiveInfo {
                return .archive(archiveURL: info.archiveURL, innerPath: info.innerPath)
            }
        }
        if item.isBrowseableZip, let url = item.url {
            return .archive(archiveURL: url, innerPath: "")
        }
        return nil
    }

    private func containerInspectorView(item: FileItem, rootLocation: BrowserLocation) -> some View {
        VStack(spacing: 0) {
            // Compact container header
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(nsImage: item.icon(size: 38))
                        .resizable()
                        .frame(width: 38, height: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(containerSubtitle(item: item))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                FiloGlassContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Button {
                            actions.openItems([item])
                        } label: {
                            Label(item.isBrowseableZip ? "浏览" : "进入", systemImage: item.isBrowseableZip ? "doc.zipper" : "arrow.right.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton(prominent: true)

                        Button {
                            actions.openInNewTab(rootLocation)
                        } label: {
                            Label("新标签", systemImage: "plus.square.on.square")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton()

                        if item.url != nil {
                            Menu {
                                Button("拷贝", systemImage: "doc.on.doc") { actions.copyItems([item]) }
                                Button("重命名", systemImage: "pencil") { actions.beginRename(item) }
                                Button("拷贝路径", systemImage: "link") { actions.copyPath([item]) }
                                Button("显示简介", systemImage: "info.circle") { actions.showInfo([item]) }
                                Divider()
                                Button("移到废纸篓", systemImage: "trash", role: .destructive) { actions.trashItems([item]) }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .frame(width: 18, height: 14)
                            }
                            .controlSize(.small)
                            .menuIndicator(.hidden)
                        }
                    }
                }
            }
            .padding(12)

            // Interactive embedded child browser occupying remaining height
            InspectorChildrenBrowser(
                rootLocation: rootLocation,
                globalActions: actions,
                onRefreshMainBrowser: {
                    tab.reload(preservingSelection: true)
                },
                onOpenLocationInMain: { loc in
                    tab.navigate(to: loc)
                }
            )
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DesignTokens.hairline.opacity(0.45), lineWidth: 0.6)
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
    }

    private func containerSubtitle(item: FileItem) -> String {
        if case .archiveSummary(let summary) = loadedContent {
            var text = "\(summary.fileCount) 个文件 · \(summary.directoryCount) 个文件夹"
            if summary.hasEncryptedEntries {
                text += " · 含加密"
            }
            return text
        }
        if case .folderSummary(let count, _) = loadedContent {
            return "\(count) 个项目 · \(FileFormatting.formatDate(item.modificationDate))"
        }
        return item.kindDescription
    }

    @ViewBuilder
    private func standardFilePreview(_ item: FileItem) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    previewCanvas(for: item)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 190, maxHeight: 300)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                        )
                        .filoGlassRounded(cornerRadius: 14)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // Title & Subtitle
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .top, spacing: 6) {
                            Text(item.displayName)
                                .font(.system(size: 13.5, weight: .semibold))
                                .textSelection(.enabled)
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            if item.isArchiveEntry {
                                Text("ZIP 内")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.orange.opacity(0.14)))
                            }
                        }

                        Text("\(item.kindDescription) — \(FileFormatting.formatSize(item.fileSize))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }

                    // Primary Action Buttons
                    actionButtonsRow(for: item)

                    Divider()

                    // Info Metadata
                    VStack(alignment: .leading, spacing: 7) {
                        Text("信息")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)

                        metadataRow("创建时间", FileFormatting.formatDate(item.creationDate))
                        metadataRow("修改时间", FileFormatting.formatDate(item.modificationDate))
                        metadataRow("位置", item.parentPath)

                        if case .image(_, let dimensions) = loadedContent {
                            metadataRow("尺寸", dimensions)
                        }
                        if case .pdf(_, let count) = loadedContent {
                            metadataRow("页数", "\(count) 页")
                        }
                        if case .archiveSummary(let summary) = loadedContent {
                            metadataRow("包含内容", "\(summary.fileCount) 个文件，\(summary.directoryCount) 个文件夹")
                            metadataRow("解压后", FileFormatting.formatUnsignedSize(summary.totalUncompressedSize))
                        } else if let info = item.archiveInfo, !item.isDirectory {
                            metadataRow("压缩后", FileFormatting.formatUnsignedSize(info.compressedSize))
                        }

                        if item.url != nil {
                            HStack(spacing: 6) {
                                Text("标签")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 58, alignment: .leading)
                                HStack(spacing: 6) {
                                    ForEach(FinderTag.allCases) { tag in
                                        let active = item.finderTags.contains(tag)
                                        Button {
                                            actions.toggleTag(tag, [item])
                                        } label: {
                                            Circle()
                                                .fill(tag.color)
                                                .frame(width: 11, height: 11)
                                                .overlay(
                                                    Circle().strokeBorder(active ? Color.primary.opacity(0.7) : Color.primary.opacity(0.18), lineWidth: active ? 1.5 : 0.5)
                                                )
                                                .overlay {
                                                    if active {
                                                        Circle().fill(.white).frame(width: 4, height: 4)
                                                    }
                                                }
                                        }
                                        .buttonStyle(.plain)
                                        .help(tag.displayName)
                                    }
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                .padding(14)
            }
            .filoScrollEdgeSoft()
        }
    }

    @ViewBuilder
    private func previewCanvas(for item: FileItem) -> some View {
        switch loadedContent {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .image(let nsImage, _):
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
                .padding(8)

        case .pdf(let document, _):
            PDFKitPreviewView(document: document)

        case .web(let markup, let fileURL, let baseURL, let isSVG):
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Picker("", selection: $showMarkdownSource) {
                        Text(isSVG ? "SVG 渲染" : "网页预览").tag(false)
                        Text("源码").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: 132)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
                Divider()

                if showMarkdownSource {
                    ScrollView {
                        Text(markup)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                } else {
                    WebContentPreviewView(markup: markup, fileURL: fileURL, baseURL: baseURL, isSVG: isSVG)
                        .id(isSVG ? "svg" : "html")
                }
            }

        case .quickLookView(let fileURL):
            NativeQLPreviewView(url: fileURL)

        case .text(let content, let isMarkdown, let isTruncated):
            VStack(spacing: 0) {
                if isMarkdown || isTruncated {
                    HStack(spacing: 6) {
                        if isMarkdown {
                            Picker("", selection: $showMarkdownSource) {
                                Text("预览").tag(false)
                                Text("源码").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .controlSize(.mini)
                            .frame(width: 108)
                        }
                        Spacer()
                        if isTruncated {
                            Text("仅显示前 256 KB")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.7))
                    Divider()
                }

                ScrollView {
                    if isMarkdown && !showMarkdownSource {
                        MarkdownSimplePreview(markdown: content)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    } else {
                        Text(content)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                }
            }

        case .media(let mediaURL):
            AVPlayerPreviewView(url: mediaURL)

        case .archiveSummary(let summary):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(nsImage: item.icon(size: 40))
                        .resizable()
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(summary.fileCount) 个文件 · \(summary.directoryCount) 个文件夹")
                            .font(.system(size: 12, weight: .medium))
                        Text("压缩率 \(compressionRatioText(summary))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if summary.hasEncryptedEntries {
                    Label("包含加密条目", systemImage: "lock.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                }

                Divider()

                VStack(alignment: .leading, spacing: 3) {
                    ForEach(summary.previewNames.prefix(6), id: \.self) { name in
                        HStack(spacing: 5) {
                            Image(systemName: "doc")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text(name)
                                .font(.system(size: 10.5))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                Spacer(minLength: 4)

                if let url = item.url {
                    HStack(spacing: 8) {
                        Button("在标签页中浏览") {
                            actions.openInNewTab(.archive(archiveURL: url, innerPath: ""))
                        }
                        .controlSize(.small)
                        .filoGlassButton(prominent: true)

                        Button("就地进入") {
                            actions.openItems([item])
                        }
                        .controlSize(.small)
                        .filoGlassButton()
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        case .folderSummary(let count, let sampleNames):
            VStack(spacing: 10) {
                Image(nsImage: item.icon(size: 64))
                    .resizable()
                    .frame(width: 64, height: 64)
                Text("\(count) 个项目")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                if !sampleNames.isEmpty {
                    VStack(alignment: .leading, spacing: 2.5) {
                        ForEach(sampleNames.prefix(5), id: \.self) { name in
                            Text("• \(name)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                }
            }
            .padding(12)

        case .thumbnail(let image):
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .padding(18)

        case .encryptedArchive:
            VStack(spacing: 8) {
                Image(systemName: "lock.doc")
                    .font(.system(size: 32))
                    .foregroundStyle(.orange)
                Text("此压缩包条目已加密")
                    .font(.system(size: 12, weight: .medium))
                Text("当前版本暂不支持预览加密内容")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(16)

        case .error(let message):
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func actionButtonsRow(for item: FileItem) -> some View {
        FiloGlassContainer(spacing: 6) {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        actions.openItems([item])
                    } label: {
                        Label(item.isBrowseableZip ? "浏览" : "打开", systemImage: item.isBrowseableZip ? "doc.zipper" : "arrow.up.forward.app")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .filoGlassButton(prominent: true)

                    if item.url != nil {
                        Button {
                            actions.copyItems([item])
                        } label: {
                            Label("拷贝", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton()
                    } else if !item.isDirectory && !item.isEncryptedArchiveEntry {
                        Button {
                            actions.extractArchiveEntry(item)
                        } label: {
                            Label("导出", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton()
                    }
                }

                HStack(spacing: 6) {
                    if item.url != nil {
                        Button {
                            actions.beginRename(item)
                        } label: {
                            Label("重命名", systemImage: "pencil")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton()

                        Button(role: .destructive) {
                            actions.trashItems([item])
                        } label: {
                            Label("废纸篓", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton()
                    } else {
                        Button {
                            actions.quickLook([item])
                        } label: {
                            Label("快速查看", systemImage: "eye")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton()

                        Button {
                            actions.copyPath([item])
                        } label: {
                            Label("拷贝路径", systemImage: "link")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton()
                    }
                }

                if item.url != nil {
                    HStack(spacing: 6) {
                        Button {
                            actions.copyToDestination([item])
                        } label: {
                            Label("复制到…", systemImage: "folder.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton()

                        Button {
                            actions.shareItems([item], NSApp.keyWindow?.contentView)
                        } label: {
                            Label("分享", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton()

                        Button {
                            actions.addToTransit([item])
                        } label: {
                            Label("暂存", systemImage: "tray.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoGlassButton()
                    }
                }
            }
        }
    }

    private func multiSelectionPreview(_ items: [FileItem]) -> some View {
        let totalSize = items.compactMap(\.fileSize).reduce(0, +)
        return VStack(spacing: 14) {
            Spacer()
            ZStack {
                ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { idx, item in
                    Image(nsImage: item.icon(size: 56))
                        .resizable()
                        .frame(width: 56, height: 56)
                        .offset(x: CGFloat(idx - 1) * 14, y: CGFloat(idx - 1) * -6)
                        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                }
            }
            .frame(height: 80)

            Text("已选中 \(items.count) 个项目")
                .font(.system(size: 14, weight: .semibold))
            Text("总大小：\(FileFormatting.formatSize(totalSize))")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("快速查看") {
                    actions.quickLook(items)
                }
                .controlSize(.small)
                .filoGlassButton(prominent: true)
                if items.allSatisfy({ $0.url != nil }) {
                    Button("拷贝") {
                        actions.copyItems(items)
                    }
                    .controlSize(.small)
                    .filoGlassButton()
                    Button("废纸篓", role: .destructive) {
                        actions.trashItems(items)
                    }
                    .controlSize(.small)
                    .filoGlassButton()
                }
            }
            Spacer()
        }
        .padding(16)
    }

    private var emptySelectionPreview: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: currentLocation.systemImageName)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.tertiary)
            Text(currentLocation.displayName)
                .font(.system(size: 13.5, weight: .medium))
            Text("选择文件即可在此预览\n按空格键可使用系统快速查看")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(20)
    }

    private func metadataRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func compressionRatioText(_ summary: ZipSummary) -> String {
        guard summary.totalUncompressedSize > 0 else { return "—" }
        let ratio = (1.0 - Double(summary.totalCompressedSize) / Double(summary.totalUncompressedSize)) * 100
        return String(format: "%.0f%%", max(0, ratio))
    }

    private func reloadPreview() {
        loadTask?.cancel()
        showMarkdownSource = false
        guard let item = activeItem else {
            loadedContent = .loading
            return
        }
        loadedContent = .loading

        loadTask = Task {
            let content = await PreviewLoader.load(item: item)
            guard !Task.isCancelled else { return }
            self.loadedContent = content
        }
    }
}

private enum PreviewLoader {
    private static let maxTextBytes = 256 * 1024

    static func load(item: FileItem) async -> LoadedPreviewContent {
        switch item.source {
        case .disk(let url):
            return await loadDiskItem(item: item, url: url)
        case .archiveEntry(let archiveURL, let innerPath, _, _, let isEncrypted):
            if item.isDirectory {
                let children = (try? ZipArchiveReader.shared.listDirectory(
                    archiveURL: archiveURL,
                    innerPath: innerPath,
                    showHidden: false
                )) ?? []
                return .folderSummary(childCount: children.count, sampleNames: children.prefix(6).map(\.displayName))
            }
            if isEncrypted {
                return .encryptedArchive
            }
            return await loadArchiveEntry(item: item, archiveURL: archiveURL, innerPath: innerPath)
        }
    }

    private static func loadDiskItem(item: FileItem, url: URL) async -> LoadedPreviewContent {
        if item.isNavigableFolder {
            return await Task.detached(priority: .utility) {
                let children = (try? FileOperations.listDirectory(url: url, showHidden: false)) ?? []
                return .folderSummary(childCount: children.count, sampleNames: children.prefix(6).map(\.displayName))
            }.value
        }

        if item.isBrowseableZip {
            return await Task.detached(priority: .userInitiated) {
                do {
                    let summary = try ZipArchiveReader.shared.summary(from: url)
                    return .archiveSummary(summary)
                } catch {
                    return .error(error.localizedDescription)
                }
            }.value
        }

        let ut = item.contentType
        if item.pathExtension == "html" || item.pathExtension == "htm" || item.pathExtension == "svg" {
            let isSVG = item.pathExtension == "svg"
            return await Task.detached(priority: .userInitiated) {
                do {
                    let data = try Data(contentsOf: url)
                    let markup = decodeText(data.prefix(maxTextBytes * 2))
                    return .web(
                        htmlOrSVG: markup,
                        fileURL: isSVG ? nil : url,
                        baseURL: url.deletingLastPathComponent(),
                        isSVG: isSVG
                    )
                } catch {
                    return .error(error.localizedDescription)
                }
            }.value
        }

        if ut?.conforms(to: .image) == true {
            return await Task.detached(priority: .userInitiated) {
                guard let image = NSImage(contentsOf: url) else {
                    return .error("无法解码图片")
                }
                let rep = image.representations.first
                let dims = rep.map { "\($0.pixelsWide) × \($0.pixelsHigh) 像素" } ?? ""
                return .image(image, dimensions: dims)
            }.value
        }

        if ut?.conforms(to: .pdf) == true || item.pathExtension == "pdf" {
            return await Task.detached(priority: .userInitiated) {
                guard let doc = PDFDocument(url: url) else {
                    return .error("无法打开 PDF 文件")
                }
                return .pdf(doc, pageCount: doc.pageCount)
            }.value
        }

        if ut?.conforms(to: .audiovisualContent) == true || ut?.conforms(to: .audio) == true || ut?.conforms(to: .movie) == true {
            return .media(url)
        }

        if isTextLike(item: item) {
            return await Task.detached(priority: .userInitiated) {
                do {
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let raw = (try handle.read(upToCount: maxTextBytes + 1)) ?? Data()
                    let truncated = raw.count > maxTextBytes
                    let slice = truncated ? raw.prefix(maxTextBytes) : raw[...]
                    let text = decodeText(Data(slice))
                    let isMD = ["md", "markdown", "mdown"].contains(item.pathExtension)
                    return .text(text, isMarkdown: isMD, isTruncated: truncated)
                } catch {
                    return .error(error.localizedDescription)
                }
            }.value
        }

        if officeAndRichExtensions.contains(item.pathExtension) || !item.isPackage {
            return .quickLookView(url)
        }

        // System QuickLook thumbnail fallback
        let req = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 480, height: 480),
            scale: 2.0,
            representationTypes: .all
        )
        if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) {
            return .thumbnail(rep.nsImage)
        }
        return .thumbnail(item.icon(size: 128))
    }

    private static func loadArchiveEntry(item: FileItem, archiveURL: URL, innerPath: String) async -> LoadedPreviewContent {
        let ut = item.contentType
        if item.pathExtension == "html" || item.pathExtension == "htm" || item.pathExtension == "svg" {
            let isSVG = item.pathExtension == "svg"
            return await Task.detached(priority: .userInitiated) {
                do {
                    let data = try ZipArchiveReader.shared.readEntryData(
                        archiveURL: archiveURL,
                        innerPath: innerPath,
                        maxBytes: maxTextBytes * 2
                    )
                    return .web(htmlOrSVG: decodeText(data), fileURL: nil, baseURL: nil, isSVG: isSVG)
                } catch {
                    return .error(error.localizedDescription)
                }
            }.value
        }

        if ut?.conforms(to: .image) == true {
            return await Task.detached(priority: .userInitiated) {
                do {
                    let data = try ZipArchiveReader.shared.readEntryData(archiveURL: archiveURL, innerPath: innerPath)
                    guard let image = NSImage(data: data) else {
                        return .error("无法解码压缩包中的图片")
                    }
                    let rep = image.representations.first
                    let dims = rep.map { "\($0.pixelsWide) × \($0.pixelsHigh) 像素" } ?? ""
                    return .image(image, dimensions: dims)
                } catch {
                    return .error(error.localizedDescription)
                }
            }.value
        }

        if ut?.conforms(to: .pdf) == true || item.pathExtension == "pdf" {
            return await Task.detached(priority: .userInitiated) {
                do {
                    let data = try ZipArchiveReader.shared.readEntryData(archiveURL: archiveURL, innerPath: innerPath)
                    guard let doc = PDFDocument(data: data) else {
                        return .error("无法解析压缩包中的 PDF")
                    }
                    return .pdf(doc, pageCount: doc.pageCount)
                } catch {
                    return .error(error.localizedDescription)
                }
            }.value
        }

        if isTextLike(item: item) {
            return await Task.detached(priority: .userInitiated) {
                do {
                    let data = try ZipArchiveReader.shared.readEntryData(
                        archiveURL: archiveURL,
                        innerPath: innerPath,
                        maxBytes: maxTextBytes + 1
                    )
                    let truncated = data.count > maxTextBytes
                    let slice = truncated ? data.prefix(maxTextBytes) : data[...]
                    let text = decodeText(Data(slice))
                    let isMD = ["md", "markdown", "mdown"].contains(item.pathExtension)
                    return .text(text, isMarkdown: isMD, isTruncated: truncated)
                } catch {
                    return .error(error.localizedDescription)
                }
            }.value
        }

        if ut?.conforms(to: .audiovisualContent) == true || ut?.conforms(to: .audio) == true || ut?.conforms(to: .movie) == true {
            if let tempURL = try? await Task.detached(priority: .userInitiated, operation: {
                try ArchivePreviewCache.shared.temporaryFileURL(archiveURL: archiveURL, innerPath: innerPath)
            }).value {
                return .media(tempURL)
            }
        }

        return .thumbnail(item.icon(size: 96))
    }

    private static let officeAndRichExtensions: Set<String> = [
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf", "rtfd", "odt", "ods", "odp", "epub", "usdz", "dae", "obj", "csv"
    ]

    private static let extraTextExtensions: Set<String> = [
        "md", "markdown", "txt", "log", "json", "yaml", "yml", "toml", "ini", "cfg", "conf",
        "swift", "py", "js", "ts", "jsx", "tsx", "html", "htm", "css", "scss", "xml", "svg",
        "sh", "zsh", "bash", "c", "h", "cpp", "hpp", "m", "mm", "rs", "go", "java", "kt",
        "rb", "php", "sql", "csv", "tsv", "env", "gitignore", "license", "makefile", "plist"
    ]

    private static func isTextLike(item: FileItem) -> Bool {
        if extraTextExtensions.contains(item.pathExtension) { return true }
        let lowerName = item.name.lowercased()
        if ["readme", "license", "makefile", "dockerfile", "changelog"].contains(lowerName) {
            return true
        }
        if let ut = item.contentType {
            if ut.conforms(to: .text) || ut.conforms(to: .sourceCode) || ut.conforms(to: .json) || ut.conforms(to: .xml) || ut.conforms(to: .propertyList) {
                return true
            }
        }
        return false
    }

    private static func decodeText(_ data: Data) -> String {
        if let str = String(data: data, encoding: .utf8) {
            return str
        }
        let gbEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let str = String(data: data, encoding: String.Encoding(rawValue: gbEncoding)) {
            return str
        }
        if let str = String(data: data, encoding: .utf16) {
            return str
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }
}

private struct WebContentPreviewView: NSViewRepresentable {
    let markup: String
    let fileURL: URL?
    let baseURL: URL?
    let isSVG: Bool

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Enable JS & local sibling CSS/JS/asset access for HTML previews; keep standalone SVGs script-free.
        config.defaultWebpagePreferences.allowsContentJavaScript = !isSVG
        if !isSVG {
            config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        }
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(!isSVG, forKey: "drawsBackground")
        load(into: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let changed = context.coordinator.lastURL?.standardizedFileURL != fileURL?.standardizedFileURL
            || context.coordinator.lastMarkup != markup
            || context.coordinator.lastIsSVG != isSVG
        if changed {
            context.coordinator.lastURL = fileURL
            context.coordinator.lastMarkup = markup
            context.coordinator.lastIsSVG = isSVG
            load(into: webView)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(lastURL: fileURL, lastMarkup: markup, lastIsSVG: isSVG)
    }

    private func load(into webView: WKWebView) {
        if !isSVG, let fileURL {
            // loadFileURL grants read access to the containing folder so relative CSS, JS, fonts, and images load properly.
            let accessDir = baseURL ?? fileURL.deletingLastPathComponent()
            webView.loadFileURL(fileURL, allowingReadAccessTo: accessDir)
            return
        }
        let html: String
        if isSVG {
            html = """
            <!doctype html><html><head><meta charset="utf-8"><style>
            html,body{margin:0;padding:12px;background:transparent;display:flex;align-items:center;justify-content:center;min-height:100vh;box-sizing:border-box;}
            svg{max-width:100%;max-height:90vh;height:auto;}
            </style></head><body>\(markup)</body></html>
            """
        } else {
            html = markup
        }
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    final class Coordinator {
        var lastURL: URL?
        var lastMarkup: String
        var lastIsSVG: Bool
        init(lastURL: URL?, lastMarkup: String, lastIsSVG: Bool) {
            self.lastURL = lastURL
            self.lastMarkup = lastMarkup
            self.lastIsSVG = lastIsSVG
        }
    }
}

private struct NativeQLPreviewView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        if (nsView.previewItem as? URL)?.standardizedFileURL != url.standardizedFileURL {
            nsView.previewItem = url as NSURL
        }
    }
}

private struct PDFKitPreviewView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .clear
        view.document = document
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document !== document {
            nsView.document = document
        }
    }
}

private struct AVPlayerPreviewView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = AVPlayer(url: url)
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        let currentURL = (nsView.player?.currentItem?.asset as? AVURLAsset)?.url
        if currentURL != url {
            nsView.player?.pause()
            nsView.player = AVPlayer(url: url)
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}

private struct MarkdownSimplePreview: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let lines = markdown.components(separatedBy: .newlines)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                markdownLine(line)
            }
        }
    }

    @ViewBuilder
    private func markdownLine(_ line: String) -> some View {
        if line.hasPrefix("### ") {
            Text(inlineMarkdown(String(line.dropFirst(4))))
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.top, 4)
        } else if line.hasPrefix("## ") {
            Text(inlineMarkdown(String(line.dropFirst(3))))
                .font(.system(size: 13.5, weight: .semibold))
                .padding(.top, 6)
        } else if line.hasPrefix("# ") {
            Text(inlineMarkdown(String(line.dropFirst(2))))
                .font(.system(size: 15, weight: .bold))
                .padding(.top, 4)
        } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 5) {
                Text("•")
                    .foregroundStyle(.secondary)
                Text(inlineMarkdown(String(line.dropFirst(2))))
                    .font(.system(size: 11.5))
            }
        } else if line.hasPrefix("> ") {
            HStack(spacing: 6) {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.55))
                    .frame(width: 2.5)
                Text(inlineMarkdown(String(line.dropFirst(2))))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
            Spacer().frame(height: 2)
        } else {
            Text(inlineMarkdown(line))
                .font(.system(size: 11.5))
                .textSelection(.enabled)
        }
    }

    private func inlineMarkdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}
