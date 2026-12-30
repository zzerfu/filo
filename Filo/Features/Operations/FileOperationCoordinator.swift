import AppKit
import FiloCore
import SwiftUI

/// Plays native macOS Finder/system feedback sounds while respecting System Settings UI sound toggle.
@MainActor
enum SystemSoundFeedback {
    private static let copySoundURL = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Volume Mount.aif")
    private static let trashSoundURLs: [URL] = [
        URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif"),
        URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/drag to trash.aif")
    ]
    private static var cachedCopySound: NSSound?
    private static var cachedTrashSound: NSSound?

    private static var isUIAudioEnabled: Bool {
        if let enabled = UserDefaults.standard.object(forKey: "com.apple.sound.uiaudio.enabled") as? Int, enabled == 0 {
            return false
        }
        return true
    }

    static func playTransferComplete() {
        // Respect macOS "Play user interface sound effects" setting.
        guard isUIAudioEnabled else { return }
        if cachedCopySound == nil {
            if FileManager.default.fileExists(atPath: copySoundURL.path),
               let sound = NSSound(contentsOf: copySoundURL, byReference: true) {
                sound.volume = 0.72
                cachedCopySound = sound
            } else if let fallback = NSSound(named: NSSound.Name("Glass")) {
                fallback.volume = 0.6
                cachedCopySound = fallback
            }
        }
        cachedCopySound?.stop()
        cachedCopySound?.currentTime = 0
        cachedCopySound?.play()
    }

    static func playCopyComplete() {
        playTransferComplete()
    }

    /// Plays macOS Finder's native paper-crumple sound when items are moved to Trash.
    static func playMoveToTrash() {
        guard isUIAudioEnabled else { return }
        if cachedTrashSound == nil {
            for url in trashSoundURLs {
                if FileManager.default.fileExists(atPath: url.path),
                   let sound = NSSound(contentsOf: url, byReference: true) {
                    sound.volume = 0.85
                    cachedTrashSound = sound
                    break
                }
            }
        }
        cachedTrashSound?.stop()
        cachedTrashSound?.currentTime = 0
        cachedTrashSound?.play()
    }
}

struct FileOperationProgress: Identifiable {
    let id: UUID
    let title: String
    var completed: Int
    var total: Int
    var currentName: String
    let onCancel: () -> Void
}

private final class LockedList<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ element: Element) {
        lock.lock()
        storage.append(element)
        lock.unlock()
    }

    func snapshot() -> [Element] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class UndoStateBox<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) {
        self.value = value
    }
}

/// Centralizes background file I/O, progress reporting, cancellation, sandbox scope tokens,
/// explicit Undo/Redo registration, incremental search indexing, and targeted tab refreshes.
@MainActor
final class FileOperationCoordinator: ObservableObject {
    @Published private(set) var activeOperations: [FileOperationProgress] = []
    @Published var alertMessage: String?
    @Published var statusToast: String?
    var onOpenPayloadParser: ((URL?) -> Void)?

    private let tabManager: TabManager
    private let scopeManager: SecurityScopeManager
    private let clipboard: FileClipboard
    private var toastDismissTask: Task<Void, Never>?

    init(
        tabManager: TabManager,
        scopeManager: SecurityScopeManager,
        clipboard: FileClipboard
    ) {
        self.tabManager = tabManager
        self.scopeManager = scopeManager
        self.clipboard = clipboard
    }

    func showToast(_ message: String) {
        toastDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.16)) {
            statusToast = message
        }
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_100_000_000)
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                if self.statusToast == message {
                    self.statusToast = nil
                }
            }
        }
    }

    // MARK: - Background Execution & Undo Registration

    func startBackgroundOperation<ResultType: Sendable>(
        title: String,
        total: Int,
        scopeURLs: [URL],
        work: @escaping @Sendable (@escaping @Sendable (Int, Int, String) -> Void) throws -> ResultType,
        onSuccess: @escaping @MainActor (ResultType) -> Void,
        onFailure: (@MainActor (Error) -> Void)? = nil
    ) {
        let opID = UUID()
        let scopeToken = scopeManager.beginAccess(to: scopeURLs)
        let progressHandler: @Sendable (Int, Int, String) -> Void = { [weak self] completed, totalCount, name in
            Task { @MainActor [weak self] in
                guard let self,
                      let idx = self.activeOperations.firstIndex(where: { $0.id == opID }) else { return }
                self.activeOperations[idx].completed = completed
                self.activeOperations[idx].total = max(1, totalCount)
                self.activeOperations[idx].currentName = name
            }
        }
        let worker = Task.detached(priority: .userInitiated) { () -> Result<ResultType, Error> in
            defer { scopeToken.endAccess() }
            do {
                let value = try work(progressHandler)
                return .success(value)
            } catch {
                return .failure(error)
            }
        }
        withAnimation(.easeOut(duration: 0.16)) {
            activeOperations.append(
                FileOperationProgress(
                    id: opID,
                    title: title,
                    completed: 0,
                    total: max(1, total),
                    currentName: "",
                    onCancel: { worker.cancel() }
                )
            )
        }
        Task { @MainActor [weak self] in
            let result = await worker.value
            guard let self else { return }
            withAnimation(.easeIn(duration: 0.16)) {
                self.activeOperations.removeAll { $0.id == opID }
            }
            switch result {
            case .success(let value):
                onSuccess(value)
            case .failure(let error):
                if let onFailure {
                    onFailure(error)
                } else if error is CancellationError {
                    self.showToast("已取消\(title)")
                } else {
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    private func reportPartialFailure(
        title: String,
        completedCount: Int,
        error: Error
    ) {
        if error is CancellationError {
            if completedCount > 0 {
                showToast("已取消\(title)（已完成 \(completedCount) 项）")
            } else {
                showToast("已取消\(title)")
            }
        } else {
            if completedCount > 0 {
                alertMessage = "\(error.localizedDescription)\n（已完成 \(completedCount) 项，已同步刷新）"
            } else {
                alertMessage = error.localizedDescription
            }
        }
    }

    private func registerRenameUndo(from oldURL: URL, to newURL: URL, tab: BrowserTab?) {
        let oldBox = UndoStateBox(oldURL.standardizedFileURL)
        let newBox = UndoStateBox(newURL.standardizedFileURL)
        FileUndoController.shared.register(
            actionName: "重命名",
            undo: { [weak self, weak tab] done in
                guard let self else {
                    done(false)
                    return
                }
                let targetName = oldBox.value.lastPathComponent
                if let reverted = self.renameWithoutRegistering(at: newBox.value, to: targetName, selectIn: tab) {
                    oldBox.value = reverted
                    self.showToast("已撤销重命名")
                    done(true)
                } else {
                    done(false)
                }
            },
            redo: { [weak self, weak tab] done in
                guard let self else {
                    done(false)
                    return
                }
                let targetName = newBox.value.lastPathComponent
                if let reapplied = self.renameWithoutRegistering(at: oldBox.value, to: targetName, selectIn: tab) {
                    newBox.value = reapplied
                    self.showToast("已重做重命名")
                    done(true)
                } else {
                    done(false)
                }
            }
        )
    }

    private func registerMoveUndo(pairs: [(from: URL, to: URL)], actionName: String) {
        guard !pairs.isEmpty else { return }
        let stateBox = UndoStateBox(pairs)
        FileUndoController.shared.register(
            actionName: actionName,
            undo: { [weak self] done in
                guard let self else {
                    done(false)
                    return
                }
                let reversePairs = stateBox.value.map { (from: $0.to, to: $0.from) }
                let affectedDirs = Array(Set(reversePairs.flatMap { [$0.from.deletingLastPathComponent(), $0.to.deletingLastPathComponent()] }))
                let scopeURLs = reversePairs.flatMap { [$0.from, $0.to.deletingLastPathComponent()] }
                let partial = LockedList<(from: URL, to: URL)>()
                self.startBackgroundOperation(
                    title: "撤销\(actionName)",
                    total: reversePairs.count,
                    scopeURLs: scopeURLs,
                    work: { onProgress in
                        try FileOperations.movePairs(
                            reversePairs,
                            onItemCompleted: { from, to in partial.append((from: from, to: to)) },
                            onProgress: onProgress
                        )
                    },
                    onSuccess: { movedBack in
                        guard !movedBack.isEmpty else {
                            self.showToast("未找到可撤销的项目")
                            done(false)
                            return
                        }
                        stateBox.value = movedBack.map { (from: $0.to, to: $0.from) }
                        LocalFileIndex.shared.move(pairs: movedBack)
                        self.tabManager.reloadTabs(affectedDirectories: affectedDirs)
                        self.showToast("已撤销\(actionName)（\(movedBack.count) 项）")
                        done(true)
                    },
                    onFailure: { error in
                        let moved = partial.snapshot()
                        if !moved.isEmpty {
                            LocalFileIndex.shared.move(pairs: moved)
                            self.tabManager.reloadTabs(affectedDirectories: affectedDirs)
                        }
                        self.reportPartialFailure(title: "撤销\(actionName)", completedCount: moved.count, error: error)
                        done(false)
                    }
                )
            },
            redo: { [weak self] done in
                guard let self else {
                    done(false)
                    return
                }
                let forwardPairs = stateBox.value
                let affectedDirs = Array(Set(forwardPairs.flatMap { [$0.from.deletingLastPathComponent(), $0.to.deletingLastPathComponent()] }))
                let scopeURLs = forwardPairs.flatMap { [$0.from, $0.to.deletingLastPathComponent()] }
                let partial = LockedList<(from: URL, to: URL)>()
                self.startBackgroundOperation(
                    title: "重做\(actionName)",
                    total: forwardPairs.count,
                    scopeURLs: scopeURLs,
                    work: { onProgress in
                        try FileOperations.movePairs(
                            forwardPairs,
                            onItemCompleted: { from, to in partial.append((from: from, to: to)) },
                            onProgress: onProgress
                        )
                    },
                    onSuccess: { movedAgain in
                        guard !movedAgain.isEmpty else {
                            self.showToast("未找到可重做的项目")
                            done(false)
                            return
                        }
                        stateBox.value = movedAgain
                        LocalFileIndex.shared.move(pairs: movedAgain)
                        self.tabManager.reloadTabs(affectedDirectories: affectedDirs)
                        self.showToast("已重做\(actionName)（\(movedAgain.count) 项）")
                        done(true)
                    },
                    onFailure: { error in
                        let moved = partial.snapshot()
                        if !moved.isEmpty {
                            LocalFileIndex.shared.move(pairs: moved)
                            self.tabManager.reloadTabs(affectedDirectories: affectedDirs)
                        }
                        self.reportPartialFailure(title: "重做\(actionName)", completedCount: moved.count, error: error)
                        done(false)
                    }
                )
            }
        )
    }

    private func runTrash(
        urls: [URL],
        title: String,
        onComplete: @escaping @MainActor (_ trashedPairs: [(original: URL, trashed: URL)], _ trashedOriginals: [URL]) -> Void,
        onFailed: @escaping @MainActor () -> Void
    ) {
        let parentDirs = Array(Set(urls.map { $0.deletingLastPathComponent() }))
        let partialOriginals = LockedList<URL>()
        let partialPairs = LockedList<(original: URL, trashed: URL)>()
        startBackgroundOperation(
            title: title,
            total: urls.count,
            scopeURLs: urls + parentDirs,
            work: { onProgress in
                try FileOperations.trashItemsReturningLocations(
                    urls,
                    onItemTrashed: { original, trashed in
                        partialOriginals.append(original)
                        if let trashed {
                            partialPairs.append((original: original, trashed: trashed))
                        }
                    },
                    onProgress: onProgress
                )
            },
            onSuccess: { _ in
                let originals = partialOriginals.snapshot()
                let pairs = partialPairs.snapshot()
                if !originals.isEmpty {
                    LocalFileIndex.shared.remove(urls: originals)
                    self.tabManager.reloadTabs(affectedDirectories: parentDirs)
                    SystemSoundFeedback.playMoveToTrash()
                }
                onComplete(pairs, originals)
            },
            onFailure: { error in
                let originals = partialOriginals.snapshot()
                if !originals.isEmpty {
                    LocalFileIndex.shared.remove(urls: originals)
                    self.tabManager.reloadTabs(affectedDirectories: parentDirs)
                }
                self.reportPartialFailure(title: title, completedCount: originals.count, error: error)
                onFailed()
            }
        )
    }

    private func runRestore(
        trashedPairs: [(original: URL, trashed: URL)],
        title: String,
        onComplete: @escaping @MainActor (_ restoredURLs: [URL]) -> Void,
        onFailed: @escaping @MainActor () -> Void
    ) {
        let restorePairs = trashedPairs.map { (from: $0.trashed, to: $0.original) }
        let affectedDirs = Array(Set(restorePairs.map { $0.to.deletingLastPathComponent() }))
        let scopeURLs = restorePairs.flatMap { [$0.from, $0.to.deletingLastPathComponent()] }
        let partialRestored = LockedList<URL>()
        startBackgroundOperation(
            title: title,
            total: restorePairs.count,
            scopeURLs: scopeURLs,
            work: { onProgress in
                try FileOperations.movePairs(
                    restorePairs,
                    onItemCompleted: { _, to in partialRestored.append(to) },
                    onProgress: onProgress
                )
            },
            onSuccess: { restored in
                let urls = restored.map(\.to)
                if !urls.isEmpty {
                    LocalFileIndex.shared.upsert(urls: urls)
                    self.tabManager.reloadTabs(affectedDirectories: affectedDirs)
                }
                onComplete(urls)
            },
            onFailure: { error in
                let urls = partialRestored.snapshot()
                if !urls.isEmpty {
                    LocalFileIndex.shared.upsert(urls: urls)
                    self.tabManager.reloadTabs(affectedDirectories: affectedDirs)
                }
                self.reportPartialFailure(title: title, completedCount: urls.count, error: error)
                onFailed()
            }
        )
    }

    private func registerCreatedUndo(urls: [URL], actionName: String) {
        guard !urls.isEmpty else { return }
        let liveBox = UndoStateBox(urls)
        let trashedBox = UndoStateBox<[(original: URL, trashed: URL)]>([])
        FileUndoController.shared.register(
            actionName: actionName,
            undo: { [weak self] done in
                guard let self, !liveBox.value.isEmpty else {
                    done(false)
                    return
                }
                self.runTrash(
                    urls: liveBox.value,
                    title: "移到废纸篓",
                    onComplete: { pairs, originals in
                        guard !originals.isEmpty else {
                            done(false)
                            return
                        }
                        trashedBox.value = pairs
                        liveBox.value = []
                        self.showToast("已撤销\(actionName)（移到废纸篓 \(originals.count) 项）")
                        done(true)
                    },
                    onFailed: { done(false) }
                )
            },
            redo: { [weak self] done in
                guard let self, !trashedBox.value.isEmpty else {
                    done(false)
                    return
                }
                self.runRestore(
                    trashedPairs: trashedBox.value,
                    title: "还原项目",
                    onComplete: { restoredURLs in
                        guard !restoredURLs.isEmpty else {
                            done(false)
                            return
                        }
                        liveBox.value = restoredURLs
                        trashedBox.value = []
                        self.showToast("已重做\(actionName)（\(restoredURLs.count) 项）")
                        done(true)
                    },
                    onFailed: { done(false) }
                )
            }
        )
    }

    private func registerTrashUndo(trashedPairs: [(original: URL, trashed: URL)], actionName: String) {
        guard !trashedPairs.isEmpty else { return }
        let trashedBox = UndoStateBox(trashedPairs)
        let liveBox = UndoStateBox<[URL]>([])
        FileUndoController.shared.register(
            actionName: actionName,
            undo: { [weak self] done in
                guard let self, !trashedBox.value.isEmpty else {
                    done(false)
                    return
                }
                self.runRestore(
                    trashedPairs: trashedBox.value,
                    title: "还原项目",
                    onComplete: { restoredURLs in
                        guard !restoredURLs.isEmpty else {
                            self.showToast("废纸篓中已找不到可还原的项目")
                            done(false)
                            return
                        }
                        liveBox.value = restoredURLs
                        trashedBox.value = []
                        self.showToast("已还原 \(restoredURLs.count) 个项目")
                        done(true)
                    },
                    onFailed: { done(false) }
                )
            },
            redo: { [weak self] done in
                guard let self, !liveBox.value.isEmpty else {
                    done(false)
                    return
                }
                self.runTrash(
                    urls: liveBox.value,
                    title: "移到废纸篓",
                    onComplete: { pairs, originals in
                        guard !originals.isEmpty else {
                            done(false)
                            return
                        }
                        trashedBox.value = pairs
                        liveBox.value = []
                        self.showToast("已再次移到废纸篓（\(originals.count) 项）")
                        done(true)
                    },
                    onFailed: { done(false) }
                )
            }
        )
    }

    // MARK: - Name Conflict Resolution

    /// Finder-style one-shot conflict prompt for a whole batch.
    /// Returns nil when the user cancels (the operation must not start).
    private func resolveNameConflicts(urls: [URL], destination: URL, isMove: Bool) -> NameConflictPolicy? {
        let names = FileOperations.conflictingNames(for: urls, in: destination, isMove: isMove)
        guard !names.isEmpty else { return .keepBoth }
        let alert = NSAlert()
        alert.alertStyle = .warning
        let destName = FileManager.default.displayName(atPath: destination.path)
        if names.count == 1 {
            alert.messageText = "「\(destName)」中已存在名为「\(names[0])」的项目"
        } else {
            alert.messageText = "「\(destName)」中已存在 \(names.count) 个同名项目"
        }
        var detail = "要替换现有项目吗？被替换的项目会先移到废纸篓，可随时恢复。"
        if names.count > 1 {
            let preview = names.prefix(3).joined(separator: "、")
            detail += "\n冲突项目：\(preview)\(names.count > 3 ? " 等" : "")"
        }
        detail += "\n选择“保留两者”会自动为新项目改名。"
        alert.informativeText = detail
        alert.addButton(withTitle: "替换")
        alert.addButton(withTitle: "保留两者")
        alert.addButton(withTitle: "取消")
        alert.buttons[0].hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .replace
        case .alertSecondButtonReturn: return .keepBoth
        default: return nil
        }
    }

    /// Warns when placing DMGs or other non-`.app` items into `/Applications` or `~/Applications`.
    /// Returns true when safe to proceed (or user explicitly confirms).
    private func confirmNonApplicationDropIfNeeded(urls: [URL], destination: URL) -> Bool {
        guard FileOperations.isApplicationsDirectory(destination) else { return true }
        let nonApps = FileOperations.nonApplicationItems(in: urls)
        guard !nonApps.isEmpty else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        let destName = FileManager.default.displayName(atPath: destination.path)
        if nonApps.count == 1 {
            let item = nonApps[0]
            if item.pathExtension.lowercased() == "dmg" {
                alert.messageText = "「\(item.lastPathComponent)」是磁盘映像（DMG），并非应用程序本体"
                alert.informativeText = "通常应先双击打开 DMG，再将其中的 .app 应用拖入「\(destName)」目录。\n确定仍要将此文件放入「\(destName)」吗？"
            } else {
                alert.messageText = "「\(item.lastPathComponent)」不是应用程序（.app）"
                alert.informativeText = "「\(destName)」通常用于存放 .app 应用程序本体。\n确定仍要将此项目放入「\(destName)」吗？"
            }
        } else {
            let hasDmg = nonApps.contains { $0.pathExtension.lowercased() == "dmg" }
            alert.messageText = hasDmg ? "包含 \(nonApps.count) 个 DMG 或非应用程序项目" : "包含 \(nonApps.count) 个非应用程序（.app）项目"
            let preview = nonApps.prefix(3).map(\.lastPathComponent).joined(separator: "、")
            alert.informativeText = "「\(destName)」通常仅用于存放 .app 应用程序本体（DMG 需先打开后再拖入其中的 .app）。\n非应用项目：\(preview)\(nonApps.count > 3 ? " 等" : "")\n确定仍要继续吗？"
        }
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "仍要放入")
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Items on a read-only volume (e.g. a mounted DMG) can never be moved away; Finder copies instead.
    private func sourcesAreReadOnly(_ urls: [URL]) -> Bool {
        urls.contains { (try? $0.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true }
    }

    // MARK: - File Operations

    func openItems(_ items: [FileItem], in tab: BrowserTab) {
        guard let first = items.first else { return }
        if items.count == 1 {
            if first.isNavigableFolder {
                if let resolved = first.resolvedTargetDirectoryURL {
                    tab.navigate(to: .directory(resolved))
                } else if let url = first.url {
                    tab.navigate(to: .directory(url))
                } else if let info = first.archiveInfo {
                    tab.navigate(to: .archive(archiveURL: info.archiveURL, innerPath: info.innerPath))
                }
                return
            }
            if first.isPayloadFileOnDisk(), let url = first.url {
                onOpenPayloadParser?(url)
                return
            }
            if let info = first.archiveInfo, first.isPayloadBinName {
                onOpenPayloadParser?(info.archiveURL)
                return
            }
            if let url = first.url {
                let cap = ArchiveFormatRegistry.shared.capability(for: url)
                if cap.isDmg {
                    mountAndBrowseDmg(url, in: tab)
                    return
                }
                if cap.isPayload {
                    onOpenPayloadParser?(url)
                    return
                }
                if cap.canBrowse {
                    if cap.isDiskImage {
                        if ArchiveFormatRegistry.shared.detectMagicFormat(at: url) == nil {
                            showToast("「\(url.lastPathComponent)」不是可直接展开的文件系统镜像（例如虚拟机交换文件或原始镜像）")
                            return
                        }
                        tab.navigate(to: .archive(archiveURL: url, innerPath: ""))
                        return
                    }
                    let defaultAppURL = NSWorkspace.shared.urlForApplication(toOpen: url)
                    let bundleID = defaultAppURL.flatMap { Bundle(url: $0)?.bundleIdentifier }
                    // Only take over browsing inside Filo when no default app is set or the default is Finder (or Filo itself).
                    if bundleID == nil || bundleID == "com.apple.finder" || bundleID == Bundle.main.bundleIdentifier {
                        tab.navigate(to: .archive(archiveURL: url, innerPath: ""))
                    } else {
                        FileOperations.openItem(url)
                    }
                    return
                }
            }
        }

        for item in items {
            switch item.source {
            case .disk(let url):
                FileOperations.openItem(url)
            case .archiveEntry(let archiveURL, let innerPath, _, _, let isEncrypted):
                if isEncrypted {
                    alertMessage = "「\(item.displayName)」已加密，当前版本暂不支持直接预览加密条目。"
                    return
                }
                if !item.isDirectory {
                    let scopeToken = scopeManager.beginAccess(to: [archiveURL])
                    Task { [weak self] in
                        do {
                            let tempURL = try await Task.detached(priority: .userInitiated) {
                                defer { scopeToken.endAccess() }
                                return try ArchivePreviewCache.shared.temporaryFileURL(archiveURL: archiveURL, innerPath: innerPath)
                            }.value
                            FileOperations.openItem(tempURL)
                        } catch {
                            self?.alertMessage = error.localizedDescription
                        }
                    }
                }
            }
        }
    }

    func copyToDestination(_ items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "复制到此处"
        guard panel.runModal() == .OK, let rawDest = panel.url else { return }
        let dest = FileOperations.resolveDestinationDirectory(rawDest)
        guard confirmNonApplicationDropIfNeeded(urls: urls, destination: dest) else { return }
        guard let policy = resolveNameConflicts(urls: urls, destination: dest, isMove: false) else { return }
        let partial = LockedList<URL>()
        startBackgroundOperation(
            title: "正在复制",
            total: urls.count,
            scopeURLs: urls + [dest],
            work: { onProgress in
                try FileOperations.copyItems(
                    urls,
                    to: dest,
                    conflictPolicy: policy,
                    onItemCompleted: { partial.append($0) },
                    onProgress: onProgress
                )
            },
            onSuccess: { copied in
                guard !copied.isEmpty else { return }
                LocalFileIndex.shared.upsert(urls: copied)
                self.tabManager.reloadTabs(affectedDirectories: [dest])
                self.registerCreatedUndo(urls: copied, actionName: "复制")
                SystemSoundFeedback.playCopyComplete()
                self.showToast("已复制 \(copied.count) 项到「\(dest.lastPathComponent)」")
            },
            onFailure: { error in
                let copied = partial.snapshot()
                if !copied.isEmpty {
                    LocalFileIndex.shared.upsert(urls: copied)
                    self.tabManager.reloadTabs(affectedDirectories: [dest])
                    self.registerCreatedUndo(urls: copied, actionName: "复制")
                }
                self.reportPartialFailure(title: "正在复制", completedCount: copied.count, error: error)
            }
        )
    }

    func shareItems(_ items: [FileItem], anchorView: NSView?) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        let picker = NSSharingServicePicker(items: urls)
        if let view = anchorView ?? NSApp.keyWindow?.contentView {
            let rect = NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
        }
    }

    func createNewFolder(in tab: BrowserTab) {
        guard let dirURL = tab.location.directoryURL else { return }
        do {
            let created = try scopeManager.withAccess(to: [dirURL]) { _ in
                try FileOperations.createNewFolder(in: dirURL)
            }
            LocalFileIndex.shared.upsert(urls: [created])
            tabManager.reloadTabs(affectedDirectories: [dirURL])
            registerCreatedUndo(urls: [created], actionName: "新建文件夹")
            let newID = created.standardizedFileURL.path
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak tab] in
                tab?.selectedItemIDs = [newID]
                tab?.pendingRenameID = newID
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func createNewFile(in tab: BrowserTab, preferredName: String, contents: String) {
        guard let dirURL = tab.location.directoryURL else { return }
        do {
            let created = try scopeManager.withAccess(to: [dirURL]) { _ in
                try FileOperations.createNewFile(in: dirURL, preferredName: preferredName, contents: contents)
            }
            LocalFileIndex.shared.upsert(urls: [created])
            tabManager.reloadTabs(affectedDirectories: [dirURL])
            registerCreatedUndo(urls: [created], actionName: "新建文件")
            let newID = created.standardizedFileURL.path
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak tab] in
                tab?.selectedItemIDs = [newID]
                tab?.pendingRenameID = newID
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    @discardableResult
    func performRename(item: FileItem, newName: String, in tab: BrowserTab) -> URL? {
        guard let url = item.url else { return nil }
        return executeRename(at: url, to: newName, in: tab)
    }

    @discardableResult
    func executeRename(at url: URL, to newName: String, in tab: BrowserTab?) -> URL? {
        guard let updated = renameWithoutRegistering(at: url, to: newName, selectIn: tab) else {
            return nil
        }
        if updated.standardizedFileURL.path != url.standardizedFileURL.path {
            registerRenameUndo(from: url, to: updated, tab: tab)
        }
        return updated
    }

    private func renameWithoutRegistering(at url: URL, to newName: String, selectIn tab: BrowserTab?) -> URL? {
        let parentDir = url.deletingLastPathComponent()
        do {
            let updated = try scopeManager.withAccess(to: [url, parentDir]) { _ in
                try FileOperations.renameItem(at: url, to: newName)
            }
            if updated.standardizedFileURL.path == url.standardizedFileURL.path {
                return updated
            }
            LocalFileIndex.shared.move(pairs: [(from: url, to: updated)])
            tabManager.reloadTabs(affectedDirectories: [parentDir])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak tab] in
                tab?.selectedItemIDs = [updated.standardizedFileURL.path]
            }
            return updated
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    func copyItems(_ items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        clipboard.copy(urls: urls)
        showToast(urls.count == 1 ? "已拷贝“\(urls[0].lastPathComponent)”" : "已拷贝 \(urls.count) 个项目")
    }

    func cutItems(_ items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        clipboard.cut(urls: urls)
        showToast(urls.count == 1 ? "已剪切“\(urls[0].lastPathComponent)”，按 ⌥⌘V 移动" : "已剪切 \(urls.count) 个项目，按 ⌥⌘V 移动")
    }

    func pasteItems(into tab: BrowserTab) {
        guard let rawDest = tab.location.directoryURL else { return }
        let destURL = FileOperations.resolveDestinationDirectory(rawDest)
        let urls = clipboard.pasteboardFileURLs()
        guard !urls.isEmpty else { return }
        if clipboard.isCutActive {
            movePasteItems(into: tab)
            return
        }
        guard confirmNonApplicationDropIfNeeded(urls: urls, destination: destURL) else { return }
        guard let policy = resolveNameConflicts(urls: urls, destination: destURL, isMove: false) else { return }
        runCopyPaste(urls: urls, into: tab, destURL: destURL, conflictPolicy: policy, clearsCutState: false)
    }

    private func runCopyPaste(
        urls: [URL],
        into tab: BrowserTab,
        destURL: URL,
        conflictPolicy: NameConflictPolicy,
        clearsCutState: Bool
    ) {
        let partial = LockedList<URL>()
        startBackgroundOperation(
            title: "正在粘贴",
            total: urls.count,
            scopeURLs: urls + [destURL],
            work: { onProgress in
                try FileOperations.copyItems(
                    urls,
                    to: destURL,
                    conflictPolicy: conflictPolicy,
                    onItemCompleted: { partial.append($0) },
                    onProgress: onProgress
                )
            },
            onSuccess: { [weak tab] pasted in
                if clearsCutState {
                    self.clipboard.clearCutState()
                }
                guard !pasted.isEmpty else { return }
                LocalFileIndex.shared.upsert(urls: pasted)
                self.tabManager.reloadTabs(affectedDirectories: [destURL])
                tab?.selectedItemIDs = Set(pasted.map { $0.standardizedFileURL.path })
                self.registerCreatedUndo(urls: pasted, actionName: "粘贴")
                SystemSoundFeedback.playCopyComplete()
                self.showToast("已粘贴 \(pasted.count) 个项目")
            },
            onFailure: { error in
                let pasted = partial.snapshot()
                if !pasted.isEmpty {
                    LocalFileIndex.shared.upsert(urls: pasted)
                    self.tabManager.reloadTabs(affectedDirectories: [destURL])
                    self.registerCreatedUndo(urls: pasted, actionName: "粘贴")
                }
                self.reportPartialFailure(title: "正在粘贴", completedCount: pasted.count, error: error)
            }
        )
    }

    func movePasteItems(into tab: BrowserTab) {
        guard let rawDest = tab.location.directoryURL else { return }
        let destURL = FileOperations.resolveDestinationDirectory(rawDest)
        let urls = clipboard.pasteboardFileURLs()
        guard !urls.isEmpty else { return }
        guard confirmNonApplicationDropIfNeeded(urls: urls, destination: destURL) else { return }
        if sourcesAreReadOnly(urls) {
            // Read-only source (mounted DMG etc.): "move" degrades to copy, like Finder.
            guard let policy = resolveNameConflicts(urls: urls, destination: destURL, isMove: false) else { return }
            runCopyPaste(urls: urls, into: tab, destURL: destURL, conflictPolicy: policy, clearsCutState: true)
            return
        }
        guard let policy = resolveNameConflicts(urls: urls, destination: destURL, isMove: true) else { return }
        let sourceDirs = urls.map { $0.deletingLastPathComponent() }
        let partial = LockedList<(from: URL, to: URL)>()
        startBackgroundOperation(
            title: "正在移动",
            total: urls.count,
            scopeURLs: urls + sourceDirs + [destURL],
            work: { onProgress in
                try FileOperations.moveItemsTrackingPairs(
                    urls,
                    to: destURL,
                    conflictPolicy: policy,
                    onItemCompleted: { from, to in partial.append((from: from, to: to)) },
                    onProgress: onProgress
                )
            },
            onSuccess: { [weak tab] pairs in
                self.clipboard.clearCutState()
                guard !pairs.isEmpty else { return }
                LocalFileIndex.shared.move(pairs: pairs)
                self.tabManager.reloadTabs(affectedDirectories: sourceDirs + [destURL])
                tab?.selectedItemIDs = Set(pairs.map { $0.to.standardizedFileURL.path })
                self.registerMoveUndo(pairs: pairs, actionName: "移动")
                SystemSoundFeedback.playTransferComplete()
                self.showToast("已移动 \(pairs.count) 个项目")
            },
            onFailure: { error in
                let pairs = partial.snapshot()
                if !pairs.isEmpty {
                    LocalFileIndex.shared.move(pairs: pairs)
                    self.tabManager.reloadTabs(affectedDirectories: sourceDirs + [destURL])
                    self.registerMoveUndo(pairs: pairs, actionName: "移动")
                }
                self.reportPartialFailure(title: "正在移动", completedCount: pairs.count, error: error)
            }
        )
    }

    func duplicateItems(_ items: [FileItem], in tab: BrowserTab) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        let parentDirs = Array(Set(urls.map { $0.deletingLastPathComponent() }))
        let partial = LockedList<URL>()
        startBackgroundOperation(
            title: "正在复制副本",
            total: urls.count,
            scopeURLs: urls + parentDirs,
            work: { onProgress in
                try FileOperations.duplicateItems(
                    urls,
                    onItemCompleted: { partial.append($0) },
                    onProgress: onProgress
                )
            },
            onSuccess: { [weak tab] created in
                guard !created.isEmpty else { return }
                LocalFileIndex.shared.upsert(urls: created)
                self.tabManager.reloadTabs(affectedDirectories: parentDirs)
                tab?.selectedItemIDs = Set(created.map { $0.standardizedFileURL.path })
                self.registerCreatedUndo(urls: created, actionName: "复制副本")
                SystemSoundFeedback.playCopyComplete()
                self.showToast("已复制副本 \(created.count) 项")
            },
            onFailure: { error in
                let created = partial.snapshot()
                if !created.isEmpty {
                    LocalFileIndex.shared.upsert(urls: created)
                    self.tabManager.reloadTabs(affectedDirectories: parentDirs)
                    self.registerCreatedUndo(urls: created, actionName: "复制副本")
                }
                self.reportPartialFailure(title: "正在复制副本", completedCount: created.count, error: error)
            }
        )
    }

    func trashItems(_ items: [FileItem], in tab: BrowserTab) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        let parentDirs = Array(Set(urls.map { $0.deletingLastPathComponent() }))
        let partialOriginals = LockedList<URL>()
        let partialPairs = LockedList<(original: URL, trashed: URL)>()
        startBackgroundOperation(
            title: "正在移到废纸篓",
            total: urls.count,
            scopeURLs: urls + parentDirs,
            work: { onProgress in
                try FileOperations.trashItemsReturningLocations(
                    urls,
                    onItemTrashed: { original, trashed in
                        partialOriginals.append(original)
                        if let trashed {
                            partialPairs.append((original: original, trashed: trashed))
                        }
                    },
                    onProgress: onProgress
                )
            },
            onSuccess: { [weak tab] _ in
                let originals = partialOriginals.snapshot()
                let pairs = partialPairs.snapshot()
                guard !originals.isEmpty else { return }
                tab?.selectedItemIDs.removeAll()
                LocalFileIndex.shared.remove(urls: originals)
                self.tabManager.reloadTabs(affectedDirectories: parentDirs)
                if !pairs.isEmpty {
                    self.registerTrashUndo(trashedPairs: pairs, actionName: "移到废纸篓")
                }
                SystemSoundFeedback.playMoveToTrash()
                self.showToast(originals.count == 1 ? "已将“\(originals[0].lastPathComponent)”移到废纸篓" : "已将 \(originals.count) 个项目移到废纸篓")
            },
            onFailure: { [weak tab] error in
                let originals = partialOriginals.snapshot()
                let pairs = partialPairs.snapshot()
                if !originals.isEmpty {
                    tab?.selectedItemIDs.removeAll()
                    LocalFileIndex.shared.remove(urls: originals)
                    self.tabManager.reloadTabs(affectedDirectories: parentDirs)
                }
                if !pairs.isEmpty {
                    self.registerTrashUndo(trashedPairs: pairs, actionName: "移到废纸篓")
                }
                self.reportPartialFailure(title: "正在移到废纸篓", completedCount: originals.count, error: error)
            }
        )
    }

    func toggleTag(_ tag: FinderTag, items: [FileItem]) {
        let urls = items.compactMap(\.url)
        guard !urls.isEmpty else { return }
        let parentDirs = Array(Set(urls.map { $0.deletingLastPathComponent() }))
        do {
            try scopeManager.withAccess(to: urls) { _ in
                try FileOperations.toggleTag(tag, on: urls)
            }
            LocalFileIndex.shared.upsert(urls: urls)
            tabManager.reloadTabs(affectedDirectories: parentDirs)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func copyPath(_ items: [FileItem]) {
        let text = items.map(\.fullPath).joined(separator: "\n")
        clipboard.copyText(text)
        showToast("已拷贝路径")
    }

    func copyName(_ items: [FileItem]) {
        let text = items.map(\.name).joined(separator: "\n")
        clipboard.copyText(text)
        showToast("已拷贝名称")
    }

    func extractArchive(_ item: FileItem) {
        guard let archiveURL = item.url, item.isExtractableArchive else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = archiveURL.deletingLastPathComponent()
        panel.prompt = "解压到此处"
        panel.message = "选择「\(archiveURL.lastPathComponent)」的解压目标文件夹"
        guard panel.runModal() == .OK, let destDir = panel.url else { return }
        performArchiveExtraction(archiveURL: archiveURL, destinationDirectory: destDir, wrapInSubfolder: false, password: nil)
    }

    func quickExtractArchive(_ item: FileItem) {
        guard let archiveURL = item.url, item.isExtractableArchive else { return }
        let destDir = archiveURL.deletingLastPathComponent()
        let scopeToken = scopeManager.beginAccess(to: [archiveURL, destDir])

        Task { [weak self] in
            let inspectResult = await Task.detached(priority: .userInitiated) { () -> Result<ArchiveRootInspection, Error> in
                defer { scopeToken.endAccess() }
                return Result { try ArchiveExtractor.inspectRoot(archiveURL: archiveURL) }
            }.value

            guard let self else { return }
            switch inspectResult {
            case .failure(let error):
                self.alertMessage = error.localizedDescription

            case .success(let inspection):
                if inspection.isEncrypted {
                    guard let pwd = self.promptArchivePassword(archiveName: archiveURL.lastPathComponent) else { return }
                    self.inspectWithPasswordAndQuickExtract(archiveURL: archiveURL, destinationDirectory: destDir, password: pwd)
                    return
                }
                self.confirmAndQuickExtract(archiveURL: archiveURL, destinationDirectory: destDir, inspection: inspection, password: nil)
            }
        }
    }

    private func inspectWithPasswordAndQuickExtract(archiveURL: URL, destinationDirectory: URL, password: String) {
        let scopeToken = scopeManager.beginAccess(to: [archiveURL, destinationDirectory])
        Task { [weak self] in
            let inspectResult = await Task.detached(priority: .userInitiated) { () -> Result<ArchiveRootInspection, Error> in
                defer { scopeToken.endAccess() }
                return Result { try ArchiveExtractor.inspectRoot(archiveURL: archiveURL, password: password) }
            }.value

            guard let self else { return }
            switch inspectResult {
            case .success(let inspection):
                self.confirmAndQuickExtract(archiveURL: archiveURL, destinationDirectory: destinationDirectory, inspection: inspection, password: password)
            case .failure(let error):
                if case ArchiveExtractError.wrongPassword = error {
                    if let retryPwd = self.promptArchivePassword(archiveName: archiveURL.lastPathComponent, errorHint: "密码不正确，请重新输入") {
                        self.inspectWithPasswordAndQuickExtract(archiveURL: archiveURL, destinationDirectory: destinationDirectory, password: retryPwd)
                    }
                } else {
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    private func confirmAndQuickExtract(
        archiveURL: URL,
        destinationDirectory: URL,
        inspection: ArchiveRootInspection,
        password: String?
    ) {
        let wrapInSubfolder: Bool
        if inspection.hasMultipleTopLevelItems {
            let folderName = ArchiveFormat.strippingArchiveExtension(from: archiveURL.lastPathComponent)
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "压缩包根目录包含 \(inspection.topLevelNames.count) 个项目"
            alert.informativeText = "「\(archiveURL.lastPathComponent)」解压后会在当前目录散开多个文件或文件夹。请选择解压方式："
            alert.addButton(withTitle: "放入「\(folderName)」文件夹")
            alert.addButton(withTitle: "直接解压到当前目录")
            alert.addButton(withTitle: "取消")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                wrapInSubfolder = true
            } else if response == .alertSecondButtonReturn {
                wrapInSubfolder = false
            } else {
                return
            }
        } else {
            // Single folder or single file at root: extract directly into current directory.
            wrapInSubfolder = false
        }

        performArchiveExtraction(
            archiveURL: archiveURL,
            destinationDirectory: destinationDirectory,
            wrapInSubfolder: wrapInSubfolder,
            password: password
        )
    }

    func mountAndBrowseDmg(_ dmgURL: URL, in tab: BrowserTab, password: String? = nil) {
        let cleanURL = dmgURL.standardizedFileURL
        startBackgroundOperation(
            title: "正在挂载 DMG",
            total: 1,
            scopeURLs: [cleanURL],
            work: { onProgress in
                onProgress(0, 1, cleanURL.lastPathComponent)
                let info = try DmgMounter.shared.mount(dmgURL: cleanURL, password: password)
                onProgress(1, 1, info.mountPoint.lastPathComponent)
                return info
            },
            onSuccess: { info in
                // DMG volumes open in a fresh tab bar tab by default; reuse one already at the mount point.
                let mountPath = info.mountPoint.standardizedFileURL.path
                let target: BrowserTab
                if let existing = self.tabManager.tabs.first(where: { $0.location.directoryURL?.standardizedFileURL.path == mountPath }) {
                    target = existing
                    self.tabManager.selectTab(id: existing.id)
                    target.reload(preservingSelection: true)
                } else {
                    target = self.tabManager.openNewTab(at: .directory(info.mountPoint))
                }
                self.showToast("已只读挂载「\(info.mountPoint.lastPathComponent)」")
                self.loadDmgLayout(for: target, mountPoint: info.mountPoint)
            },
            onFailure: { error in
                switch error {
                case DmgMountError.passwordRequired:
                    if let pwd = self.promptArchivePassword(archiveName: cleanURL.lastPathComponent) {
                        self.mountAndBrowseDmg(cleanURL, in: tab, password: pwd)
                    }
                case DmgMountError.wrongPassword:
                    if let pwd = self.promptArchivePassword(archiveName: cleanURL.lastPathComponent, errorHint: "密码不正确，请重新输入") {
                        self.mountAndBrowseDmg(cleanURL, in: tab, password: pwd)
                    }
                case is CancellationError:
                    self.showToast("已取消挂载")
                default:
                    self.alertMessage = error.localizedDescription
                }
            }
        )
    }

    /// Reads the volume's built-in installer layout off the main thread, then presents it in the tab.
    private func loadDmgLayout(for tab: BrowserTab, mountPoint: URL) {
        let scopeToken = scopeManager.beginAccess(to: [mountPoint])
        Task { [weak tab] in
            let layout = await Task.detached(priority: .userInitiated) { () -> DmgVolumeLayout? in
                defer { scopeToken.endAccess() }
                return DmgVolumeLayout.read(volumeRoot: mountPoint)
            }.value
            guard let tab,
                  tab.location.directoryURL?.standardizedFileURL.path == mountPoint.standardizedFileURL.path else {
                return
            }
            if let layout {
                tab.dmgLayout = layout
                if tab.viewModeOverride == nil {
                    tab.viewModeOverride = .icon
                }
            }
        }
    }

    private func performArchiveExtraction(
        archiveURL: URL,
        destinationDirectory: URL,
        wrapInSubfolder: Bool,
        password: String?,
        allowLargeOrHighRatio: Bool = false
    ) {
        let forceGBK = ArchiveBackendManager.shared.isForceGBK(for: archiveURL)
        startBackgroundOperation(
            title: "正在解压",
            total: 1,
            scopeURLs: [archiveURL, destinationDirectory],
            work: { onProgress in
                onProgress(0, 1, archiveURL.lastPathComponent)
                let outcome = try ArchiveExtractor.extractDetailed(
                    archiveURL: archiveURL,
                    to: destinationDirectory,
                    wrapInSubfolder: wrapInSubfolder,
                    password: password,
                    allowLargeOrHighRatio: allowLargeOrHighRatio,
                    forceGBK: forceGBK
                )
                onProgress(1, 1, archiveURL.lastPathComponent)
                return outcome
            },
            onSuccess: { outcome in
                let toIndex = outcome.createdURLs.isEmpty ? [outcome.outputDirectory] : outcome.createdURLs
                LocalFileIndex.shared.upsert(urls: toIndex)
                self.tabManager.reloadTabs(affectedDirectories: [destinationDirectory])
                self.showToast(wrapInSubfolder
                    ? "已解压到「\(outcome.outputDirectory.lastPathComponent)」"
                    : "已解压「\(archiveURL.lastPathComponent)」")
            },
            onFailure: { error in
                switch error {
                case ArchiveExtractError.passwordRequired:
                    if let pwd = self.promptArchivePassword(archiveName: archiveURL.lastPathComponent) {
                        self.performArchiveExtraction(archiveURL: archiveURL, destinationDirectory: destinationDirectory, wrapInSubfolder: wrapInSubfolder, password: pwd, allowLargeOrHighRatio: allowLargeOrHighRatio)
                    }
                case ArchiveExtractError.wrongPassword:
                    if let pwd = self.promptArchivePassword(archiveName: archiveURL.lastPathComponent, errorHint: "密码不正确，请重新输入") {
                        self.performArchiveExtraction(archiveURL: archiveURL, destinationDirectory: destinationDirectory, wrapInSubfolder: wrapInSubfolder, password: pwd, allowLargeOrHighRatio: allowLargeOrHighRatio)
                    }
                case ArchiveExtractError.zipBombSuspected(let compressed, let uncompressed, let count, let ratio):
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "检测到高压缩比归档（可能是解压炸弹）"
                    alert.informativeText = "压缩包「\(archiveURL.lastPathComponent)」声明从 \(FileFormatting.formatUnsignedSize(compressed)) 解压至 \(FileFormatting.formatUnsignedSize(uncompressed))（压缩比约 \(String(format: "%.0f:1", ratio))，共 \(count) 项）。\n确认要继续解压吗？"
                    alert.addButton(withTitle: "取消（推荐）")
                    alert.addButton(withTitle: "仍要解压")
                    if alert.runModal() == .alertSecondButtonReturn {
                        self.performArchiveExtraction(
                            archiveURL: archiveURL,
                            destinationDirectory: destinationDirectory,
                            wrapInSubfolder: wrapInSubfolder,
                            password: password,
                            allowLargeOrHighRatio: true
                        )
                    }
                case is CancellationError:
                    self.showToast("已取消解压")
                default:
                    self.alertMessage = error.localizedDescription
                }
            }
        )
    }

    private func promptArchivePassword(archiveName: String, errorHint: String? = nil) -> String? {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "输入解压密码"
        alert.informativeText = errorHint ?? "「\(archiveName)」已加密，请输入密码："
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "密码"
        alert.accessoryView = field
        alert.addButton(withTitle: "继续解压")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue
        return value.isEmpty ? nil : value
    }

    func extractArchiveEntry(_ item: FileItem) {
        guard let info = item.archiveInfo, !item.isDirectory else { return }
        var pwd = ArchiveBackendManager.shared.sessionPassword(for: info.archiveURL)
        if info.isEncrypted && (pwd?.isEmpty != false) {
            guard let entered = promptArchivePassword(archiveName: info.archiveURL.lastPathComponent) else { return }
            ArchiveBackendManager.shared.setSessionPassword(entered, for: info.archiveURL)
            pwd = entered
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.name
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let destURL = panel.url else { return }
        let scopeToken = scopeManager.beginAccess(to: [info.archiveURL, destURL.deletingLastPathComponent()])
        let finalPassword = pwd

        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    defer { scopeToken.endAccess() }
                    try ArchiveBackendManager.shared.extractEntry(
                        archiveURL: info.archiveURL,
                        innerPath: info.innerPath,
                        to: destURL,
                        password: finalPassword
                    )
                }.value
                LocalFileIndex.shared.upsert(urls: [destURL])
                self?.tabManager.reloadTabs(affectedDirectories: [destURL.deletingLastPathComponent()])
                self?.showToast("已导出“\(item.name)”")
            } catch {
                self?.alertMessage = error.localizedDescription
            }
        }
    }

    func handleTrashDroppedURLs(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        let parentDirs = Array(Set(existing.map { $0.deletingLastPathComponent() }))
        let partialOriginals = LockedList<URL>()
        let partialPairs = LockedList<(original: URL, trashed: URL)>()
        startBackgroundOperation(
            title: "正在移到废纸篓",
            total: existing.count,
            scopeURLs: existing + parentDirs,
            work: { onProgress in
                try FileOperations.trashItemsReturningLocations(
                    existing,
                    onItemTrashed: { original, trashed in
                        partialOriginals.append(original)
                        if let trashed {
                            partialPairs.append((original: original, trashed: trashed))
                        }
                    },
                    onProgress: onProgress
                )
            },
            onSuccess: { _ in
                let originals = partialOriginals.snapshot()
                let pairs = partialPairs.snapshot()
                guard !originals.isEmpty else { return }
                LocalFileIndex.shared.remove(urls: originals)
                self.tabManager.reloadTabs(affectedDirectories: parentDirs)
                if !pairs.isEmpty {
                    self.registerTrashUndo(trashedPairs: pairs, actionName: "移到废纸篓")
                }
                SystemSoundFeedback.playMoveToTrash()
                self.showToast(originals.count == 1 ? "已将“\(originals[0].lastPathComponent)”移到废纸篓" : "已将 \(originals.count) 个项目移到废纸篓")
            },
            onFailure: { error in
                let originals = partialOriginals.snapshot()
                let pairs = partialPairs.snapshot()
                if !originals.isEmpty {
                    LocalFileIndex.shared.remove(urls: originals)
                    self.tabManager.reloadTabs(affectedDirectories: parentDirs)
                }
                if !pairs.isEmpty {
                    self.registerTrashUndo(trashedPairs: pairs, actionName: "移到废纸篓")
                }
                self.reportPartialFailure(title: "正在移到废纸篓", completedCount: originals.count, error: error)
            }
        )
    }

    func ejectDmg(_ info: MountedDmgInfo, from tab: BrowserTab) {
        let mountPath = info.mountPoint.standardizedFileURL.path
        let dmgParent = info.dmgURL.deletingLastPathComponent()
        let fallbackDir = FileManager.default.fileExists(atPath: dmgParent.path)
            ? dmgParent
            : FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL

        let allTabs = tabManager.tabs + tabManager.paneTabs.filter { pane in
            !tabManager.tabs.contains(where: { $0.id == pane.id })
        }
        for candidate in allTabs {
            guard let dirPath = candidate.location.directoryURL?.standardizedFileURL.path,
                  dirPath == mountPath || dirPath.hasPrefix(mountPath + "/") else {
                continue
            }
            candidate.dmgLayout = nil
            if candidate.id != tab.id {
                candidate.navigate(to: .directory(fallbackDir))
            }
        }

        tab.dmgLayout = nil
        if tabManager.tabs.count > 1 && tabManager.tabs.contains(where: { $0.id == tab.id }) {
            tabManager.closeTab(id: tab.id, recordHistory: false)
        } else {
            tab.navigate(to: .directory(fallbackDir))
        }

        let volumeName = info.mountPoint.lastPathComponent
        let dmgURL = info.dmgURL
        Task { [weak self] in
            await Task.detached(priority: .userInitiated) {
                try? DmgMounter.shared.detach(dmgURL: dmgURL)
            }.value
            self?.showToast("已推出「\(volumeName)」")
        }
    }

    func handleDropFiles(_ urls: [URL], to destinationDirectory: URL, isCopy: Bool) {
        let resolvedDest = FileOperations.resolveDestinationDirectory(destinationDirectory)
        let userTrashPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash")
            .standardizedFileURL.path
        if !urls.isEmpty, !isCopy, resolvedDest.standardizedFileURL.path == userTrashPath {
            handleTrashDroppedURLs(urls)
            return
        }
        if urls.isEmpty {
            tabManager.reloadTabs(affectedDirectories: [resolvedDest])
            SystemSoundFeedback.playTransferComplete()
            showToast("已解压并添加到「\(resolvedDest.lastPathComponent)」")
            return
        }
        guard confirmNonApplicationDropIfNeeded(urls: urls, destination: resolvedDest) else { return }
        // Read-only sources (mounted DMG) always copy; conflicts ask once: replace / keep both / cancel.
        let effectiveCopy = isCopy || sourcesAreReadOnly(urls)
        guard let policy = resolveNameConflicts(urls: urls, destination: resolvedDest, isMove: !effectiveCopy) else { return }
        let sourceDirs = urls.map { $0.deletingLastPathComponent() }
        if effectiveCopy {
            let partial = LockedList<URL>()
            startBackgroundOperation(
                title: "正在拷贝",
                total: urls.count,
                scopeURLs: urls + [resolvedDest],
                work: { onProgress in
                    try FileOperations.copyItems(
                        urls,
                        to: resolvedDest,
                        conflictPolicy: policy,
                        onItemCompleted: { partial.append($0) },
                        onProgress: onProgress
                    )
                },
                onSuccess: { copied in
                    guard !copied.isEmpty else { return }
                    LocalFileIndex.shared.upsert(urls: copied)
                    self.tabManager.reloadTabs(affectedDirectories: [resolvedDest])
                    self.registerCreatedUndo(urls: copied, actionName: "拷贝")
                    SystemSoundFeedback.playTransferComplete()
                    self.showToast("已拷贝 \(copied.count) 项到「\(resolvedDest.lastPathComponent)」")
                },
                onFailure: { error in
                    let copied = partial.snapshot()
                    if !copied.isEmpty {
                        LocalFileIndex.shared.upsert(urls: copied)
                        self.tabManager.reloadTabs(affectedDirectories: [resolvedDest])
                        self.registerCreatedUndo(urls: copied, actionName: "拷贝")
                    }
                    self.reportPartialFailure(title: "正在拷贝", completedCount: copied.count, error: error)
                }
            )
        } else {
            let partial = LockedList<(from: URL, to: URL)>()
            startBackgroundOperation(
                title: "正在移动",
                total: urls.count,
                scopeURLs: urls + sourceDirs + [resolvedDest],
                work: { onProgress in
                    try FileOperations.moveItemsTrackingPairs(
                        urls,
                        to: resolvedDest,
                        conflictPolicy: policy,
                        onItemCompleted: { from, to in partial.append((from: from, to: to)) },
                        onProgress: onProgress
                    )
                },
                onSuccess: { pairs in
                    guard !pairs.isEmpty else { return }
                    LocalFileIndex.shared.move(pairs: pairs)
                    self.tabManager.reloadTabs(affectedDirectories: sourceDirs + [resolvedDest])
                    self.registerMoveUndo(pairs: pairs, actionName: "移动")
                    SystemSoundFeedback.playTransferComplete()
                    self.showToast("已移动 \(pairs.count) 项到「\(resolvedDest.lastPathComponent)」")
                },
                onFailure: { error in
                    let pairs = partial.snapshot()
                    if !pairs.isEmpty {
                        LocalFileIndex.shared.move(pairs: pairs)
                        self.tabManager.reloadTabs(affectedDirectories: sourceDirs + [resolvedDest])
                        self.registerMoveUndo(pairs: pairs, actionName: "移动")
                    }
                    self.reportPartialFailure(title: "正在移动", completedCount: pairs.count, error: error)
                }
            )
        }
    }

    func authorizeFolder(in activeTab: BrowserTab) {
        if let folder = scopeManager.requestFolderAuthorization(),
           let url = scopeManager.url(for: folder) {
            activeTab.navigate(to: .directory(url))
            let roots = LocalFileIndex.shared.defaultIndexRoots(scopeManager: scopeManager)
            LocalFileIndex.shared.rebuildIndex(roots: roots)
            showToast("已授权并添加「\(folder.displayName)」")
        }
    }
}
