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
    var embeddedInCard: Bool = true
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

    /// DMG built-in installer layout applies only at the volume root, outside search,
    /// and unless the user explicitly switched this tab to list view.
    private var activeDmgLayout: DmgVolumeLayout? {
        guard let layout = tab.dmgLayout,
              let dir = tab.location.directoryURL,
              dir.standardizedFileURL.path == layout.volumeRoot.standardizedFileURL.path,
              !tab.isSearchActive,
              tab.viewModeOverride != .list else {
            return nil
        }
        return layout
    }

    private var isGlass: Bool {
        settings.theme == .liquidGlass
    }

    private var showsBanner: Bool {
        tab.isSearchActive || tab.location.isArchive || mountedDmgInfo != nil
    }

    private var splitHeaderHeight: CGFloat {
        isSplitMode ? 28 : 0
    }

    private var liquidGlassTopInset: CGFloat {
        topOverlayInset + splitHeaderHeight + (showsBanner ? DesignTokens.toolbarBannerHeight + 10 : 0)
    }

    private var liquidGlassBottomInset: CGFloat {
        if settings.showPathBar || settings.showStatusBar || isEditingAddress {
            return max(DesignTokens.liquidGlassPathBarHeight, DesignTokens.liquidGlassStatusBarHeight) + DesignTokens.floatingBottomPadding * 2
        }
        return 8
    }

    /// Minimal breathing room at the top/bottom of the scroll content inside the DuoGit card.
    private var contentInset: CGFloat { 4 }

    var body: some View {
        let displayed = tab.displayedItems
        Group {
            if isGlass {
                liquidGlassBody(displayed: displayed)
            } else {
                duoGitBody(displayed: displayed)
            }
        }
        .onChange(of: addressBarToggleRequest?.nonce) { _, _ in
            if addressBarToggleRequest?.tabID == tab.id {
                withAnimation(DesignTokens.springSnappy) {
                    isEditingAddress.toggle()
                }
            }
        }
        .onChange(of: tab.id) { _, _ in
            isEditingAddress = false
        }
    }

    @ViewBuilder
    private func duoGitBody(displayed: [FileItem]) -> some View {
        let paneBody = VStack(spacing: 0) {
            if isSplitMode {
                splitPaneMiniBar
                Rectangle().fill(FiloTheme.hairline).frame(height: 1)
            }

            if tab.isSearchActive {
                searchScopeBanner
                Rectangle().fill(FiloTheme.hairline).frame(height: 1)
            } else if case .archive(let archiveURL, _) = tab.location {
                archiveBanner(archiveURL: archiveURL)
                Rectangle().fill(FiloTheme.hairline).frame(height: 1)
            } else if let dmg = mountedDmgInfo {
                dmgBanner(info: dmg)
                Rectangle().fill(FiloTheme.hairline).frame(height: 1)
            }

            Group {
                if tab.archiveNeedsPassword, case .archive(let archiveURL, _) = tab.location {
                    archivePasswordStateView(archiveURL: archiveURL)
                } else if let errorMessage = tab.errorMessage {
                    errorStateView(message: errorMessage)
                } else if tab.isLoading && displayed.isEmpty && !tab.isSearchActive {
                    ProgressView("正在加载…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if displayed.isEmpty {
                    emptyStateView
                } else {
                    browserContent(displayed: displayed, topInset: contentInset, bottomInset: contentInset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if settings.showPathBar || settings.showStatusBar || isEditingAddress {
                Rectangle().fill(FiloTheme.hairline).frame(height: 1)
                bottomBar(displayedCount: displayed.count)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FiloTheme.surface)
        .overlay(alignment: .bottom) {
            if isEditingAddress {
                EditableAddressBarView(
                    currentLocation: tab.location,
                    popoverAbove: true,
                    theme: .duoGit,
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
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
                .transition(.opacity)
            }
        }

        if embeddedInCard {
            paneBody
        } else {
            paneBody
                .clipShape(RoundedRectangle(cornerRadius: FiloTheme.radiusCard, style: .continuous))
                .filoCard(
                    cornerRadius: FiloTheme.radiusCard,
                    stroke: (isSplitMode && isActivePane) ? FiloTheme.accentBorder : FiloTheme.borderCard
                )
        }
    }

    private func liquidGlassBody(displayed: [FileItem]) -> some View {
        let topInset = liquidGlassTopInset
        let bottomInset = liquidGlassBottomInset
        return ZStack {
            Group {
                if tab.archiveNeedsPassword, case .archive(let archiveURL, _) = tab.location {
                    archivePasswordStateView(archiveURL: archiveURL)
                } else if let errorMessage = tab.errorMessage {
                    errorStateView(message: errorMessage)
                } else if tab.isLoading && displayed.isEmpty && !tab.isSearchActive {
                    ProgressView("正在加载…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(DesignTokens.liquidGlassContentBackground)
                } else if displayed.isEmpty {
                    emptyStateView
                        .background(DesignTokens.liquidGlassContentBackground)
                } else {
                    browserContent(displayed: displayed, topInset: topInset, bottomInset: bottomInset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Soft top & bottom fade when scrolled beneath floating Liquid Glass chrome
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        DesignTokens.liquidGlassContentBackground.opacity(0.62),
                        DesignTokens.liquidGlassContentBackground.opacity(0.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: max(18, topInset + 10))
                .allowsHitTesting(false)

                Spacer()

                if settings.showPathBar || settings.showStatusBar {
                    LinearGradient(
                        colors: [
                            DesignTokens.liquidGlassContentBackground.opacity(0.0),
                            DesignTokens.liquidGlassContentBackground.opacity(0.55)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: bottomInset + 8)
                }
            }
            .allowsHitTesting(false)

            // Floating top split pane bar & search/archive/dmg banners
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

            // Floating Liquid Glass Path Bar & Status Pill at bottom
            if settings.showPathBar || settings.showStatusBar || isEditingAddress {
                VStack {
                    Spacer()
                    FiloGlassContainer(spacing: 8) {
                        HStack(alignment: .bottom, spacing: 8) {
                            if isEditingAddress {
                                EditableAddressBarView(
                                    currentLocation: tab.location,
                                    popoverAbove: true,
                                    theme: .liquidGlass,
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
                                    theme: .liquidGlass,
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
                                    itemCount: displayed.count,
                                    selectedCount: tab.selectedItemIDs.count,
                                    isArchive: tab.location.isArchive,
                                    isSearchActive: tab.isSearchActive,
                                    theme: .liquidGlass
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, DesignTokens.floatingBottomPadding)
                }
            }
        }
    }

    private func bottomBar(displayedCount: Int) -> some View {
        HStack(alignment: .center, spacing: 10) {
            if isEditingAddress {
                // EditableAddressBarView renders as a bottom overlay so autocomplete suggestions
                // expand upward over the file list without clipping or shifting scroll content.
                Spacer(minLength: 0)
            } else if settings.showPathBar {
                PathBarView(
                    location: tab.location,
                    theme: .duoGit,
                    onNavigate: { target in
                        tab.navigate(to: target)
                    },
                    onBeginEditPath: {
                        withAnimation(DesignTokens.springSnappy) {
                            isEditingAddress = true
                        }
                    }
                )
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
            } else {
                Spacer(minLength: 0)
            }

            if settings.showStatusBar && !isEditingAddress {
                StatusBarView(
                    itemCount: displayedCount,
                    selectedCount: tab.selectedItemIDs.count,
                    isArchive: tab.location.isArchive,
                    isSearchActive: tab.isSearchActive,
                    theme: .duoGit
                )
            }
        }
        .padding(.horizontal, 12)
        .frame(height: DesignTokens.pathBarHeight)
        .background(FiloTheme.surface)
    }

    @ViewBuilder
    private func browserContent(displayed: [FileItem], topInset: CGFloat, bottomInset: CGFloat) -> some View {
        let cutSet = clipboard.isCutActive ? clipboard.cutPaths : Set<String>()
        let revision = tab.displayRevisionToken

        if let layout = activeDmgLayout {
            DmgInstallerView(
                items: displayed.filter { !$0.isHidden },
                layout: layout,
                selection: $tab.selectedItemIDs,
                actions: actions,
                topInset: topInset,
                bottomInset: bottomInset,
                onNavigate: { target in
                    tab.navigate(to: target)
                }
            )
        } else if paneViewMode == .list {
            FileTableView(
                tabID: tab.id,
                itemsRevision: revision,
                items: displayed,
                folderSizes: tab.folderSizes,
                folderSizeRevision: tab.folderSizeRevision,
                calculateFolderSizes: settings.calculateFolderSizes,
                selection: $tab.selectedItemIDs,
                pendingRenameID: $tab.pendingRenameID,
                currentLocation: tab.location,
                sortField: settings.sortField,
                sortOrder: settings.sortOrder,
                showLocationColumn: tab.isSearchActive || tab.location.isTag,
                cutPaths: cutSet,
                topInset: topInset,
                bottomInset: bottomInset,
                theme: settings.theme,
                actions: actions,
                onSortChange: { field in
                    settings.toggleSort(for: field)
                }
            )
        } else {
            FileIconGridView(
                tabID: tab.id,
                itemsRevision: revision,
                items: displayed,
                selection: $tab.selectedItemIDs,
                pendingRenameID: $tab.pendingRenameID,
                currentLocation: tab.location,
                iconSize: CGFloat(settings.iconSize),
                sortField: settings.sortField,
                sortOrder: settings.sortOrder,
                cutPaths: cutSet,
                topInset: topInset,
                bottomInset: bottomInset,
                theme: settings.theme,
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
                Image(systemName: "chevron.left")
                    .font(FiloFont.label)
                    .foregroundStyle(tab.canGoBack ? FiloTheme.textPrimary : FiloTheme.textTertiary)
            }
            .buttonStyle(.plain)
            .disabled(!tab.canGoBack)

            Button { tab.goForward() } label: {
                Image(systemName: "chevron.right")
                    .font(FiloFont.label)
                    .foregroundStyle(tab.canGoForward ? FiloTheme.textPrimary : FiloTheme.textTertiary)
            }
            .buttonStyle(.plain)
            .disabled(!tab.canGoForward)

            Circle()
                .fill(isActivePane ? FiloTheme.accent : FiloTheme.statusIdle)
                .frame(width: 6, height: 6)

            Image(systemName: tab.location.systemImageName)
                .font(.system(size: 10.5, weight: isActivePane ? .semibold : .regular))
                .foregroundStyle(isActivePane ? FiloTheme.accent : FiloTheme.textSecondary)

            Text(tab.title)
                .font(FiloFont.label)
                .foregroundStyle(isActivePane ? FiloTheme.textPrimary : FiloTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if isActivePane {
                Text("当前")
                    .font(FiloFont.label)
                    .foregroundStyle(FiloTheme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(FiloTheme.accentSoft))
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }

            Spacer()

            Button {
                withAnimation(DesignTokens.springBouncy) {
                    tab.viewModeOverride = (paneViewMode == .list) ? .icon : .list
                }
            } label: {
                Image(systemName: paneViewMode == .list ? "square.grid.2x2" : "list.bullet")
                    .font(FiloFont.caption)
                    .foregroundStyle(isActivePane ? FiloTheme.textPrimary : FiloTheme.textSecondary)
            }
            .buttonStyle(FiloJellyButtonStyle())
            .help("切换此窗格列表/图标视图")
        }
        .padding(.horizontal, isGlass ? 10 : 12)
        .frame(height: isGlass ? 26 : 32)
        .modifier(BannerSurfaceModifier(
            isGlass: isGlass,
            duoBackground: isActivePane ? FiloTheme.accentSoft.opacity(0.65) : FiloTheme.surfaceSubtle,
            glassTint: isActivePane ? Color.accentColor.opacity(0.22) : nil,
            glassInteractive: false
        ))
        .opacity((isGlass && !isActivePane) ? 0.72 : 1.0)
        .animation(DesignTokens.springSnappy, value: isActivePane)
    }

    private var searchScopeBanner: some View {
        HStack(spacing: 10) {
            Text("搜索范围")
                .font(FiloFont.label)
                .foregroundStyle(FiloTheme.textSecondary)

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
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
            } else {
                Text("\(tab.searchResults.count) 项匹配")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
            }

            Spacer()

            Button("清除") {
                tab.updateSearch(query: "")
            }
            .controlSize(.small)
            .filoButton()
        }
        .padding(.horizontal, isGlass ? 12 : 14)
        .frame(height: isGlass ? (DesignTokens.toolbarBannerHeight + 4) : 38)
        .modifier(BannerSurfaceModifier(
            isGlass: isGlass,
            duoBackground: FiloTheme.surfaceSubtle,
            glassTint: nil,
            glassInteractive: true
        ))
    }

    private func archiveBanner(archiveURL: URL) -> some View {
        let label = ArchiveFormatRegistry.shared.descriptor(forFileName: archiveURL.lastPathComponent)?.displayName ?? "归档"
        return HStack(spacing: 8) {
            Image(systemName: ArchiveFormatRegistry.shared.descriptor(forFileName: archiveURL.lastPathComponent)?.sfSymbol ?? "doc.zipper")
                .font(FiloFont.label)
                .foregroundStyle(FiloTheme.accent)
            Text("正在就地浏览：\(archiveURL.lastPathComponent)")
                .font(FiloFont.label)
                .foregroundStyle(FiloTheme.textPrimary)
                .lineLimit(1)
            Text("\(label) · 只读")
                .font(FiloFont.caption)
                .foregroundStyle(FiloTheme.textSecondary)
            Spacer()
            Button(tab.archiveForceGBK ? "已用 GBK 解码" : "GBK 解码") {
                tab.toggleArchiveGBK()
            }
            .controlSize(.small)
            .filoButton(prominent: tab.archiveForceGBK)
            .help("当 Windows 打包的中文文件名乱码时切换 GB18030 解码")
            Button("访达显示") {
                FileOperations.revealInFinder([archiveURL])
            }
            .controlSize(.small)
            .filoButton()
            Button("退出") {
                tab.navigate(to: .directory(archiveURL.deletingLastPathComponent()))
            }
            .controlSize(.small)
            .filoButton(prominent: true)
        }
        .padding(.horizontal, isGlass ? 12 : 14)
        .frame(height: isGlass ? (DesignTokens.toolbarBannerHeight + 4) : 38)
        .modifier(BannerSurfaceModifier(
            isGlass: isGlass,
            duoBackground: FiloTheme.accentSoft.opacity(0.55),
            glassTint: .orange,
            glassInteractive: true
        ))
    }

    private func dmgBanner(info: MountedDmgInfo) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "externaldrive")
                .font(FiloFont.label)
                .foregroundStyle(FiloTheme.accent)
            Text("已只读挂载 DMG：\(info.dmgURL.lastPathComponent)")
                .font(FiloFont.label)
                .foregroundStyle(FiloTheme.textPrimary)
                .lineLimit(1)
            Spacer()
            if tab.dmgLayout != nil {
                Button(tab.viewModeOverride == .list ? "布局视图" : "列表视图") {
                    withAnimation(DesignTokens.springSnappy) {
                        tab.viewModeOverride = (tab.viewModeOverride == .list) ? .icon : .list
                    }
                }
                .controlSize(.small)
                .filoButton()
                .help("在 DMG 内置安装布局与普通列表视图之间切换")
            }
            Button("访达显示") {
                FileOperations.revealInFinder([info.dmgURL])
            }
            .controlSize(.small)
            .filoButton()
            Button("推出并关闭") {
                actions.ejectDmg(info)
            }
            .controlSize(.small)
            .filoButton(prominent: true)
        }
        .padding(.horizontal, isGlass ? 12 : 14)
        .frame(height: isGlass ? (DesignTokens.toolbarBannerHeight + 4) : 38)
        .modifier(BannerSurfaceModifier(
            isGlass: isGlass,
            duoBackground: FiloTheme.accentSoft.opacity(0.55),
            glassTint: .accentColor,
            glassInteractive: true
        ))
    }

    private func archivePasswordStateView(archiveURL: URL) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.doc")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(FiloTheme.textTertiary)
            Text("此归档已加密")
                .font(FiloFont.title)
                .foregroundStyle(FiloTheme.textPrimary)
            Text(tab.archivePasswordHint ?? "请输入密码以浏览「\(archiveURL.lastPathComponent)」内容")
                .font(FiloFont.body)
                .foregroundStyle(tab.archivePasswordHint != nil ? FiloTheme.statusFailed : FiloTheme.textSecondary)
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
                .filoButton()
                Button("解锁浏览") {
                    let pwd = archivePasswordInput
                    guard !pwd.isEmpty else { return }
                    archivePasswordInput = ""
                    tab.unlockArchive(password: pwd)
                }
                .disabled(archivePasswordInput.isEmpty)
                .filoButton(prominent: true)
            }
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        .foregroundStyle(FiloTheme.textTertiary)
                    Text("没有找到匹配 “\(tab.searchQuery)” 的文件")
                        .font(FiloFont.body)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
            } else if case .tag(let tag) = tab.location {
                Circle()
                    .fill(tag.color.opacity(0.85))
                    .frame(width: 26, height: 26)
                Text("没有标记为“\(tag.displayName)”的文件")
                    .font(FiloFont.body)
                    .foregroundStyle(FiloTheme.textSecondary)
                Text("在任意文件上右键即可设置 Finder 标签颜色")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textTertiary)
            } else {
                Image(systemName: "folder")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(FiloTheme.textTertiary)
                Text("此文件夹为空")
                    .font(FiloFont.body)
                    .foregroundStyle(FiloTheme.textSecondary)
                if tab.location.isDirectory {
                    HStack(spacing: 8) {
                        Button("新建文件夹") {
                            actions.newFolder()
                        }
                        .controlSize(.small)
                        .filoButton()
                        Button("新建文件") {
                            actions.newFile("未命名文件.txt", "")
                        }
                        .controlSize(.small)
                        .filoButton()
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func isPermissionErrorMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("operation not permitted")
            || lower.contains("permission denied")
            || lower.contains("not authorized")
            || lower.contains("code=257")
            || message.contains("无权限")
            || message.contains("没有权限")
            || message.contains("不允许")
    }

    private func errorStateView(message: String) -> some View {
        let isArchiveFailure = tab.location.isArchive && !isPermissionErrorMessage(message)
        let isPermissionFailure = isPermissionErrorMessage(message)
            || (!tab.location.isArchive && !SecurityScopeManager.shared.hasFullDiskAccess)
        let isUnsupportedArchive = isArchiveFailure
            && (message.localizedCaseInsensitiveContains("Cannot open the file as archive")
                || message.localizedCaseInsensitiveContains("Is not archive"))

        let iconName: String = isArchiveFailure
            ? "externaldrive.badge.exclamationmark"
            : (isPermissionFailure ? "lock.folder" : "exclamationmark.triangle")
        let titleText: String = isArchiveFailure ? "无法展开此归档 / 镜像" : "无法读取此位置"
        let displayMessage: String = isUnsupportedArchive
            ? "该文件不是受支持的归档或文件系统镜像格式（例如虚拟机交换文件、原始裸镜像或文件已损坏），无法直接浏览内部内容。"
            : message

        return VStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(FiloTheme.textTertiary)
            Text(titleText)
                .font(FiloFont.title)
                .foregroundStyle(FiloTheme.textPrimary)
            Text(displayMessage)
                .font(FiloFont.body)
                .foregroundStyle(FiloTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 10) {
                if isArchiveFailure {
                    if tab.canGoUp {
                        Button("返回所在目录") {
                            tab.goUp()
                        }
                        .filoButton(prominent: true)
                    }
                    if let archiveURL = tab.location.archiveInfo?.archiveURL {
                        Button("在访达中显示") {
                            FileOperations.revealInFinder([archiveURL])
                        }
                        .filoButton()
                    }
                    Button("重试") {
                        tab.reload(preservingSelection: false)
                    }
                    .filoButton()
                } else {
                    if isPermissionFailure {
                        Button("开启完全磁盘访问…") {
                            SecurityScopeManager.shared.openFullDiskAccessSettings()
                        }
                        .filoButton(prominent: true)
                    } else if tab.canGoUp {
                        Button("返回上一级") {
                            tab.goUp()
                        }
                        .filoButton(prominent: true)
                    }
                    Button("重试") {
                        tab.reload(preservingSelection: false)
                    }
                    .filoButton()
                }
            }
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct BannerSurfaceModifier: ViewModifier {
    let isGlass: Bool
    let duoBackground: Color
    let glassTint: Color?
    let glassInteractive: Bool

    func body(content: Content) -> some View {
        if isGlass {
            content.filoGlassCapsule(interactive: glassInteractive, tint: glassTint)
        } else {
            content.background(duoBackground)
        }
    }
}
