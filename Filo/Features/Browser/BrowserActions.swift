import AppKit
import FiloCore
import Foundation

@MainActor
struct BrowserActions {
    var openItems: ([FileItem]) -> Void
    var openInNewTab: (BrowserLocation) -> Void
    var revealInFinder: ([FileItem]) -> Void
    var quickLook: ([FileItem]) -> Void
    var showInfo: ([FileItem]) -> Void
    var newFolder: () -> Void
    var newFile: (String, String) -> Void = { _, _ in }
    var addToFavorites: (URL) -> Void = { _ in }
    var beginRename: (FileItem) -> Void
    var commitRename: (FileItem, String) -> Void
    var copyItems: ([FileItem]) -> Void
    var cutItems: ([FileItem]) -> Void
    var pasteItems: () -> Void
    var movePasteItems: () -> Void
    var duplicateItems: ([FileItem]) -> Void
    var trashItems: ([FileItem]) -> Void
    var toggleTag: (FinderTag, [FileItem]) -> Void
    var copyPath: ([FileItem]) -> Void
    var copyName: ([FileItem]) -> Void
    var extractArchiveEntry: (FileItem) -> Void
    var dropFiles: ([URL], URL, Bool) -> Void
    var goUp: () -> Void
    var goBack: () -> Void
    var goForward: () -> Void
    var canPaste: () -> Bool
    var canMovePaste: () -> Bool
    var isCurrentLocationWritable: () -> Bool

    // Extended Filo workspace & toolbox actions (AGENTS.md)
    var copyToDestination: ([FileItem]) -> Void = { _ in }
    var shareItems: ([FileItem], NSView?) -> Void = { _, _ in }
    var openBatchRename: ([FileItem]) -> Void = { _ in }
    var openCompressArchive: ([FileItem]) -> Void = { _ in }
    var openPayloadParser: (URL?) -> Void = { _ in }
    var extractArchive: (FileItem) -> Void = { _ in }
    var quickExtractArchive: (FileItem) -> Void = { _ in }
    var openCustomFolderIcon: (FileItem) -> Void = { _ in }
    var openFolderCompare: ([FileItem]) -> Void = { _ in }
    var openDiskAnalysis: (URL?) -> Void = { _ in }
    var addToTransit: ([FileItem]) -> Void = { _ in }
    var ejectDmg: (MountedDmgInfo) -> Void = { _ in }
}
