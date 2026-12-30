import AppKit
import FiloCore
import ObjectiveC.runtime
import UniformTypeIdentifiers

@MainActor
final class FileContextMenuBuilder: NSObject {
    private static var menuAssociationKey: UInt8 = 0

    private let items: [FileItem]
    private let actions: BrowserActions
    private let onSortChange: ((SortField) -> Void)?
    private let currentSortField: SortField?
    private let currentSortOrder: FileSortOrder?

    init(
        items: [FileItem],
        actions: BrowserActions,
        onSortChange: ((SortField) -> Void)? = nil,
        currentSortField: SortField? = nil,
        currentSortOrder: FileSortOrder? = nil
    ) {
        self.items = items
        self.actions = actions
        self.onSortChange = onSortChange
        self.currentSortField = currentSortField
        self.currentSortOrder = currentSortOrder
    }

    static func buildMenu(
        for items: [FileItem],
        actions: BrowserActions,
        onSortChange: ((SortField) -> Void)? = nil,
        currentSortField: SortField? = nil,
        currentSortOrder: FileSortOrder? = nil
    ) -> NSMenu {
        let builder = FileContextMenuBuilder(
            items: items,
            actions: actions,
            onSortChange: onSortChange,
            currentSortField: currentSortField,
            currentSortOrder: currentSortOrder
        )
        let menu = builder.createMenu()
        // Tie builder lifetime to the NSMenu instance so it releases cleanly when the menu closes.
        objc_setAssociatedObject(menu, &menuAssociationKey, builder, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return menu
    }

    private func createMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        if items.isEmpty {
            if actions.isCurrentLocationWritable() {
                addItem(menu, title: "新建文件夹", action: #selector(handleNewFolder), keyEquivalent: "N", modifiers: [.command, .shift])

                let newFileItem = NSMenuItem(title: "新建文件", action: nil, keyEquivalent: "")
                let templatesMenu = NSMenu()
                templatesMenu.autoenablesItems = false
                let templates: [(title: String, name: String, content: String)] = [
                    ("文本文档 (.txt)", "未命名文件.txt", ""),
                    ("Markdown 文档 (.md)", "未命名.md", "# 标题\n\n"),
                    ("JSON 文件 (.json)", "untitled.json", "{\n  \n}\n"),
                    ("HTML 文件 (.html)", "index.html", "<!doctype html>\n<html lang=\"zh-CN\">\n<head>\n  <meta charset=\"utf-8\">\n  <title>Untitled</title>\n</head>\n<body>\n\n</body>\n</html>\n"),
                    ("Python 脚本 (.py)", "script.py", "#!/usr/bin/env python3\n\n"),
                    ("Shell 脚本 (.sh)", "script.sh", "#!/usr/bin/env bash\nset -euo pipefail\n\n")
                ]
                for tpl in templates {
                    let entry = NSMenuItem(title: tpl.title, action: #selector(handleNewFileTemplate(_:)), keyEquivalent: "")
                    entry.target = self
                    entry.representedObject = [tpl.name, tpl.content]
                    templatesMenu.addItem(entry)
                }
                newFileItem.submenu = templatesMenu
                menu.addItem(newFileItem)

                menu.addItem(.separator())
            }

            if actions.canPaste() && actions.isCurrentLocationWritable() {
                addItem(menu, title: "粘贴项目", action: #selector(handlePaste), keyEquivalent: "v", modifiers: [.command])
            }
            if actions.canMovePaste() && actions.isCurrentLocationWritable() {
                addItem(menu, title: "将项目移动到此处", action: #selector(handleMovePaste), keyEquivalent: "v", modifiers: [.command, .option])
            }
            if actions.canPaste() && actions.isCurrentLocationWritable() {
                menu.addItem(.separator())
            }

            if onSortChange != nil {
                let sortItem = NSMenuItem(title: "排序方式", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for field in SortField.allCases {
                    let entry = NSMenuItem(title: field.title, action: #selector(handleSort(_:)), keyEquivalent: "")
                    entry.target = self
                    entry.representedObject = field.rawValue
                    if field == currentSortField {
                        entry.state = .on
                    }
                    sub.addItem(entry)
                }
                sortItem.submenu = sub
                menu.addItem(sortItem)
            }

            addItem(menu, title: "分析当前目录空间…", action: #selector(handleAnalyzeCurrentDirectory))
            addItem(menu, title: "显示简介", action: #selector(handleShowInfo), keyEquivalent: "i", modifiers: [.command])
            return menu
        }

        let settings = AppSettings.shared
        let allDisk = items.allSatisfy { $0.url != nil }
        let single = items.count == 1 ? items.first : nil
        let folderCount = items.filter { $0.isNavigableFolder && $0.url != nil }.count

        var needsSeparator = false

        for actionID in settings.contextMenuOrder {
            guard settings.isContextActionVisible(actionID) else { continue }
            switch actionID {
            case .open:
                if let single {
                    if single.isNavigableFolder {
                        addItem(menu, title: "打开", action: #selector(handleOpen))
                        if let url = single.url {
                            addItem(menu, title: "在新标签页中打开", action: #selector(handleOpenInNewTab(_:)), representedObject: BrowserLocation.directory(url))
                        } else if let info = single.archiveInfo {
                            addItem(menu, title: "在新标签页中打开", action: #selector(handleOpenInNewTab(_:)), representedObject: BrowserLocation.archive(archiveURL: info.archiveURL, innerPath: info.innerPath))
                        }
                    } else if let url = single.url {
                        let cap = ArchiveFormatRegistry.shared.capability(for: url)
                        if cap.isDmg {
                            addItem(menu, title: "挂载并浏览", action: #selector(handleOpen))
                            addItem(menu, title: "使用默认应用打开", action: #selector(handleOpenWithDefaultApp))
                        } else if cap.isDiskImage && cap.canBrowse {
                            addItem(menu, title: "在 Filo 中浏览镜像", action: #selector(handleOpenInNewTab(_:)), representedObject: BrowserLocation.archive(archiveURL: url, innerPath: ""))
                            addItem(menu, title: "使用默认应用打开", action: #selector(handleOpenWithDefaultApp))
                            if cap.canExtract {
                                addItem(menu, title: "提取镜像内容…", action: #selector(handleExtractArchive))
                            }
                        } else if cap.canBrowse {
                            addItem(menu, title: "在 Filo 中浏览归档", action: #selector(handleOpenInNewTab(_:)), representedObject: BrowserLocation.archive(archiveURL: url, innerPath: ""))
                            addItem(menu, title: "使用默认应用打开", action: #selector(handleOpenWithDefaultApp))
                            if cap.canExtract {
                                addItem(menu, title: "解压…", action: #selector(handleExtractArchive))
                                addItem(menu, title: "快速解压", action: #selector(handleQuickExtractArchive))
                            }
                        } else {
                            addItem(menu, title: "打开", action: #selector(handleOpen))
                            if cap.canExtract {
                                addItem(menu, title: "解压…", action: #selector(handleExtractArchive))
                                addItem(menu, title: "快速解压", action: #selector(handleQuickExtractArchive))
                            }
                        }
                    } else {
                        addItem(menu, title: single.isArchiveEntry ? "预览 / 打开副本" : "打开", action: #selector(handleOpen))
                    }
                } else {
                    addItem(menu, title: "打开 \(items.count) 项", action: #selector(handleOpen))
                }
                if let single, single.isArchiveEntry && !single.isDirectory {
                    addItem(menu, title: "导出此文件…", action: #selector(handleExtractEntry))
                }
                needsSeparator = true

            case .quickLook:
                if let single {
                    addItem(menu, title: "快速查看“\(single.displayName)”", action: #selector(handleQuickLook))
                } else {
                    addItem(menu, title: "快速查看 \(items.count) 项", action: #selector(handleQuickLook))
                }

            case .revealInFinder:
                if allDisk {
                    addItem(menu, title: "在访达中显示", action: #selector(handleRevealInFinder))
                }

            case .share:
                if allDisk {
                    addItem(menu, title: "分享…", action: #selector(handleShare))
                }

            case .copyTo:
                if allDisk {
                    addItem(menu, title: "复制到…", action: #selector(handleCopyTo))
                }

            case .addToTransit:
                if allDisk {
                    addItem(menu, title: "发送到暂存区", action: #selector(handleAddToTransit))
                }

            case .rename:
                if allDisk, single != nil {
                    if needsSeparator { menu.addItem(.separator()); needsSeparator = false }
                    addItem(menu, title: "重新命名", action: #selector(handleRename))
                }

            case .batchRename:
                if allDisk {
                    addItem(menu, title: "批量重命名…", action: #selector(handleBatchRename))
                }

            case .compressArchive:
                if allDisk {
                    addItem(menu, title: "压缩", action: #selector(handleCompressArchive))
                }

            case .parsePayload:
                if let single {
                    if single.isPayloadFileOnDisk() {
                        addItem(menu, title: "解析 Payload…", action: #selector(handleParsePayload))
                    } else if single.isBrowseableZip,
                              let url = single.url,
                              PayloadParser.findPayloadEntryInZip(archiveURL: url) != nil {
                        addItem(menu, title: "解析 Payload…", action: #selector(handleParsePayload))
                    } else if single.archiveInfo != nil, single.isPayloadBinName {
                        addItem(menu, title: "解析 Payload…", action: #selector(handleParsePayloadArchive))
                    }
                }

            case .customFolderIcon:
                if let single, single.isNavigableFolder, single.url != nil {
                    addItem(menu, title: "添加到个人收藏", action: #selector(handleAddToFavorites))
                    addItem(menu, title: "自定义文件夹图标…", action: #selector(handleCustomFolderIcon))
                }

            case .compareFolders:
                if allDisk && folderCount >= 1 {
                    addItem(menu, title: folderCount >= 2 ? "对比这两个文件夹…" : "文件夹对比同步…", action: #selector(handleCompareFolders))
                }

            case .analyzeDiskUsage:
                if let single, single.isDirectory, single.url != nil {
                    addItem(menu, title: "分析磁盘占用…", action: #selector(handleAnalyzeDiskUsage))
                }

            case .duplicate:
                if allDisk {
                    addItem(menu, title: "复制副本", action: #selector(handleDuplicate))
                }

            case .copy:
                if allDisk {
                    if needsSeparator { menu.addItem(.separator()); needsSeparator = false }
                    addItem(menu, title: items.count == 1 ? "拷贝“\(items[0].displayName)”" : "拷贝 \(items.count) 项", action: #selector(handleCopy))
                }

            case .cut:
                if allDisk {
                    addItem(menu, title: "剪切（准备移动）", action: #selector(handleCut))
                }

            case .copyPath:
                addItem(menu, title: "拷贝路径", action: #selector(handleCopyPath))
                if single != nil {
                    addItem(menu, title: "拷贝名称", action: #selector(handleCopyName))
                }

            case .showInfo:
                addItem(menu, title: "显示简介", action: #selector(handleShowInfo))

            case .trash:
                if allDisk {
                    menu.addItem(.separator())
                    addItem(menu, title: "移到废纸篓", action: #selector(handleTrash))
                }

            case .finderTags:
                if allDisk {
                    menu.addItem(.separator())
                    let tagMenuItem = NSMenuItem()
                    let selectedTags = Set(items.flatMap(\.finderTags))
                    let dotView = TagDotsMenuView(selectedTags: selectedTags) { [weak self, weak menu] tag in
                        guard let self else { return }
                        self.actions.toggleTag(tag, self.items)
                        menu?.cancelTracking()
                    }
                    tagMenuItem.view = dotView
                    menu.addItem(tagMenuItem)
                }
            }
        }

        return menu
    }

    private func addItem(
        _ menu: NSMenu,
        title: String,
        action: Selector,
        keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        representedObject: Any? = nil
    ) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        item.representedObject = representedObject
        menu.addItem(item)
    }

    @objc private func handleOpen() { actions.openItems(items) }
    @objc private func handleOpenWithDefaultApp() {
        let urls = items.compactMap(\.url)
        for url in urls {
            FileOperations.openItem(url)
        }
    }
    @objc private func handleOpenInNewTab(_ sender: NSMenuItem) {
        if let loc = sender.representedObject as? BrowserLocation {
            actions.openInNewTab(loc)
        }
    }
    @objc private func handleQuickLook() { actions.quickLook(items) }
    @objc private func handleRevealInFinder() { actions.revealInFinder(items) }
    @objc private func handleShare() { actions.shareItems(items, NSApp.keyWindow?.contentView) }
    @objc private func handleCopyTo() { actions.copyToDestination(items) }
    @objc private func handleAddToTransit() { actions.addToTransit(items) }
    @objc private func handleRename() {
        guard let single = items.first else { return }
        let beginRename = actions.beginRename
        // Let NSMenu finish closing its tracking session before focusing the inline text field.
        DispatchQueue.main.async {
            beginRename(single)
        }
    }
    @objc private func handleBatchRename() { actions.openBatchRename(items) }
    @objc private func handleCompressArchive() { actions.openCompressArchive(items) }
    @objc private func handleParsePayload() { actions.openPayloadParser(items.first?.url) }
    @objc private func handleParsePayloadArchive() { actions.openPayloadParser(items.first?.archiveInfo?.archiveURL) }
    @objc private func handleExtractArchive() {
        if let single = items.first { actions.extractArchive(single) }
    }
    @objc private func handleQuickExtractArchive() {
        if let single = items.first { actions.quickExtractArchive(single) }
    }
    @objc private func handleCustomFolderIcon() {
        if let single = items.first { actions.openCustomFolderIcon(single) }
    }
    @objc private func handleCompareFolders() { actions.openFolderCompare(items) }
    @objc private func handleAnalyzeDiskUsage() {
        actions.openDiskAnalysis(items.first?.url)
    }
    @objc private func handleAnalyzeCurrentDirectory() {
        actions.openDiskAnalysis(nil)
    }
    @objc private func handleDuplicate() { actions.duplicateItems(items) }
    @objc private func handleTrash() { actions.trashItems(items) }
    @objc private func handleShowInfo() { actions.showInfo(items) }
    @objc private func handleCopy() { actions.copyItems(items) }
    @objc private func handleCut() { actions.cutItems(items) }
    @objc private func handlePaste() { actions.pasteItems() }
    @objc private func handleMovePaste() { actions.movePasteItems() }
    @objc private func handleCopyPath() { actions.copyPath(items) }
    @objc private func handleCopyName() { actions.copyName(items) }
    @objc private func handleNewFolder() { actions.newFolder() }
    @objc private func handleAddToFavorites() {
        if let url = items.first?.url {
            actions.addToFavorites(url)
        }
    }
    @objc private func handleNewFileTemplate(_ sender: NSMenuItem) {
        if let payload = sender.representedObject as? [String], payload.count == 2 {
            actions.newFile(payload[0], payload[1])
        } else {
            actions.newFile("未命名文件.txt", "")
        }
    }
    @objc private func handleExtractEntry() {
        if let single = items.first { actions.extractArchiveEntry(single) }
    }
    @objc private func handleSort(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let field = SortField(rawValue: raw) {
            onSortChange?(field)
        }
    }
}

private final class TagDotsMenuView: NSView {
    private let selectedTags: Set<FinderTag>
    private let onSelectTag: (FinderTag) -> Void
    private let statusLabel = NSTextField(labelWithString: "标签")
    private var buttons: [TagDotButton] = []

    init(selectedTags: Set<FinderTag>, onSelectTag: @escaping (FinderTag) -> Void) {
        self.selectedTags = selectedTags
        self.onSelectTag = onSelectTag
        super.init(frame: NSRect(x: 0, y: 0, width: 196, height: 44))

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.frame = NSRect(x: 18, y: 2, width: 160, height: 15)
        addSubview(statusLabel)

        let dotSize: CGFloat = 15
        let spacing: CGFloat = 8
        var x: CGFloat = 18
        for tag in FinderTag.allCases {
            let button = TagDotButton(
                frame: NSRect(x: x, y: 21, width: dotSize, height: dotSize),
                tag: tag,
                isActive: selectedTags.contains(tag),
                onHover: { [weak self] hovering in
                    self?.statusLabel.stringValue = hovering ? tag.displayName : "标签"
                },
                onClick: { [weak self] in
                    self?.onSelectTag(tag)
                }
            )
            addSubview(button)
            buttons.append(button)
            x += dotSize + spacing
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class TagDotButton: NSView {
    private let finderTag: FinderTag
    private let isActive: Bool
    private let onHover: (Bool) -> Void
    private let onClick: () -> Void
    private var isHovered = false {
        didSet { needsDisplay = true }
    }

    init(
        frame: NSRect,
        tag: FinderTag,
        isActive: Bool,
        onHover: @escaping (Bool) -> Void,
        onClick: @escaping () -> Void
    ) {
        self.finderTag = tag
        self.isActive = isActive
        self.onHover = onHover
        self.onClick = onClick
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onHover(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHover(false)
    }

    override func mouseUp(with event: NSEvent) {
        onClick()
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = isHovered ? 0.5 : 1.5
        let circleRect = bounds.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(ovalIn: circleRect)
        finderTag.nsColor.setFill()
        path.fill()

        if isHovered || isActive {
            NSColor.labelColor.withAlphaComponent(0.35).setStroke()
            path.lineWidth = isHovered ? 1.5 : 1.0
            path.stroke()
        }

        if isActive {
            let checkRect = circleRect.insetBy(dx: 3.5, dy: 3.5)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: checkRect).fill()
        }
    }
}
