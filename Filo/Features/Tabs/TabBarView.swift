import AppKit
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let filoTabID = UTType(exportedAs: "app.filo.tab-id", conformingTo: .plainText)
}

struct TabBarView: View {
    @ObservedObject var tabManager: TabManager
    @ObservedObject var settings: AppSettings
    var embeddedInCard: Bool = true
    var onOpenDiskAnalysis: (() -> Void)? = nil
    let onDropFilesToTab: ([URL], URL, Bool) -> Void

    @Namespace private var tabGlassNamespace
    @State private var draggingTabID: UUID?
    @State private var fileDropHoveredTabID: UUID?
    @State private var newGroupTargetTabID: UUID?
    @State private var newGroupName: String = ""
    @State private var newGroupColor: FinderTag = .blue
    @State private var renamingGroupID: UUID?
    @State private var renameGroupText: String = ""
    @State private var visualSelectedTabID: UUID?
    @State private var hoveredTabID: UUID?
    @State private var tabBarWidth: CGFloat = 0
    @State private var fallbackCapacityBytes: Int64?

    private var activeAvailableCapacity: Int64? {
        tabManager.activeTab.availableCapacityBytes ?? fallbackCapacityBytes
    }

    private var groupedTabSections: [(group: TabGroup?, tabs: [BrowserTab])] {
        var result: [(TabGroup?, [BrowserTab])] = []
        let groupMap = Dictionary(uniqueKeysWithValues: settings.tabGroups.map { ($0.id, $0) })

        for group in settings.tabGroups {
            let members = tabManager.tabs.filter { $0.groupID == group.id }
            if !members.isEmpty {
                result.append((group, members))
            }
        }
        let ungrouped = tabManager.tabs.filter { tab in
            guard let gid = tab.groupID else { return true }
            return groupMap[gid] == nil
        }
        if !ungrouped.isEmpty {
            result.append((nil, ungrouped))
        }
        return result
    }

    var body: some View {
        let selectedID = visualSelectedTabID ?? tabManager.primarySelectedTab.id
        let sections = groupedTabSections
        let visibleTabs: [BrowserTab] = sections.flatMap { section -> [BrowserTab] in
            if let group = section.group, group.isCollapsed {
                return []
            }
            return section.tabs
        }
        let groupChipCount = sections.reduce(0) { $0 + ($1.group != nil ? 1 : 0) }
        let groupChipsWidth = sections.reduce(CGFloat(0)) { partial, section in
            guard let group = section.group else { return partial }
            return partial + TabBarLayout.groupChipWidth(
                name: group.name,
                count: section.tabs.count,
                isCollapsed: group.isCollapsed
            )
        }
        let tabWidths = TabBarLayout.computeWidths(
            tabs: visibleTabs,
            selectedID: selectedID,
            hoveredID: hoveredTabID,
            availableWidth: tabBarWidth,
            groupChipsWidth: groupChipsWidth,
            groupChipCount: groupChipCount
        )
        let totalItemCount = visibleTabs.count + groupChipCount
        let totalGaps = CGFloat(max(0, totalItemCount - 1)) * TabBarLayout.itemSpacing
        let totalContentWidth = tabWidths.values.reduce(0, +)
            + groupChipsWidth
            + totalGaps
            + TabBarLayout.containerPadding * 2
        let isGlass = (settings.theme == .liquidGlass)
        let trailingSpacerWidth = max(0, tabBarWidth - totalContentWidth - TabBarLayout.itemSpacing)
        let scrollContent = ScrollViewReader { scrollProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: TabBarLayout.itemSpacing) {
                    ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                        if let group = section.group {
                            groupChip(group: group, count: section.tabs.count)
                            if !group.isCollapsed {
                                ForEach(section.tabs) { tab in
                                    tabRow(
                                        tab: tab,
                                        selectedID: selectedID,
                                        width: tabWidths[tab.id] ?? TabBarLayout.iconOnlyWidth,
                                        groupColor: group.color
                                    )
                                    .id(tab.id)
                                }
                            }
                        } else {
                            ForEach(section.tabs) { tab in
                                tabRow(
                                    tab: tab,
                                    selectedID: selectedID,
                                    width: tabWidths[tab.id] ?? TabBarLayout.iconOnlyWidth,
                                    groupColor: nil
                                )
                                .id(tab.id)
                            }
                        }
                    }

                    if trailingSpacerWidth > 1 {
                        Color.clear
                            .frame(width: trailingSpacerWidth, height: isGlass ? DesignTokens.liquidGlassTabBarHeight - 6 : DesignTokens.tabBarHeight - 10)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                withAnimation(DesignTokens.springBouncy) {
                                    _ = tabManager.openNewTab()
                                }
                            }
                    }
                }
                .padding(.vertical, isGlass ? TabBarLayout.containerPadding : 4)
                .padding(.horizontal, isGlass ? TabBarLayout.containerPadding : 2)
                .background(TabBarWheelScrollBridge())
                .animation(TabBarLayout.switchAnimation, value: selectedID)
                .animation(TabBarLayout.hoverAnimation, value: hoveredTabID)
                .animation(DesignTokens.springBouncy, value: tabManager.tabs.map(\.id))
                .animation(DesignTokens.springBouncy, value: settings.tabGroups.map(\.isCollapsed))
            }
            .onChange(of: tabManager.primarySelectedTab.id) { _, newID in
                guard totalContentWidth > tabBarWidth + 1 else { return }
                DispatchQueue.main.async {
                    guard tabManager.primarySelectedTab.id == newID else { return }
                    withAnimation(DesignTokens.springSilk) {
                        scrollProxy.scrollTo(newID)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        if abs(tabBarWidth - geo.size.width) > 0.5 {
                            tabBarWidth = geo.size.width
                        }
                    }
                    .onChange(of: geo.size.width) { _, newWidth in
                        if abs(tabBarWidth - newWidth) > 0.5 {
                            tabBarWidth = newWidth
                        }
                    }
            }
        )

        Group {
            if isGlass {
                FiloGlassContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        scrollContent
                            .frame(height: DesignTokens.liquidGlassTabBarHeight)
                            .filoGlassCapsule(interactive: false)

                        Button {
                            withAnimation(DesignTokens.springBouncy) {
                                _ = tabManager.openNewTab()
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary.opacity(0.85))
                                .frame(width: DesignTokens.liquidGlassTabBarHeight, height: DesignTokens.liquidGlassTabBarHeight)
                                .contentShape(Circle())
                        }
                        .buttonStyle(FiloJellyButtonStyle(scaleDown: 0.86))
                        .filoGlassCapsule(interactive: true)
                        .help("新建标签页 (⌘T)")

                        if let capacityBytes = activeAvailableCapacity {
                            Button {
                                onOpenDiskAnalysis?()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "internaldrive")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                    Text("可用 \(FileFormatting.formatSize(capacityBytes))")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: DesignTokens.liquidGlassTabBarHeight)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(FiloJellyButtonStyle(scaleDown: 0.94))
                            .filoGlassCapsule(interactive: true)
                            .help("点击打开磁盘空间分析")
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, DesignTokens.tabBarTopPadding)
                .padding(.bottom, DesignTokens.tabBarBottomPadding)
            } else {
                HStack(spacing: 6) {
                    scrollContent

                    Button {
                        withAnimation(DesignTokens.springBouncy) {
                            _ = tabManager.openNewTab()
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(FiloHeaderButtonStyle())
                    .help("新建标签页 (⌘T)")

                    if let capacityBytes = activeAvailableCapacity {
                        Button {
                            onOpenDiskAnalysis?()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "internaldrive")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(FiloTheme.textTertiary)
                                Text("可用 \(FileFormatting.formatSize(capacityBytes))")
                                    .font(.system(size: 11.5, weight: .regular))
                                    .foregroundStyle(FiloTheme.textTertiary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous))
                        }
                        .buttonStyle(FiloHeaderButtonStyle())
                        .help("点击打开磁盘空间分析")
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 40)
                .background(FiloTheme.surface)
                .modifier(TabBarCardContainerModifier(embeddedInCard: embeddedInCard))
            }
        }
        .onAppear {
            visualSelectedTabID = tabManager.primarySelectedTab.id
            if fallbackCapacityBytes == nil {
                Task.detached(priority: .utility) {
                    let cap = FileOperations.availableCapacity(for: URL(fileURLWithPath: "/"))
                    await MainActor.run {
                        fallbackCapacityBytes = cap
                    }
                }
            }
        }
        .onChange(of: tabManager.primarySelectedTab.id) { _, newID in
            if visualSelectedTabID != newID {
                withAnimation(TabBarLayout.switchAnimation) {
                    visualSelectedTabID = newID
                }
            }
        }
        .onChange(of: tabManager.tabs.map(\.id)) { _, ids in
            if let hoveredTabID, !ids.contains(hoveredTabID) {
                self.hoveredTabID = nil
            }
        }
        .sheet(isPresented: Binding(
            get: { newGroupTargetTabID != nil },
            set: { if !$0 { newGroupTargetTabID = nil } }
        )) {
            createGroupSheet
        }
        .sheet(isPresented: Binding(
            get: { renamingGroupID != nil },
            set: { if !$0 { renamingGroupID = nil } }
        )) {
            renameGroupSheet
        }
    }

    @ViewBuilder
    private func groupChip(group: TabGroup, count: Int) -> some View {
        Button {
            withAnimation(DesignTokens.springBouncy) {
                tabManager.toggleGroupCollapsed(id: group.id)
            }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(group.color.color)
                    .frame(width: 7, height: 7)
                Text(group.name)
                    .font(FiloFont.label)
                    .foregroundStyle(group.color.color)
                    .lineLimit(1)
                if group.isCollapsed {
                    Text("\(count)")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(group.color.color.opacity(0.85))
                }
                Image(systemName: group.isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(group.color.color.opacity(0.8))
            }
            .padding(.horizontal, 8)
            .frame(height: DesignTokens.tabBarHeight - 8)
            .filoCapsule(
                fill: group.color.color.opacity(0.10),
                stroke: group.color.color.opacity(0.24),
                interactive: true
            )
        }
        .buttonStyle(FiloJellyButtonStyle())
        .contextMenu {
            Button(group.isCollapsed ? "展开分组" : "折叠分组") {
                tabManager.toggleGroupCollapsed(id: group.id)
            }
            Button("在分组内新建标签页") {
                _ = tabManager.openNewTab(groupID: group.id)
            }
            Button("重命名分组…") {
                renameGroupText = group.name
                renamingGroupID = group.id
            }
            Menu("分组颜色") {
                ForEach(FinderTag.allCases) { tag in
                    Button {
                        tabManager.recolorGroup(id: group.id, color: tag)
                    } label: {
                        Label(tag.displayName, systemImage: group.color == tag ? "checkmark.circle.fill" : "circle.fill")
                    }
                }
            }
            Divider()
            Button("解散分组（保留标签页）") {
                tabManager.deleteGroup(id: group.id, closeTabs: false)
            }
            Button("关闭分组及标签页", role: .destructive) {
                tabManager.deleteGroup(id: group.id, closeTabs: true)
            }
        }
    }

    @ViewBuilder
    private func tabRow(tab: BrowserTab, selectedID: UUID, width: CGFloat, groupColor: FinderTag?) -> some View {
        TabItemView(
            tab: tab,
            width: width,
            theme: settings.theme,
            isSelected: tab.id == selectedID,
            isHovering: hoveredTabID == tab.id,
            canClose: tabManager.tabs.count > 1,
            isFileDropTargeted: fileDropHoveredTabID == tab.id,
            groupColor: groupColor,
            namespace: tabGlassNamespace,
            onHoverChange: { hovering in
                withAnimation(TabBarLayout.hoverAnimation) {
                    if hovering {
                        hoveredTabID = tab.id
                    } else if hoveredTabID == tab.id {
                        hoveredTabID = nil
                    }
                }
            },
            onSelect: {
                guard tab.id != tabManager.primarySelectedTab.id || tabManager.activePaneIndex != 0 else { return }
                // Switch underlying AppKit file browser immediately without animating content,
                // while gliding the Liquid Glass tab pill smoothly in a single pass.
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) {
                    tabManager.selectTab(id: tab.id)
                }
                withAnimation(TabBarLayout.switchAnimation) {
                    visualSelectedTabID = tab.id
                }
            },
            onClose: {
                if hoveredTabID == tab.id {
                    hoveredTabID = nil
                }
                withAnimation(DesignTokens.springBouncy) {
                    tabManager.closeTab(id: tab.id)
                }
            }
        )
        .transition(.asymmetric(
            insertion: .scale(scale: 0.78).combined(with: .opacity),
            removal: .scale(scale: 0.72).combined(with: .opacity)
        ))
        .onDrag {
            hoveredTabID = nil
            draggingTabID = tab.id
            return NSItemProvider(object: "filo-tab:\(tab.id.uuidString)" as NSString)
        }
        .onDrop(
            of: [.fileURL, .plainText, .text],
            delegate: TabDropDelegate(
                targetTab: tab,
                tabManager: tabManager,
                draggingTabID: $draggingTabID,
                fileDropHoveredTabID: $fileDropHoveredTabID,
                onDropFilesToTab: onDropFilesToTab
            )
        )
        .contextMenu {
            Button("新建标签页") {
                _ = tabManager.openNewTab(at: tab.location, groupID: tab.groupID)
            }
            Button("复制标签页") {
                tabManager.duplicateTab(id: tab.id)
            }
            Divider()
            Menu("标签分组") {
                Button("新建分组…") {
                    newGroupName = ""
                    newGroupColor = .blue
                    newGroupTargetTabID = tab.id
                }
                if !settings.tabGroups.isEmpty {
                    Divider()
                    ForEach(settings.tabGroups) { group in
                        Button {
                            tabManager.assignTab(tab.id, toGroup: group.id)
                        } label: {
                            HStack {
                                Text(group.name)
                                if tab.groupID == group.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                if tab.groupID != nil {
                    Divider()
                    Button("移出分组") {
                        tabManager.assignTab(tab.id, toGroup: nil)
                    }
                }
            }
            Divider()
            Button("关闭标签页") {
                tabManager.closeTab(id: tab.id)
            }
            .disabled(tabManager.tabs.count <= 1)
            Button("关闭其他标签页") {
                tabManager.closeOtherTabs(keeping: tab.id)
            }
            .disabled(tabManager.tabs.count <= 1)
            Divider()
            Button("重新打开关闭的标签页") {
                tabManager.reopenLastClosedTab()
            }
            .disabled(!tabManager.canReopenClosedTab)
        }
    }

    private var createGroupSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建标签分组")
                .font(FiloFont.title)
                .foregroundStyle(FiloTheme.textPrimary)
            TextField("分组名称（如：设计稿、项目 A）", text: $newGroupName)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                Text("配色")
                    .font(FiloFont.caption)
                    .foregroundStyle(FiloTheme.textSecondary)
                ForEach(FinderTag.allCases) { tag in
                    Button {
                        newGroupColor = tag
                    } label: {
                        Circle()
                            .fill(tag.color)
                            .frame(width: 18, height: 18)
                            .overlay(
                                Circle().strokeBorder(newGroupColor == tag ? Color.primary : Color.clear, lineWidth: 2)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                Spacer()
                Button("取消") { newGroupTargetTabID = nil }
                    .filoButton()
                Button("创建") {
                    let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
                    tabManager.createGroup(
                        name: name.isEmpty ? "分组 \(settings.tabGroups.count + 1)" : name,
                        color: newGroupColor,
                        assignTabID: newGroupTargetTabID
                    )
                    newGroupTargetTabID = nil
                }
                .keyboardShortcut(.defaultAction)
                .filoButton(prominent: true)
            }
        }
        .padding(18)
        .frame(width: 320)
    }

    private var renameGroupSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("重命名标签分组")
                .font(FiloFont.title)
                .foregroundStyle(FiloTheme.textPrimary)
            TextField("分组名称", text: $renameGroupText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { renamingGroupID = nil }
                    .filoButton()
                Button("保存") {
                    if let gid = renamingGroupID {
                        tabManager.renameGroup(id: gid, name: renameGroupText)
                    }
                    renamingGroupID = nil
                }
                .keyboardShortcut(.defaultAction)
                .filoButton(prominent: true)
            }
        }
        .padding(18)
        .frame(width: 280)
    }
}

@MainActor
private enum TabBarLayout {
    static let iconOnlyWidth: CGFloat = 34
    static let compactTextThreshold: CGFloat = 56
    static let relaxedMinWidth: CGFloat = 106
    static let activeMinWidth: CGFloat = 96
    static let maxWidth: CGFloat = 204
    static let itemSpacing: CGFloat = 4
    static let containerPadding: CGFloat = 3
    static let switchAnimation = Animation.spring(duration: 0.34, bounce: 0.34)
    static let hoverAnimation = Animation.spring(duration: 0.24, bounce: 0.14)

    private static let regularTitleFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let semiboldTitleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let groupTitleFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let groupCountFont = NSFont.systemFont(ofSize: 9.5, weight: .bold)
    private static var titleWidthCache: [String: CGFloat] = [:]

    static func measureTitleWidth(_ title: String, isSelected: Bool) -> CGFloat {
        let key = isSelected ? "b:\(title)" : "r:\(title)"
        if let cached = titleWidthCache[key] {
            return cached
        }
        let font = isSelected ? semiboldTitleFont : regularTitleFont
        let width = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        if titleWidthCache.count > 500 {
            titleWidthCache.removeAll(keepingCapacity: true)
        }
        titleWidthCache[key] = width
        return width
    }

    static func groupChipWidth(name: String, count: Int, isCollapsed: Bool) -> CGFloat {
        let nameWidth = ceil((name as NSString).size(withAttributes: [.font: groupTitleFont]).width)
        // padding(8*2) + dot(7) + spacing(4) + name + spacing(4) + chevron(10)
        var width: CGFloat = 41 + nameWidth
        if isCollapsed {
            let countWidth = ceil(("\(count)" as NSString).size(withAttributes: [.font: groupCountFont]).width)
            width += 4 + countWidth
        }
        return width
    }

    static func naturalWidth(for title: String, isSelected: Bool) -> CGFloat {
        // padding(10*2) + icon(16) + spacing(6) + small slack(2)
        let raw = measureTitleWidth(title, isSelected: isSelected) + 44
        return min(max(raw, activeMinWidth), maxWidth)
    }

    static func relaxedWidth(for title: String, isSelected: Bool) -> CGFloat {
        let raw = measureTitleWidth(title, isSelected: isSelected) + 44
        return min(max(raw, relaxedMinWidth), maxWidth)
    }

    static func computeWidths(
        tabs: [BrowserTab],
        selectedID: UUID,
        hoveredID: UUID?,
        availableWidth: CGFloat,
        groupChipsWidth: CGFloat,
        groupChipCount: Int
    ) -> [UUID: CGFloat] {
        guard !tabs.isEmpty else { return [:] }
        guard availableWidth > 0 else {
            return Dictionary(uniqueKeysWithValues: tabs.map {
                ($0.id, relaxedWidth(for: $0.title, isSelected: $0.id == selectedID))
            })
        }

        let itemCount = tabs.count + groupChipCount
        let totalGaps = CGFloat(max(0, itemCount - 1)) * itemSpacing
        let budget = availableWidth - containerPadding * 2 - groupChipsWidth - totalGaps

        let relaxedMap = Dictionary(uniqueKeysWithValues: tabs.map {
            ($0.id, relaxedWidth(for: $0.title, isSelected: $0.id == selectedID))
        })
        var widths: [UUID: CGFloat] = [:]

        if relaxedMap.values.reduce(0, +) <= budget {
            widths = relaxedMap
        } else {
            let activeTab = tabs.first(where: { $0.id == selectedID })
            let activeWidth = activeTab.map { naturalWidth(for: $0.title, isSelected: true) } ?? 0
            if let activeTab {
                widths[activeTab.id] = activeWidth
            }

            let inactiveTabs = tabs.filter { $0.id != selectedID }
            if !inactiveTabs.isEmpty {
                let remaining = budget - activeWidth
                let equalShare = remaining / CGFloat(inactiveTabs.count)
                if equalShare < compactTextThreshold {
                    for tab in inactiveTabs {
                        widths[tab.id] = iconOnlyWidth
                    }
                } else {
                    let allocated = allocateWaterFilled(
                        tabs: inactiveTabs,
                        relaxedMap: relaxedMap,
                        budget: remaining
                    )
                    for (id, w) in allocated {
                        widths[id] = w < compactTextThreshold ? iconOnlyWidth : w
                    }
                }
            }
        }

        // Expand hovered tab independently so tabs to its left never shift under the pointer.
        if let hoveredID, let hoveredTab = tabs.first(where: { $0.id == hoveredID }) {
            let current = widths[hoveredID] ?? iconOnlyWidth
            let expanded = naturalWidth(for: hoveredTab.title, isSelected: hoveredID == selectedID)
            if expanded > current {
                widths[hoveredID] = expanded
            }
        }

        return widths
    }

    private static func allocateWaterFilled(
        tabs: [BrowserTab],
        relaxedMap: [UUID: CGFloat],
        budget: CGFloat
    ) -> [UUID: CGFloat] {
        var result: [UUID: CGFloat] = [:]
        var remainingBudget = budget
        var pending = tabs.sorted { (relaxedMap[$0.id] ?? relaxedMinWidth) < (relaxedMap[$1.id] ?? relaxedMinWidth) }

        while !pending.isEmpty {
            let share = remainingBudget / CGFloat(pending.count)
            let shortest = pending[0]
            let shortestRelaxed = relaxedMap[shortest.id] ?? relaxedMinWidth
            if shortestRelaxed <= share {
                result[shortest.id] = shortestRelaxed
                remainingBudget -= shortestRelaxed
                pending.removeFirst()
            } else {
                for tab in pending {
                    result[tab.id] = share
                }
                break
            }
        }
        return result
    }
}

private struct TabItemView: View {
    @ObservedObject var tab: BrowserTab
    let width: CGFloat
    let theme: AppTheme
    let isSelected: Bool
    let isHovering: Bool
    let canClose: Bool
    let isFileDropTargeted: Bool
    let groupColor: FinderTag?
    let namespace: Namespace.ID
    let onHoverChange: (Bool) -> Void
    let onSelect: () -> Void
    let onClose: () -> Void

    private var showsTitle: Bool {
        isSelected || isHovering || width >= TabBarLayout.compactTextThreshold
    }

    private var isCompact: Bool {
        !showsTitle
    }

    private var horizontalPadding: CGFloat {
        isCompact ? 0 : (width < 82 ? 7 : 10)
    }

    private var contentSpacing: CGFloat {
        isCompact ? 0 : (width < 82 ? 4 : 6)
    }

    var body: some View {
        let isGlass = (theme == .liquidGlass)
        Button(action: onSelect) {
            HStack(spacing: contentSpacing) {
                ZStack {
                    if canClose && isHovering {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(isGlass ? .secondary : FiloTheme.textSecondary)
                            .frame(width: 15, height: 15)
                            .background(Circle().fill(isGlass ? Color.primary.opacity(0.08) : FiloTheme.surfaceHover))
                            .highPriorityGesture(
                                TapGesture().onEnded { onClose() }
                            )
                            .help("关闭标签页 (⌘W)")
                    } else {
                        tabIcon
                            .frame(width: 14, height: 14)
                    }
                }
                .frame(width: 16, height: 16)

                if showsTitle {
                    Text(tab.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isGlass ? (isSelected ? .primary : .secondary) : (isSelected ? FiloTheme.accent : FiloTheme.textSecondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .transition(.opacity)

                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .frame(width: width, height: 28, alignment: isCompact ? .center : .leading)
            .clipped()
            .background {
                if isGlass {
                    if isSelected {
                        Color.clear
                            .filoGlassCapsule(
                                interactive: true,
                                tint: isFileDropTargeted ? .accentColor : (groupColor?.color ?? .accentColor.opacity(0.18))
                            )
                            .matchedGeometryEffect(id: "filoActiveTabPill", in: namespace)
                            .shadow(color: Color.black.opacity(0.10), radius: 5, y: 1.5)
                    } else if isFileDropTargeted {
                        Capsule()
                            .fill(Color.accentColor.opacity(0.22))
                            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 0.9))
                    } else if isHovering {
                        Capsule()
                            .fill(Color.primary.opacity(0.06))
                    }
                } else {
                    let pill = RoundedRectangle(cornerRadius: FiloTheme.radiusChip, style: .continuous)
                    if isSelected {
                        pill
                            .fill(isFileDropTargeted ? FiloTheme.accent.opacity(0.22) : FiloTheme.accentSoft)
                            .matchedGeometryEffect(id: "filoActiveTabPill", in: namespace)
                    } else if isFileDropTargeted {
                        pill
                            .fill(FiloTheme.accentSoft)
                            .overlay(pill.strokeBorder(FiloTheme.accentBorder, lineWidth: 1))
                    } else if isHovering {
                        pill.fill(FiloTheme.surfaceHover)
                    }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: isGlass ? 14 : FiloTheme.radiusChip, style: .continuous))
        }
        .buttonStyle(FiloJellyButtonStyle(scaleDown: 0.93))
        .help(tab.location.canonicalPath)
        .onHover(perform: onHoverChange)
    }

    @ViewBuilder
    private var tabIcon: some View {
        let isGlass = (theme == .liquidGlass)
        switch tab.location {
        case .tag(let tag):
            Circle()
                .fill(tag.color)
                .frame(width: 8, height: 8)
        default:
            Image(systemName: tab.location.systemImageName)
                .font(FiloFont.label)
                .foregroundStyle(
                    isGlass
                        ? (tab.location.isArchive ? Color.orange : (groupColor?.color ?? (isSelected ? Color.accentColor : Color.secondary)))
                        : (groupColor?.color ?? (isSelected ? FiloTheme.accent : FiloTheme.textSecondary))
                )
        }
    }
}

private struct TabBarCardContainerModifier: ViewModifier {
    let embeddedInCard: Bool

    func body(content: Content) -> some View {
        if embeddedInCard {
            content
        } else {
            content
                .clipShape(RoundedRectangle(cornerRadius: FiloTheme.radiusCard, style: .continuous))
                .filoCard(cornerRadius: FiloTheme.radiusCard)
        }
    }
}

private struct TabDropDelegate: DropDelegate {
    let targetTab: BrowserTab
    let tabManager: TabManager
    @Binding var draggingTabID: UUID?
    @Binding var fileDropHoveredTabID: UUID?
    let onDropFilesToTab: ([URL], URL, Bool) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        if draggingTabID != nil {
            return true
        }
        return info.hasItemsConforming(to: [.fileURL]) && targetTab.location.isDirectory
    }

    func dropEntered(info: DropInfo) {
        if let dragging = draggingTabID {
            guard dragging != targetTab.id else { return }
            tabManager.moveTab(fromID: dragging, toID: targetTab.id)
        } else if info.hasItemsConforming(to: [.fileURL]), targetTab.location.isDirectory {
            fileDropHoveredTabID = targetTab.id
        }
    }

    func dropExited(info: DropInfo) {
        if fileDropHoveredTabID == targetTab.id {
            fileDropHoveredTabID = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if draggingTabID != nil {
            return DropProposal(operation: .move)
        }
        if info.hasItemsConforming(to: [.fileURL]), targetTab.location.isDirectory {
            return DropProposal(operation: NSEvent.modifierFlags.contains(.option) ? .copy : .move)
        }
        return DropProposal(operation: .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        fileDropHoveredTabID = nil
        if draggingTabID != nil {
            draggingTabID = nil
            return true
        }
        guard let destURL = targetTab.location.directoryURL else { return false }
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        let shouldCopy = NSEvent.modifierFlags.contains(.option)
        loadFileURLs(from: providers) { urls in
            guard !urls.isEmpty else { return }
            Task { @MainActor in
                onDropFilesToTab(urls, destURL, shouldCopy)
            }
        }
        return true
    }
}

/// Translates vertical mouse-wheel scrolling over the horizontal tab bar into horizontal scroll offset,
/// while letting horizontal trackpad swipes and Shift+wheel pass through natively.
private struct TabBarWheelScrollBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> WheelScrollBridgeView {
        WheelScrollBridgeView()
    }

    func updateNSView(_ nsView: WheelScrollBridgeView, context: Context) {}

    static func dismantleNSView(_ nsView: WheelScrollBridgeView, coordinator: ()) {
        nsView.stopMonitoring()
    }

    final class WheelScrollBridgeView: NSView {
        private var scrollMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                startMonitoring()
            } else {
                stopMonitoring()
            }
        }

        deinit {
            stopMonitoring()
        }

        private func startMonitoring() {
            guard scrollMonitor == nil else { return }
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handleScrollWheel(event) ? nil : event
            }
        }

        func stopMonitoring() {
            if let scrollMonitor {
                NSEvent.removeMonitor(scrollMonitor)
                self.scrollMonitor = nil
            }
        }

        private func handleScrollWheel(_ event: NSEvent) -> Bool {
            guard let scrollView = enclosingScrollView,
                  let window = scrollView.window,
                  event.window === window,
                  let documentView = scrollView.documentView else {
                return false
            }

            let locationInScrollView = scrollView.convert(event.locationInWindow, from: nil)
            guard scrollView.bounds.contains(locationInScrollView) else {
                return false
            }

            let deltaX = event.scrollingDeltaX
            let deltaY = event.scrollingDeltaY
            // Keep native horizontal trackpad swipes and Shift+Wheel momentum untouched.
            guard abs(deltaY) > abs(deltaX), deltaY != 0 else {
                return false
            }

            let clipView = scrollView.contentView
            let clipBounds = clipView.bounds
            let minX = -scrollView.contentInsets.left
            let maxX = max(minX, documentView.bounds.width + scrollView.contentInsets.right - clipBounds.width)
            guard maxX > minX + 0.5 else {
                return false
            }

            let horizontalDelta = event.hasPreciseScrollingDeltas ? deltaY : deltaY * 32.0
            // Match macOS scroll sign convention: scrolling down (negative deltaY) reveals tabs to the right.
            let targetX = min(max(minX, clipBounds.origin.x - horizontalDelta), maxX)
            if abs(targetX - clipBounds.origin.x) > 0.01 {
                clipView.scroll(to: NSPoint(x: targetX, y: clipBounds.origin.y))
                scrollView.reflectScrolledClipView(clipView)
            }
            return true
        }
    }
}
