import AppKit
import FiloCore
import SwiftUI

/// Renders a mounted DMG with its built-in Finder installer layout:
/// background artwork, icon size and exact icon positions from the volume's `.DS_Store`.
/// Supports click selection, double-click open, dragging apps out to install,
/// and dropping onto the "Applications" alias inside the layout.
struct DmgInstallerView: NSViewRepresentable {
    let items: [FileItem]
    let layout: DmgVolumeLayout
    @Binding var selection: Set<String>
    let actions: BrowserActions
    let topInset: CGFloat
    let bottomInset: CGFloat
    let onNavigate: (BrowserLocation) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> DmgInstallerContainerView {
        let container = DmgInstallerContainerView()
        container.coordinator = context.coordinator
        container.canvas.coordinator = context.coordinator
        context.coordinator.container = container
        return container
    }

    func updateNSView(_ container: DmgInstallerContainerView, context: Context) {
        context.coordinator.parent = self
        container.coordinator = context.coordinator
        container.topInset = topInset
        container.bottomInset = bottomInset
        context.coordinator.reload(items: items, layout: layout, selection: selection)
        if container.lastNaturalCanvasSize != layout.canvasSize {
            container.lastNaturalCanvasSize = layout.canvasSize
            container.needsLayout = true
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSDraggingSource {
        var parent: DmgInstallerView
        weak var container: DmgInstallerContainerView?
        private(set) var layout: DmgVolumeLayout
        private var itemViews: [String: DmgIconItemView] = [:]
        private var builtKey: String = ""
        private var currentSelection: Set<String> = []
        private var labelColor: NSColor = .black
        private var hasCustomBackground: Bool = false
        private var scale: CGFloat = 1
        private var lastItems: [FileItem] = []

        init(parent: DmgInstallerView) {
            self.parent = parent
            self.layout = parent.layout
        }

        var canvas: DmgCanvasView? { container?.canvas }

        func reload(items: [FileItem], layout: DmgVolumeLayout, selection: Set<String>) {
            self.layout = layout
            lastItems = items
            guard let canvas else { return }
            let key = Self.buildKey(items: items, layout: layout) + "#\(scale)"
            if key != builtKey {
                builtKey = key
                rebuild(items: items, layout: layout, canvas: canvas)
            }
            currentSelection = selection
            for (id, view) in itemViews {
                view.isSelected = selection.contains(id)
            }
        }

        /// The container aspect-fits the natural canvas; content is scaled explicitly
        /// (not via bounds≠frame, which mis-orients NSImage background drawing).
        func setScale(_ newScale: CGFloat) {
            guard abs(newScale - scale) > 0.0001 else { return }
            scale = newScale
            guard let canvas else { return }
            rebuild(items: lastItems, layout: layout, canvas: canvas)
            builtKey = Self.buildKey(items: lastItems, layout: layout) + "#\(scale)"
            for (id, view) in itemViews {
                view.isSelected = currentSelection.contains(id)
            }
        }

        private static func buildKey(items: [FileItem], layout: DmgVolumeLayout) -> String {
            let ids = items.map(\.id).joined(separator: "|")
            return "\(layout.volumeRoot.path)#\(layout.canvasSize.width)x\(layout.canvasSize.height)#\(layout.iconSize)#\(layout.textSize)#\(layout.backgroundImageURL?.path ?? "")#\(ids)"
        }

        private func rebuild(items: [FileItem], layout: DmgVolumeLayout, canvas: DmgCanvasView) {
            canvas.subviews.forEach { $0.removeFromSuperview() }
            itemViews.removeAll()

            let backgroundImage = layout.backgroundImageURL.flatMap { NSImage(contentsOf: $0) }
            let hasExplicitColor = layout.backgroundColor != nil
            hasCustomBackground = (backgroundImage != nil || hasExplicitColor)
            canvas.backgroundImage = backgroundImage
            canvas.usesSystemBackground = !hasCustomBackground
            canvas.hasStyledFrame = hasCustomBackground
            if let bg = layout.backgroundColor {
                canvas.backgroundColor = NSColor(
                    calibratedRed: CGFloat(bg.red),
                    green: CGFloat(bg.green),
                    blue: CGFloat(bg.blue),
                    alpha: 1
                )
            } else if hasCustomBackground {
                canvas.backgroundColor = .white
            } else {
                canvas.backgroundColor = .filoSurface
            }
            labelColor = hasCustomBackground
                ? Self.labelColor(backgroundImage: backgroundImage, backgroundColor: canvas.backgroundColor)
                : .labelColor

            let iconSize = layout.iconSize * scale
            let textSize = layout.textSize * scale
            let positioned = items.filter { layout.iconPositions[$0.name] != nil }
            let unpositioned = items.filter { layout.iconPositions[$0.name] == nil }

            for item in positioned {
                guard let anchor = layout.iconPositions[item.name] else { continue }
                let view = DmgIconItemView(
                    item: item,
                    coordinator: self,
                    iconSize: iconSize,
                    textSize: textSize,
                    labelColor: labelColor,
                    usesLabelShadow: hasCustomBackground,
                    scale: scale
                )
                var frame = view.frame
                // Finder .DS_Store Iloc stores the icon center (centerX, centerY) in top-left coordinates.
                frame.origin = CGPoint(
                    x: anchor.x * scale - frame.width / 2,
                    y: anchor.y * scale - iconSize / 2
                )
                view.frame = frame
                canvas.addSubview(view)
                itemViews[item.id] = view
            }

            // Files without a stored position fall back to a tidy grid below the styled icons.
            if !unpositioned.isEmpty {
                let slotWidth = iconSize + 48 * scale
                let columns = max(1, Int((layout.canvasSize.width * scale) / slotWidth))
                let startY = positioned.compactMap { layout.iconPositions[$0.name]?.y }.max().map { $0 * scale + iconSize / 2 + 52 * scale } ?? 24 * scale
                for (index, item) in unpositioned.enumerated() {
                    let col = index % columns
                    let row = index / columns
                    let view = DmgIconItemView(
                        item: item,
                        coordinator: self,
                        iconSize: iconSize,
                        textSize: textSize,
                        labelColor: labelColor,
                        usesLabelShadow: hasCustomBackground,
                        scale: scale
                    )
                    var frame = view.frame
                    frame.origin = CGPoint(
                        x: 24 * scale + CGFloat(col) * slotWidth,
                        y: startY + CGFloat(row) * (iconSize + 64 * scale)
                    )
                    view.frame = frame
                    canvas.addSubview(view)
                    itemViews[item.id] = view
                }
            }
        }

        func refreshSystemAppearance() {
            guard !hasCustomBackground, let canvas else { return }
            canvas.backgroundColor = .filoSurface
            for view in itemViews.values {
                view.applySystemLabelColor(.labelColor)
            }
        }

        func quickLookAnchor(for itemID: String) -> (frame: NSRect, image: NSImage?)? {
            guard let view = itemViews[itemID], let window = view.window else { return nil }
            let windowRect = view.convert(view.iconFrame, to: nil)
            return (window.convertToScreen(windowRect), view.item.icon(size: 128))
        }

        func selectAll() {
            let allIDs = Set(parent.items.map(\.id))
            currentSelection = allIDs
            parent.selection = allIDs
            for (id, view) in itemViews {
                view.isSelected = allIDs.contains(id)
            }
        }

        private static func labelColor(backgroundImage: NSImage?, backgroundColor: NSColor) -> NSColor {
            if let image = backgroundImage, let luminance = averageLuminance(of: image) {
                return luminance > 0.52 ? .black : .white
            }
            let rgb = backgroundColor.usingColorSpace(.deviceRGB) ?? .white
            let luminance = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
            return luminance > 0.52 ? .black : .white
        }

        private static func averageLuminance(of image: NSImage) -> CGFloat? {
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            let side = 8
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            guard let ctx = CGContext(
                data: &pixels,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            var sum: CGFloat = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let r = CGFloat(pixels[i]) / 255
                let g = CGFloat(pixels[i + 1]) / 255
                let b = CGFloat(pixels[i + 2]) / 255
                sum += 0.299 * r + 0.587 * g + 0.114 * b
            }
            return sum / CGFloat(side * side)
        }

        // MARK: Selection & Opening

        func select(itemID: String, extending: Bool) {
            var next = currentSelection
            if extending {
                if next.contains(itemID) { next.remove(itemID) } else { next.insert(itemID) }
            } else if !next.contains(itemID) {
                next = [itemID]
            }
            currentSelection = next
            parent.selection = next
            for (id, view) in itemViews {
                view.isSelected = next.contains(id)
            }
        }

        func clearSelection() {
            currentSelection = []
            parent.selection = []
            for view in itemViews.values {
                view.isSelected = false
            }
        }

        func selectedItems() -> [FileItem] {
            parent.items.filter { currentSelection.contains($0.id) }
        }

        func open(item: FileItem) {
            let selection = selectedItems()
            if selection.count > 1, currentSelection.contains(item.id) {
                parent.actions.openItems(selection)
                return
            }
            // The "Applications" alias / symlink should browse the real folder.
            if let resolved = item.resolvedTargetDirectoryURL {
                parent.onNavigate(.directory(resolved))
                return
            }
            if let url = item.url, item.isSymbolicLink {
                let resolved = FileOperations.resolveDestinationDirectory(url)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                    parent.onNavigate(.directory(resolved))
                    return
                }
            }
            parent.actions.openItems([item])
        }

        func itemView(at point: NSPoint) -> DmgIconItemView? {
            guard let canvas else { return nil }
            return canvas.subviews.reversed().compactMap { $0 as? DmgIconItemView }.first { $0.frame.contains(point) }
        }

        func setDropTarget(itemID: String?) {
            for (id, view) in itemViews {
                view.isDropTarget = (id == itemID)
            }
        }

        // MARK: Drag Source (install by dragging out)

        func startDrag(from itemView: DmgIconItemView, event: NSEvent) {
            let dragged: [FileItem]
            if currentSelection.contains(itemView.item.id) {
                dragged = selectedItems().filter { $0.url != nil }
            } else {
                dragged = itemView.item.url != nil ? [itemView.item] : []
            }
            guard !dragged.isEmpty else { return }

            let draggingItems: [NSDraggingItem] = dragged.enumerated().compactMap { index, item in
                guard let url = item.url else { return nil }
                let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
                let iconFrame = itemView.iconFrame
                let icon = item.icon(size: max(iconFrame.width, iconFrame.height))
                let offset = CGFloat(index) * 6
                draggingItem.setDraggingFrame(
                    iconFrame.offsetBy(dx: offset, dy: offset),
                    contents: icon
                )
                return draggingItem
            }
            itemView.beginDraggingSession(with: draggingItems, event: event, source: self)
        }

        nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            [.copy, .move]
        }

        nonisolated func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            // Read-only source: nothing to clean up after a copy/move install.
        }
    }
}

// MARK: - Container (centers & aspect-fits the natural-size canvas)

final class DmgInstallerContainerView: NSView {
    weak var coordinator: DmgInstallerView.Coordinator?
    let canvas = DmgCanvasView()
    var lastNaturalCanvasSize: CGSize = .zero
    var topInset: CGFloat = 0 {
        didSet {
            if abs(topInset - oldValue) > 0.1 { needsLayout = true }
        }
    }
    var bottomInset: CGFloat = 0 {
        didSet {
            if abs(bottomInset - oldValue) > 0.1 { needsLayout = true }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(canvas)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.filoSurface.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayer()
    }

    override func layout() {
        super.layout()
        guard let natural = coordinator?.layout.canvasSize, natural.width > 0, natural.height > 0 else { return }
        let available = NSRect(
            x: 0,
            y: topInset,
            width: bounds.width,
            height: max(0, bounds.height - topInset - bottomInset)
        )
        guard available.width > 0, available.height > 0 else { return }
        let scale = min(available.width / natural.width, available.height / natural.height, 1.0)
        let scaled = NSSize(width: natural.width * scale, height: natural.height * scale)
        // bounds == frame (1:1): a plain flipped view, so NSImage background art draws upright.
        // Content is scaled explicitly by the coordinator instead of via bounds scaling.
        let targetBounds = NSRect(origin: .zero, size: scaled)
        let targetFrame = NSRect(
            x: available.midX - scaled.width / 2,
            y: available.midY - scaled.height / 2,
            width: scaled.width,
            height: scaled.height
        )
        if !NSEqualRects(canvas.bounds, targetBounds) {
            canvas.bounds = targetBounds
        }
        if !NSEqualRects(canvas.frame, targetFrame) {
            canvas.frame = targetFrame
        }
        coordinator?.setScale(scale)
    }
}

// MARK: - Canvas (background art + drop destination for folder aliases)

final class DmgCanvasView: NSView {
    weak var coordinator: DmgInstallerView.Coordinator?
    var backgroundImage: NSImage? { didSet { needsDisplay = true } }
    var backgroundColor: NSColor = .white { didSet { needsDisplay = true } }
    var usesSystemBackground: Bool = false { didSet { needsDisplay = true } }
    var hasStyledFrame: Bool = false {
        didSet {
            updateFrameAppearance()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
        updateFrameAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func updateFrameAppearance() {
        guard let layer else { return }
        if hasStyledFrame {
            layer.cornerRadius = 12
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            layer.borderWidth = 0.5
            layer.borderColor = NSColor.filoHairlineStrong.cgColor
        } else {
            layer.cornerRadius = 0
            layer.masksToBounds = false
            layer.borderWidth = 0
            layer.borderColor = nil
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if usesSystemBackground {
            coordinator?.refreshSystemAppearance()
            needsDisplay = true
        }
        if hasStyledFrame {
            layer?.borderColor = NSColor.filoHairlineStrong.cgColor
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        (usesSystemBackground ? NSColor.filoSurface : backgroundColor).setFill()
        bounds.fill()
        // Draw via Core Graphics with an explicit y-flip. NSImage.draw(in:) mis-orients
        // the artwork (180°) in this flipped canvas; CG draws deterministically upright.
        var proposed = bounds
        if let cg = backgroundImage?.cgImage(forProposedRect: &proposed, context: NSGraphicsContext.current, hints: nil) {
            let ctx = NSGraphicsContext.current!.cgContext
            ctx.saveGState()
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cg, in: bounds)
            ctx.restoreGState()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        coordinator?.clearSelection()
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator else {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let selected = coordinator.selectedItems()

        if event.keyCode == 49 && flags.isEmpty { // Space -> QuickLook
            if !selected.isEmpty {
                QuickLookController.shared.togglePreview(for: selected) { [weak coordinator] id in
                    coordinator?.quickLookAnchor(for: id)
                }
                return
            }
        }
        if (event.keyCode == 36 || event.keyCode == 76) && flags.isEmpty { // Return -> Open
            if !selected.isEmpty {
                coordinator.parent.actions.openItems(selected)
                return
            }
        }
        if flags == .command {
            switch event.keyCode {
            case 0: coordinator.selectAll(); return // ⌘A
            case 8: if !selected.isEmpty { coordinator.parent.actions.copyItems(selected); return } // ⌘C
            case 31, 125: if !selected.isEmpty { coordinator.parent.actions.openItems(selected); return } // ⌘O / ⌘↓
            case 34: if !selected.isEmpty { coordinator.parent.actions.showInfo(selected); return } // ⌘I
            default: break
            }
        }
        super.keyDown(with: event)
    }

    // MARK: Drop destination (only folder aliases such as "Applications")

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let coordinator else { return [] }
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else {
            return []
        }
        let point = convert(sender.draggingLocation, from: nil)
        if let target = coordinator.itemView(at: point), target.item.isNavigableFolder, let targetURL = target.item.url {
            let destination = target.item.resolvedTargetDirectoryURL ?? FileOperations.resolveDestinationDirectory(targetURL)
            let hasValid = urls.contains { url in
                let clean = url.standardizedFileURL
                return clean.path != targetURL.standardizedFileURL.path
                    && FileOperations.resolveDestinationDirectory(clean).path != destination.path
                    && !FileOperations.isDescendant(destination, of: clean)
            }
            guard hasValid else {
                coordinator.setDropTarget(itemID: nil)
                return []
            }
            coordinator.setDropTarget(itemID: target.item.id)
            let isReadOnlySource = urls.contains {
                (try? $0.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
            }
            return (NSEvent.modifierFlags.contains(.option) || isReadOnlySource) ? .copy : .move
        }
        coordinator.setDropTarget(itemID: nil)
        return []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        coordinator?.setDropTarget(itemID: nil)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        coordinator?.setDropTarget(itemID: nil)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { coordinator?.setDropTarget(itemID: nil) }
        guard let coordinator else { return false }
        let point = convert(sender.draggingLocation, from: nil)
        guard let target = coordinator.itemView(at: point),
              target.item.isNavigableFolder,
              let targetURL = target.item.url,
              let urls = sender.draggingPasteboard.readObjects(
                  forClasses: [NSURL.self],
                  options: [.urlReadingFileURLsOnly: true]
              ) as? [URL], !urls.isEmpty else {
            return false
        }
        let destination = target.item.resolvedTargetDirectoryURL ?? FileOperations.resolveDestinationDirectory(targetURL)
        let valid = urls.filter { url in
            let clean = url.standardizedFileURL
            return clean.path != targetURL.standardizedFileURL.path
                && FileOperations.resolveDestinationDirectory(clean).path != destination.path
                && !FileOperations.isDescendant(destination, of: clean)
        }
        guard !valid.isEmpty else { return false }
        let isCopy = NSEvent.modifierFlags.contains(.option)
        DispatchQueue.main.async { [weak coordinator] in
            coordinator?.parent.actions.dropFiles(valid, destination, isCopy)
        }
        return true
    }
}

// MARK: - Icon item (icon + label, selection, double-click, drag-out, context menu)

final class DmgIconItemView: NSView {
    let item: FileItem
    weak var coordinator: DmgInstallerView.Coordinator?
    private let iconView = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var mouseDownPoint: NSPoint?

    var iconFrame: NSRect { iconView.frame }
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true } } }
    var isDropTarget = false { didSet { if isDropTarget != oldValue { needsDisplay = true } } }

    init(
        item: FileItem,
        coordinator: DmgInstallerView.Coordinator,
        iconSize: CGFloat,
        textSize: CGFloat,
        labelColor: NSColor,
        usesLabelShadow: Bool = true,
        scale: CGFloat = 1
    ) {
        self.item = item
        self.coordinator = coordinator
        let labelHeight = ceil(textSize * 1.35) * 2 + 2 * scale
        let width = max(iconSize + 36 * scale, 100 * scale)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: iconSize + 4 * scale + labelHeight))

        iconView.image = item.icon(size: iconSize)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.isEditable = false
        iconView.unregisterDraggedTypes()
        iconView.frame = NSRect(x: (width - iconSize) / 2, y: 0, width: iconSize, height: iconSize)
        addSubview(iconView)

        label.stringValue = item.displayName
        label.font = .systemFont(ofSize: textSize)
        label.textColor = labelColor
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.isEditable = false
        label.isSelectable = false
        label.drawsBackground = false
        label.isBordered = false
        label.frame = NSRect(x: 2 * scale, y: iconSize + 4 * scale, width: width - 4 * scale, height: labelHeight)
        if usesLabelShadow {
            let shadow = NSShadow()
            shadow.shadowColor = labelColor == .black
                ? NSColor.white.withAlphaComponent(0.85)
                : NSColor.black.withAlphaComponent(0.75)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = .zero
            label.shadow = shadow
        } else {
            label.shadow = nil
        }
        addSubview(label)
    }

    func applySystemLabelColor(_ color: NSColor) {
        label.textColor = color
        label.shadow = nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected || isDropTarget else { return }
        let rect = bounds.insetBy(dx: 3, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        if isDropTarget {
            NSColor.filoAccent.withAlphaComponent(0.16).setFill()
            path.fill()
            NSColor.filoAccent.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        } else {
            NSColor.filoSelection.setFill()
            path.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        superview?.window?.makeFirstResponder(superview)
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        coordinator?.select(itemID: item.id, extending: event.modifierFlags.contains(.command))
        if event.clickCount == 2 {
            coordinator?.open(item: item)
        }
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        super.mouseUp(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        mouseDownPoint = nil
        coordinator?.startDrag(from: self, event: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let coordinator else { return nil }
        let currentlySelected = coordinator.selectedItems()
        if !currentlySelected.contains(where: { $0.id == item.id }) {
            coordinator.select(itemID: item.id, extending: false)
        }
        let targets = coordinator.selectedItems().isEmpty ? [item] : coordinator.selectedItems()
        return FileContextMenuBuilder.buildMenu(for: targets, actions: coordinator.parent.actions)
    }
}