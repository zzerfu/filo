import AppKit
import FiloCore
import SwiftUI

/// Single-icon search toggle in toolbar that glides smoothly open when clicked.
struct ExpandingToolbarSearch: View {
    @Binding var text: String
    @Binding var isExpanded: Bool
    var isFocused: FocusState<Bool>.Binding
    let onExpand: () -> Void
    let onCollapse: () -> Void

    var body: some View {
        let open = isExpanded || !text.isEmpty
        HStack(spacing: open ? 6 : 0) {
            Button {
                if !open {
                    onExpand()
                } else {
                    isFocused.wrappedValue = true
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(open ? .secondary : .primary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                TextField("搜索", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused(isFocused)
                    .onExitCommand(perform: onCollapse)
                    .transition(.opacity.animation(.easeInOut(duration: 0.22).delay(0.10)))

                Button(action: onCollapse) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("关闭搜索 (Esc)")
                .transition(.opacity.animation(.easeInOut(duration: 0.20).delay(0.12)))
            }
        }
        .padding(.horizontal, open ? 6 : 2)
        .frame(width: open ? 208 : 28, height: 26, alignment: .leading)
        .clipped()
        .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.42), value: open)
        .help(open ? "搜索" : "搜索 (⌘F)")
    }
}

/// Persists and restores main window size/position cleanly across launches.
struct WindowFrameObserver: NSViewRepresentable {
    let settings: AppSettings

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            context.coordinator.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(settings: settings)
    }

    @MainActor
    final class Coordinator: NSObject {
        private let settings: AppSettings
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var hasAppliedFrame = false

        init(settings: AppSettings) {
            self.settings = settings
        }

        func attach(to window: NSWindow) {
            guard self.window !== window else { return }
            self.window = window
            window.minSize = NSSize(width: 820, height: 500)
            window.titlebarSeparatorStyle = .none
            window.toolbarStyle = .unified

            if !hasAppliedFrame, let saved = settings.windowFrame {
                hasAppliedFrame = true
                let rect = NSRect(x: saved.x, y: saved.y, width: saved.width, height: saved.height)
                if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) {
                    window.setFrame(rect, display: true)
                }
            }

            let center = NotificationCenter.default
            for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
                let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let frame = window?.frame else { return }
                    Task { @MainActor in
                        self.settings.windowFrame = CodableRect(
                            x: Double(frame.origin.x),
                            y: Double(frame.origin.y),
                            width: Double(frame.size.width),
                            height: Double(frame.size.height)
                        )
                    }
                }
                observers.append(token)
            }
        }

        deinit {
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }
}
