import AppKit
import FiloCore
import Foundation

@MainActor
final class FileTransitStore: ObservableObject {
    static let shared = FileTransitStore()

    @Published var items: [URL] = []
    @Published var isLocked: Bool {
        didSet { AppSettings.shared.transitLocked = isLocked }
    }

    init() {
        self.isLocked = AppSettings.shared.transitLocked
        let existing = AppSettings.shared.transitPaths
            .map { URL(fileURLWithPath: $0).standardizedFileURL }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        self.items = existing
    }

    func add(urls: [URL]) {
        for url in urls {
            let clean = url.standardizedFileURL
            if FileManager.default.fileExists(atPath: clean.path) && !items.contains(where: { $0.path == clean.path }) {
                items.append(clean)
            }
        }
        persist()
    }

    func remove(url: URL) {
        items.removeAll { $0.path == url.standardizedFileURL.path }
        persist()
    }

    func clear() {
        items.removeAll()
        persist()
    }

    func notifyDraggedOut() {
        if !isLocked {
            // Keep brief delay so dragging receiver finishes reading URLs before clearing visual list
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, !self.isLocked else { return }
                self.clear()
            }
        }
    }

    /// Converts image or text currently on NSPasteboard.general into a real file on disk and parks it in Transit.
    @discardableResult
    func pasteClipboardAsFile(destinationDirectory: URL? = nil) -> URL? {
        let pb = NSPasteboard.general
        let dir = destinationDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. If real file URLs are on pasteboard, simply park them in Transit
        if let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            add(urls: fileURLs)
            return fileURLs.first
        }

        let stamp = Self.timestampString()

        // 2. Image on pasteboard -> PNG file
        if let image = NSImage(pasteboard: pb),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let dest = FileOperations.uniqueURL(in: dir, preferredName: "剪贴板图片_\(stamp).png", isCopy: false)
            if (try? png.write(to: dest, options: .atomic)) != nil {
                add(urls: [dest])
                return dest
            }
        }

        // 3. Plain text on pasteboard -> UTF-8 txt/md file
        if let text = pb.string(forType: .string), !text.isEmpty {
            let looksMarkdown = text.contains("# ") || text.contains("```")
            let ext = looksMarkdown ? "md" : "txt"
            let dest = FileOperations.uniqueURL(in: dir, preferredName: "剪贴板文本_\(stamp).\(ext)", isCopy: false)
            if (try? text.write(to: dest, atomically: true, encoding: .utf8)) != nil {
                add(urls: [dest])
                return dest
            }
        }

        return nil
    }

    private func persist() {
        AppSettings.shared.transitPaths = items.map(\.path)
    }

    private static func timestampString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: Date())
    }
}
