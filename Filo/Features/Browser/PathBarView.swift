import AppKit
import FiloCore
import SwiftUI

struct PathBarView: View {
    let location: BrowserLocation
    let onNavigate: (BrowserLocation) -> Void
    var onBeginEditPath: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 0) {
            switch location {
            case .directory(let url):
                NativePathControl(
                    url: url,
                    onSelectURL: { selected in
                        onNavigate(.directory(selected))
                    },
                    onClickEmptyArea: {
                        onBeginEditPath?()
                    }
                )
                .padding(.leading, 10)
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
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                    Text(info.archiveURL.deletingLastPathComponent().lastPathComponent)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)

                            ForEach(Array(location.archivePathSegments.enumerated()), id: \.offset) { idx, seg in
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)

                                Button {
                                    onNavigate(seg.location)
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: idx == 0 ? "doc.zipper" : "folder.fill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(idx == 0 ? .orange : .secondary)
                                        Text(seg.title)
                                            .font(.system(
                                                size: 11.5,
                                                weight: idx == location.archivePathSegments.count - 1 ? .semibold : .regular
                                            ))
                                            .foregroundStyle(idx == location.archivePathSegments.count - 1 ? .primary : .secondary)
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
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Text("· 已授权位置 / 常用目录")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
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
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: DesignTokens.pathBarHeight - 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 5)
                .help("编辑路径并跳转（点击空白处或按 ⌘L）")
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: DesignTokens.pathBarHeight)
        .filoGlassCapsule(interactive: true)
    }
}

/// Wraps macOS AppKit's native Finder path bar component (`NSPathControl`).
/// Clicking a segment navigates to that folder; clicking blank space enters Windows-style manual path editing.
struct NativePathControl: NSViewRepresentable {
    let url: URL
    let onSelectURL: (URL) -> Void
    var onClickEmptyArea: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectURL: onSelectURL, onClickEmptyArea: onClickEmptyArea)
    }

    func makeNSView(context: Context) -> ClickableNSPathControl {
        let control = ClickableNSPathControl()
        control.pathStyle = .standard
        control.isEditable = false
        control.focusRingType = .none
        control.backgroundColor = .clear
        control.font = NSFont.systemFont(ofSize: 11.5)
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
    var onEmptyAreaClick: (() -> Void)?

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: DesignTokens.pathBarHeight)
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
