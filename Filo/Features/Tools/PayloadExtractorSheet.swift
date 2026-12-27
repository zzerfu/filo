import AppKit
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

struct PayloadExtractorSheet: View {
    let initialURL: URL?
    let onOpenOutputDirectory: (URL) -> Void
    let onCompleted: (String) -> Void
    let onClose: () -> Void

    @State private var sourceURL: URL?
    @State private var manifest: PayloadManifest?
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var isDropTargeted = false

    @State private var searchText = ""
    @State private var selectedPartitions: Set<String> = []
    @State private var outputDirectory: URL?
    @State private var verifyHash = true

    @State private var isExtracting = false
    @State private var progress: PayloadExtractionProgress?
    @State private var extractError: String?
    @State private var extractionResult: PayloadExtractionResult?

    @State private var inspectTask: Task<Void, Never>?
    @State private var extractionTask: Task<Void, Never>?

    init(
        initialURL: URL?,
        onOpenOutputDirectory: @escaping (URL) -> Void,
        onCompleted: @escaping (String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.initialURL = initialURL
        self.onOpenOutputDirectory = onOpenOutputDirectory
        self.onCompleted = onCompleted
        self.onClose = onClose
        self._sourceURL = State(initialValue: initialURL)
    }

    private var filteredPartitions: [PayloadPartition] {
        guard let manifest else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return manifest.partitions }
        return manifest.partitions.filter { $0.name.lowercased().contains(query) }
    }

    private var selectedExtractableNames: [String] {
        guard let manifest else { return [] }
        return manifest.partitions
            .filter { !$0.isIncrementalOnly && selectedPartitions.contains($0.name) }
            .map(\.name)
    }

    private var selectedTotalSize: UInt64 {
        guard let manifest else { return 0 }
        let names = Set(selectedExtractableNames)
        return manifest.partitions
            .filter { names.contains($0.name) }
            .reduce(0) { $0 &+ $1.size }
    }

    private var canExtractSelected: Bool {
        manifest != nil && outputDirectory != nil && !selectedExtractableNames.isEmpty && !isExtracting
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            Group {
                if sourceURL == nil {
                    emptyDropState
                } else if isLoading {
                    loadingState
                } else if let loadError {
                    errorState(loadError)
                } else if let manifest {
                    manifestContent(manifest)
                } else {
                    emptyDropState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(width: 680, height: 570)
        .background(FiloTheme.canvas)
        .onAppear {
            if let initialURL {
                loadPayload(from: initialURL)
            }
        }
        .onDisappear {
            inspectTask?.cancel()
            extractionTask?.cancel()
        }
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "cpu")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(FiloTheme.accent)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(FiloTheme.accent.opacity(0.14))
                )

            VStack(alignment: .leading, spacing: 1.5) {
                Text("Android OTA Payload 解析器")
                    .font(FiloFont.title)
                if let manifest {
                    Text(manifest.source.sourceLabel)
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if let sourceURL {
                    Text(sourceURL.path)
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("选择或拖入 payload.bin / 未压缩的 OTA .zip")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
            }

            Spacer()

            Button("选择文件…") {
                chooseSourceFile()
            }
            .controlSize(.small)
            .disabled(isExtracting)
            .filoButton()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if isExtracting {
                Button("取消提取") {
                    extractionTask?.cancel()
                }
                .controlSize(.regular)
                .filoButton()
            }

            if manifest != nil, !isLoading, loadError == nil {
                Text(selectedExtractableNames.isEmpty
                     ? "未选择分区"
                     : "已选 \(selectedExtractableNames.count) 个分区 · \(FileFormatting.formatUnsignedSize(selectedTotalSize))")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .monospacedDigit()
            }

            Spacer()

            Button("关闭") {
                extractionTask?.cancel()
                onClose()
            }
            .keyboardShortcut(.cancelAction)
            .filoButton()

            Button("提取所选镜像") {
                startExtraction(partitionNames: selectedExtractableNames)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!canExtractSelected)
            .filoButton(prominent: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - States

    private var emptyDropState: some View {
        VStack(spacing: 14) {
            Image(systemName: "shippingbox.and.arrow.backward")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(isDropTargeted ? FiloTheme.accent : .secondary)

            VStack(spacing: 4) {
                Text("拖入 payload.bin 或 Android OTA .zip")
                    .font(FiloFont.title)
                Text("支持直接从 STORED（仅存储）的 OTA ZIP 中零拷贝读取分区并提取镜像（RAW / BZ2 / XZ / ZSTD / ZERO）")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }

            Button("选择 payload.bin 或 OTA .zip…") {
                chooseSourceFile()
            }
            .filoButton(prominent: true)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? FiloTheme.accent : DesignTokens.hairline.opacity(0.6),
                    style: StrokeStyle(lineWidth: isDropTargeted ? 1.8 : 1.0, dash: [6, 4])
                )
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(isDropTargeted ? FiloTheme.accent.opacity(0.08) : FiloTheme.surfaceSubtle)
                )
        )
        .padding(20)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private var loadingState: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.regular)
            Text("正在解析 Payload 清单…")
                .font(FiloFont.body)
                .foregroundStyle(FiloTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(FiloTheme.statusFailed)
            Text("无法解析此文件")
                .font(FiloFont.title)
            Text(message)
                .font(FiloFont.body)
                .foregroundStyle(FiloTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Button("重新选择文件…") {
                    chooseSourceFile()
                }
                .filoButton(prominent: true)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Manifest Content

    private func manifestContent(_ manifest: PayloadManifest) -> some View {
        VStack(spacing: 10) {
            // Metadata strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    metaBadge("格式 v\(manifest.version)", tint: FiloTheme.accent)
                    metaBadge("块大小 \(FileFormatting.formatUnsignedSize(manifest.blockSize))", tint: .secondary)
                    metaBadge(
                        manifest.isIncremental ? "增量 OTA" : "完整 OTA",
                        tint: manifest.isIncremental ? FiloTheme.statusIdle : FiloTheme.statusGood
                    )
                    if let patch = manifest.securityPatchLevel {
                        metaBadge("安全补丁 \(patch)", tint: .secondary)
                    }
                    if manifest.isPartialUpdate {
                        metaBadge("局部更新", tint: FiloTheme.statusIdle)
                    }
                    metaBadge(
                        "共 \(manifest.partitions.count) 个分区 · 总计 \(FileFormatting.formatUnsignedSize(manifest.totalExtractedSize))",
                        tint: .secondary
                    )
                }
                .padding(.horizontal, 16)
            }
            .padding(.top, 10)

            // Filter & quick-selection controls
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                    TextField("筛选分区名称…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(FiloFont.body)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(FiloTheme.surfaceSubtle)
                )
                .frame(maxWidth: 230)

                Spacer()

                Button("常用引导镜像") {
                    selectedPartitions = Set(
                        manifest.extractablePartitions
                            .filter { PayloadParser.commonBootPartitionNames.contains($0.name.lowercased()) }
                            .map(\.name)
                    )
                }
                .controlSize(.small)
                .disabled(isExtracting)
                .filoButton()

                Button("全选可提取") {
                    selectedPartitions = Set(manifest.extractablePartitions.map(\.name))
                }
                .controlSize(.small)
                .disabled(isExtracting)
                .filoButton()

                Button("清空") {
                    selectedPartitions.removeAll()
                }
                .controlSize(.small)
                .disabled(isExtracting || selectedPartitions.isEmpty)
                .filoButton()
            }
            .padding(.horizontal, 16)

            // Partition list
            ScrollView {
                LazyVStack(spacing: 4) {
                    if filteredPartitions.isEmpty {
                        Text("没有匹配的分区")
                            .font(FiloFont.body)
                            .foregroundStyle(FiloTheme.textSecondary)
                            .padding(.vertical, 36)
                    } else {
                        ForEach(filteredPartitions) { partition in
                            partitionRow(partition)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .filoCard(cornerRadius: FiloTheme.radiusCard)
            .padding(.horizontal, 16)

            // Output directory & verification options
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("输出目录")
                        .font(FiloFont.label)
                        .foregroundStyle(FiloTheme.textSecondary)
                    Text(outputDirectory?.path ?? "未选择")
                        .font(FiloFont.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("更改…") {
                        chooseOutputDirectory()
                    }
                    .controlSize(.small)
                    .disabled(isExtracting)
                    .filoButton()
                }

                Toggle("校验 SHA-256 哈希（推荐，防止镜像损坏）", isOn: $verifyHash)
                    .font(FiloFont.caption)
                    .disabled(isExtracting)
            }
            .padding(10)
            .filoCard(cornerRadius: FiloTheme.radiusCard)
            .padding(.horizontal, 16)

            // Progress / Error / Completion banners
            if isExtracting, let progress {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(progress.stage)
                            .font(FiloFont.label)
                            .lineLimit(1)
                        Spacer()
                        Text("已完成 \(progress.completedPartitions) / \(progress.totalPartitions)")
                            .font(FiloFont.caption)
                            .foregroundStyle(FiloTheme.textSecondary)
                            .monospacedDigit()
                    }
                    ProgressView(
                        value: progress.overallTotalBytes > 0 ? Double(progress.overallBytes) : 0,
                        total: progress.overallTotalBytes > 0 ? Double(progress.overallTotalBytes) : 1
                    )
                    .progressViewStyle(.linear)
                }
                .padding(.horizontal, 16)
            } else if let extractError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(FiloTheme.statusFailed)
                    Text(extractError)
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textPrimary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer()
                }
                .padding(.horizontal, 16)
            } else if let result = extractionResult {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("已提取 \(result.extractedFiles.count) 个镜像" + (result.verifiedCount > 0 ? "（\(result.verifiedCount) 个已通过 SHA-256 校验）" : ""))
                        .font(FiloFont.label)
                    Spacer()
                    Button("在 Filo 中打开") {
                        onOpenOutputDirectory(result.outputDirectory)
                        onClose()
                    }
                    .controlSize(.small)
                    .filoButton(prominent: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.green.opacity(0.10))
                )
                .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 10)
    }

    private func partitionRow(_ partition: PayloadPartition) -> some View {
        let isSelected = selectedPartitions.contains(partition.name)

        return HStack(spacing: 8) {
            Toggle("", isOn: Binding(
                get: { isSelected && !partition.isIncrementalOnly },
                set: { checked in
                    guard !partition.isIncrementalOnly else { return }
                    if checked {
                        selectedPartitions.insert(partition.name)
                    } else {
                        selectedPartitions.remove(partition.name)
                    }
                }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(partition.isIncrementalOnly || isExtracting)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(partition.name).img")
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(partition.isIncrementalOnly ? .secondary : .primary)
                        .lineLimit(1)

                    if partition.isIncrementalOnly {
                        tagPill("增量补丁", color: FiloTheme.statusIdle)
                    } else {
                        ForEach(partition.compressionTags.prefix(3), id: \.self) { tag in
                            tagPill(tag, color: tagColor(for: tag))
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text("\(partition.operations.count) 个操作")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)

                    if !partition.sha256Hex.isEmpty {
                        HStack(spacing: 3) {
                            Text("SHA-256: \(partition.sha256Hex.prefix(12))…")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(FiloTheme.textTertiary)
                            Button {
                                FileClipboard.shared.copyText(partition.sha256Hex)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(FiloFont.caption)
                                    .foregroundStyle(FiloTheme.textSecondary)
                            }
                            .buttonStyle(.plain)
                            .help("复制完整 SHA-256")
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            Text(FileFormatting.formatUnsignedSize(partition.size))
                .font(FiloFont.label)
                .foregroundStyle(FiloTheme.textSecondary)
                .monospacedDigit()

            Button("提取") {
                startExtraction(partitionNames: [partition.name])
            }
            .controlSize(.mini)
            .disabled(partition.isIncrementalOnly || isExtracting || outputDirectory == nil)
            .filoButton()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected && !partition.isIncrementalOnly
                      ? FiloTheme.accent.opacity(0.08)
                      : FiloTheme.surfaceSubtle)
        )
    }

    private func metaBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(FiloFont.label)
            .foregroundStyle(tint == .secondary ? .secondary : tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(tint == .secondary ? FiloTheme.surfaceSubtle : tint.opacity(0.14))
            )
            .lineLimit(1)
    }

    private func tagPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(FiloFont.label)
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.14)))
    }

    private func tagColor(for tag: String) -> Color {
        switch tag {
        case "XZ": return FiloTheme.accent
        case "ZSTD": return FiloTheme.accent
        case "BZ2": return FiloTheme.accent
        case "RAW": return FiloTheme.statusGood
        case "ZERO", "DISCARD": return FiloTheme.textTertiary
        default: return FiloTheme.statusIdle
        }
    }

    // MARK: - Actions

    private func chooseSourceFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.zip]
        if let binType = UTType(filenameExtension: "bin") {
            types.insert(binType, at: 0)
        }
        panel.allowedContentTypes = types
        panel.prompt = "解析"
        panel.message = "选择 Android OTA payload.bin 或包含未压缩 payload.bin 的 .zip 包"
        if panel.runModal() == .OK, let url = panel.url {
            loadPayload(from: url)
        }
    }

    private func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择输出目录"
        if let current = outputDirectory {
            panel.directoryURL = current.deletingLastPathComponent()
        }
        if panel.runModal() == .OK, let url = panel.url {
            outputDirectory = url.standardizedFileURL
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        loadFileURLs(from: providers) { urls in
            guard let first = urls.first else { return }
            Task { @MainActor in
                loadPayload(from: first)
            }
        }
        return !providers.isEmpty
    }

    private func loadPayload(from url: URL) {
        inspectTask?.cancel()
        extractionTask?.cancel()

        let clean = url.standardizedFileURL
        sourceURL = clean
        manifest = nil
        loadError = nil
        extractError = nil
        extractionResult = nil
        selectedPartitions.removeAll()
        isLoading = true

        let stem = ArchiveFormat.strippingArchiveExtension(from: clean.lastPathComponent)
        let rawStem = clean.deletingPathExtension().lastPathComponent
        let folderStem = stem.isEmpty ? (rawStem.isEmpty ? "payload" : rawStem) : stem
        outputDirectory = clean.deletingLastPathComponent().appendingPathComponent("\(folderStem)_payload", isDirectory: true)

        inspectTask = Task {
            let scopeToken = SecurityScopeManager.shared.beginAccess(to: [clean])
            let result = await Task.detached(priority: .userInitiated) { () -> Result<PayloadManifest, Error> in
                defer { scopeToken.endAccess() }
                do {
                    return .success(try PayloadParser.inspect(url: clean))
                } catch {
                    return .failure(error)
                }
            }.value

            guard !Task.isCancelled else { return }
            isLoading = false
            switch result {
            case .success(let parsed):
                manifest = parsed
                // Pre-select boot images by default when present (most common Android OTA extraction task).
                let bootMatches = parsed.extractablePartitions
                    .filter { PayloadParser.commonBootPartitionNames.contains($0.name.lowercased()) }
                    .map(\.name)
                if !bootMatches.isEmpty {
                    selectedPartitions = Set(bootMatches)
                }
            case .failure(let error):
                loadError = error.localizedDescription
            }
        }
    }

    private func startExtraction(partitionNames: [String]) {
        guard let manifest, let outputDir = outputDirectory, !partitionNames.isEmpty else { return }
        extractionTask?.cancel()
        extractError = nil
        extractionResult = nil
        isExtracting = true

        let shouldVerify = verifyHash
        let sourceFile = manifest.source.displayFileURL

        extractionTask = Task {
            let scopeToken = SecurityScopeManager.shared.beginAccess(to: [sourceFile, outputDir])
            let result = await Task.detached(priority: .userInitiated) { () -> Result<PayloadExtractionResult, Error> in
                defer { scopeToken.endAccess() }
                do {
                    let res = try PayloadParser.extract(
                        manifest: manifest,
                        partitionNames: partitionNames,
                        to: outputDir,
                        verifyHash: shouldVerify,
                        onProgress: { update in
                            Task { @MainActor in
                                self.progress = update
                            }
                        }
                    )
                    return .success(res)
                } catch {
                    return .failure(error)
                }
            }.value

            isExtracting = false
            progress = nil

            switch result {
            case .success(let res):
                extractionResult = res
                onCompleted("已提取 \(res.extractedFiles.count) 个分区镜像到「\(res.outputDirectory.lastPathComponent)」")
            case .failure(let error):
                if error is CancellationError {
                    extractError = "已取消提取（未完成的临时文件已清理）"
                } else {
                    extractError = error.localizedDescription
                }
            }
        }
    }
}
