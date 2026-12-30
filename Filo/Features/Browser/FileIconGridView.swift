import AppKit
import FiloCore
import QuickLookThumbnailing
import SwiftUI

struct FileIconGridView: NSViewRepresentable {
    let tabID: UUID
    let itemsRevision: Int
    let items: [FileItem]
    @Binding var selection: Set<String>
    @Binding var pendingRenameID: String?
    let currentLocation: BrowserLocation
    let iconSize: CGFloat
    let sortField: SortField
    let sortOrder: FileSortOrder
    let cutPaths: Set<String>
    let topInset: CGFloat
    let bottomInset: CGFloat
    var theme: AppTheme = .duoGit
    let actions: BrowserActions
    let onSortChange: (SortField) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.focusRingType = .none
        scrollView.drawsBackground = true
        scrollView.backgroundColor = theme == .liquidGlass ? .controlBackgroundColor : .filoSurface
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        scrollView.scrollerInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)

        let layout = NSCollectionViewFlowLayout()
        layout.sectionInset = NSEdgeInsets(top: 12, left: 24, bottom: 12, right: 24)
        layout.minimumInteritemSpacing = 12
        layout.minimumLineSpacing = 14
        layout.itemSize = Self.cellSize(for: iconSize)

        let collectionView = FiloNSCollectionView()
        collectionView.focusRingType = .none
        collectionView.coordinator = context.coordinator
        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [theme == .liquidGlass ? .controlBackgroundColor : .filoSurface]
        collectionView.register(
            FiloIconCollectionItem.self,
            forItemWithIdentifier: FiloIconCollectionItem.identifier
        )
        var dropTypes: [NSPasteboard.PasteboardType] = [.fileURL]
        dropTypes.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        collectionView.registerForDraggedTypes(dropTypes)
        collectionView.setDraggingSourceOperationMask([.copy, .move, .delete], forLocal: true)
        collectionView.setDraggingSourceOperationMask([.copy, .move, .delete], forLocal: false)

        collectionView.dataSource = context.coordinator
        collectionView.delegate = context.coordinator

        scrollView.documentView = collectionView
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -topInset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        context.coordinator.collectionView = collectionView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let collectionView = coordinator.collectionView else { return }

        let targetInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        if scrollView.contentInsets.top != targetInsets.top || scrollView.contentInsets.bottom != targetInsets.bottom {
            let wasAtTop = scrollView.contentView.bounds.origin.y <= -scrollView.contentInsets.top + 2
            scrollView.contentInsets = targetInsets
            scrollView.scrollerInsets = targetInsets
            if wasAtTop {
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: -topInset))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        if let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout {
            let expected = Self.cellSize(for: iconSize)
            if layout.itemSize != expected {
                layout.itemSize = expected
                layout.invalidateLayout()
            }
        }

        let themeChanged = coordinator.lastTheme != theme
        if themeChanged {
            coordinator.lastTheme = theme
            let bg: NSColor = theme == .liquidGlass ? .controlBackgroundColor : .filoSurface
            scrollView.backgroundColor = bg
            collectionView.backgroundColors = [bg]
        }

        let needsReload = !coordinator.hasLoadedOnce
            || coordinator.lastTabID != tabID
            || coordinator.lastItemsRevision != itemsRevision
            || coordinator.cutPaths != cutPaths
            || coordinator.iconSize != iconSize
            || themeChanged
        coordinator.items = items
        coordinator.cutPaths = cutPaths
        coordinator.iconSize = iconSize

        if needsReload {
            coordinator.hasLoadedOnce = true
            coordinator.lastTabID = tabID
            coordinator.lastItemsRevision = itemsRevision
            coordinator.isSyncingSelection = true
            collectionView.reloadData()
            coordinator.syncSelection(to: selection)
            coordinator.isSyncingSelection = false
        } else if !coordinator.isRenaming {
            let current = coordinator.selectedIDs()
            if current != selection {
                coordinator.isSyncingSelection = true
                coordinator.syncSelection(to: selection)
                coordinator.isSyncingSelection = false
            }
        }

        if let renameID = pendingRenameID, coordinator.queuedRenameID != renameID {
            coordinator.queuedRenameID = renameID
            DispatchQueue.main.async {
                self.pendingRenameID = nil
                coordinator.beginDeferredInlineRename(itemID: renameID)
            }
        }
    }

    private static func cellSize(for iconSize: CGFloat) -> NSSize {
        NSSize(width: max(96, iconSize + 32), height: iconSize + 48)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSTextFieldDelegate {
        var parent: FileIconGridView
        var items: [FileItem] = []
        var cutPaths: Set<String> = []
        var iconSize: CGFloat
        weak var collectionView: FiloNSCollectionView?
        var hasLoadedOnce = false
        var lastTabID: UUID?
        var lastItemsRevision: Int = 0
        var lastTheme: AppTheme?
        var isSyncingSelection = false
        var queuedRenameID: String?
        private var renamingItemID: String?
        var isRenaming: Bool { renamingItemID != nil }
        private var draggedItems: [FileItem] = []
        private let promiseQueue: OperationQueue = {
            let q = OperationQueue()
            q.name = "app.filo.gridPromiseQueue"
            q.qualityOfService = .userInitiated
            return q
        }()

        init(parent: FileIconGridView) {
            self.parent = parent
            self.items = []
            self.cutPaths = []
            self.iconSize = parent.iconSize
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            items.count
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let viewItem = collectionView.makeItem(
                withIdentifier: FiloIconCollectionItem.identifier,
                for: indexPath
            ) as! FiloIconCollectionItem
            let item = items[indexPath.item]
            let isCut = item.url.map { cutPaths.contains($0.standardizedFileURL.path) } ?? false
            viewItem.configure(
                item: item,
                iconSize: iconSize,
                isCut: isCut,
                theme: parent.theme,
                delegate: self,
                onDoubleClick: { [weak self] in
                    self?.parent.actions.openItems([item])
                }
            )
            return viewItem
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            guard !isSyncingSelection else { return }
            QuickLookController.shared.registerAnchorProvider { [weak self] id in
                self?.quickLookAnchor(for: id)
            }
            parent.selection = selectedIDs()
        }

        func quickLookAnchor(for itemID: String) -> (frame: NSRect, image: NSImage?)? {
            guard let collectionView,
                  let window = collectionView.window,
                  let idx = items.firstIndex(where: { $0.id == itemID }) else {
                return nil
            }
            let path = IndexPath(item: idx, section: 0)
            guard let viewItem = collectionView.item(at: path) else { return nil }
            let targetView = viewItem.imageView ?? viewItem.view
            let localRect = targetView.convert(targetView.bounds, to: collectionView)
            guard collectionView.visibleRect.intersects(localRect) else { return nil }
            let windowRect = collectionView.convert(localRect, to: nil)
            let image = viewItem.imageView?.image ?? items[idx].icon(size: 128)
            return (window.convertToScreen(windowRect), image)
        }

        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            guard !isSyncingSelection else { return }
            parent.selection = selectedIDs()
        }

        func selectedIDs() -> Set<String> {
            guard let collectionView else { return [] }
            return Set(collectionView.selectionIndexPaths.compactMap { path in
                (path.item >= 0 && path.item < items.count) ? items[path.item].id : nil
            })
        }

        func selectedItems() -> [FileItem] {
            guard let collectionView else { return [] }
            return collectionView.selectionIndexPaths.compactMap { path in
                (path.item >= 0 && path.item < items.count) ? items[path.item] : nil
            }
        }

        func syncSelection(to ids: Set<String>) {
            guard let collectionView else { return }
            let paths = Set(items.enumerated().compactMap { idx, item in
                ids.contains(item.id) ? IndexPath(item: idx, section: 0) : nil
            })
            collectionView.deselectAll(nil)
            if !paths.isEmpty {
                collectionView.selectItems(at: paths, scrollPosition: [])
            }
        }

        // MARK: - Drag Source

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
            guard indexPath.item >= 0 && indexPath.item < items.count,
                  let url = items[indexPath.item].url else {
                return nil
            }
            return url as NSURL
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
            draggedItems = indexPaths.compactMap { path in
                (path.item >= 0 && path.item < items.count) ? items[path.item] : nil
            }
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
            defer { draggedItems = [] }
            if operation == .delete {
                let remaining = draggedItems.filter { item in
                    guard let url = item.url else { return false }
                    return FileManager.default.fileExists(atPath: url.path)
                }
                if !remaining.isEmpty {
                    parent.actions.trashItems(remaining)
                }
            }
        }

        // MARK: - Drag Destination

        func collectionView(
            _ collectionView: NSCollectionView,
            validateDrop draggingInfo: NSDraggingInfo,
            proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
            dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
        ) -> NSDragOperation {
            let hasURLs = draggingInfo.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            let hasPromises = draggingInfo.draggingPasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
            guard hasURLs || hasPromises else {
                return []
            }
            let isCopy = hasPromises || NSEvent.modifierFlags.contains(.option)
            let idx = proposedDropIndexPath.pointee.item
            if proposedDropOperation.pointee == .on, idx >= 0 && idx < items.count {
                let target = items[idx]
                if target.isNavigableFolder && target.url != nil {
                    return isCopy ? .copy : .move
                }
            }
            if parent.currentLocation.isDirectory && parent.actions.isCurrentLocationWritable() {
                proposedDropOperation.pointee = .before
                return isCopy ? .copy : .move
            }
            return []
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            acceptDrop draggingInfo: NSDraggingInfo,
            indexPath: IndexPath,
            dropOperation: NSCollectionView.DropOperation
        ) -> Bool {
            let destURL: URL?
            if dropOperation == .on, indexPath.item >= 0 && indexPath.item < items.count,
               items[indexPath.item].isNavigableFolder, let folderURL = items[indexPath.item].url {
                destURL = items[indexPath.item].resolvedTargetDirectoryURL ?? folderURL
            } else {
                destURL = parent.currentLocation.directoryURL
            }
            guard let rawDest = destURL else { return false }
            let destination = FileOperations.resolveDestinationDirectory(rawDest)

            if let urls = draggingInfo.draggingPasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL], !urls.isEmpty {
                let isCopy = NSEvent.modifierFlags.contains(.option)
                DispatchQueue.main.async { [weak self] in
                    self?.parent.actions.dropFiles(urls, destination, isCopy)
                }
                return true
            }

            if let receivers = draggingInfo.draggingPasteboard.readObjects(
                forClasses: [NSFilePromiseReceiver.self],
                options: nil
            ) as? [NSFilePromiseReceiver], !receivers.isEmpty {
                let group = DispatchGroup()
                for receiver in receivers {
                    group.enter()
                    receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: promiseQueue) { _, _ in
                        group.leave()
                    }
                }
                group.notify(queue: .main) { [weak self] in
                    self?.parent.actions.dropFiles([], destination, true)
                }
                return true
            }

            return false
        }

        // MARK: - Inline Rename

        func beginDeferredInlineRename(itemID: String) {
            if queuedRenameID == itemID {
                queuedRenameID = nil
            }
            startInlineRename(itemID: itemID, attempt: 0)
        }

        func startInlineRename(itemID: String, attempt: Int = 0) {
            guard let collectionView,
                  let idx = items.firstIndex(where: { $0.id == itemID }),
                  items[idx].url != nil else {
                return
            }
            let path = IndexPath(item: idx, section: 0)
            if collectionView.selectionIndexPaths != [path] {
                isSyncingSelection = true
                collectionView.deselectAll(nil)
                collectionView.selectItems(at: [path], scrollPosition: .nearestHorizontalEdge)
                isSyncingSelection = false
            } else {
                collectionView.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            }
            collectionView.layoutSubtreeIfNeeded()

            guard let viewItem = collectionView.item(at: path) as? FiloIconCollectionItem else {
                if attempt < 3 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                        self?.startInlineRename(itemID: itemID, attempt: attempt + 1)
                    }
                }
                return
            }

            if renamingItemID == itemID,
               let editor = viewItem.textField?.currentEditor(),
               collectionView.window?.firstResponder === editor {
                return
            }

            if let window = collectionView.window, !window.isKeyWindow {
                window.makeKey()
            }

            renamingItemID = itemID
            let focused = viewItem.beginEditing(item: items[idx])
            if !focused && attempt < 3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.startInlineRename(itemID: itemID, attempt: attempt + 1)
                }
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField,
                  let itemID = renamingItemID,
                  let item = items.first(where: { $0.id == itemID }) else {
                return
            }
            renamingItemID = nil
            field.isEditable = false
            field.isBordered = false
            field.drawsBackground = false
            if let idx = items.firstIndex(where: { $0.id == itemID }),
               let viewItem = collectionView?.item(at: IndexPath(item: idx, section: 0)) as? FiloIconCollectionItem {
                viewItem.endEditingAppearance()
            }

            let movement = (obj.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
            if movement == .cancel {
                field.stringValue = item.displayName
                return
            }
            let proposed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if proposed.isEmpty || proposed == item.name {
                field.stringValue = item.displayName
                return
            }
            parent.actions.commitRename(item, proposed)
            collectionView?.window?.makeFirstResponder(collectionView)
        }

        func buildContextMenu(at point: NSPoint) -> NSMenu {
            guard let collectionView else {
                return FileContextMenuBuilder.buildMenu(for: [], actions: parent.actions)
            }
            if let hitPath = collectionView.indexPathForItem(at: point), hitPath.item < items.count {
                if !collectionView.selectionIndexPaths.contains(hitPath) {
                    collectionView.deselectAll(nil)
                    collectionView.selectItems(at: [hitPath], scrollPosition: [])
                }
                let targets = selectedItems().isEmpty ? [items[hitPath.item]] : selectedItems()
                return FileContextMenuBuilder.buildMenu(
                    for: targets,
                    actions: parent.actions,
                    onSortChange: parent.onSortChange,
                    currentSortField: parent.sortField,
                    currentSortOrder: parent.sortOrder
                )
            }
            return FileContextMenuBuilder.buildMenu(
                for: [],
                actions: parent.actions,
                onSortChange: parent.onSortChange,
                currentSortField: parent.sortField,
                currentSortOrder: parent.sortOrder
            )
        }
    }
}

final class FiloNSCollectionView: NSCollectionView {
    weak var coordinator: FileIconGridView.Coordinator?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return coordinator?.buildContextMenu(at: point)
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator else {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let selected = coordinator.selectedItems()

        if event.keyCode == 49 && flags.isEmpty { // Space -> QuickLook with native zoom animation
            if !selected.isEmpty {
                QuickLookController.shared.togglePreview(for: selected) { [weak coordinator] id in
                    coordinator?.quickLookAnchor(for: id)
                }
                return
            }
        }
        if (event.keyCode == 36 || event.keyCode == 76) && flags.isEmpty { // Return -> Rename
            if selected.count == 1, let single = selected.first, single.url != nil {
                coordinator.startInlineRename(itemID: single.id)
                return
            }
        }
        if flags == .command {
            switch event.keyCode {
            case 125: if !selected.isEmpty { coordinator.parent.actions.openItems(selected); return }
            case 126: coordinator.parent.actions.goUp(); return
            case 51: if !selected.isEmpty { coordinator.parent.actions.trashItems(selected); return }
            case 31: if !selected.isEmpty { coordinator.parent.actions.openItems(selected); return }
            case 34: coordinator.parent.actions.showInfo(selected); return
            case 8: if !selected.isEmpty { coordinator.parent.actions.copyItems(selected); return }
            case 7: if !selected.isEmpty { coordinator.parent.actions.cutItems(selected); return }
            case 9: coordinator.parent.actions.pasteItems(); return
            case 2: if !selected.isEmpty { coordinator.parent.actions.duplicateItems(selected); return }
            case 33: coordinator.parent.actions.goBack(); return
            case 30: coordinator.parent.actions.goForward(); return
            default: break
            }
        }
        if flags == [.command, .option] && event.keyCode == 9 {
            coordinator.parent.actions.movePasteItems()
            return
        }
        super.keyDown(with: event)
    }
}

private enum IconThumbnailCache {
    static let shared: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB
        return cache
    }()

    static func key(for item: FileItem, pixelSize: Int, scale: CGFloat) -> NSString {
        let path = item.url?.standardizedFileURL.path ?? item.id
        let mtimeMs = Int64(((item.modificationDate?.timeIntervalSince1970 ?? 0) * 1000).rounded())
        let scaleBucket = Int((scale * 10).rounded())
        return "\(path)|\(mtimeMs)|\(pixelSize)|\(scaleBucket)" as NSString
    }

    static func estimatedCost(for image: NSImage) -> Int {
        var maxBytes = 0
        for rep in image.representations where rep.pixelsWide > 0 && rep.pixelsHigh > 0 {
            let bytes = rep.pixelsWide * rep.pixelsHigh * 4
            if bytes > maxBytes { maxBytes = bytes }
        }
        if maxBytes > 0 { return maxBytes }
        let w = max(1, Int((image.size.width * 2).rounded()))
        let h = max(1, Int((image.size.height * 2).rounded()))
        return w * h * 4
    }
}

final class FiloIconCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FiloIconCollectionItem")

    private let thumbContainer = NSView()
    private let thumbImageView = NSImageView()
    private let titlePill = NSView()
    private let titleField = NSTextField()
    private let tagStack = NSStackView()
    private var iconWidthConstraint: NSLayoutConstraint?
    private var iconHeightConstraint: NSLayoutConstraint?
    private var editingWidthConstraint: NSLayoutConstraint?
    private var currentItemID: String?
    private var activeThumbnailRequest: QLThumbnailGenerator.Request?
    private var onDoubleClick: (() -> Void)?

    override func prepareForReuse() {
        super.prepareForReuse()
        if let req = activeThumbnailRequest {
            QLThumbnailGenerator.shared.cancel(req)
            activeThumbnailRequest = nil
        }
        currentItemID = nil
        onDoubleClick = nil
    }

    override var isSelected: Bool {
        didSet { updateSelectionAppearance() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { updateSelectionAppearance() }
    }

    override func loadView() {
        let root = IconItemRootView()
        root.wantsLayer = true
        root.onDoubleClick = { [weak self] in
            self?.onDoubleClick?()
        }
        root.onAppearanceChange = { [weak self] in
            self?.updateSelectionAppearance()
        }

        thumbContainer.translatesAutoresizingMaskIntoConstraints = false
        thumbContainer.wantsLayer = true
        thumbContainer.layer?.cornerRadius = 8

        thumbImageView.translatesAutoresizingMaskIntoConstraints = false
        thumbImageView.imageScaling = .scaleProportionallyUpOrDown
        thumbContainer.addSubview(thumbImageView)

        titlePill.translatesAutoresizingMaskIntoConstraints = false
        titlePill.wantsLayer = true
        titlePill.layer?.cornerRadius = 4.5

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.font = .systemFont(ofSize: 11.5)
        titleField.alignment = .center
        titleField.isEditable = false
        titleField.isSelectable = false
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.maximumNumberOfLines = 2
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.setContentHuggingPriority(.required, for: .horizontal)
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titlePill.addSubview(titleField)

        tagStack.translatesAutoresizingMaskIntoConstraints = false
        tagStack.orientation = .horizontal
        tagStack.spacing = -2

        root.addSubview(thumbContainer)
        root.addSubview(titlePill)
        root.addSubview(tagStack)

        let w = thumbContainer.widthAnchor.constraint(equalToConstant: 80)
        let h = thumbContainer.heightAnchor.constraint(equalToConstant: 80)
        iconWidthConstraint = w
        iconHeightConstraint = h

        let editWidth = titlePill.widthAnchor.constraint(greaterThanOrEqualTo: root.widthAnchor, constant: -10)
        editWidth.isActive = false
        editingWidthConstraint = editWidth

        NSLayoutConstraint.activate([
            thumbContainer.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            thumbContainer.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            w,
            h,

            thumbImageView.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor, constant: 6),
            thumbImageView.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor, constant: -6),
            thumbImageView.topAnchor.constraint(equalTo: thumbContainer.topAnchor, constant: 6),
            thumbImageView.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor, constant: -6),

            titlePill.topAnchor.constraint(equalTo: thumbContainer.bottomAnchor, constant: 4),
            titlePill.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            titlePill.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 4),
            titlePill.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -4),

            titleField.leadingAnchor.constraint(equalTo: titlePill.leadingAnchor, constant: 5),
            titleField.trailingAnchor.constraint(equalTo: titlePill.trailingAnchor, constant: -5),
            titleField.topAnchor.constraint(equalTo: titlePill.topAnchor, constant: 1.5),
            titleField.bottomAnchor.constraint(equalTo: titlePill.bottomAnchor, constant: -1.5),

            tagStack.topAnchor.constraint(equalTo: titlePill.bottomAnchor, constant: 2),
            tagStack.centerXAnchor.constraint(equalTo: root.centerXAnchor)
        ])

        self.view = root
        self.imageView = thumbImageView
        self.textField = titleField
    }

    private var currentTheme: AppTheme = .duoGit

    func configure(
        item: FileItem,
        iconSize: CGFloat,
        isCut: Bool,
        theme: AppTheme,
        delegate: NSTextFieldDelegate,
        onDoubleClick: @escaping () -> Void
    ) {
        self.currentTheme = theme
        if let prevReq = activeThumbnailRequest {
            QLThumbnailGenerator.shared.cancel(prevReq)
            activeThumbnailRequest = nil
        }

        self.currentItemID = item.id
        self.onDoubleClick = onDoubleClick
        iconWidthConstraint?.constant = iconSize
        iconHeightConstraint?.constant = iconSize
        editingWidthConstraint?.isActive = false
        let maxTextWidth = max(60, max(96, iconSize + 32) - 18)
        titleField.preferredMaxLayoutWidth = maxTextWidth

        titleField.stringValue = item.displayName
        titleField.invalidateIntrinsicContentSize()
        titleField.delegate = delegate
        titleField.isEditable = false
        titleField.isBordered = false
        titleField.drawsBackground = false
        view.alphaValue = isCut ? 0.45 : 1.0

        tagStack.arrangedSubviews.forEach {
            tagStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for tag in item.finderTags.prefix(4) {
            tagStack.addArrangedSubview(FiloTagDotView(color: tag.nsColor, diameter: 8, borderWidth: 0.7))
        }

        // Load real Finder-style QuickLook thumbnails with bounded NSCache, safety guard, and reuse cancellation.
        if let url = item.url, !item.isDirectory, PreviewSafetyPolicy.canGenerateThumbnail(for: item) {
            let requestEdge = max(64, iconSize - 12)
            let pixelBucket = Int((requestEdge / 16.0).rounded() * 16.0)
            let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            let cacheKey = IconThumbnailCache.key(for: item, pixelSize: pixelBucket, scale: scale)

            if let cached = IconThumbnailCache.shared.object(forKey: cacheKey) {
                thumbImageView.image = cached
            } else {
                thumbImageView.image = FileIconCache.shared.icon(for: item, size: iconSize)
                let expectedID = item.id
                let requestSize = CGSize(width: requestEdge, height: requestEdge)
                let req = QLThumbnailGenerator.Request(
                    fileAt: url,
                    size: requestSize,
                    scale: scale,
                    representationTypes: .thumbnail
                )
                activeThumbnailRequest = req
                QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
                    let nsImage = rep?.nsImage
                    if let nsImage {
                        IconThumbnailCache.shared.setObject(
                            nsImage,
                            forKey: cacheKey,
                            cost: IconThumbnailCache.estimatedCost(for: nsImage)
                        )
                    }
                    DispatchQueue.main.async {
                        guard let self, self.currentItemID == expectedID else { return }
                        if self.activeThumbnailRequest === req {
                            self.activeThumbnailRequest = nil
                        }
                        if let nsImage {
                            self.thumbImageView.image = nsImage
                        }
                    }
                }
            }
        } else {
            thumbImageView.image = FileIconCache.shared.icon(for: item, size: iconSize)
        }

        updateSelectionAppearance()
    }

    @discardableResult
    func beginEditing(item: FileItem) -> Bool {
        editingWidthConstraint?.isActive = true
        titlePill.layer?.backgroundColor = NSColor.clear.cgColor
        titleField.stringValue = item.name
        titleField.isEditable = true
        titleField.isSelectable = true
        titleField.isBordered = true
        titleField.drawsBackground = true
        titleField.backgroundColor = currentTheme == .liquidGlass ? .textBackgroundColor : .filoSurface
        titleField.textColor = currentTheme == .liquidGlass ? .labelColor : .filoTextPrimary
        let didFocus = view.window?.makeFirstResponder(titleField) ?? false

        if let editor = titleField.currentEditor() {
            let full = item.name as NSString
            let stemLen: Int
            if item.isDirectory {
                stemLen = full.length
            } else {
                let ext = full.pathExtension
                stemLen = ext.isEmpty ? full.length : max(0, full.length - ext.count - 1)
            }
            editor.selectedRange = NSRange(location: 0, length: stemLen)
            return didFocus && (view.window?.firstResponder === editor)
        }
        return false
    }

    func endEditingAppearance() {
        editingWidthConstraint?.isActive = false
        titleField.invalidateIntrinsicContentSize()
        updateSelectionAppearance()
    }

    private func updateSelectionAppearance() {
        let active = isSelected || highlightState == .forSelection
        let isDrop = highlightState == .asDropTarget
        if currentTheme == .liquidGlass {
            if isDrop {
                thumbContainer.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor
                thumbContainer.layer?.borderWidth = 1.5
                thumbContainer.layer?.borderColor = NSColor.controlAccentColor.cgColor
            } else if active {
                thumbContainer.layer?.backgroundColor = NSColor.unemphasizedSelectedContentBackgroundColor.withAlphaComponent(0.55).cgColor
                thumbContainer.layer?.borderWidth = 0
                titlePill.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
                titleField.textColor = .white
            } else {
                thumbContainer.layer?.backgroundColor = NSColor.clear.cgColor
                thumbContainer.layer?.borderWidth = 0
                titlePill.layer?.backgroundColor = NSColor.clear.cgColor
                titleField.textColor = .labelColor
            }
        } else {
            if isDrop {
                thumbContainer.layer?.backgroundColor = NSColor.filoAccentSoft.cgColor
                thumbContainer.layer?.borderWidth = 1.5
                thumbContainer.layer?.borderColor = NSColor.filoAccent.cgColor
            } else if active {
                thumbContainer.layer?.backgroundColor = NSColor.filoSelection.cgColor
                thumbContainer.layer?.borderWidth = 0
                titlePill.layer?.backgroundColor = NSColor.filoSelection.cgColor
                titleField.textColor = .filoTextPrimary
            } else {
                thumbContainer.layer?.backgroundColor = NSColor.clear.cgColor
                thumbContainer.layer?.borderWidth = 0
                titlePill.layer?.backgroundColor = NSColor.clear.cgColor
                titleField.textColor = .filoTextPrimary
            }
        }
    }
}

private final class IconItemRootView: NSView {
    var onDoubleClick: (() -> Void)?
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        super.mouseDown(with: event)
    }
}
