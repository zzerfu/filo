import FiloCore
import Foundation

public final class ArchivePreviewCache: @unchecked Sendable {
    public static let shared = ArchivePreviewCache()

    private let baseDirectory: URL
    private let lock = NSLock()
    private var cachedFiles: [String: URL] = [:]

    private init() {
        baseDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiloArchivePreview", isDirectory: true)
    }

    public func temporaryFileURL(archiveURL: URL, innerPath: String) throws -> URL {
        let key = "\(archiveURL.standardizedFileURL.path)::\(innerPath)"
        lock.lock()
        if let existing = cachedFiles[key], FileManager.default.fileExists(atPath: existing.path) {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let fileName = (innerPath as NSString).lastPathComponent
        let hash = String(abs(key.hashValue), radix: 36)
        let dir = baseDirectory.appendingPathComponent(hash, isDirectory: true)
        let destination = dir.appendingPathComponent(fileName)

        try ZipArchiveReader.shared.extractEntry(
            archiveURL: archiveURL,
            innerPath: innerPath,
            to: destination
        )

        lock.lock()
        cachedFiles[key] = destination
        lock.unlock()
        return destination
    }

    public func cleanup() {
        lock.lock()
        cachedFiles.removeAll()
        lock.unlock()
        try? FileManager.default.removeItem(at: baseDirectory)
    }
}
