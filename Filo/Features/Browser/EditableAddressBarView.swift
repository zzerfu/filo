import AppKit
import FiloCore
import SwiftUI

struct EditableAddressBarView: View {
    let currentLocation: BrowserLocation
    var popoverAbove: Bool = true
    var theme: AppTheme = .duoGit
    let onNavigate: (BrowserLocation, String?) -> Void
    let onDismiss: () -> Void

    @State private var inputText: String = ""
    @State private var suggestions: [String] = []
    @State private var highlightedIndex: Int = 0
    @State private var errorHint: String?
    @State private var didCopy = false
    @State private var isHoveringCopy = false
    @State private var isHoveringGo = false
    @State private var isHoveringClose = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if popoverAbove {
                feedbackOrSuggestionsView
            }

            // Address input capsule
            HStack(spacing: 8) {
                Image(systemName: "folder.fill")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)

                AddressBarNSTextField(
                    text: $inputText,
                    placeholder: "输入路径并按回车跳转（支持 ~、绝对路径、相对路径）",
                    onSubmit: submitCurrentPath,
                    onCancel: onDismiss,
                    onTabComplete: autocompleteHighlighted,
                    onMoveUp: { moveHighlight(delta: -1) },
                    onMoveDown: { moveHighlight(delta: 1) }
                )
                .frame(minWidth: 40, maxWidth: .infinity)
                .frame(height: 18)

                Button {
                    copyCurrentPath()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: didCopy ? .semibold : .regular))
                        if didCopy {
                            Text("已复制")
                                .font(FiloFont.label)
                        }
                    }
                    .foregroundStyle(didCopy ? .green : (isHoveringCopy ? .primary : .secondary))
                    .padding(.horizontal, didCopy ? 6 : 0)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(
                        Capsule().fill(
                            didCopy
                                ? Color.green.opacity(0.14)
                                : (isHoveringCopy ? FiloTheme.surfaceHover : Color.clear)
                        )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { isHoveringCopy = $0 }
                .help("拷贝当前路径")

                Button(action: submitCurrentPath) {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(FiloFont.title)
                        .foregroundStyle(isHoveringGo ? FiloTheme.accent : FiloTheme.accent.opacity(0.85))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(isHoveringGo ? FiloTheme.accent.opacity(0.12) : Color.clear))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { isHoveringGo = $0 }
                .help("前往 (↩)")

                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(FiloFont.title)
                        .foregroundStyle(isHoveringClose ? .primary : .secondary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(isHoveringClose ? FiloTheme.surfaceHover : Color.clear))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { isHoveringClose = $0 }
                .help("退出编辑 (Esc)")
            }
            .padding(.horizontal, theme == .liquidGlass ? 12 : 10)
            .frame(height: theme == .liquidGlass ? DesignTokens.liquidGlassPathBarHeight : (DesignTokens.pathBarHeight - 8))
            .modifier(EditableAddressInputSurfaceModifier(theme: theme))

            if !popoverAbove {
                feedbackOrSuggestionsView
            }
        }
        .background(OutsideClickDismissMonitor(onOutsideClick: onDismiss))
        .onAppear {
            inputText = initialEditablePath(for: currentLocation)
            errorHint = nil
            updateSuggestions(for: inputText)
        }
        .onDisappear {
            copyResetTask?.cancel()
        }
        .onChange(of: inputText) { _, newValue in
            errorHint = nil
            updateSuggestions(for: newValue)
        }
    }

    private func copyCurrentPath() {
        let value = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        FileClipboard.shared.copyText(value.isEmpty ? currentLocation.canonicalPath : value)
        copyResetTask?.cancel()
        withAnimation(.easeOut(duration: 0.16)) {
            didCopy = true
        }
        copyResetTask = Task {
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeIn(duration: 0.18)) {
                    didCopy = false
                }
            }
        }
    }

    @ViewBuilder
    private var feedbackOrSuggestionsView: some View {
        if let errorHint {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.statusFailed)
                Text(errorHint)
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .filoPanel(cornerRadius: 10)
            .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)
        } else if !suggestions.isEmpty {
            VStack(spacing: 1) {
                ForEach(Array(suggestions.prefix(7).enumerated()), id: \.offset) { idx, path in
                    let isHighlighted = (idx == highlightedIndex)
                    Button {
                        inputText = path
                        submitCurrentPath()
                    } label: {
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                .resizable()
                                .frame(width: 15, height: 15)
                            Text((path as NSString).lastPathComponent)
                                .font(.system(size: 11.5, weight: isHighlighted ? .semibold : .regular))
                                .foregroundStyle(isHighlighted ? .white : .primary)
                                .lineLimit(1)
                            Spacer()
                            Text(path)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(isHighlighted ? Color.white.opacity(0.8) : FiloTheme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isHighlighted ? FiloTheme.accent : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(5)
            .filoPanel(cornerRadius: 12)
            .shadow(color: Color.black.opacity(0.10), radius: 14, y: 4)
        }
    }

    private func initialEditablePath(for location: BrowserLocation) -> String {
        switch location {
        case .directory(let url):
            return url.standardizedFileURL.path
        case .archive(let archiveURL, _):
            return archiveURL.standardizedFileURL.path
        case .tag:
            return FileManager.default.homeDirectoryForCurrentUser.path
        }
    }

    private func moveHighlight(delta: Int) {
        let count = min(suggestions.count, 7)
        guard count > 0 else { return }
        highlightedIndex = (highlightedIndex + delta + count) % count
    }

    private func autocompleteHighlighted() {
        let count = min(suggestions.count, 7)
        guard count > 0, highlightedIndex < count else { return }
        let chosen = suggestions[highlightedIndex]
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: chosen, isDirectory: &isDir), isDir.boolValue {
            inputText = chosen.hasSuffix("/") ? chosen : chosen + "/"
        } else {
            inputText = chosen
        }
    }

    private func resolveInputPath(_ raw: String) -> URL? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        // Strip matching shell quotes if pasted from terminal
        if (cleaned.hasPrefix("\"") && cleaned.hasSuffix("\"")) ||
           (cleaned.hasPrefix("'") && cleaned.hasSuffix("'")) {
            cleaned = String(cleaned.dropFirst().dropLast())
        }
        if cleaned == "~" || cleaned.hasPrefix("~/") {
            cleaned = (cleaned as NSString).expandingTildeInPath
        }
        if cleaned.hasPrefix("/") {
            return URL(fileURLWithPath: cleaned).standardizedFileURL
        }
        if let base = currentLocation.directoryURL {
            return base.appendingPathComponent(cleaned).standardizedFileURL
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(cleaned).standardizedFileURL
    }

    private func submitCurrentPath() {
        guard let url = resolveInputPath(inputText) else {
            errorHint = "请输入有效的本地路径"
            return
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            // If a suggestion is highlighted, jump to that suggestion if text is a prefix
            if !suggestions.isEmpty, highlightedIndex < suggestions.count {
                let suggestedURL = URL(fileURLWithPath: suggestions[highlightedIndex]).standardizedFileURL
                if fm.fileExists(atPath: suggestedURL.path, isDirectory: &isDir) {
                    jump(to: suggestedURL, isDirectory: isDir.boolValue)
                    return
                }
            }
            errorHint = "找不到路径：\(url.path)"
            return
        }
        jump(to: url, isDirectory: isDir.boolValue)
    }

    private func jump(to url: URL, isDirectory: Bool) {
        if isDirectory {
            onNavigate(.directory(url), nil)
            onDismiss()
            return
        }
        if ArchiveFormatRegistry.shared.isBrowseableFileName(url.lastPathComponent)
            && !ArchiveFormatRegistry.shared.descriptor(forFileName: url.lastPathComponent)!.isDmg {
            onNavigate(.archive(archiveURL: url, innerPath: ""), nil)
            onDismiss()
            return
        }
        // Regular file: navigate to parent directory and highlight that file
        onNavigate(.directory(url.deletingLastPathComponent()), url.standardizedFileURL.path)
        onDismiss()
    }

    private func updateSuggestions(for raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            suggestions = []
            highlightedIndex = 0
            return
        }

        let expanded: String
        if trimmed == "~" || trimmed.hasPrefix("~/") {
            expanded = (trimmed as NSString).expandingTildeInPath
        } else if trimmed.hasPrefix("/") {
            expanded = trimmed
        } else if let base = currentLocation.directoryURL {
            expanded = base.appendingPathComponent(trimmed).path
        } else {
            suggestions = []
            return
        }

        let fm = FileManager.default
        let searchDir: String
        let prefix: String
        if expanded.hasSuffix("/") {
            searchDir = expanded
            prefix = ""
        } else {
            let ns = expanded as NSString
            searchDir = ns.deletingLastPathComponent
            prefix = ns.lastPathComponent.lowercased()
        }

        guard let children = try? fm.contentsOfDirectory(atPath: searchDir) else {
            suggestions = []
            highlightedIndex = 0
            return
        }

        let showHidden = prefix.hasPrefix(".")
        var matches: [String] = []
        for name in children {
            if !showHidden && name.hasPrefix(".") { continue }
            if !prefix.isEmpty && !name.lowercased().hasPrefix(prefix) { continue }
            let full = (searchDir as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: full, isDirectory: &isDir) {
                if isDir.boolValue || ArchiveFormatRegistry.shared.isBrowseableFileName(name) {
                    matches.append(full)
                }
            }
        }
        matches.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        // Don't show dropdown when exact match already equals the full directory path without trailing slash
        if matches.count == 1 && matches[0] == expanded {
            suggestions = []
        } else {
            suggestions = Array(matches.prefix(7))
        }
        highlightedIndex = 0
    }
}

/// AppKit NSTextField wrapper that auto-focuses with full text selected and handles Tab/Up/Down/Esc cleanly.
private struct AddressBarNSTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onTabComplete: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.stringValue = text

        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() {
                editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AddressBarNSTextField

        init(parent: AddressBarNSTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            case #selector(NSResponder.insertTab(_:)):
                parent.onTabComplete()
                return true
            case #selector(NSResponder.moveUp(_:)):
                parent.onMoveUp()
                return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMoveDown()
                return true
            default:
                return false
            }
        }
    }
}

/// Monitors mouse-down events in the enclosing window; any click outside this view's bounds
/// immediately triggers `onOutsideClick` while allowing the click event itself to pass through normally.
private struct OutsideClickDismissMonitor: NSViewRepresentable {
    let onOutsideClick: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOutsideClick: onOutsideClick)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onOutsideClick = onOutsideClick
        context.coordinator.attach(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator {
        var onOutsideClick: () -> Void
        private weak var anchorView: NSView?
        private var monitor: Any?

        init(onOutsideClick: @escaping () -> Void) {
            self.onOutsideClick = onOutsideClick
        }

        func attach(to view: NSView) {
            anchorView = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self,
                      let anchor = self.anchorView,
                      let window = anchor.window,
                      event.window === window else {
                    return event
                }
                let localPoint = anchor.convert(event.locationInWindow, from: nil)
                if !anchor.bounds.contains(localPoint) {
                    DispatchQueue.main.async {
                        self.onOutsideClick()
                    }
                }
                return event
            }
        }

        func detach() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            detach()
        }
    }
}

private struct EditableAddressInputSurfaceModifier: ViewModifier {
    let theme: AppTheme

    func body(content: Content) -> some View {
        if theme == .liquidGlass {
            content.filoGlassCapsule(interactive: true)
        } else {
            content
                .background(
                    RoundedRectangle(cornerRadius: FiloTheme.radiusChip, style: .continuous)
                        .fill(FiloTheme.surfaceSubtle)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: FiloTheme.radiusChip, style: .continuous)
                        .strokeBorder(FiloTheme.accentBorder, lineWidth: 1)
                )
        }
    }
}
