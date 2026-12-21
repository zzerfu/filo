import FiloCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var scopeManager: SecurityScopeManager

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("通用", systemImage: "gearshape")
                }
            floatingAndShortcutsTab
                .tabItem {
                    Label("浮窗与快捷键", systemImage: "command")
                }
            contextMenuTab
                .tabItem {
                    Label("右键菜单", systemImage: "contextualmenu.and.cursorarrow")
                }
            permissionsTab
                .tabItem {
                    Label("授权与隐私", systemImage: "lock.shield")
                }
        }
        .frame(width: 540, height: 420)
    }

    private var generalTab: some View {
        Form {
            Section("显示") {
                Picker("默认视图", selection: $settings.viewMode) {
                    ForEach(ViewMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.systemImage).tag(mode)
                    }
                }
                Slider(value: $settings.iconSize, in: 48...128, step: 8) {
                    Text("图标大小")
                }
                Toggle("将文件夹保留在顶部", isOn: $settings.foldersFirst)
                Toggle("显示隐藏文件", isOn: $settings.showHiddenFiles)
                Toggle("显示标签栏", isOn: $settings.showTabBar)
                Toggle("显示路径栏", isOn: $settings.showPathBar)
                Toggle("显示状态栏", isOn: $settings.showStatusBar)
                Toggle("显示预览检查器", isOn: $settings.showPreviewInspector)
            }

            Section("会话") {
                Toggle("启动时恢复上次打开的标签页", isOn: $settings.restoreTabsOnLaunch)
                Picker("默认搜索范围", selection: $settings.searchScope) {
                    ForEach(SearchScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
            }

            Section("关于") {
                HStack {
                    Text("版本")
                    Spacer()
                    Text(versionText)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private var floatingAndShortcutsTab: some View {
        Form {
            Section("文件浮窗（边缘 / 刘海唤出）") {
                Toggle("启用屏幕边缘 / 刘海滑入唤出文件浮窗", isOn: $settings.floatingShelfEnabled)
                Picker("唤出位置", selection: $settings.floatingEdge) {
                    ForEach(FloatingEdge.allCases) { edge in
                        Text(edge.title).tag(edge)
                    }
                }
                Toggle("在顶部菜单栏显示 Filo 快捷图标", isOn: $settings.showMenuBarIcon)
                HStack {
                    Spacer()
                    Button("立即显示 / 隐藏文件浮窗") {
                        FloatingShelfController.shared.toggle(pinned: true)
                    }
                    .filoGlassButton()
                }
            }

            Section("闪电搜索全局快捷键") {
                Picker("全局呼出快捷键", selection: $settings.globalSearchShortcut) {
                    ForEach(GlobalSearchShortcut.allCases) { sc in
                        Text(sc.title).tag(sc)
                    }
                }
                .onChange(of: settings.globalSearchShortcut) { _, newValue in
                    GlobalHotKeyManager.shared.register(shortcut: newValue) {
                        LightningSearchPanelController.shared.toggle()
                    }
                }
                Text("全局呼出无需切换主窗口，所有索引与内容搜索均在本机完成。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private var contextMenuTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自定义右键菜单顺序与显隐")
                        .font(.headline)
                    Text("把常用动作排在菜单前列，不常用的动作可取消勾选隐藏。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("恢复默认") {
                    settings.resetContextMenuOrder()
                }
                .controlSize(.small)
                .filoGlassButton()
            }

            List {
                ForEach(Array(settings.contextMenuOrder.enumerated()), id: \.element) { idx, actionID in
                    HStack {
                        Toggle("", isOn: Binding(
                            get: { settings.isContextActionVisible(actionID) },
                            set: { visible in
                                if visible {
                                    settings.hiddenContextMenuActions.remove(actionID)
                                } else {
                                    settings.hiddenContextMenuActions.insert(actionID)
                                }
                            }
                        ))
                        .labelsHidden()

                        Text(actionID.title)
                            .font(.system(size: 12.5))

                        Spacer()

                        Button {
                            if idx > 0 { settings.contextMenuOrder.swapAt(idx, idx - 1) }
                        } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.plain)
                        .disabled(idx == 0)

                        Button {
                            if idx < settings.contextMenuOrder.count - 1 { settings.contextMenuOrder.swapAt(idx, idx + 1) }
                        } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.plain)
                        .disabled(idx == settings.contextMenuOrder.count - 1)
                    }
                }
            }
            .listStyle(.bordered)
        }
        .padding(14)
    }

    private var permissionsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Primary: Non-sandbox Full Disk Access guide
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: scopeManager.hasFullDiskAccess ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(scopeManager.hasFullDiskAccess ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(scopeManager.hasFullDiskAccess ? "已开启完全磁盘访问权限" : "建议开启完全磁盘访问权限")
                            .font(.headline)
                        Text("Filo 以非沙盒模式运行，一次开启即可访问桌面、下载、文稿与整个磁盘，无需逐个文件夹重复授权。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    Button("打开系统设置授权…") {
                        scopeManager.openFullDiskAccessSettings()
                    }
                    .filoGlassButton(prominent: true)

                    Button("在访达中显示 Filo.app") {
                        scopeManager.revealAppInFinder()
                    }
                    .filoGlassButton()

                    Button("重新检测") {
                        scopeManager.refreshFullDiskAccessStatus()
                    }
                    .filoGlassButton()
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )

            // Secondary optional quick directory list
            HStack {
                Text("可选：索引与快捷位置列表")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("添加文件夹…") {
                    scopeManager.requestFolderAuthorization()
                }
                .controlSize(.small)
                .filoGlassButton()
            }

            List {
                if scopeManager.authorizedFolders.isEmpty {
                    Text("默认索引桌面、下载、文稿、图片、影片与音乐；如需指定额外索引目录可点击右上角添加。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 14)
                } else {
                    ForEach(scopeManager.authorizedFolders) { folder in
                        HStack {
                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(folder.displayName)
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(folder.originalPath)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button("移除") {
                                scopeManager.removeAuthorization(id: folder.id)
                            }
                            .controlSize(.small)
                            .filoGlassButton()
                        }
                    }
                }
            }
            .listStyle(.bordered)

            Text("隐私原则：所有索引、预览、图片/PDF 处理与暂存均在本机完成，无需注册账号，不上传任何文件数据。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .onAppear {
            scopeManager.refreshFullDiskAccessStatus()
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (构建 \(build))"
    }
}
