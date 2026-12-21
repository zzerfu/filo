import FiloCore
import SwiftUI

extension Notification.Name {
    static let filoFocusSearch = Notification.Name("app.filo.focusSearch")
    static let filoEditAddressBar = Notification.Name("app.filo.editAddressBar")
    static let filoOpenToolNotification = Notification.Name("app.filo.openTool")
}

struct AppCommands: Commands {
    @ObservedObject var tabManager: TabManager
    @ObservedObject var settings: AppSettings
    @ObservedObject var scopeManager: SecurityScopeManager

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建标签页") {
                _ = tabManager.openNewTab()
            }
            .keyboardShortcut("t", modifiers: .command)

            Button("新建文件夹") {
                guard let dir = tabManager.activeTab.location.directoryURL else { return }
                if let created = try? FileOperations.createNewFolder(in: dir) {
                    tabManager.activeTab.reload(preservingSelection: false)
                    let id = created.standardizedFileURL.path
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                        tabManager.activeTab.selectedItemIDs = [id]
                        tabManager.activeTab.pendingRenameID = id
                    }
                }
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
        }

        CommandMenu("工具") {
            Button("闪电搜索…") { postTool("lightningSearch") }
                .keyboardShortcut("f", modifiers: [.command, .shift])

            Divider()

            Button("批量重命名…") { postTool("batchRename") }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("图片工具箱…") { postTool("imageTools") }
            Button("PDF 工具箱…") { postTool("pdfTools") }
            Button("压缩 / 加密压缩…") { postTool("compress") }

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

    private func postTool(_ id: String) {
        NotificationCenter.default.post(name: .filoOpenToolNotification, object: id)
    }
}
