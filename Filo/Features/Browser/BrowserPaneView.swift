import AppKit
import FiloCore
import SwiftUI

struct BrowserPaneView: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var settings: AppSettings
    @ObservedObject var clipboard: FileClipboard
    let topOverlayInset: CGFloat
    var isSplitMode: Bool = false
    var isActivePane: Bool = true
    var addressBarToggleRequest: (tabID: UUID, nonce: Int)? = nil
    let actions: BrowserActions
    let onRequestAuthorizeFolder: () -> Void

    @State private var isEditingAddress = false
    @State private var archivePasswordInput = ""

    private var paneViewMode: ViewMode {
        tab.viewModeOverride ?? settings.viewMode
    }

    private var mountedDmgInfo: MountedDmgInfo? {
        guard case .directory(let url) = tab.location else { return nil }
        return DmgMounter.shared.isMountedByFilo(mountPoint: url)
    }

    private var showsBanner: Bool {
        tab.isSearchActive || tab.location.isArchive || mountedDmgInfo != nil
    }

    private var splitHeaderHeight: CGFloat {
        isSplitMode ? 28 : 0
    }

    private var effectiveTopInset: CGFloat {
        topOverlayInset + splitHeaderHeight + (showsBanner ? DesignTokens.toolbarBannerHeight + 10 : 0)
    }

    private var effectiveBottomInset: CGFloat {
        if settings.showPathBar || settings.showStatusBar || isEditingAddress {
            return max(DesignTokens.pathBarHeight, DesignTokens.statusBarHeight) + DesignTokens.floatingBottomPadding * 2
        }
        return 8
    }

    var body: some View {
        ZStack {
            // Main full-bleed canvas (scrolls cleanly beneath floating Liquid Glass chrome)
            Group {
                if tab.archiveNeedsPassword, case .archive(let archiveURL, _) = tab.location {
                    archivePasswordStateView(archiveURL: archiveURL)
                } else if let errorMessage = tab.errorMessage {
                    errorStateView(message: errorMessage)
                } else if tab.isLoading && tab.displayedItems.isEmpty && !tab.isSearchActive {
                    ProgressView("正在加载…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(DesignTokens.contentBackground)
                } else if tab.displayedItems.isEmpty {
                    emptyStateView
                } else {
                    browserContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Soft top fade when scrolled beneath floating glass chrome
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        DesignTokens.contentBackground.opacity(0.62),
                        DesignTokens.contentBackground.opacity(0.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: max(18, effectiveTopInset + 10))
                .allowsHitTesting(false)

                Spacer()

                if settings.showPathBar || settings.showStatusBar {
                    LinearGradient(
                        colors: [
                            DesignTokens.contentBackground.opacity(0.0),
                            DesignTokens.contentBackground.opacity(0.55)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: effectiveBottomInset + 8)
                }
            }
            .allowsHitTesting(false)

            // Floating top split pane bar & search/archive banners
            if isSplitMode || showsBanner {
                VStack(spacing: 4) {
                    Spacer().frame(height: topOverlayInset + 2)
                    if isSplitMode {
                        splitPaneMiniBar
                    }
                    if tab.isSearchActive {
                        searchScopeBanner
                    } else if case .archive(let archiveURL, _) = tab.location {
                        archiveBanner(archiveURL: archiveURL)
                    } else if let dmg = mountedDmgInfo {
                        dmgBanner(info: dmg)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
            }

            // Floating Liquid Glass Path Bar (with in-place Windows-style editable address mode) & Status Pill at bottom
            if settings.showPathBar || settings.showStatusBar || isEditingAddress {
                VStack {
                    Spacer()
                    FiloGlassContainer(spacing: 8) {
                        HStack(alignment: .bottom, spacing: 8) {
                            if isEditingAddress {
                                EditableAddressBarView(
                                    currentLocation: tab.location,
                                    popoverAbove: true,
                                    onNavigate: { targetLocation, highlightID in
                                        tab.navigate(to: targetLocation)
                                        if let highlightID {
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                                                tab.selectedItemIDs = [highlightID]
                                            }
                                        }
                                    },
                                    onDismiss: {
                                        withAnimation(DesignTokens.springSnappy) {
                                            isEditingAddress = false
                                        }
                                    }
                                )
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                .transition(.scale(scale: 0.96, anchor: .leading).combined(with: .opacity))
                            } else if settings.showPathBar {
                                PathBarView(
                                    location: tab.location,
                                    onNavigate: { target in
                                        tab.navigate(to: target)
                                    },
                                    onBeginEditPath: {
                                        withAnimation(DesignTokens.springBouncy) {
                                            isEditingAddress = true
                                        }
                                    }
                                )
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                .transition(.opacity)
                            } else {
                                Spacer(minLength: 0)
                            }

                            if settings.showStatusBar {
                                StatusBarView(
                                    itemCount: tab.displayedItems.count,
                                    selectedCount: tab.selectedItemIDs.count,
                                    isArchive: tab.location.isArchive,
                                    isSearchActive: tab.isSearchActive
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, DesignTokens.floatingBottomPadding)
                }
            }
        }
        .onChange(of: addressBarToggleRequest?.nonce) { _, _ in
            if addressBarToggleRequest?.tabID == tab.id {
                withAnimation(DesignTokens.springBouncy) {
                    isEditingAddress.toggle()
                }
            }
        }
        .onChange(of: tab.id) { _, _ in
            isEditingAddress = false
        }
    }

    @ViewBuilder
    private var browserContent: some View {
        let displayed = tab.displayedItems
        let cutSet = clipboard.isCutActive ? clipboard.cutPaths : Set<String>()

        if paneViewMode == .list {
            FileTableView(
                items: displayed,
                selection: $tab.selectedItemIDs,
                pendingRenameID: $tab.pendingRenameID,
                currentLocation: tab.location,
                sortField: settings.sortField,
                sortOrder: settings.sortOrder,
                showLocationColumn: tab.isSearchActive || tab.location.isTag,
                cutPaths: cutSet,
                topInset: effectiveTopInset,
                bottomInset: effectiveBottomInset,
                actions: actions,
                onSortChange: { field in
                    settings.toggleSort(for: field)
                }
            )
        } else {
            FileIconGridView(
                items: displayed,
                selection: $tab.selectedItemIDs,
                pendingRenameID: $tab.pendingRenameID,
                currentLocation: tab.location,
                iconSize: CGFloat(settings.iconSize),
                sortField: settings.sortField,
                sortOrder: settings.sortOrder,
                cutPaths: cutSet,
                topInset: effectiveTopInset,
                bottomInset: effectiveBottomInset,
                actions: actions,
                onSortChange: { field in
                    settings.toggleSort(for: field)
                }
            )
        }
    }

    private var splitPaneMiniBar: some View {
        HStack(spacing: 6) {
            Button { tab.goBack() } label: {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.plain)
            .disabled(!tab.canGoBack)

            Button { tab.goForward() } label: {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.plain)
            .disabled(!tab.canGoForward)

            if isActivePane {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                    .shadow(color: Color.accentColor.opacity(0.65), radius: 3)
            } else {
                Circle()
                    .fill(Color.secondary.opacity(0.28))
                    .frame(width: 5, height: 5)
            }

            Image(systemName: tab.location.systemImageName)
                .font(.system(size: 10.5, weight: isActivePane ? .semibold : .regular))
                .foregroundStyle(isActivePane ? Color.accentColor : .secondary)

            Text(tab.title)
                .font(.system(size: 11, weight: isActivePane ? .semibold : .regular))
                .foregroundStyle(isActivePane ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if isActivePane {
                Text("当前")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }

            Spacer()

            Button {
                withAnimation(DesignTokens.springBouncy) {
                    tab.viewModeOverride = (paneViewMode == .list) ? .icon : .list
                }
            } label: {
                Image(systemName: paneViewMode == .list ? "square.grid.2x2" : "list.bullet")
                    .font(.system(size: 10.5))
                    .foregroundStyle(isActivePane ? Color.primary.opacity(0.8) : Color.secondary)
            }
            .buttonStyle(FiloJellyButtonStyle())
            .help("切换此窗格列表/图标视图")
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .filoGlassCapsule(interactive: false, tint: isActivePane ? Color.accentColor.opacity(0.22) : nil)
        .opacity(isActivePane ? 1.0 : 0.72)
        .animation(DesignTokens.springBouncy, value: isActivePane)
    }

    private var searchScopeBanner: some View {
        HStack(spacing: 10) {
            Text("搜索范围")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Picker("", selection: Binding(
                get: { tab.searchScope },
                set: { newScope in tab.updateSearch(scope: newScope) }
            )) {
                Text("此文件夹").tag(SearchScope.currentFolder)
                Text("已授权位置").tag(SearchScope.authorizedFolders)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 174)

            if tab.isSearching {
                ProgressView()
                    .controlSize(.mini)
                Text("正在索引…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Text("\(tab.searchResults.count) 项匹配")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("清除") {
                tab.updateSearch(query: "")
            }
            .controlSize(.small)
            .filoGlassButton()
        }
        .padding(.horizontal, 12)
        .frame(height: DesignTokens.toolbarBannerHeight + 4)
        .filoGlassCapsule(interactive: true)
    }

    private func archiveBanner(archiveURL: URL) -> some View {
        let label = ArchiveFormatRegistry.shared.descriptor(forFileName: archiveURL.lastPathComponent)?.displayName ?? "归档"
        return HStack(spacing: 8) {
            Image(systemName: ArchiveFormatRegistry.shared.descriptor(forFileName: archiveURL.lastPathComponent)?.sfSymbol ?? "doc.zipper")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.orange)
            Text("正在就地浏览：\(archiveURL.lastPathComponent)")
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
            Text("\(label) · 只读")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Button(tab.archiveForceGBK ? "已用 GBK 解码" : "GBK 解码") {
                tab.toggleArchiveGBK()
            }
            .controlSize(.small)
            .filoGlassButton(prominent: tab.archiveForceGBK)
            .help("当 Windows 打包的中文文件名乱码时切换 GB18030 解码")
            Button("访达显示") {
                FileOperations.revealInFinder([archiveURL])
            }
            .controlSize(.small)
            .filoGlassButton()
            Button("退出") {
                tab.navigate(to: .directory(archiveURL.deletingLastPathComponent()))
            }
            .controlSize(.small)
            .filoGlassButton(prominent: true)
        }
        .padding(.horizontal, 12)
        .frame(height: DesignTokens.toolbarBannerHeight + 4)
        .filoGlassCapsule(interactive: true, tint: .orange)
    }

    private func dmgBanner(info: MountedDmgInfo) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "externaldrive")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("已只读挂载 DMG：\(info.dmgURL.lastPathComponent)")
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
            Spacer()
            Button("访达显示") {
                FileOperations.revealInFinder([info.dmgURL])
            }
            .controlSize(.small)
            .filoGlassButton()
            Button("推出并关闭") {
                let backDir = info.dmgURL.deletingLastPathComponent()
                tab.navigate(to: .directory(backDir))
                Task.detached(priority: .userInitiated) {
                    try? DmgMounter.shared.detach(dmgURL: info.dmgURL)
                }
            }
            .controlSize(.small)
            .filoGlassButton(prominent: true)
        }
        .padding(.horizontal, 12)
        .frame(height: DesignTokens.toolbarBannerHeight + 4)
        .filoGlassCapsule(interactive: true, tint: .accentColor)
    }

    private func archivePasswordStateView(archiveURL: URL) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.doc")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.orange)
            Text("此归档已加密")
                .font(.system(size: 14, weight: .semibold))
            Text(tab.archivePasswordHint ?? "请输入密码以浏览「\(archiveURL.lastPathComponent)」内容")
                .font(.system(size: 12))
                .foregroundStyle(tab.archivePasswordHint != nil ? .red : .secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)

            SecureField("输入密码", text: $archivePasswordInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .onSubmit {
                    let pwd = archivePasswordInput
                    guard !pwd.isEmpty else { return }
                    archivePasswordInput = ""
                    tab.unlockArchive(password: pwd)
                }

            HStack(spacing: 8) {
                Button("返回目录") {
                    archivePasswordInput = ""
                    tab.navigate(to: .directory(archiveURL.deletingLastPathComponent()))
                }
                .filoGlassButton()
                Button("解锁浏览") {
                    let pwd = archivePasswordInput
                    guard !pwd.isEmpty else { return }
                    archivePasswordInput = ""
                    tab.unlockArchive(password: pwd)
                }
                .disabled(archivePasswordInput.isEmpty)
                .filoGlassButton(prominent: true)
            }
        }
        .padding(26)
        .filoGlassRounded(cornerRadius: 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTokens.contentBackground)
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            if tab.isSearchActive {
                if tab.isSearching {
                    ProgressView("正在搜索 “\(tab.searchQuery)”…")
                        .controlSize(.small)
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("没有找到匹配 “\(tab.searchQuery)” 的文件")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            } else if case .tag(let tag) = tab.location {
                Circle()
                    .fill(tag.color.opacity(0.85))
                    .frame(width: 26, height: 26)
                Text("没有标记为“\(tag.displayName)”的文件")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Text("在任意文件上右键即可设置 Finder 标签颜色")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            } else {
                Image(systemName: "folder")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("此文件夹为空")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                if tab.location.isDirectory {
                    HStack(spacing: 8) {
                        Button("新建文件夹") {
                            actions.newFolder()
                        }
                        .controlSize(.small)
                        .filoGlassButton()
                        Button("新建文件") {
                            actions.newFile("未命名文件.txt", "")
                        }
                        .controlSize(.small)
                        .filoGlassButton()
                    }
                }
            }
        }
        .padding(24)
        .filoGlassRounded(cornerRadius: 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTokens.contentBackground)
    }

    private func errorStateView(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.folder")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text("无法读取此位置")
                .font(.system(size: 14, weight: .semibold))
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            HStack(spacing: 10) {
                Button("开启完全磁盘访问…") {
                    SecurityScopeManager.shared.openFullDiskAccessSettings()
                }
                .filoGlassButton(prominent: true)
                Button("重试") {
                    tab.reload(preservingSelection: false)
                }
                .filoGlassButton()
            }
        }
        .padding(26)
        .filoGlassRounded(cornerRadius: 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTokens.contentBackground)
    }
}
