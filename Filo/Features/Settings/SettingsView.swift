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
            appearanceTab
                .tabItem {
                    Label("主题与外观", systemImage: "paintbrush")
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
        .frame(width: 580, height: 460)
        .tint(settings.theme == .duoGit ? FiloTheme.accent : nil)
        .background(settings.theme == .duoGit ? FiloTheme.canvas : Color.clear)
    }

    private var appearanceTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("界面主题")
                        .font(FiloFont.title)
                        .foregroundStyle(FiloTheme.textPrimary)
                    Text("在极简卡片与 macOS 原生液态玻璃两套完整主题间即时切换，所有访达布局与快捷键均保持一致。")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)

                    HStack(spacing: 12) {
                        ForEach(AppTheme.allCases) { theme in
                            ThemePreviewCard(
                                theme: theme,
                                isSelected: settings.theme == theme
                            ) {
                                settings.theme = theme
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("外观模式")
                        .font(FiloFont.title)
                        .foregroundStyle(FiloTheme.textPrimary)

                    Picker("", selection: $settings.appearanceMode) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: settings.appearanceMode) { _, newValue in
                        newValue.apply()
                    }

                    Text("两套主题均完整适配浅色与深色模式，也可通过菜单栏「显示 → 界面主题」随时切换。")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                .padding(14)
                .filoCard(cornerRadius: FiloTheme.radiusCard)
            }
            .padding(18)
        }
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
                Toggle("实时计算文件夹大小", isOn: $settings.calculateFolderSizes)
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
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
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
                    .filoButton()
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
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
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
                        .font(FiloFont.title)
                        .foregroundStyle(FiloTheme.textPrimary)
                    Text("把常用动作排在菜单前列，不常用的动作可取消勾选隐藏。")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                Spacer()
                Button("恢复默认") {
                    settings.resetContextMenuOrder()
                }
                .controlSize(.small)
                .filoButton()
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
                            .font(FiloFont.body)
                            .foregroundStyle(FiloTheme.textPrimary)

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
                        .foregroundStyle(scopeManager.hasFullDiskAccess ? FiloTheme.statusGood : FiloTheme.statusFailed)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(scopeManager.hasFullDiskAccess ? "已开启完全磁盘访问权限" : "建议开启完全磁盘访问权限")
                                .font(FiloFont.title)
                                .foregroundStyle(FiloTheme.textPrimary)
                            FiloStatusBadge(
                                kind: scopeManager.hasFullDiskAccess ? .good : .failed,
                                title: scopeManager.hasFullDiskAccess ? "已授权" : "未授权"
                            )
                        }
                        Text("Filo 以非沙盒模式运行，一次开启即可访问桌面、下载、文稿与整个磁盘，无需逐个文件夹重复授权。")
                            .font(FiloFont.caption)
                            .foregroundStyle(FiloTheme.textSecondary)
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    Button("打开系统设置授权…") {
                        scopeManager.openFullDiskAccessSettings()
                    }
                    .filoButton(prominent: true)

                    Button("在访达中显示 Filo.app") {
                        scopeManager.revealAppInFinder()
                    }
                    .filoButton()

                    Button("重新检测") {
                        scopeManager.refreshFullDiskAccessStatus()
                    }
                    .filoButton()
                }
            }
            .padding(14)
            .filoCard(cornerRadius: FiloTheme.radiusCard)

            // Secondary optional quick directory list
            HStack {
                Text("可选：索引与快捷位置列表")
                    .font(FiloFont.label)
                    .foregroundStyle(FiloTheme.textSecondary)
                Spacer()
                Button("添加文件夹…") {
                    scopeManager.requestFolderAuthorization()
                }
                .controlSize(.small)
                .filoButton()
            }

            List {
                if scopeManager.authorizedFolders.isEmpty {
                    Text("默认索引桌面、下载、文稿、图片、影片与音乐；如需指定额外索引目录可点击右上角添加。")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 14)
                } else {
                    ForEach(scopeManager.authorizedFolders) { folder in
                        HStack {
                            Image(systemName: "folder")
                                .foregroundStyle(FiloTheme.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(folder.displayName)
                                    .font(FiloFont.body)
                                    .foregroundStyle(FiloTheme.textPrimary)
                                Text(folder.originalPath)
                                    .font(FiloFont.caption)
                                    .foregroundStyle(FiloTheme.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button("移除") {
                                scopeManager.removeAuthorization(id: folder.id)
                            }
                            .controlSize(.small)
                            .filoButton()
                        }
                    }
                }
            }
            .listStyle(.bordered)

            Text("隐私原则：所有索引、预览、图片/PDF 处理与暂存均在本机完成，无需注册账号，不上传任何文件数据。")
                .font(FiloFont.caption)
                .foregroundStyle(FiloTheme.textTertiary)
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

private struct ThemePreviewCard: View {
    let theme: AppTheme
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                thumbnail
                    .frame(height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(FiloTheme.hairline, lineWidth: 1)
                    )

                HStack(alignment: .center, spacing: 6) {
                    Text(theme.title)
                        .font(FiloFont.title)
                        .foregroundStyle(isSelected ? FiloTheme.accent : FiloTheme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isSelected ? FiloTheme.accent : FiloTheme.textTertiary)
                }

                Text(theme.subtitle)
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                shape.fill(isSelected ? FiloTheme.accentSoft.opacity(0.6) : (isHovering ? FiloTheme.surfaceSubtle : FiloTheme.surface))
            )
            .overlay(
                shape.strokeBorder(
                    isSelected ? FiloTheme.accent : (isHovering ? FiloTheme.hairlineStrong : FiloTheme.borderCard),
                    lineWidth: isSelected ? 1.5 : 1
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.22), value: isSelected)
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if theme == .duoGit {
            // Miniature DuoGit seamless canvas + borderless sidebar + crisp rounded card
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 3) {
                        Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 5, height: 5)
                        Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 5, height: 5)
                        Circle().fill(Color(red: 0.15, green: 0.79, blue: 0.25)).frame(width: 5, height: 5)
                    }
                    .padding(.bottom, 4)

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(FiloTheme.accentSoft)
                        .frame(height: 11)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(FiloTheme.surfaceHover)
                        .frame(width: 34, height: 8)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(FiloTheme.surfaceHover)
                        .frame(width: 40, height: 8)
                    Spacer()
                }
                .padding(8)
                .frame(width: 62)

                VStack(spacing: 5) {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3).fill(FiloTheme.textPrimary.opacity(0.65)).frame(width: 28, height: 6)
                        Spacer()
                        RoundedRectangle(cornerRadius: 4).fill(FiloTheme.track).frame(width: 24, height: 9)
                        RoundedRectangle(cornerRadius: 4).fill(FiloTheme.accentSoft).frame(width: 11, height: 9)
                    }
                    .padding(.top, 6)
                    .padding(.trailing, 8)

                    VStack(spacing: 0) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 4).fill(FiloTheme.accentSoft).frame(width: 34, height: 9)
                            RoundedRectangle(cornerRadius: 4).fill(FiloTheme.surfaceHover).frame(width: 26, height: 9)
                            Spacer()
                        }
                        .padding(5)
                        Rectangle().fill(FiloTheme.hairline).frame(height: 1)
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 3).fill(FiloTheme.surfaceSubtle).frame(height: 9)
                            Rectangle().fill(FiloTheme.hairline).frame(height: 1)
                            RoundedRectangle(cornerRadius: 3).fill(FiloTheme.accentSoft.opacity(0.8)).frame(height: 9)
                            Rectangle().fill(FiloTheme.hairline).frame(height: 1)
                            RoundedRectangle(cornerRadius: 3).fill(FiloTheme.surfaceSubtle.opacity(0.6)).frame(height: 9)
                        }
                        .padding(5)
                        Spacer(minLength: 0)
                    }
                    .background(FiloTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(FiloTheme.borderCard, lineWidth: 1)
                    )
                    .padding(.trailing, 8)
                    .padding(.bottom, 8)
                }
            }
            .background(FiloTheme.canvas)
        } else {
            // Miniature macOS 26 Liquid Glass translucent sidebar + floating capsules
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 3) {
                        Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 5, height: 5)
                        Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 5, height: 5)
                        Circle().fill(Color(red: 0.15, green: 0.79, blue: 0.25)).frame(width: 5, height: 5)
                    }
                    .padding(.bottom, 4)

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.accentColor)
                        .frame(height: 11)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 34, height: 8)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 40, height: 8)
                    Spacer()
                }
                .padding(8)
                .frame(width: 62)
                .background(
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.16), Color.purple.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

                Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1)

                ZStack {
                    Color(nsColor: .controlBackgroundColor)
                    VStack(spacing: 5) {
                        // Floating glass tab capsule
                        HStack(spacing: 4) {
                            Capsule().fill(Color.accentColor.opacity(0.24)).frame(width: 32, height: 10)
                            Capsule().fill(Color.primary.opacity(0.08)).frame(width: 24, height: 10)
                            Spacer()
                        }
                        .padding(3)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6))

                        // Alternating Finder stripes
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.05)).frame(height: 10)
                            RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.85)).frame(height: 10)
                            RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.05)).frame(height: 10)
                        }

                        Spacer(minLength: 0)

                        // Floating glass path & status capsules
                        HStack(spacing: 4) {
                            Capsule()
                                .fill(.ultraThinMaterial)
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6))
                                .frame(height: 11)
                            Capsule()
                                .fill(.ultraThinMaterial)
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6))
                                .frame(width: 28, height: 11)
                        }
                    }
                    .padding(7)
                }
            }
        }
    }
}
