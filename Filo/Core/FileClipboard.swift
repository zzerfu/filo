import AppKit
import Foundation

@MainActor
public final class FileClipboard: ObservableObject {
    public static let shared = FileClipboard()

    @Published public private(set) var cutPaths: Set<String> = []
    @Published public private(set) var lastCopiedChangeCount: Int = -1

    public init() {}

    public func copy(urls: [URL]) {
        guard !urls.isEmpty else { return }
        cutPaths.removeAll()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        lastCopiedChangeCount = pasteboard.changeCount
    }

    public func cut(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        lastCopiedChangeCount = pasteboard.changeCount
        cutPaths = Set(urls.map { $0.standardizedFileURL.path })
    }

    public func pasteboardFileURLs() -> [URL] {
        let pasteboard = NSPasteboard.general
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let objs = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return []
        }
        return objs
    }

    public var hasFileURLs: Bool {
        !pasteboardFileURLs().isEmpty
    }

    public var isCutActive: Bool {
        guard !cutPaths.isEmpty else { return false }
        return NSPasteboard.general.changeCount == lastCopiedChangeCount
    }

    public func isCut(url: URL) -> Bool {
        guard isCutActive else { return false }
        return cutPaths.contains(url.standardizedFileURL.path)
    }

    public func clearCutState() {
        cutPaths.removeAll()
    }

    public func copyText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
