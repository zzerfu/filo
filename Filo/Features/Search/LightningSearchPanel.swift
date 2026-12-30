import AppKit
import FiloCore
import PDFKit
import SwiftUI

@MainActor
final class LightningSearchPanelController: NSObject, NSWindowDelegate {
    static let shared = LightningSearchPanelController()

    private var panel: NSPanel?
    private let bubbleState = BubbleTransitionState()
    private var lastAnchor: NSPoint?
    private var isClosing = false
    var onRevealInFilo: ((URL) -> Void)?

    func toggle(from anchor: NSPoint? = nil) {
        if let panel, panel.isVisible, !isClosing {
            dismiss()
            return
        }
        show(from: anchor)
    }

    func dismiss() {
        guard let panel, panel.isVisible, !isClosing else { return }
        isClosing = true
        bubbleState.originUnitPoint = computeOriginUnitPoint(anchor: lastAnchor, panelFrame: panel.frame)
        bubbleState.collapse { [weak self, weak panel] in
            panel?.orderOut(nil)
            self?.isClosing = false
        }
    }

    func show(from anchor: NSPoint? = nil) {
        isClosing = false
        lastAnchor = anchor
        let index = LocalFileIndex.shared
        let roots = index.defaultIndexRoots(scopeManager: SecurityScopeManager.shared)
        if index.entries.isEmpty && !index.isIndexing {
            index.rebuildIndex(roots: roots)
        }

        if panel == nil {
            let p = KeyableBorderlessPanel(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isMovableByWindowBackground = true
            p.isFloatingPanel = true
            p.level = .floating
            p.hidesOnDeactivate = false
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.delegate = self

            let content = BubbleAnimatedContainer(state: bubbleState, cornerRadius: 18) { [weak self] in
                LightningSearchView(
                    index: index,
                    onDismiss: { [weak self] in self?.dismiss() },
                    onRevealInFilo: { [weak self] url in
                        self?.dismiss()
                        NSApp.activate(ignoringOtherApps: true)
                        self?.onRevealInFilo?(url)
                    }
                )
            }
            p.contentView = NSHostingView(rootView: content)
            self.panel = p
        }

        guard let panel else { return }
        let targetOrigin = computePanelOrigin(panelSize: panel.frame.size, anchor: anchor)
        panel.setFrameOrigin(targetOrigin)
        let originUnit = computeOriginUnitPoint(anchor: anchor, panelFrame: panel.frame)
        panel.makeKeyAndOrderFront(nil)
        bubbleState.expand(from: originUnit)
        NotificationCenter.default.post(name: .filoLightningSearchFocus, object: nil)
    }

    /// Positions the Lightning Search panel relative to Filo's actual browser window frame (clamped within
    /// the host screen's visible bounds), falling back to the cursor's screen only when no Filo window is visible.
    private func computePanelOrigin(panelSize: NSSize, anchor: NSPoint?) -> NSPoint {
        if let filoWindow = FiloMainWindowRegistry.activeWindow(containing: anchor) {
            let winFrame = filoWindow.frame
            let hostScreen = filoWindow.screen
                ?? NSScreen.screens.first(where: { $0.frame.intersects(winFrame) })
                ?? NSScreen.main
            let visible = hostScreen?.visibleFrame ?? winFrame

            // Center horizontally on Filo's window and sit slightly above vertical center (Spotlight feel).
            let rawX = winFrame.midX - panelSize.width / 2
            let upwardBias = min(44, max(0, (winFrame.height - panelSize.height) * 0.14))
            let rawY = winFrame.midY - panelSize.height / 2 + upwardBias

            let minX = visible.minX + 16
            let maxX = max(minX, visible.maxX - panelSize.width - 16)
            let minY = visible.minY + 16
            let maxY = max(minY, visible.maxY - panelSize.height - 16)

            return NSPoint(
                x: min(max(minX, rawX), maxX).rounded(),
                y: min(max(minY, rawY), maxY).rounded()
            )
        }

        let mouse = NSEvent.mouseLocation
        let fallbackScreen = anchor.flatMap { pt in
            NSScreen.screens.first(where: { $0.frame.contains(pt) })
        } ?? NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main

        guard let visible = fallbackScreen?.visibleFrame else {
            return NSPoint(x: 200, y: 200)
        }
        let x = visible.midX - panelSize.width / 2
        let y = min(max(visible.minY + 16, visible.maxY - panelSize.height - 110), visible.maxY - panelSize.height - 16)
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    private func computeOriginUnitPoint(anchor: NSPoint?, panelFrame: NSRect) -> UnitPoint {
        guard let anchor else { return .top }
        let clampedX = min(max(anchor.x, panelFrame.minX - 120), panelFrame.maxX)
        let nx = (clampedX - panelFrame.minX) / max(1, panelFrame.width)
        let ny = 1.0 - (anchor.y - panelFrame.minY) / max(1, panelFrame.height)
        return UnitPoint(x: min(max(-0.2, nx), 1.0), y: min(max(0.05, ny), 0.95))
    }
}

private extension Notification.Name {
    static let filoLightningSearchFocus = Notification.Name("app.filo.lightningSearchFocus")
}

private struct LightningSearchView: View {
    @ObservedObject var index: LocalFileIndex
    let onDismiss: () -> Void
    let onRevealInFilo: (URL) -> Void

    @State private var query: String = ""
    @State private var category: LightningFileCategory = .all
    @State private var searchContent: Bool = false
    @State private var hits: [LightningSearchHit] = []
    @State private var selectedHitID: String?
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    private var selectedHit: LightningSearchHit? {
        hits.first(where: { $0.id == selectedHitID }) ?? hits.first
    }

    var body: some View {
        VStack(spacing: 0) {
            // Search input header
            HStack(spacing: 10) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(FiloTheme.accent)

                TextField("闪电搜索… 支持 ext:pdf  size:>5mb  in:downloads  tag:红色  content:词", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($isFocused)
                    .onSubmit {
                        if let hit = selectedHit {
                            onRevealInFilo(hit.entry.url)
                        }
                    }
                    .onExitCommand { onDismiss() }

                if index.isIndexing {
                    ProgressView()
                        .controlSize(.small)
                }

                Toggle("搜内容", isOn: $searchContent)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help("搜索文本/代码/PDF 内部文字（纯本地处理）")

                Button {
                    let roots = index.defaultIndexRoots(scopeManager: SecurityScopeManager.shared)
                    index.rebuildIndex(roots: roots)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(FiloFont.body)
                }
                .buttonStyle(.plain)
                .help("重建本地索引（已索引 \(index.entries.count) 项）")

                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(FiloFont.title)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            // Filter category chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(LightningFileCategory.allCases) { cat in
                        let active = (cat == category)
                        Button {
                            withAnimation(DesignTokens.springJelly) {
                                category = cat
                            }
                        } label: {
                            Text(cat.title)
                                .font(.system(size: 11, weight: active ? .semibold : .regular))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(active ? FiloTheme.accent.opacity(0.22) : FiloTheme.surfaceSubtle)
                                )
                                .foregroundStyle(active ? FiloTheme.accent : .secondary)
                        }
                        .buttonStyle(FiloJellyButtonStyle())
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }

            Divider().opacity(0.45)

            // Results + Inline Preview Split
            HSplitView {
                // Left hits list
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if hits.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: query.isEmpty ? "bolt.circle" : "magnifyingglass")
                                    .font(.system(size: 28, weight: .light))
                                    .foregroundStyle(FiloTheme.textTertiary)
                                Text(query.isEmpty
                                     ? "已本地索引 \(index.entries.count) 个文件，输入关键词即时查找"
                                     : "没有匹配项")
                                    .font(FiloFont.body)
                                    .foregroundStyle(FiloTheme.textSecondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 90)
                        } else {
                            ForEach(hits) { hit in
                                hitRow(hit)
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(minWidth: 360, maxWidth: .infinity)

                // Right live preview
                previewPane
                    .frame(minWidth: 270, idealWidth: 310, maxWidth: 360)
            }

            Divider().opacity(0.45)

            HStack {
                Text("共 \(hits.count) 项匹配 · 索引总数 \(index.entries.count) · 纯本地索引不上传")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                Spacer()
                Text("回车在 Filo 新标签打开 · Esc 关闭")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textTertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: 26)
        }
        .frame(width: 760, height: 480)
        .filoPanel(cornerRadius: 18)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear {
            isFocused = true
            runSearch()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filoLightningSearchFocus)) { _ in
            isFocused = true
            runSearch()
        }
        .onChange(of: query) { _, _ in runSearch() }
        .onChange(of: category) { _, _ in runSearch() }
        .onChange(of: searchContent) { _, _ in runSearch() }
        .onChange(of: index.entries.count) { _, _ in runSearch() }
    }

    @ViewBuilder
    private func hitRow(_ hit: LightningSearchHit) -> some View {
        let isSelected = (selectedHit?.id == hit.id)
        Button {
            selectedHitID = hit.id
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: hit.entry.path))
                    .resizable()
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(hit.entry.name)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .white : .primary)
                        .lineLimit(1)

                    if let snippet = hit.snippet {
                        Text(snippet)
                            .font(FiloFont.caption)
                            .foregroundStyle(isSelected ? .white.opacity(0.85) : FiloTheme.accent)
                            .lineLimit(1)
                    } else {
                        Text((hit.entry.path as NSString).deletingLastPathComponent)
                            .font(FiloFont.caption)
                            .foregroundStyle(isSelected ? .white.opacity(0.75) : .secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Spacer()
                if !hit.entry.isDirectory {
                    Text(FileFormatting.formatSize(hit.entry.fileSize))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : FiloTheme.textTertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? FiloTheme.accent : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                onRevealInFilo(hit.entry.url)
            }
        )
    }

    @ViewBuilder
    private var previewPane: some View {
        if let hit = selectedHit {
            VStack(spacing: 10) {
                Spacer(minLength: 4)
                quickPreviewVisual(for: hit.entry)
                    .frame(maxWidth: .infinity, maxHeight: 190)

                VStack(spacing: 2) {
                    Text(hit.entry.name)
                        .font(FiloFont.title)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text("\(FileFormatting.formatSize(hit.entry.isDirectory ? nil : hit.entry.fileSize)) · \(FileFormatting.formatDate(hit.entry.modificationDate))")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                .padding(.horizontal, 8)

                Spacer(minLength: 4)

                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Button("打开") {
                            onRevealInFilo(hit.entry.url)
                        }
                        .controlSize(.small)
                        .filoButton(prominent: true)

                        Button("在访达中打开") {
                            FileOperations.revealInFinder([hit.entry.url])
                            onDismiss()
                        }
                        .controlSize(.small)
                        .filoButton()
                    }
                    HStack(spacing: 6) {
                        Button("快速查看") {
                            QuickLookController.shared.showPreview(for: [FileItem.fromDiskURL(hit.entry.url)])
                        }
                        .controlSize(.small)
                        .filoButton()

                        Button("拷贝文件") {
                            FileClipboard.shared.copy(urls: [hit.entry.url])
                        }
                        .controlSize(.small)
                        .filoButton()

                        Button("拷贝路径") {
                            FileClipboard.shared.copyText(hit.entry.path)
                        }
                        .controlSize(.small)
                        .filoButton()
                    }
                }
                .padding(.bottom, 10)
            }
            .padding(.horizontal, 10)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(FiloTheme.textTertiary)
                Text("选择结果即可预览")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func quickPreviewVisual(for entry: IndexedFileEntry) -> some View {
        if entry.category == .image,
           PreviewSafetyPolicy.canDecodeAsImage(
               url: entry.url,
               fileName: entry.name,
               fileSize: entry.fileSize,
               contentType: nil,
               maxBytes: PreviewSafetyPolicy.maxInlineSearchImageBytes
           ),
           let img = NSImage(contentsOf: entry.url) {
            Image(nsImage: img)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if entry.category == .pdf,
                  PreviewSafetyPolicy.canLoadPDF(fileSize: entry.fileSize, url: entry.url, maxBytes: 20 * 1024 * 1024),
                  let doc = PDFDocument(url: entry.url),
                  let page = doc.page(at: 0) {
            let thumb = page.thumbnail(of: CGSize(width: 240, height: 240), for: .cropBox)
            Image(nsImage: thumb)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.path))
                .resizable()
                .frame(width: 72, height: 72)
        }
    }

    private func runSearch() {
        searchTask?.cancel()
        let q = query
        let cat = category
        let content = searchContent
        let snapshot = index.entries

        if q.trimmingCharacters(in: .whitespaces).isEmpty && cat == .all {
            let recent = snapshot
                .sorted { ($0.modificationDate ?? .distantPast) > ($1.modificationDate ?? .distantPast) }
                .prefix(40)
                .map { LightningSearchHit(id: $0.id, entry: $0, snippet: nil) }
            hits = Array(recent)
            selectedHitID = hits.first?.id
            return
        }

        searchTask = Task {
            let found = await Task.detached(priority: .userInitiated) {
                LocalFileIndex.filter(
                    entries: snapshot,
                    rawQuery: q,
                    category: cat,
                    searchContent: content
                )
            }.value
            guard !Task.isCancelled else { return }
            hits = found
            if !found.contains(where: { $0.id == selectedHitID }) {
                selectedHitID = found.first?.id
            }
        }
    }
}
