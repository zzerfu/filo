import AppKit
import AVFoundation
import AVKit
import FiloCore
import ImageIO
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
    case archiveSummary(ArchiveSummary, otaPayload: PayloadManifest?)
    case dmgPreview
    case safeSummary(title: String, detail: String, allocatedBytes: Int64?, logicalBytes: Int64?)
    case payloadSummary(PayloadManifest, sourceURL: URL)
    case folderSummary(childCount: Int, sampleNames: [String])
    case thumbnail(NSImage)
    case encryptedArchive
    case error(String)
}

struct PreviewInspectorView: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var settings = AppSettings.shared
    let actions: BrowserActions

    @State private var loadedContent: LoadedPreviewContent = .loading
    @State private var showMarkdownSource = false
    @State private var loadTask: Task<Void, Never>?
    @State private var activeFolderSize: FolderSizeSnapshot?
    @State private var folderSizeTask: Task<Void, Never>?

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
        .modifier(InspectorCardChromeModifier(isDuoGit: settings.theme == .duoGit))
        .onChange(of: activeItem?.id) { _, _ in
            reloadPreview()
        }
        .onChange(of: activeItem?.modificationDate) { _, _ in
            reloadPreview()
        }
        .onAppear {
            reloadPreview()
        }
        .onDisappear {
            loadTask?.cancel()
            folderSizeTask?.cancel()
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
        if PreviewSafetyPolicy.canAutoBrowseArchive(for: item), let url = item.url {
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
                            .font(FiloFont.title)
                            .foregroundStyle(FiloTheme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(containerSubtitle(item: item))
                            .font(FiloFont.caption)
                            .foregroundStyle(FiloTheme.textSecondary)
                    }
                    Spacer(minLength: 0)
                }

                FiloCluster(spacing: 6) {
                    HStack(spacing: 6) {
                        Button {
                            actions.openItems([item])
                        } label: {
                            Label(item.isBrowseableArchive ? "浏览" : "进入", systemImage: item.isBrowseableArchive ? "doc.zipper" : "arrow.right.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton(prominent: true)

                        Button {
                            actions.openInNewTab(rootLocation)
                        } label: {
                            Label("新标签", systemImage: "plus.square.on.square")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton()

                        if let url = item.url {
                            Menu {
                                Button("分析磁盘占用…", systemImage: "chart.pie") { actions.openDiskAnalysis(url) }
                                Divider()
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

            if case .archiveSummary(_, let otaPayload?) = loadedContent, let zipURL = item.url {
                HStack(spacing: 8) {
                    Image(systemName: "cpu")
                        .font(FiloFont.label)
                        .foregroundStyle(FiloTheme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Android OTA · \(otaPayload.partitions.count) 个分区")
                            .font(FiloFont.label)
                            .foregroundStyle(FiloTheme.textPrimary)
                        Text("解包总计 \(FileFormatting.formatUnsignedSize(otaPayload.totalExtractedSize))")
                            .font(FiloFont.caption)
                            .foregroundStyle(FiloTheme.textSecondary)
                    }
                    Spacer(minLength: 4)
                    Button("解析 Payload…") {
                        actions.openPayloadParser(zipURL)
                    }
                    .controlSize(.small)
                    .filoButton(prominent: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .filoCard(
                    cornerRadius: FiloTheme.radiusControl,
                    fill: FiloTheme.accentSoft,
                    stroke: FiloTheme.accentBorder
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            Rectangle()
                .fill(FiloTheme.hairline)
                .frame(height: 1)

            // Interactive embedded child browser occupying remaining card height seamlessly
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
        }
    }

    private func containerSubtitle(item: FileItem) -> String {
        if case .archiveSummary(let summary, _) = loadedContent {
            var text = "\(summary.fileCount) 个文件 · \(summary.directoryCount) 个文件夹"
            if summary.hasEncryptedEntries {
                text += " · 含加密"
            }
            return text
        }
        if item.isNavigableFolder, let url = item.url {
            let snap = activeFolderSize ?? tab.folderSizes[url.standardizedFileURL.path]
            if let snap {
                let formatted = FileFormatting.formatSize(snap.sizeBytes)
                if snap.isPartial {
                    return "统计中 \(formatted)… · \(snap.fileCount) 个文件"
                }
                return "\(formatted) · \(snap.fileCount) 个文件，\(snap.folderCount) 个子文件夹"
            }
            return "正在统计文件夹体积…"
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
                        .background(FiloTheme.surfaceSubtle)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    // Title & key metric
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 6) {
                            Text(item.displayName)
                                .font(FiloFont.title)
                                .foregroundStyle(FiloTheme.textPrimary)
                                .textSelection(.enabled)
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            if item.isArchiveEntry {
                                Text("ZIP 内")
                                    .font(FiloFont.label)
                                    .foregroundStyle(FiloTheme.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(FiloTheme.accentSoft))
                            }
                        }

                        let displaySizeText: String = {
                            if item.isDirectory, let url = item.url {
                                if let snap = activeFolderSize ?? tab.folderSizes[url.standardizedFileURL.path] {
                                    let formatted = FileFormatting.formatSize(snap.sizeBytes)
                                    return snap.isPartial ? "\(formatted)…" : formatted
                                }
                                return "计算中…"
                            }
                            return FileFormatting.formatSize(item.fileSize)
                        }()

                        FiloMetric(
                            value: displaySizeText,
                            label: item.kindDescription,
                            compact: true
                        )
                    }

                    // Primary Action Buttons
                    actionButtonsRow(for: item)

                    Rectangle()
                        .fill(FiloTheme.hairline)
                        .frame(height: 1)
                        .padding(.vertical, 2)

                    // Info Metadata (directly inside the single unified inspector card)
                    VStack(alignment: .leading, spacing: 8) {
                        FiloSectionLabel(title: "信息")

                        metadataRow("创建时间", FileFormatting.formatDate(item.creationDate))
                        metadataRow("修改时间", FileFormatting.formatDate(item.modificationDate))
                        metadataRow("位置", item.parentPath)

                        if case .image(_, let dimensions) = loadedContent {
                            metadataRow("尺寸", dimensions)
                        }
                        if case .pdf(_, let count) = loadedContent {
                            metadataRow("页数", "\(count) 页")
                        }
                        if case .archiveSummary(let summary, _) = loadedContent {
                            metadataRow("包含内容", "\(summary.fileCount) 个文件，\(summary.directoryCount) 个文件夹")
                            metadataRow("解压后", FileFormatting.formatUnsignedSize(summary.totalUncompressedSize))
                        } else if case .payloadSummary(let manifest, _) = loadedContent {
                            metadataRow("分区数量", "\(manifest.partitions.count) 个" + (manifest.isIncremental ? "（含增量）" : ""))
                            metadataRow("解包总大小", FileFormatting.formatUnsignedSize(manifest.totalExtractedSize))
                            metadataRow("块大小", FileFormatting.formatUnsignedSize(manifest.blockSize))
                            if let patch = manifest.securityPatchLevel {
                                metadataRow("安全补丁", patch)
                            }
                        } else if let info = item.archiveInfo, !item.isDirectory {
                            metadataRow("压缩后", FileFormatting.formatUnsignedSize(info.compressedSize))
                        }

                        if item.url != nil {
                            HStack(spacing: 6) {
                                Text("标签")
                                    .font(FiloFont.caption)
                                    .foregroundStyle(FiloTheme.textSecondary)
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
                                                    Circle().strokeBorder(active ? FiloTheme.textSecondary : FiloTheme.hairlineStrong, lineWidth: active ? 1.5 : 0.5)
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
                .padding(16)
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
                .background(FiloTheme.surfaceSubtle)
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
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.textSecondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(FiloTheme.surfaceSubtle)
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

        case .archiveSummary(let summary, let otaPayload):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(nsImage: item.icon(size: 40))
                        .resizable()
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(summary.fileCount) 个文件 · \(summary.directoryCount) 个文件夹")
                            .font(FiloFont.label)
                            .foregroundStyle(FiloTheme.textPrimary)
                        Text("压缩率 \(compressionRatioText(summary))")
                            .font(FiloFont.caption)
                            .foregroundStyle(FiloTheme.textSecondary)
                    }
                    Spacer()
                }

                if summary.hasEncryptedEntries {
                    Label("包含加密条目", systemImage: "lock.fill")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.statusFailed)
                }

                if let otaPayload {
                    Label("检测到 Android OTA Payload（\(otaPayload.partitions.count) 个分区）", systemImage: "cpu")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.accent)
                }

                Divider()

                VStack(alignment: .leading, spacing: 3) {
                    ForEach(summary.previewNames.prefix(6), id: \.self) { name in
                        HStack(spacing: 5) {
                            Image(systemName: "doc")
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.textTertiary)
                            Text(name)
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                Spacer(minLength: 4)

                if let url = item.url {
                    HStack(spacing: 8) {
                        if otaPayload != nil {
                            Button("解析 Payload…") {
                                actions.openPayloadParser(url)
                            }
                            .controlSize(.small)
                            .filoButton(prominent: true)
                        } else {
                            Button("在标签页中浏览") {
                                actions.openInNewTab(.archive(archiveURL: url, innerPath: ""))
                            }
                            .controlSize(.small)
                            .filoButton(prominent: true)
                        }

                        Button("就地进入") {
                            actions.openItems([item])
                        }
                        .controlSize(.small)
                        .filoButton()
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        case .dmgPreview:
            VStack(spacing: 10) {
                Image(systemName: "externaldrive")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(FiloTheme.accent)
                Text("DMG 磁盘映像")
                    .font(FiloFont.title)
                    .foregroundStyle(FiloTheme.textPrimary)
                Text("点击挂载并只读浏览内部文件，退出 Filo 时自动卸载")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 220)
                Button {
                    actions.openItems([item])
                } label: {
                    Label("挂载并浏览", systemImage: "externaldrive.badge.plus")
                }
                .controlSize(.small)
                .filoButton(prominent: true)
            }
            .padding(16)

        case .safeSummary(let title, let detail, let allocatedBytes, let logicalBytes):
            VStack(spacing: 10) {
                Image(nsImage: item.icon(size: 56))
                    .resizable()
                    .frame(width: 56, height: 56)
                Text(title)
                    .font(FiloFont.title)
                    .foregroundStyle(FiloTheme.textPrimary)
                if let alloc = allocatedBytes, let logical = logicalBytes, logical > 0, abs(alloc - logical) > 1_048_576 {
                    Text("磁盘实际占用 \(FileFormatting.formatSize(alloc)) · 逻辑大小 \(FileFormatting.formatSize(logical))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(FiloTheme.accent)
                        .multilineTextAlignment(.center)
                }
                Text(detail)
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 240)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .payloadSummary(let manifest, let sourceURL):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "cpu")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(FiloTheme.accent)
                        .frame(width: 38, height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(FiloTheme.accent.opacity(0.14))
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Android OTA Payload (v\(manifest.version))")
                            .font(FiloFont.label)
                            .foregroundStyle(FiloTheme.textPrimary)
                        Text("\(manifest.partitions.count) 个分区 · 总计 \(FileFormatting.formatUnsignedSize(manifest.totalExtractedSize))")
                            .font(FiloFont.caption)
                            .foregroundStyle(FiloTheme.textSecondary)
                    }
                    Spacer()
                }

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(manifest.partitions.prefix(24)) { part in
                            HStack(spacing: 6) {
                                Text("\(part.name).img")
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                                if let tag = part.compressionTags.first {
                                    Text(part.isIncrementalOnly ? "增量" : tag)
                                        .font(FiloFont.label)
                                        .foregroundStyle(part.isIncrementalOnly ? FiloTheme.textSecondary : FiloTheme.accent)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 0.5)
                                        .background(
                                            Capsule().fill(part.isIncrementalOnly ? FiloTheme.statusIdleSoft : FiloTheme.accentSoft)
                                        )
                                }
                                Spacer(minLength: 4)
                                Text(FileFormatting.formatUnsignedSize(part.size))
                                    .font(FiloFont.caption)
                                    .foregroundStyle(FiloTheme.textSecondary)
                                    .monospacedDigit()
                            }
                        }
                        if manifest.partitions.count > 24 {
                            Text("以及另外 \(manifest.partitions.count - 24) 个分区…")
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.textSecondary)
                        }
                    }
                }

                Button {
                    actions.openPayloadParser(sourceURL)
                } label: {
                    Label("解析并提取镜像…", systemImage: "cpu")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .filoButton(prominent: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        case .folderSummary(let count, let sampleNames):
            VStack(spacing: 10) {
                Image(nsImage: item.icon(size: 64))
                    .resizable()
                    .frame(width: 64, height: 64)
                Text("\(count) 个项目")
                    .font(FiloFont.label)
                    .foregroundStyle(FiloTheme.textSecondary)
                if !sampleNames.isEmpty {
                    VStack(alignment: .leading, spacing: 2.5) {
                        ForEach(sampleNames.prefix(5), id: \.self) { name in
                            Text("• \(name)")
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.textSecondary)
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
                    .foregroundStyle(FiloTheme.statusFailed)
                Text("此压缩包条目已加密")
                    .font(FiloFont.label)
                    .foregroundStyle(FiloTheme.textPrimary)
                Text("当前版本暂不支持预览加密内容")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
            }
            .padding(16)

        case .error(let message):
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28))
                    .foregroundStyle(FiloTheme.statusFailed)
                Text(message)
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func actionButtonsRow(for item: FileItem) -> some View {
        FiloCluster(spacing: 6) {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    if case .payloadSummary(_, let sourceURL) = loadedContent {
                        Button {
                            actions.openPayloadParser(sourceURL)
                        } label: {
                            Label("解析 Payload", systemImage: "cpu")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton(prominent: true)
                    } else {
                        Button {
                            actions.openItems([item])
                        } label: {
                            Label(item.isDmg ? "挂载浏览" : (item.isBrowseableArchive ? "浏览" : "打开"), systemImage: item.isDmg ? "externaldrive" : (item.isBrowseableArchive ? "doc.zipper" : "arrow.up.forward.app"))
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton(prominent: true)
                    }

                    if item.url != nil {
                        Button {
                            actions.copyItems([item])
                        } label: {
                            Label("拷贝", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton()
                    } else if !item.isDirectory && !item.isEncryptedArchiveEntry {
                        Button {
                            actions.extractArchiveEntry(item)
                        } label: {
                            Label("导出", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton()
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
                        .filoButton()

                        Button(role: .destructive) {
                            actions.trashItems([item])
                        } label: {
                            Label("废纸篓", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton()
                    } else {
                        Button {
                            actions.quickLook([item])
                        } label: {
                            Label("快速查看", systemImage: "eye")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton()

                        Button {
                            actions.copyPath([item])
                        } label: {
                            Label("拷贝路径", systemImage: "link")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton()
                    }
                }

                if item.url != nil {
                    HStack(spacing: 6) {
                        Button {
                            actions.copyToDestination([item])
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "folder.badge.plus")
                                Text("复制到…")
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton()

                        Button {
                            actions.shareItems([item], NSApp.keyWindow?.contentView)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "square.and.arrow.up")
                                Text("分享")
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton()

                        Button {
                            actions.addToTransit([item])
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "tray.and.arrow.down")
                                Text("暂存")
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .filoButton()
                    }
                }
            }
        }
    }

    private func multiSelectionPreview(_ items: [FileItem]) -> some View {
        var totalSize: Int64 = 0
        var hasUnsizedFolders = false
        for item in items {
            if let fileSize = item.fileSize {
                totalSize += fileSize
            } else if item.isDirectory, let url = item.url {
                let path = url.standardizedFileURL.path
                if let snap = tab.folderSizes[path] ?? FolderSizeService.shared.cachedSize(forPath: path) {
                    totalSize += snap.sizeBytes
                    if snap.isPartial { hasUnsizedFolders = true }
                } else {
                    hasUnsizedFolders = true
                }
            }
        }
        let metricText = hasUnsizedFolders
            ? "\(FileFormatting.formatSize(totalSize))+"
            : FileFormatting.formatSize(totalSize)
        return VStack(spacing: 14) {
            Spacer()
            ZStack {
                ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { idx, item in
                    Image(nsImage: item.icon(size: 56))
                        .resizable()
                        .frame(width: 56, height: 56)
                        .offset(x: CGFloat(idx - 1) * 14, y: CGFloat(idx - 1) * -6)
                }
            }
            .frame(height: 80)

            FiloMetric(
                value: metricText,
                label: "总大小 · 已选中 \(items.count) 个项目"
            )

            HStack(spacing: 8) {
                Button("快速查看") {
                    actions.quickLook(items)
                }
                .controlSize(.small)
                .filoButton(prominent: true)
                if items.allSatisfy({ $0.url != nil }) {
                    Button("拷贝") {
                        actions.copyItems(items)
                    }
                    .controlSize(.small)
                    .filoButton()
                    Button("废纸篓", role: .destructive) {
                        actions.trashItems(items)
                    }
                    .controlSize(.small)
                    .filoButton()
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
                .foregroundStyle(FiloTheme.textTertiary)
            Text(currentLocation.displayName)
                .font(FiloFont.title)
                .foregroundStyle(FiloTheme.textPrimary)
            Text("选择文件即可在此预览\n按空格键可使用系统快速查看")
                .font(FiloFont.caption)
                .foregroundStyle(FiloTheme.textSecondary)
                .multilineTextAlignment(.center)
            if let dirURL = currentLocation.directoryURL {
                Button {
                    actions.openDiskAnalysis(dirURL)
                } label: {
                    Label("分析当前目录空间", systemImage: "chart.pie")
                }
                .controlSize(.small)
                .filoButton()
                .padding(.top, 4)
            }
            Spacer()
        }
        .padding(20)
    }

    private func metadataRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(title)
                .font(FiloFont.caption)
                .foregroundStyle(FiloTheme.textSecondary)
                .frame(width: 58, alignment: .leading)
            Text(value)
                .font(FiloFont.caption)
                .foregroundStyle(FiloTheme.textPrimary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func compressionRatioText(_ summary: ArchiveSummary) -> String {
        guard summary.totalUncompressedSize > 0 else { return "—" }
        let ratio = (1.0 - Double(summary.totalCompressedSize) / Double(summary.totalUncompressedSize)) * 100
        return String(format: "%.0f%%", max(0, ratio))
    }

    private func reloadPreview() {
        loadTask?.cancel()
        loadTask = nil
        folderSizeTask?.cancel()
        folderSizeTask = nil
        activeFolderSize = nil
        if showMarkdownSource {
            showMarkdownSource = false
        }
        guard let item = activeItem else { return }

        if item.isDirectory, let url = item.url {
            let path = url.standardizedFileURL.path
            if let existing = tab.folderSizes[path] ?? FolderSizeService.shared.cachedSize(forPath: path), !existing.isPartial {
                activeFolderSize = existing
            } else {
                folderSizeTask = FolderSizeService.shared.calculatePriority(
                    url: url,
                    scopeManager: SecurityScopeManager.shared
                ) { snapshot in
                    guard activeItem?.id == item.id else { return }
                    activeFolderSize = snapshot
                }
            }
        }

        if inspectableContainerLocation(for: item) != nil {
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
                let children = (try? ArchiveBackendManager.shared.listDirectory(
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

        if item.isDmg {
            return .dmgPreview
        }

        if item.isPayloadFileOnDisk() {
            return await Task.detached(priority: .userInitiated) {
                do {
                    let manifest = try PayloadParser.inspect(url: url)
                    return .payloadSummary(manifest, sourceURL: url)
                } catch {
                    return .error(error.localizedDescription)
                }
            }.value
        }

        if item.isBrowseableArchive {
            if PreviewSafetyPolicy.canAutoBrowseArchive(for: item) {
                return await Task.detached(priority: .userInitiated) {
                    do {
                        let summary = try ArchiveBackendManager.shared.summary(from: url)
                        var otaPayload: PayloadManifest?
                        if item.isBrowseableZip && PayloadParser.findPayloadEntryInZip(archiveURL: url) != nil {
                            otaPayload = try? PayloadParser.inspect(url: url)
                        }
                        return .archiveSummary(summary, otaPayload: otaPayload)
                    } catch {
                        return .error(error.localizedDescription)
                    }
                }.value
            } else {
                let sizes = PreviewSafetyPolicy.allocatedAndLogicalSize(for: url)
                let hasValidMagic = ArchiveFormatRegistry.shared.detectMagicFormat(at: url) != nil
                return .safeSummary(
                    title: hasValidMagic ? "大型磁盘文件系统镜像" : "原始 / 虚拟磁盘镜像",
                    detail: hasValidMagic
                        ? "镜像体积超过 512 MB 自动预览上限，已跳过自动展开；如需浏览请右键选择「在 Filo 中浏览镜像」"
                        : "该镜像不包含可直接展开的文件系统目录结构（如虚拟机交换文件或裸磁盘镜像），无法直接预览内部内容",
                    allocatedBytes: sizes?.allocated,
                    logicalBytes: sizes?.logical
                )
            }
        }

        // Guard against VM disk images & non-camera `.raw` files (e.g. OrbStack 460 GB data.img.raw)
        // BEFORE checking UTType.image / QuickLook, since macOS maps `.raw` to Panasonic Camera RAW.
        if PreviewSafetyPolicy.isDiskOrRawImageFile(fileName: item.name, fileSize: item.fileSize, url: url) {
            let sizes = PreviewSafetyPolicy.allocatedAndLogicalSize(for: url)
            return .safeSummary(
                title: "磁盘 / 原始镜像文件",
                detail: "为避免系统图像解码器与 QuickLook 读取大镜像导致卡死，已跳过自动预览",
                allocatedBytes: sizes?.allocated,
                logicalBytes: sizes?.logical
            )
        }

        let ut = item.contentType
        if item.pathExtension == "html" || item.pathExtension == "htm" || item.pathExtension == "svg" {
            let isSVG = item.pathExtension == "svg"
            return await Task.detached(priority: .userInitiated) {
                do {
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let data = (try handle.read(upToCount: maxTextBytes * 2)) ?? Data()
                    let markup = decodeText(data)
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
            guard PreviewSafetyPolicy.canDecodeAsImage(for: item) else {
                let sizes = PreviewSafetyPolicy.allocatedAndLogicalSize(for: url)
                return .safeSummary(
                    title: "大型图像文件",
                    detail: "图像体积超过 80 MB 安全预览上限，已跳过直接内存解码以保持流畅",
                    allocatedBytes: sizes?.allocated,
                    logicalBytes: sizes?.logical
                )
            }
            return await Task.detached(priority: .userInitiated) {
                guard let (image, dims) = decodeSafePreviewImage(url: url, fileSize: item.fileSize) else {
                    return .error("无法解码图片")
                }
                return .image(image, dimensions: dims)
            }.value
        }

        if ut?.conforms(to: .pdf) == true || item.pathExtension == "pdf" {
            guard PreviewSafetyPolicy.canLoadPDF(fileSize: item.fileSize, url: url) else {
                let sizes = PreviewSafetyPolicy.allocatedAndLogicalSize(for: url)
                return .safeSummary(
                    title: "大型 PDF 文档",
                    detail: "文档体积超过 200 MB，已跳过侧栏自动加载，可双击使用系统应用打开",
                    allocatedBytes: sizes?.allocated,
                    logicalBytes: sizes?.logical
                )
            }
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

        if !PreviewSafetyPolicy.canUseQuickLook(for: item) {
            let sizes = PreviewSafetyPolicy.allocatedAndLogicalSize(for: url)
            return .safeSummary(
                title: item.kindDescription,
                detail: "文件体积较大，已跳过系统 QuickLook 自动解析以保持系统流畅",
                allocatedBytes: sizes?.allocated,
                logicalBytes: sizes?.logical
            )
        }

        if officeAndRichExtensions.contains(item.pathExtension) || !item.isPackage {
            return .quickLookView(url)
        }

        if PreviewSafetyPolicy.canGenerateThumbnail(for: item) {
            let req = QLThumbnailGenerator.Request(
                fileAt: url,
                size: CGSize(width: 480, height: 480),
                scale: 2.0,
                representationTypes: .all
            )
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) {
                return .thumbnail(rep.nsImage)
            }
        }
        return .thumbnail(item.icon(size: 128))
    }

    /// Decodes preview images via ImageIO with bounded thumbnailing so large high-MP photos don't spike RAM.
    private static func decodeSafePreviewImage(url: URL, fileSize: Int64?) -> (NSImage, String)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pw = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let ph = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let dims = (pw > 0 && ph > 0) ? "\(pw) × \(ph) 像素" : ""

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            return (nsImage, dims)
        }
        if (fileSize ?? 0) <= 16 * 1024 * 1024, let fallback = NSImage(contentsOf: url) {
            let rep = fallback.representations.first
            let fallbackDims = dims.isEmpty ? (rep.map { "\($0.pixelsWide) × \($0.pixelsHigh) 像素" } ?? "") : dims
            return (fallback, fallbackDims)
        }
        return nil
    }

    private static func loadArchiveEntry(item: FileItem, archiveURL: URL, innerPath: String) async -> LoadedPreviewContent {
        if item.isPayloadBinName {
            return await Task.detached(priority: .userInitiated) {
                do {
                    let manifest = try PayloadParser.inspect(url: archiveURL)
                    return .payloadSummary(manifest, sourceURL: archiveURL)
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
                    let data = try ArchiveBackendManager.shared.readEntryData(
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
                    let data = try ArchiveBackendManager.shared.readEntryData(archiveURL: archiveURL, innerPath: innerPath)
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
                    let data = try ArchiveBackendManager.shared.readEntryData(archiveURL: archiveURL, innerPath: innerPath)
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
                    let data = try ArchiveBackendManager.shared.readEntryData(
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
                .font(FiloFont.label)
                .padding(.top, 4)
        } else if line.hasPrefix("## ") {
            Text(inlineMarkdown(String(line.dropFirst(3))))
                .font(FiloFont.title)
                .padding(.top, 6)
        } else if line.hasPrefix("# ") {
            Text(inlineMarkdown(String(line.dropFirst(2))))
                .font(.system(size: 15, weight: .bold))
                .padding(.top, 4)
        } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 5) {
                Text("•")
                    .foregroundStyle(FiloTheme.textSecondary)
                Text(inlineMarkdown(String(line.dropFirst(2))))
                    .font(FiloFont.caption)
            }
        } else if line.hasPrefix("> ") {
            HStack(spacing: 6) {
                Rectangle()
                    .fill(FiloTheme.accent.opacity(0.55))
                    .frame(width: 2.5)
                Text(inlineMarkdown(String(line.dropFirst(2))))
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
            }
        } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
            Spacer().frame(height: 2)
        } else {
            Text(inlineMarkdown(line))
                .font(FiloFont.caption)
                .textSelection(.enabled)
        }
    }

    private func inlineMarkdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}

private struct InspectorCardChromeModifier: ViewModifier {
    let isDuoGit: Bool

    func body(content: Content) -> some View {
        if isDuoGit {
            content
                .background(FiloTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: FiloTheme.radiusCard, style: .continuous))
                .filoCard(cornerRadius: FiloTheme.radiusCard)
        } else {
            content
        }
    }
}
