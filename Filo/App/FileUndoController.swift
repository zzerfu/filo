import Foundation

/// Explicit async-safe Undo/Redo stack coordinator for file-system mutations.
/// Unlike `NSUndoManager`, entries only move between Undo and Redo stacks after
/// their background disk operation actually succeeds.
@MainActor
final class FileUndoController: ObservableObject {
    static let shared = FileUndoController()

    private struct Entry {
        let actionName: String
        let performUndo: (@escaping @MainActor (Bool) -> Void) -> Void
        let performRedo: (@escaping @MainActor (Bool) -> Void) -> Void
    }

    private let maxLevelsOfUndo = 40
    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []
    private var stackGeneration: Int = 0

    @Published private(set) var canUndo: Bool = false
    @Published private(set) var canRedo: Bool = false
    @Published private(set) var undoActionName: String = ""
    @Published private(set) var redoActionName: String = ""
    @Published private(set) var isPerforming: Bool = false

    private init() {}

    func register(
        actionName: String,
        undo: @escaping @MainActor (@escaping @MainActor (Bool) -> Void) -> Void,
        redo: @escaping @MainActor (@escaping @MainActor (Bool) -> Void) -> Void
    ) {
        undoStack.append(Entry(actionName: actionName, performUndo: undo, performRedo: redo))
        if undoStack.count > maxLevelsOfUndo {
            undoStack.removeFirst(undoStack.count - maxLevelsOfUndo)
        }
        redoStack.removeAll()
        syncState()
    }

    func undo() {
        guard !isPerforming, let entry = undoStack.popLast() else { return }
        let generation = stackGeneration
        isPerforming = true
        syncState()
        entry.performUndo { [weak self] succeeded in
            guard let self else { return }
            if self.stackGeneration == generation {
                if succeeded {
                    self.redoStack.append(entry)
                } else {
                    self.undoStack.append(entry)
                }
            }
            self.isPerforming = false
            self.syncState()
        }
    }

    func redo() {
        guard !isPerforming, let entry = redoStack.popLast() else { return }
        let generation = stackGeneration
        isPerforming = true
        syncState()
        entry.performRedo { [weak self] succeeded in
            guard let self else { return }
            if self.stackGeneration == generation {
                if succeeded {
                    self.undoStack.append(entry)
                } else {
                    self.redoStack.append(entry)
                }
            }
            self.isPerforming = false
            self.syncState()
        }
    }

    func removeAllActions() {
        stackGeneration &+= 1
        undoStack.removeAll()
        redoStack.removeAll()
        isPerforming = false
        syncState()
    }

    private func syncState() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        undoActionName = undoStack.last?.actionName ?? ""
        redoActionName = redoStack.last?.actionName ?? ""
    }
}
