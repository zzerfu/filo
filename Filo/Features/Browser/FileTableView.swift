import AppKit
import FiloCore
import SwiftUI

struct FileTableView: NSViewRepresentable {
    let items: [FileItem]
    @Binding var selection: Set<String>
    @Binding var pendingRenameID: String?
    let currentLocation: BrowserLocation
    let sortField: SortField
    let sortOrder: FileSortOrder
    let showLocationColumn: Bool
    let cutPaths: Set<String>
    let topInset: CGFloat
    let bottomInset: CGFloat
    let actions: BrowserActions
    let onSortChange: (SortField) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    static let sideMargin: CGFloat = 16

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = FiloTableScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.focusRingType = .none
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .controlBackgroundColor
        scrollView.automaticallyAdjustsContentInsets = false
        let side = Self.sideMargin
        scrollView.contentInsets = NSEdgeInsets(top: topInset, left: side, bottom: bottomInset, right: side)
        scrollView.scrollerInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)

        let tableView = FiloNSTableView()
        tableView.focusRingType = .none
        tableView.coordinator = context.coordinator
        tableView.style = .inset
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .controlBackgroundColor
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = 26
        tableView.intercellSpacing = NSSize(width: 6, height: 2)
        tableView.draggingDestinationFeedbackStyle = .regular
        tableView.setDraggingSourceOperationMask([.copy, .move, .delete], forLocal: true)
        tableView.setDraggingSourceOperationMask([.copy, .move, .delete], forLocal: false)
        var dropTypes: [NSPasteboard.PasteboardType] = [.fileURL]
        dropTypes.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        tableView.registerForDraggedTypes(dropTypes)

        let nameCol = NSTableColumn(identifier: .init("name"))
        nameCol.title = "名称"
        nameCol.minWidth = 100
        nameCol.width = 240
        nameCol.resizingMask = [.autoresizingMask, .userResizingMask]
        nameCol.sortDescriptorPrototype = NSSortDescriptor(key: SortField.name.rawValue, ascending: true)

        let dateCol = NSTableColumn(identifier: .init("dateModified"))
        dateCol.title = "修改日期"
        dateCol.minWidth = 84
        dateCol.width = 132
        dateCol.sortDescriptorPrototype = NSSortDescriptor(key: SortField.dateModified.rawValue, ascending: false)

        let sizeCol = NSTableColumn(identifier: .init("size"))
        sizeCol.title = "大小"
        sizeCol.minWidth = 56
        sizeCol.width = 76
        sizeCol.headerCell.alignment = .right
        sizeCol.sortDescriptorPrototype = NSSortDescriptor(key: SortField.size.rawValue, ascending: false)

        let kindCol = NSTableColumn(identifier: .init("kind"))
        kindCol.title = "种类"
        kindCol.minWidth = 68
        kindCol.width = 108
        kindCol.sortDescriptorPrototype = NSSortDescriptor(key: SortField.kind.rawValue, ascending: true)

        let locationCol = NSTableColumn(identifier: .init("location"))
        locationCol.title = "位置"
        locationCol.minWidth = 90
        locationCol.width = 150
        locationCol.isHidden = !showLocationColumn

        tableView.addTableColumn(nameCol)
        tableView.addTableColumn(dateCol)
        tableView.addTableColumn(sizeCol)
        tableView.addTableColumn(kindCol)
        tableView.addTableColumn(locationCol)

        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        tableView.target = context.coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))

        scrollView.documentView = tableView
        scrollView.contentView.scroll(to: NSPoint(x: -side, y: -topInset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        context.coordinator.tableView = tableView
        context.coordinator.applySortIndicator(field: sortField, order: sortOrder)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let tableView = coordinator.tableView else { return }

        let side = Self.sideMargin
        let targetInsets = NSEdgeInsets(top: topInset, left: side, bottom: bottomInset, right: side)
        let targetScrollerInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        if scrollView.contentInsets.top != targetInsets.top
            || scrollView.contentInsets.bottom != targetInsets.bottom
            || scrollView.contentInsets.left != targetInsets.left
            || scrollView.contentInsets.right != targetInsets.right {
            let wasAtTop = scrollView.contentView.bounds.origin.y <= -scrollView.contentInsets.top + 2
            scrollView.contentInsets = targetInsets
            scrollView.scrollerInsets = targetScrollerInsets
            if wasAtTop {
                scrollView.contentView.scroll(to: NSPoint(x: -side, y: -topInset))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        if let locationCol = tableView.tableColumn(withIdentifier: .init("location")) {
            locationCol.isHidden = !showLocationColumn
        }

        let needsReload = !coordinator.hasLoadedOnce || coordinator.items != items || coordinator.cutPaths != cutPaths
        coordinator.items = items
        coordinator.cutPaths = cutPaths

        if needsReload {
            coordinator.hasLoadedOnce = true
            coordinator.isSyncingSelection = true
            tableView.reloadData()
            coordinator.syncTableSelection(to: selection)
            coordinator.isSyncingSelection = false
        } else {
            let currentTableIDs = coordinator.selectedIDsInTable()
            if currentTableIDs != selection {
                coordinator.isSyncingSelection = true
                coordinator.syncTableSelection(to: selection)
                coordinator.isSyncingSelection = false
            }
        }

        coordinator.applySortIndicator(field: sortField, order: sortOrder)

        if let renameID = pendingRenameID {
            DispatchQueue.main.async {
                coordinator.startInlineRename(itemID: renameID)
                self.pendingRenameID = nil
            }
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        var parent: FileTableView
        var items: [FileItem] = []
        var cutPaths: Set<String> = []
        weak var tableView: FiloNSTableView?
        var hasLoadedOnce = false
        var isSyncingSelection = false
        private var renamingItemID: String?
        private var isUpdatingSortIndicator = false
        private var draggedItems: [FileItem] = []
        private let promiseQueue: OperationQueue = {
            let q = OperationQueue()
            q.name = "app.filo.tablePromiseQueue"
            q.qualityOfService = .userInitiated
            return q
        }()
        private let iconCache: NSCache<NSString, NSImage> = {
            let cache = NSCache<NSString, NSImage>()
            cache.countLimit = 800
            return cache
        }()

        private func cachedIcon(for item: FileItem) -> NSImage {
            let key = item.id as NSString
            if let cached = iconCache.object(forKey: key) {
                return cached
            }
            let image = item.icon(size: 18)
            iconCache.setObject(image, forKey: key)
            return image
        }

        init(parent: FileTableView) {
            self.parent = parent
            self.items = []
            self.cutPaths = []
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            items.count
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let identifier = NSUserInterfaceItemIdentifier("FiloTableRowView")
            if let existing = tableView.makeView(withIdentifier: identifier, owner: self) as? FiloTableRowView {
                return existing
            }
            let rowView = FiloTableRowView()
            rowView.identifier = identifier
            rowView.backgroundColor = .clear
            return rowView
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0 && row < items.count, let columnID = tableColumn?.identifier else { return nil }
            let item = items[row]
            let isCut = item.url.map { cutPaths.contains($0.standardizedFileURL.path) } ?? false

            switch columnID.rawValue {
            case "name":
                let identifier = NSUserInterfaceItemIdentifier("FiloNameCell")
                let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? NameCellView) ?? NameCellView(identifier: identifier)
                cell.configure(item: item, icon: cachedIcon(for: item), isCut: isCut, delegate: self)
                return cell

            case "dateModified":
                let cell = makeTextCell(tableView: tableView, id: "FiloDateCell", alignment: .left, color: .secondaryLabelColor)
                cell.textField?.stringValue = FileFormatting.formatDate(item.modificationDate)
                cell.alphaValue = isCut ? 0.45 : 1.0
                return cell

            case "size":
                let cell = makeTextCell(tableView: tableView, id: "FiloSizeCell", alignment: .right, color: .secondaryLabelColor)
                cell.textField?.stringValue = FileFormatting.formatSize(item.fileSize)
                cell.textField?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                cell.alphaValue = isCut ? 0.45 : 1.0
                return cell

            case "kind":
                let cell = makeTextCell(tableView: tableView, id: "FiloKindCell", alignment: .left, color: .secondaryLabelColor)
                cell.textField?.stringValue = item.kindDescription
                cell.alphaValue = isCut ? 0.45 : 1.0
                return cell

            case "location":
                let cell = makeTextCell(tableView: tableView, id: "FiloLocationCell", alignment: .left, color: .secondaryLabelColor)
                cell.textField?.stringValue = item.parentPath
                cell.textField?.lineBreakMode = .byTruncatingHead
                cell.alphaValue = isCut ? 0.45 : 1.0
                return cell

            default:
                return nil
            }
        }

        private func makeTextCell(
            tableView: NSTableView,
            id: String,
            alignment: NSTextAlignment,
            color: NSColor
        ) -> NSTableCellView {
            let identifier = NSUserInterfaceItemIdentifier(id)
            if let existing = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                return existing
            }
            let cell = NSTableCellView()
            cell.identifier = identifier
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = .systemFont(ofSize: 12)
            label.textColor = color
            label.alignment = alignment
            label.lineBreakMode = .byTruncatingTail
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection else { return }
            QuickLookController.shared.registerAnchorProvider { [weak self] id in
                self?.quickLookAnchor(for: id)
            }
            let selected = selectedIDsInTable()
            if parent.selection != selected {
                parent.selection = selected
            }
        }

        func quickLookAnchor(for itemID: String) -> (frame: NSRect, image: NSImage?)? {
            guard let tableView,
                  let window = tableView.window,
                  let row = items.firstIndex(where: { $0.id == itemID }) else {
                return nil
            }
            let rowRect = tableView.rect(ofRow: row)
            guard tableView.visibleRect.intersects(rowRect) else { return nil }
            let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NameCellView
            let localRect: NSRect
            if let iconView = cell?.imageView {
                localRect = iconView.convert(iconView.bounds, to: tableView)
            } else {
                localRect = NSRect(x: rowRect.minX + 4, y: rowRect.minY + 4, width: 18, height: 18)
            }
            let windowRect = tableView.convert(localRect, to: nil)
            return (window.convertToScreen(windowRect), items[row].icon(size: 128))
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isUpdatingSortIndicator,
                  let descriptor = tableView.sortDescriptors.first,
                  let key = descriptor.key,
                  let field = SortField(rawValue: key) else {
                return
            }
            parent.onSortChange(field)
        }

        func applySortIndicator(field: SortField, order: FileSortOrder) {
            guard let tableView else { return }
            let ascending = (order == .ascending)
            if let current = tableView.sortDescriptors.first,
               current.key == field.rawValue,
               current.ascending == ascending {
                return
            }
            isUpdatingSortIndicator = true
            tableView.sortDescriptors = [NSSortDescriptor(key: field.rawValue, ascending: ascending)]
            isUpdatingSortIndicator = false
        }

        func selectedIDsInTable() -> Set<String> {
            guard let tableView else { return [] }
            var ids = Set<String>()
            tableView.selectedRowIndexes.forEach { idx in
                if idx >= 0 && idx < items.count {
                    ids.insert(items[idx].id)
                }
            }
            return ids
        }

        func selectedItems() -> [FileItem] {
            guard let tableView else { return [] }
            return tableView.selectedRowIndexes.compactMap { idx in
                (idx >= 0 && idx < items.count) ? items[idx] : nil
            }
        }

        func syncTableSelection(to ids: Set<String>) {
            guard let tableView else { return }
            let indexes = NSMutableIndexSet()
            for (idx, item) in items.enumerated() where ids.contains(item.id) {
                indexes.add(idx)
            }
            tableView.selectRowIndexes(indexes as IndexSet, byExtendingSelection: false)
        }

        @objc func handleDoubleClick(_ sender: NSTableView) {
            let clickedRow = sender.clickedRow
            guard clickedRow >= 0 && clickedRow < items.count else { return }
            let item = items[clickedRow]
            parent.actions.openItems([item])
        }

        // MARK: - Drag Source

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard row >= 0 && row < items.count, let url = items[row].url else { return nil }
            return url as NSURL
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            draggedItems = rowIndexes.compactMap { idx in
                (idx >= 0 && idx < items.count) ? items[idx] : nil
            }
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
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

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            let hasURLs = info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            let hasPromises = info.draggingPasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
            guard hasURLs || hasPromises else {
                return []
            }
            let isCopy = hasPromises || NSEvent.modifierFlags.contains(.option)
            if row >= 0 && row < items.count {
                let target = items[row]
                if target.isNavigableFolder && target.url != nil {
                    tableView.setDropRow(row, dropOperation: .on)
                    return isCopy ? .copy : .move
                }
            }
            if parent.currentLocation.isDirectory && parent.actions.isCurrentLocationWritable() {
                tableView.setDropRow(-1, dropOperation: .on)
                return isCopy ? .copy : .move
            }
            return []
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            let destURL: URL?
            if row >= 0 && row < items.count, items[row].isNavigableFolder, let folderURL = items[row].url {
                destURL = folderURL
            } else {
                destURL = parent.currentLocation.directoryURL
            }
            guard let destination = destURL else { return false }

            if let urls = info.draggingPasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL], !urls.isEmpty {
                let isCopy = NSEvent.modifierFlags.contains(.option)
                parent.actions.dropFiles(urls, destination, isCopy)
                return true
            }

            if let receivers = info.draggingPasteboard.readObjects(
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

        func startInlineRename(itemID: String) {
            guard let tableView,
                  let row = items.firstIndex(where: { $0.id == itemID }),
                  items[row].url != nil else {
                return
            }
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            tableView.scrollRowToVisible(row)
            guard let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? NameCellView else {
                return
            }
            renamingItemID = itemID
            cell.beginEditing(item: items[row])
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
            tableView?.window?.makeFirstResponder(tableView)
        }

        func buildContextMenu(forRow row: Int) -> NSMenu {
            if row >= 0 && row < items.count {
                let clicked = items[row]
                if let tableView, !tableView.selectedRowIndexes.contains(row) {
                    tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                let targetItems = selectedItems().isEmpty ? [clicked] : selectedItems()
                return FileContextMenuBuilder.buildMenu(
                    for: targetItems,
                    actions: parent.actions,
                    onSortChange: parent.onSortChange,
                    currentSortField: parent.sortField,
                    currentSortOrder: parent.sortOrder
                )
            } else {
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
}

final class FiloTableScrollView: NSScrollView {
    private var marqueeView: NSView?

    override func mouseDown(with event: NSEvent) {
        guard let tableView = documentView as? FiloNSTableView else {
            super.mouseDown(with: event)
            return
        }
        let ptInScroll = convert(event.locationInWindow, from: nil)
        if let vScroller = verticalScroller, !vScroller.isHidden, vScroller.frame.contains(ptInScroll) {
            super.mouseDown(with: event)
            return
        }
        if let header = tableView.headerView {
            let headerRect = header.convert(header.bounds, to: self)
            if headerRect.contains(ptInScroll) {
                super.mouseDown(with: event)
                return
            }
        }
        let ptInTable = tableView.convert(event.locationInWindow, from: nil)
        let inSideGutter = ptInTable.x < FiloNSTableView.sideMarqueeInset
            || ptInTable.x > tableView.bounds.width - FiloNSTableView.sideMarqueeInset
        let hitRow = tableView.row(at: ptInTable)
        if inSideGutter || hitRow == -1 {
            tableView.beginMarqueeSelection(with: event, overlayHost: self)
            return
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if let tableView = documentView as? FiloNSTableView {
            let ptInTable = tableView.convert(event.locationInWindow, from: nil)
            let inSideGutter = ptInTable.x < FiloNSTableView.sideMarqueeInset
                || ptInTable.x > tableView.bounds.width - FiloNSTableView.sideMarqueeInset
            let row = inSideGutter ? -1 : tableView.row(at: ptInTable)
            return tableView.coordinator?.buildContextMenu(forRow: row)
        }
        return super.menu(for: event)
    }

    fileprivate func showMarquee(rect: NSRect) {
        if marqueeView == nil {
            let v = NSView(frame: rect)
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
            v.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
            v.layer?.borderWidth = 1.0
            v.layer?.cornerRadius = 6.0
            v.layer?.cornerCurve = .continuous
            addSubview(v)
            marqueeView = v
        } else {
            marqueeView?.frame = rect
            marqueeView?.isHidden = false
        }
    }

    fileprivate func hideMarquee() {
        marqueeView?.isHidden = true
    }
}

final class FiloNSTableView: NSTableView {
    static let sideMarqueeInset: CGFloat = 10
    weak var coordinator: FileTableView.Coordinator?
    private var lastAdaptiveWidth: CGFloat = 0

    override func layout() {
        super.layout()
        adaptColumnsToAvailableWidth()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged {
            needsDisplay = true
        }
    }

    override func drawBackground(inClipRect clipRect: NSRect) {
        // Fill opaque base first so translucent dark-mode alternating stripes never alpha-stack
        // or leave stranded rounded caps across partial dirty rects during column/pane resizes.
        NSColor.controlBackgroundColor.setFill()
        clipRect.fill()

        let colors = NSColor.alternatingContentBackgroundColors
        guard colors.count >= 2 else { return }
        let stripeColor = colors[1]
        let rowStride = rowHeight + intercellSpacing.height
        guard rowStride > 0, bounds.width > 0 else { return }

        let baseTop: CGFloat = numberOfRows > 0 ? rect(ofRow: 0).minY : 10.0
        let firstRow = max(0, Int(floor((clipRect.minY - baseTop) / rowStride)))
        let lastRow = max(firstRow, Int(ceil((clipRect.maxY - baseTop) / rowStride)))

        stripeColor.setFill()
        for row in firstRow...lastRow where row % 2 == 1 {
            let rowRect = row < numberOfRows
                ? rect(ofRow: row)
                : NSRect(x: 0, y: baseTop + CGFloat(row) * rowStride, width: bounds.width, height: rowStride)
            let stripeRect = NSRect(
                x: 0,
                y: rowRect.minY + 1,
                width: bounds.width,
                height: max(0, rowRect.height - 2)
            )
            guard stripeRect.intersects(clipRect) else { continue }
            let radius = min(8.0, min(stripeRect.width, stripeRect.height) / 2.0)
            NSBezierPath(roundedRect: stripeRect, xRadius: radius, yRadius: radius).fill()
        }
    }

    private func adaptColumnsToAvailableWidth() {
        guard let scrollView = enclosingScrollView else { return }
        let clipWidth = scrollView.contentView.bounds.width
        let sideInsets = scrollView.contentInsets.left + scrollView.contentInsets.right
        let usableWidth = max(120, clipWidth - sideInsets)
        guard usableWidth > 40 else { return }
        if abs(usableWidth - lastAdaptiveWidth) < 2 { return }
        lastAdaptiveWidth = usableWidth

        let hideKind = usableWidth < 430
        let hideDate = usableWidth < 310
        let hideSize = usableWidth < 200

        if let kindCol = tableColumn(withIdentifier: .init("kind")), kindCol.isHidden != hideKind {
            kindCol.isHidden = hideKind
        }
        if let dateCol = tableColumn(withIdentifier: .init("dateModified")), dateCol.isHidden != hideDate {
            dateCol.isHidden = hideDate
        }
        if let sizeCol = tableColumn(withIdentifier: .init("size")), sizeCol.isHidden != hideSize {
            sizeCol.isHidden = hideSize
        }

        // Size name column cleanly so files are never half-clipped in narrow split panes.
        if let nameCol = tableColumn(withIdentifier: .init("name")) {
            let visibleOthers = tableColumns
                .filter { !$0.isHidden && $0 !== nameCol }
                .reduce(CGFloat(0)) { $0 + $1.width + intercellSpacing.width }
            let targetNameWidth = max(nameCol.minWidth, usableWidth - visibleOthers - 18)
            if abs(nameCol.width - targetNameWidth) > 2 {
                nameCol.width = targetNameWidth
                needsDisplay = true
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let ptInTable = convert(event.locationInWindow, from: nil)
        let inSideGutter = ptInTable.x < Self.sideMarqueeInset
            || ptInTable.x > bounds.width - Self.sideMarqueeInset
        if (inSideGutter || row(at: ptInTable) == -1),
           let scrollView = enclosingScrollView as? FiloTableScrollView {
            beginMarqueeSelection(with: event, overlayHost: scrollView)
            return
        }
        super.mouseDown(with: event)
    }

    /// Finder-style rubber-band marquee multi-selection from side gutters or empty rows.
    fileprivate func beginMarqueeSelection(with initialEvent: NSEvent, overlayHost scrollView: FiloTableScrollView) {
        window?.makeFirstResponder(self)
        let flags = initialEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isExtending = flags.contains(.shift)
        let isToggling = flags.contains(.command)
        let baseSelection = (isExtending || isToggling) ? selectedRowIndexes : IndexSet()

        let startInTable = convert(initialEvent.locationInWindow, from: nil)
        var didDrag = false

        window?.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { [weak self, weak scrollView] event, stop in
            guard let self, let scrollView, let event else {
                stop.pointee = true
                return
            }

            if event.type == .leftMouseUp {
                scrollView.hideMarquee()
                if !didDrag && !isExtending && !isToggling {
                    self.deselectAll(nil)
                }
                stop.pointee = true
                return
            }

            // Auto-scroll smoothly when dragging near the top or bottom visible edge.
            self.autoscroll(with: event)

            let currentInTable = self.convert(event.locationInWindow, from: nil)
            let dx = currentInTable.x - startInTable.x
            let dy = currentInTable.y - startInTable.y
            if !didDrag && hypot(dx, dy) < 4 {
                return
            }
            didDrag = true

            let marqueeInTable = NSRect(
                x: min(startInTable.x, currentInTable.x),
                y: min(startInTable.y, currentInTable.y),
                width: abs(dx),
                height: abs(dy)
            )
            let marqueeInHost = self.convert(marqueeInTable, to: scrollView)
            scrollView.showMarquee(rect: marqueeInHost.intersection(scrollView.bounds))

            // Match Finder list behavior: vertical overlap selects rows even when dragging in the side gutters.
            var hitRows = IndexSet()
            let totalRows = self.numberOfRows
            for rowIndex in 0..<totalRows {
                let rowRect = self.rect(ofRow: rowIndex)
                if marqueeInTable.maxY >= rowRect.minY && marqueeInTable.minY <= rowRect.maxY {
                    hitRows.insert(rowIndex)
                }
            }

            let targetSelection: IndexSet
            if isToggling {
                var next = baseSelection
                for row in hitRows {
                    if next.contains(row) {
                        next.remove(row)
                    } else {
                        next.insert(row)
                    }
                }
                targetSelection = next
            } else if isExtending {
                targetSelection = baseSelection.union(hitRows)
            } else {
                targetSelection = hitRows
            }

            if self.selectedRowIndexes != targetSelection {
                self.selectRowIndexes(targetSelection, byExtendingSelection: false)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let inSideGutter = point.x < Self.sideMarqueeInset || point.x > bounds.width - Self.sideMarqueeInset
        let row = inSideGutter ? -1 : self.row(at: point)
        return coordinator?.buildContextMenu(forRow: row)
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator else {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let selected = coordinator.selectedItems()

        // Space -> QuickLook with native zoom animation
        if event.keyCode == 49 && flags.isEmpty {
            if !selected.isEmpty {
                QuickLookController.shared.togglePreview(for: selected) { [weak coordinator] id in
                    coordinator?.quickLookAnchor(for: id)
                }
                return
            }
        }

        // Return -> Inline rename
        if (event.keyCode == 36 || event.keyCode == 76) && flags.isEmpty {
            if selected.count == 1, let single = selected.first, single.url != nil {
                coordinator.startInlineRename(itemID: single.id)
                return
            }
        }

        if flags == .command {
            switch event.keyCode {
            case 125: // Down arrow -> Open
                if !selected.isEmpty { coordinator.parent.actions.openItems(selected); return }
            case 126: // Up arrow -> Parent folder
                coordinator.parent.actions.goUp(); return
            case 51: // Backspace -> Move to Trash
                if !selected.isEmpty { coordinator.parent.actions.trashItems(selected); return }
            case 31: // O -> Open
                if !selected.isEmpty { coordinator.parent.actions.openItems(selected); return }
            case 34: // I -> Get Info
                coordinator.parent.actions.showInfo(selected); return
            case 8: // C -> Copy
                if !selected.isEmpty { coordinator.parent.actions.copyItems(selected); return }
            case 7: // X -> Cut
                if !selected.isEmpty { coordinator.parent.actions.cutItems(selected); return }
            case 9: // V -> Paste
                coordinator.parent.actions.pasteItems(); return
            case 2: // D -> Duplicate
                if !selected.isEmpty { coordinator.parent.actions.duplicateItems(selected); return }
            case 33: // [ -> Back
                coordinator.parent.actions.goBack(); return
            case 30: // ] -> Forward
                coordinator.parent.actions.goForward(); return
            default:
                break
            }
        }

        if flags == [.command, .option] && event.keyCode == 9 { // Opt+Cmd+V -> Move here
            coordinator.parent.actions.movePasteItems()
            return
        }

        super.keyDown(with: event)
    }
}

private final class NameCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let nameField = NSTextField()
    private let tagStack = NSStackView()
    private var renderedTags: [FinderTag] = []

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.font = .systemFont(ofSize: 12.5)
        nameField.isEditable = false
        nameField.isSelectable = false
        nameField.isBordered = false
        nameField.drawsBackground = false
        nameField.lineBreakMode = .byTruncatingTail
        nameField.focusRingType = .default

        tagStack.translatesAutoresizingMaskIntoConstraints = false
        tagStack.orientation = .horizontal
        tagStack.spacing = -2
        tagStack.alignment = .centerY

        addSubview(iconView)
        addSubview(nameField)
        addSubview(tagStack)

        imageView = iconView
        textField = nameField

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),

            nameField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            nameField.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameField.trailingAnchor.constraint(lessThanOrEqualTo: tagStack.leadingAnchor, constant: -6),

            tagStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            tagStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(item: FileItem, icon: NSImage, isCut: Bool, delegate: NSTextFieldDelegate) {
        iconView.image = icon
        nameField.stringValue = item.displayName
        nameField.delegate = delegate
        nameField.isEditable = false
        nameField.isBordered = false
        nameField.drawsBackground = false
        nameField.textColor = item.isHidden ? .secondaryLabelColor : .labelColor
        alphaValue = isCut ? 0.45 : 1.0

        let tags = Array(item.finderTags.prefix(3))
        if tags != renderedTags {
            renderedTags = tags
            tagStack.arrangedSubviews.forEach {
                tagStack.removeArrangedSubview($0)
                $0.removeFromSuperview()
            }
            for tag in tags {
                let dot = NSView()
                dot.translatesAutoresizingMaskIntoConstraints = false
                dot.wantsLayer = true
                dot.layer?.backgroundColor = tag.nsColor.cgColor
                dot.layer?.cornerRadius = 4.5
                dot.layer?.borderColor = NSColor.white.withAlphaComponent(0.75).cgColor
                dot.layer?.borderWidth = 0.8
                NSLayoutConstraint.activate([
                    dot.widthAnchor.constraint(equalToConstant: 9),
                    dot.heightAnchor.constraint(equalToConstant: 9)
                ])
                tagStack.addArrangedSubview(dot)
            }
        }
    }

    func beginEditing(item: FileItem) {
        nameField.stringValue = item.name
        nameField.isEditable = true
        nameField.isSelectable = true
        nameField.isBordered = true
        nameField.drawsBackground = true
        nameField.backgroundColor = .textBackgroundColor
        window?.makeFirstResponder(nameField)

        // Select filename stem without extension, just like macOS Finder.
        if let editor = nameField.currentEditor() {
            let full = item.name as NSString
            let stemLength: Int
            if item.isDirectory {
                stemLength = full.length
            } else {
                let ext = full.pathExtension
                stemLength = ext.isEmpty ? full.length : max(0, full.length - ext.count - 1)
            }
            editor.selectedRange = NSRange(location: 0, length: stemLength)
        }
    }
}

/// Custom table row view that renders rounded grouped selection highlights inside the inset margins.
private final class FiloTableRowView: NSTableRowView {
    override var isOpaque: Bool { false }

    override func drawBackground(in dirtyRect: NSRect) {
        // Alternating row stripes are drawn atomically by FiloNSTableView.drawBackground(inClipRect:).
    }

    override var isSelected: Bool {
        didSet { needsDisplay = true }
    }

    override var isEmphasized: Bool {
        didSet { needsDisplay = true }
    }

    override var isPreviousRowSelected: Bool {
        didSet { needsDisplay = true }
    }

    override var isNextRowSelected: Bool {
        didSet { needsDisplay = true }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let selectionRect = bounds
        let radius = min(8.0, min(selectionRect.width, selectionRect.height) / 2.0)
        let path = Self.roundedRowPath(
            rect: selectionRect,
            radius: radius,
            roundTop: !isPreviousRowSelected,
            roundBottom: !isNextRowSelected
        )
        let color: NSColor = isEmphasized
            ? .selectedContentBackgroundColor
            : .unemphasizedSelectedContentBackgroundColor
        color.setFill()
        path.fill()
    }

    private static func roundedRowPath(
        rect: NSRect,
        radius: CGFloat,
        roundTop: Bool,
        roundBottom: Bool
    ) -> NSBezierPath {
        let rTop = roundTop ? radius : 0
        let rBottom = roundBottom ? radius : 0
        let path = NSBezierPath()

        // NSTableRowView is flipped (+y downward), so increasing angle runs clockwise visually.
        path.move(to: NSPoint(x: rect.minX, y: rect.minY + rTop))
        if rTop > 0 {
            path.appendArc(
                withCenter: NSPoint(x: rect.minX + rTop, y: rect.minY + rTop),
                radius: rTop,
                startAngle: 180,
                endAngle: 270,
                clockwise: false
            )
            path.appendArc(
                withCenter: NSPoint(x: rect.maxX - rTop, y: rect.minY + rTop),
                radius: rTop,
                startAngle: 270,
                endAngle: 0,
                clockwise: false
            )
        } else {
            path.line(to: NSPoint(x: rect.minX, y: rect.minY))
            path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        }

        if rBottom > 0 {
            path.appendArc(
                withCenter: NSPoint(x: rect.maxX - rBottom, y: rect.maxY - rBottom),
                radius: rBottom,
                startAngle: 0,
                endAngle: 90,
                clockwise: false
            )
            path.appendArc(
                withCenter: NSPoint(x: rect.minX + rBottom, y: rect.maxY - rBottom),
                radius: rBottom,
                startAngle: 90,
                endAngle: 180,
                clockwise: false
            )
        } else {
            path.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
            path.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        }

        path.close()
        return path
    }
}
