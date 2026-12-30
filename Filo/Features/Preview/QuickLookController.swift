import AppKit
import FiloCore
import Quartz

@MainActor
final class QuickLookController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookController()

    typealias SourceAnchorProvider = (String) -> (frame: NSRect, image: NSImage?)?

    private var previewURLs: [URL] = []
    private var urlToItemID: [String: String] = [:]
    private var lastItemIDs: [String] = []
    private var fallbackIcons: [String: NSImage] = [:]
    private var activeAnchorProvider: SourceAnchorProvider?
    var onBlockedPreview: ((String) -> Void)?

    func registerAnchorProvider(_ provider: SourceAnchorProvider?) {
        activeAnchorProvider = provider
    }

    func togglePreview(for items: [FileItem], anchorProvider: SourceAnchorProvider? = nil) {
        guard !items.isEmpty else { return }
        if let anchorProvider {
            activeAnchorProvider = anchorProvider
        }
        let ids = items.map(\.id)

        if QLPreviewPanel.sharedPreviewPanelExists(),
           let panel = QLPreviewPanel.shared(),
           panel.isVisible,
           lastItemIDs == ids {
            panel.orderOut(nil)
            return
        }

        showPreview(for: items, anchorProvider: anchorProvider)
    }

    func showPreview(for items: [FileItem], anchorProvider: SourceAnchorProvider? = nil) {
        guard !items.isEmpty else { return }
        if let anchorProvider {
            activeAnchorProvider = anchorProvider
        }
        let safeItems = items.filter { PreviewSafetyPolicy.canUseQuickLook(for: $0) }
        guard !safeItems.isEmpty else {
            if let first = items.first {
                onBlockedPreview?(PreviewSafetyPolicy.blockedPreviewMessage(for: first))
            }
            return
        }
        let ids = safeItems.map(\.id)

        // Snapshot icons immediately so the zoom animation always has a crisp transition image.
        var iconMap: [String: NSImage] = [:]
        for item in safeItems {
            iconMap[item.id] = item.icon(size: 128)
        }

        Task {
            var resolved: [URL] = []
            var mapping: [String: String] = [:]
            for item in safeItems {
                switch item.source {
                case .disk(let url):
                    resolved.append(url)
                    mapping[url.standardizedFileURL.path] = item.id
                case .archiveEntry(let archiveURL, let innerPath, _, _, let isEncrypted):
                    guard !item.isDirectory && !isEncrypted else { continue }
                    if let tempURL = try? await Task.detached(priority: .userInitiated, operation: {
                        try ArchivePreviewCache.shared.temporaryFileURL(archiveURL: archiveURL, innerPath: innerPath)
                    }).value {
                        resolved.append(tempURL)
                        mapping[tempURL.standardizedFileURL.path] = item.id
                    }
                }
            }

            guard !resolved.isEmpty else { return }
            self.lastItemIDs = ids
            self.previewURLs = resolved
            self.urlToItemID = mapping
            self.fallbackIcons = iconMap

            guard let panel = QLPreviewPanel.shared() else { return }
            panel.dataSource = self
            panel.delegate = self
            panel.reloadData()
            panel.currentPreviewItemIndex = 0
            panel.updateController()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func updateSelectionIfVisible(items: [FileItem]) {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared(),
              panel.isVisible,
              !items.isEmpty else {
            return
        }
        let safeItems = items.filter { PreviewSafetyPolicy.canUseQuickLook(for: $0) }
        guard !safeItems.isEmpty else {
            panel.orderOut(nil)
            return
        }
        let diskURLs = safeItems.compactMap(\.url)
        if diskURLs.count == safeItems.count && !diskURLs.isEmpty {
            lastItemIDs = safeItems.map(\.id)
            previewURLs = diskURLs
            var mapping: [String: String] = [:]
            var iconMap: [String: NSImage] = [:]
            for item in safeItems {
                if let url = item.url {
                    mapping[url.standardizedFileURL.path] = item.id
                }
                iconMap[item.id] = item.icon(size: 128)
            }
            urlToItemID = mapping
            fallbackIcons = iconMap
            panel.reloadData()
            panel.currentPreviewItemIndex = 0
        }
    }

    private func itemID(for previewItem: (any QLPreviewItem)!) -> String? {
        guard let url = previewItem?.previewItemURL else { return nil }
        return urlToItemID[url.standardizedFileURL.path]
    }

    // MARK: - QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            previewURLs.count
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated {
            guard index >= 0 && index < previewURLs.count else { return nil }
            return previewURLs[index] as NSURL
        }
    }

    // MARK: - QLPreviewPanelDelegate (Native macOS Finder Zoom Animation)

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        MainActor.assumeIsolated {
            guard let id = itemID(for: item),
                  let anchor = activeAnchorProvider?(id) else {
                return .zero
            }
            return anchor.frame
        }
    }

    nonisolated func previewPanel(
        _ panel: QLPreviewPanel!,
        transitionImageFor item: (any QLPreviewItem)!,
        contentRect: UnsafeMutablePointer<NSRect>!
    ) -> Any! {
        MainActor.assumeIsolated {
            guard let id = itemID(for: item) else { return nil }
            let image = activeAnchorProvider?(id)?.image ?? fallbackIcons[id]
            if let image, let contentRect {
                contentRect.pointee = NSRect(origin: .zero, size: image.size)
            }
            return image
        }
    }
}
