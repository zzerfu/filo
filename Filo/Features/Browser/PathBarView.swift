import AppKit
import FiloCore
import SwiftUI

struct PathBarView: View {
    let location: BrowserLocation
    var theme: AppTheme = .duoGit
    let onNavigate: (BrowserLocation) -> Void
    var onBeginEditPath: (() -> Void)? = nil

    private var barHeight: CGFloat {
        theme == .liquidGlass ? DesignTokens.liquidGlassPathBarHeight : DesignTokens.pathBarHeight
    }

    var body: some View {
        let isGlass = (theme == .liquidGlass)
        HStack(spacing: 0) {
            switch location {
            case .directory(let url):
                NativePathControl(
                    url: url,
                    barHeight: barHeight,
                    onSelectURL: { selected in
                        onNavigate(.directory(selected))
                    },
                    onClickEmptyArea: {
                        onBeginEditPath?()
                    }
                )
                .padding(.leading, isGlass ? 10 : 2)
                .padding(.trailing, 4)

            case .archive:
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        if let info = location.archiveInfo {
                            Button {
                                onNavigate(.directory(info.archiveURL.deletingLastPathComponent()))
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "folder.fill")
                                        .font(FiloFont.caption)
                                        .foregroundStyle(FiloTheme.textTertiary)
                                    Text(info.archiveURL.deletingLastPathComponent().lastPathComponent)
                                        .font(FiloFont.body)
                                        .foregroundStyle(FiloTheme.textSecondary)
                                }
                            }
                            .buttonStyle(.plain)

                            ForEach(Array(location.archivePathSegments.enumerated()), id: \.offset) { idx, seg in
                                Image(systemName: "chevron.right")
                                    .font(FiloFont.label)
                                    .foregroundStyle(FiloTheme.textTertiary)

                                Button {
                                    onNavigate(seg.location)
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: idx == 0 ? "doc.zipper" : "folder.fill")
                                            .font(FiloFont.caption)
                                            .foregroundStyle(idx == 0 ? FiloTheme.accent : FiloTheme.textTertiary)
                                        Text(seg.title)
                                            .font(.system(
                                                size: 12.5,
                                                weight: idx == location.archivePathSegments.count - 1 ? .semibold : .regular
                                            ))
                                            .foregroundStyle(idx == location.archivePathSegments.count - 1 ? FiloTheme.textPrimary : FiloTheme.textSecondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Color.clear
                            .frame(minWidth: 24, maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onBeginEditPath?()
                            }
                    }
                    .padding(.horizontal, 12)
                }

            case .tag(let tag):
                HStack(spacing: 6) {
                    Circle()
                        .fill(tag.color)
                        .frame(width: 9, height: 9)
                    Text("标签：\(tag.displayName)")
                        .font(FiloFont.label)
                        .foregroundStyle(FiloTheme.textPrimary)
                    Text("· 已授权位置 / 常用目录")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .contentShape(Rectangle())
                .onTapGesture {
                    onBeginEditPath?()
                }
            }

            if let onBeginEditPath {
                Button(action: onBeginEditPath) {
                    Image(systemName: "pencil")
                        .font(FiloFont.label)
                        .foregroundStyle(isGlass ? .secondary : FiloTheme.textSecondary)
                        .frame(width: 24, height: barHeight - 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 5)
                .help("编辑路径并跳转（点击空白处或按 ⌘L）")
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: barHeight)
        .modifier(PathBarGlassModifier(isGlass: isGlass))
    }
}

private struct PathBarGlassModifier: ViewModifier {
    let isGlass: Bool

    func body(content: Content) -> some View {
        if isGlass {
            content.filoGlassCapsule(interactive: true)
        } else {
            content
        }
    }
}

/// Wraps macOS AppKit's native Finder path bar component (`NSPathControl`).
/// Clicking a segment navigates to that folder; clicking blank space enters Windows-style manual path editing.
struct NativePathControl: NSViewRepresentable {
    let url: URL
    var barHeight: CGFloat = DesignTokens.pathBarHeight
    let onSelectURL: (URL) -> Void
    var onClickEmptyArea: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectURL: onSelectURL, onClickEmptyArea: onClickEmptyArea)
    }

    func makeNSView(context: Context) -> ClickableNSPathControl {
        let control = ClickableNSPathControl()
        control.barHeight = barHeight
        control.pathStyle = .standard
        control.isEditable = false
        control.focusRingType = .none
        control.backgroundColor = .clear
        control.font = NSFont.systemFont(ofSize: 12)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.target = context.coordinator
        control.action = #selector(Coordinator.pathClicked(_:))
        control.onEmptyAreaClick = { [weak coordinator = context.coordinator] in
            coordinator?.onClickEmptyArea?()
        }
        control.url = url
        return control
    }

    func updateNSView(_ nsView: ClickableNSPathControl, context: Context) {
        context.coordinator.onSelectURL = onSelectURL
        context.coordinator.onClickEmptyArea = onClickEmptyArea
        if nsView.barHeight != barHeight {
            nsView.barHeight = barHeight
            nsView.invalidateIntrinsicContentSize()
        }
        if nsView.url?.standardizedFileURL != url.standardizedFileURL {
            nsView.url = url
        }
    }

    final class Coordinator: NSObject {
        var onSelectURL: (URL) -> Void
        var onClickEmptyArea: (() -> Void)?

        init(onSelectURL: @escaping (URL) -> Void, onClickEmptyArea: (() -> Void)?) {
            self.onSelectURL = onSelectURL
            self.onClickEmptyArea = onClickEmptyArea
        }

        @objc func pathClicked(_ sender: NSPathControl) {
            if let clickedURL = sender.clickedPathItem?.url {
                onSelectURL(clickedURL)
            } else {
                onClickEmptyArea?()
            }
        }
    }
}

final class ClickableNSPathControl: NSPathControl {
    var barHeight: CGFloat = DesignTokens.pathBarHeight
    var onEmptyAreaClick: (() -> Void)?

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: barHeight)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let cell = self.cell as? NSPathCell,
           cell.pathComponentCell(at: point, withFrame: bounds, in: self) == nil {
            onEmptyAreaClick?()
            return
        }
        super.mouseDown(with: event)
    }
}
