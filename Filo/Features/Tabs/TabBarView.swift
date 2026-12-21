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
    let onDropFilesToTab: ([URL], URL, Bool) -> Void

    @Namespace private var tabGlassNamespace
    @State private var draggingTabID: UUID?
    @State private var fileDropHoveredTabID: UUID?
    @State private var newGroupTargetTabID: UUID?
    @State private var newGroupName: String = ""
    @State private var newGroupColor: FinderTag = .blue
    @State private var renamingGroupID: UUID?
    @State private var renameGroupText: String = ""
    @State private var jellyPulseTabID: UUID?

    private var activeAvailableCapacity: Int64? {
        tabManager.activeTab.availableCapacityBytes
            ?? FileOperations.availableCapacity(for: URL(fileURLWithPath: "/"))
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
        let selectedID = tabManager.primarySelectedTab.id

        FiloGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(groupedTabSections.enumerated()), id: \.offset) { _, section in
                            if let group = section.group {
                                groupChip(group: group, count: section.tabs.count)
                                if !group.isCollapsed {
                                    ForEach(section.tabs) { tab in
                                        tabRow(tab: tab, selectedID: selectedID, groupColor: group.color)
                                    }
                                }
                            } else {
                                ForEach(section.tabs) { tab in
                                    tabRow(tab: tab, selectedID: selectedID, groupColor: nil)
                                }
                            }
                        }

                        Color.clear
                            .frame(minWidth: 36, maxWidth: .infinity)
                            .frame(height: DesignTokens.tabBarHeight - 6)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                withAnimation(DesignTokens.springBouncy) {
                                    _ = tabManager.openNewTab()
                                }
                            }
                    }
                    .padding(3)
                    .animation(DesignTokens.springJelly, value: selectedID)
                    .animation(DesignTokens.springBouncy, value: tabManager.tabs.map(\.id))
                    .animation(DesignTokens.springBouncy, value: settings.tabGroups.map(\.isCollapsed))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: DesignTokens.tabBarHeight)
                .filoGlassCapsule(interactive: false)

                Button {
                    withAnimation(DesignTokens.springBouncy) {
                        _ = tabManager.openNewTab()
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(width: DesignTokens.tabBarHeight, height: DesignTokens.tabBarHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(FiloJellyButtonStyle(scaleDown: 0.86))
                .filoGlassCapsule(interactive: true)
                .help("新建标签页 (⌘T)")

                if let capacityBytes = activeAvailableCapacity {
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
                    .frame(height: DesignTokens.tabBarHeight)
                    .filoGlassCapsule(interactive: false)
                    .help("当前磁盘可用容量")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, DesignTokens.tabBarTopPadding)
        .padding(.bottom, DesignTokens.tabBarBottomPadding)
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
                    .font(.system(size: 11, weight: .semibold))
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
            .filoGlassCapsule(interactive: true, tint: group.color.color)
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
    private func tabRow(tab: BrowserTab, selectedID: UUID, groupColor: FinderTag?) -> some View {
        TabItemView(
            tab: tab,
            isSelected: tab.id == selectedID,
            canClose: tabManager.tabs.count > 1,
            isFileDropTargeted: fileDropHoveredTabID == tab.id,
            groupColor: groupColor,
            jellyPulsing: jellyPulseTabID == tab.id,
            namespace: tabGlassNamespace,
            onSelect: {
                withAnimation(DesignTokens.springJelly) {
                    tabManager.selectTab(id: tab.id)
                    jellyPulseTabID = tab.id
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                    withAnimation(DesignTokens.springJelly) {
                        if jellyPulseTabID == tab.id {
                            jellyPulseTabID = nil
                        }
                    }
                }
            },
            onClose: {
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
                .font(.headline)
            TextField("分组名称（如：设计稿、项目 A）", text: $newGroupName)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                Text("配色")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                    .filoGlassButton()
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
                .filoGlassButton(prominent: true)
            }
        }
        .padding(18)
        .frame(width: 320)
    }

    private var renameGroupSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("重命名标签分组")
                .font(.headline)
            TextField("分组名称", text: $renameGroupText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { renamingGroupID = nil }
                    .filoGlassButton()
                Button("保存") {
                    if let gid = renamingGroupID {
                        tabManager.renameGroup(id: gid, name: renameGroupText)
                    }
                    renamingGroupID = nil
                }
                .keyboardShortcut(.defaultAction)
                .filoGlassButton(prominent: true)
            }
        }
        .padding(18)
        .frame(width: 280)
    }
}

private struct TabItemView: View {
    @ObservedObject var tab: BrowserTab
    let isSelected: Bool
    let canClose: Bool
    let isFileDropTargeted: Bool
    let groupColor: FinderTag?
    let jellyPulsing: Bool
    let namespace: Namespace.ID
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 6) {
                ZStack {
                    if canClose && isHovering {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 15, height: 15)
                            .background(Circle().fill(Color.primary.opacity(0.10)))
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

                Text(tab.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minWidth: 106, maxWidth: 204)
            .frame(height: DesignTokens.tabBarHeight - 6)
            .background {
                if isSelected {
                    // Native macOS 26 interactive Liquid Glass capsule morphs smoothly across tabs like jelly.
                    Color.clear
                        .filoGlassCapsule(
                            interactive: true,
                            tint: isFileDropTargeted ? .accentColor : (groupColor?.color ?? .accentColor.opacity(0.18))
                        )
                        .matchedGeometryEffect(id: "filoActiveTabPill", in: namespace)
                        .filoGlassID("filoActiveTabPill", in: namespace)
                        .shadow(color: Color.black.opacity(0.10), radius: 5, y: 1.5)
                } else if isFileDropTargeted {
                    Capsule()
                        .fill(Color.accentColor.opacity(0.22))
                        .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 0.9))
                } else if isHovering {
                    Capsule()
                        .fill(Color.primary.opacity(0.06))
                }
            }
            .scaleEffect(
                x: jellyPulsing ? 1.07 : 1.0,
                y: jellyPulsing ? 0.91 : 1.0
            )
            .contentShape(Capsule())
        }
        .buttonStyle(FiloJellyButtonStyle(scaleDown: 0.93))
        .help(tab.location.canonicalPath)
        .onHover { hovering in
            withAnimation(DesignTokens.springSnappy) {
                isHovering = hovering
            }
        }
    }

    @ViewBuilder
    private var tabIcon: some View {
        switch tab.location {
        case .tag(let tag):
            Circle()
                .fill(tag.color)
                .frame(width: 8, height: 8)
        default:
            Image(systemName: tab.location.systemImageName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tab.location.isArchive ? .orange : (groupColor?.color ?? (isSelected ? Color.accentColor : .secondary)))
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
