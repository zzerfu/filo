import AppKit
import Combine
import FiloCore
import SwiftUI

/// Tracks whether an editable text view currently has focus and whether its undo stack has actions.
@MainActor
private final class ActiveTextUndoMonitor: ObservableObject {
    static let shared = ActiveTextUndoMonitor()

    @Published private(set) var isEditingText = false
    @Published private(set) var canUndoText = false
    @Published private(set) var canRedoText = false

    private var tokens: [NSObjectProtocol] = []

    private init() {
        let names: [Notification.Name] = [
            NSText.didBeginEditingNotification,
            NSText.didEndEditingNotification,
            NSText.didChangeNotification,
            NSTextView.didChangeSelectionNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            .NSUndoManagerDidUndoChange,
            .NSUndoManagerDidRedoChange,
            .NSUndoManagerDidCloseUndoGroup
        ]
        let center = NotificationCenter.default
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            tokens.append(token)
        }
        refresh()
    }

    var activeTextView: NSTextView? {
        guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.isEditable else {
            return nil
        }
        return tv
    }

    func refresh() {
        let tv = activeTextView
        let editing = tv != nil
        let undo = tv?.undoManager?.canUndo == true
        let redo = tv?.undoManager?.canRedo == true
        if isEditingText != editing { isEditingText = editing }
        if canUndoText != undo { canUndoText = undo }
        if canRedoText != redo { canRedoText = redo }
    }

    deinit {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

extension Notification.Name {
    static let filoFocusSearch = Notification.Name("app.filo.focusSearch")
    static let filoEditAddressBar = Notification.Name("app.filo.editAddressBar")
    static let filoToggleSidebar = Notification.Name("app.filo.toggleSidebar")
    static let filoOpenToolNotification = Notification.Name("app.filo.openTool")
}

struct AppCommands: Commands {
    @ObservedObject var tabManager: TabManager
    @ObservedObject var settings: AppSettings
    @ObservedObject var scopeManager: SecurityScopeManager
    @ObservedObject private var undoController = FileUndoController.shared
    @ObservedObject private var textUndo = ActiveTextUndoMonitor.shared

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(undoMenuTitle) {
                if let textView = textUndo.activeTextView {
                    textView.undoManager?.undo()
                    textUndo.refresh()
                } else {
                    undoController.undo()
                }
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(isUndoDisabled)

            Button(redoMenuTitle) {
                if let textView = textUndo.activeTextView {
                    textView.undoManager?.redo()
                    textUndo.refresh()
                } else {
                    undoController.redo()
                }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(isRedoDisabled)
        }

        CommandGroup(replacing: .newItem) {
            Button("新建标签页") {
                _ = tabManager.openNewTab()
            }
            .keyboardShortcut("t", modifiers: .command)

            Button("新建文件夹") {
                postTool("newFolder")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Button("新建文件") {
                postTool("newFile")
            }
            .keyboardShortcut("n", modifiers: [.command, .option])

            Button("关闭标签页") {
                tabManager.closeTab(id: tabManager.primarySelectedTab.id)
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(tabManager.tabs.count <= 1)

            Button("重新打开关闭的标签页") {
                tabManager.reopenLastClosedTab()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!tabManager.canReopenClosedTab)

            Divider()

            Button("授权文件夹…") {
                if let folder = scopeManager.requestFolderAuthorization(),
                   let url = scopeManager.url(for: folder) {
                    tabManager.activeTab.navigate(to: .directory(url))
                }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
        }

        CommandMenu("前往") {
            Button("返回") {
                tabManager.activeTab.goBack()
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!tabManager.activeTab.canGoBack)

            Button("前进") {
                tabManager.activeTab.goForward()
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!tabManager.activeTab.canGoForward)

            Button("上层文件夹") {
                tabManager.activeTab.goUp()
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(!tabManager.activeTab.canGoUp)

            Divider()

            Button("刷新当前目录") {
                tabManager.activeTab.reload(preservingSelection: true)
            }
            .keyboardShortcut("r", modifiers: .command)

            Button("搜索当前目录") {
                NotificationCenter.default.post(name: .filoFocusSearch, object: nil)
            }
            .keyboardShortcut("f", modifiers: .command)

            Button("编辑路径 / 地址栏") {
                NotificationCenter.default.post(name: .filoEditAddressBar, object: nil)
            }
            .keyboardShortcut("l", modifiers: .command)

            Button("连接服务器…") {
                postTool("networkConnect")
            }
            .keyboardShortcut("k", modifiers: .command)

            Divider()

            let home = FileManager.default.homeDirectoryForCurrentUser
            Button("桌面") { tabManager.activeTab.navigate(to: .directory(home.appendingPathComponent("Desktop"))) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Button("下载") { tabManager.activeTab.navigate(to: .directory(home.appendingPathComponent("Downloads"))) }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button("文稿") { tabManager.activeTab.navigate(to: .directory(home.appendingPathComponent("Documents"))) }
                .keyboardShortcut("o", modifiers: [.command, .option])
            Button("个人主目录") { tabManager.activeTab.navigate(to: .directory(home)) }
                .keyboardShortcut("h", modifiers: [.command, .shift])

            Divider()

            Button("上一个标签页") { tabManager.selectPreviousTab() }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Button("下一个标签页") { tabManager.selectNextTab() }
                .keyboardShortcut(.tab, modifiers: .control)
        }

        CommandMenu("显示") {
            Button("作为列表") { settings.viewMode = .list }
                .keyboardShortcut("2", modifiers: .command)
            Button("作为图标") { settings.viewMode = .icon }
                .keyboardShortcut("1", modifiers: .command)

            Divider()

            Menu("分屏布局（12 种）") {
                ForEach(SplitLayout.allCases) { layout in
                    Button {
                        tabManager.splitLayout = layout
                    } label: {
                        if tabManager.splitLayout == layout {
                            Label(layout.title, systemImage: "checkmark")
                        } else {
                            Text(layout.title)
                        }
                    }
                }
            }

            Divider()

            Menu("界面主题") {
                ForEach(AppTheme.allCases) { theme in
                    Button {
                        settings.theme = theme
                    } label: {
                        if settings.theme == theme {
                            Label(theme.title, systemImage: "checkmark")
                        } else {
                            Text(theme.title)
                        }
                    }
                }
            }

            Menu("外观模式") {
                ForEach(AppAppearanceMode.allCases) { mode in
                    Button {
                        settings.appearanceMode = mode
                    } label: {
                        if settings.appearanceMode == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            }

            Divider()

            Button("显示 / 隐藏边栏") {
                NotificationCenter.default.post(name: .filoToggleSidebar, object: nil)
            }
            .keyboardShortcut("s", modifiers: [.command, .control])

            Toggle("显示标签栏", isOn: $settings.showTabBar)
            Toggle("显示路径栏", isOn: $settings.showPathBar)
                .keyboardShortcut("p", modifiers: [.command, .option])
            Toggle("显示状态栏", isOn: $settings.showStatusBar)
                .keyboardShortcut("/", modifiers: .command)
            Toggle("显示预览检查器", isOn: $settings.showPreviewInspector)
                .keyboardShortcut("p", modifiers: [.command, .shift])

            Divider()

            Toggle("显示隐藏文件", isOn: $settings.showHiddenFiles)
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Toggle("将文件夹保留在顶部", isOn: $settings.foldersFirst)
            Toggle("实时计算文件夹大小", isOn: $settings.calculateFolderSizes)
        }

        CommandMenu("工具") {
            Button("闪电搜索…") { postTool("lightningSearch") }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("磁盘空间分析…") { postTool("diskAnalysis") }
                .keyboardShortcut("d", modifiers: [.command, .option])

            Divider()

            Button("批量重命名…") { postTool("batchRename") }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("压缩…") { postTool("compress") }
            Button("解析 payload.bin…") { postTool("payloadParser") }

            Divider()

            Button("文件夹对比与同步…") { postTool("compare") }
            Button("自定义文件夹图标…") { postTool("folderIcon") }
            Button("桌面收纳…") { postTool("desktopOrganizer") }

            Divider()

            Button("显示 / 隐藏文件浮窗") { postTool("floatingShelf") }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Button("剪贴板粘贴为文件") { postTool("pasteClipboard") }
                .keyboardShortcut("v", modifiers: [.command, .shift])

            Divider()

            Button("导入访达收藏") { postTool("importFinder") }
        }
    }

    private var undoMenuTitle: String {
        if textUndo.isEditingText || undoController.undoActionName.isEmpty {
            return "撤销"
        }
        return "撤销 \(undoController.undoActionName)"
    }

    private var redoMenuTitle: String {
        if textUndo.isEditingText || undoController.redoActionName.isEmpty {
            return "重做"
        }
        return "重做 \(undoController.redoActionName)"
    }

    private var isUndoDisabled: Bool {
        if textUndo.isEditingText {
            return !textUndo.canUndoText
        }
        return !undoController.canUndo || undoController.isPerforming
    }

    private var isRedoDisabled: Bool {
        if textUndo.isEditingText {
            return !textUndo.canRedoText
        }
        return !undoController.canRedo || undoController.isPerforming
    }

    private func postTool(_ id: String) {
        NotificationCenter.default.post(name: .filoOpenToolNotification, object: id)
    }
}
