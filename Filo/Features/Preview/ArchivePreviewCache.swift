import CryptoKit
import FiloCore
import Foundation

/// Bounded LRU preview extraction cache backed by `ArchiveBackendManager`.
/// Keys incorporate archive inode, modification timestamp (ms), entry path, and GBK decoding flag
/// so external edits automatically invalidate stale cached files.
public final class ArchivePreviewCache: @unchecked Sendable {
    public static let shared = ArchivePreviewCache()

    private static let maxEntries = 100
    private static let maxTotalBytes: Int64 = 128 * 1024 * 1024

    private struct CacheRecord {
        let url: URL
        let sizeBytes: Int64
        var lastAccess: Date
    }

    private let baseDirectory: URL
    private let lock = NSLock()
    private var cachedFiles: [String: CacheRecord] = [:]

    private init() {
        baseDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiloTemp/ArchivePreview", isDirectory: true)
    }

    public func temporaryFileURL(
        archiveURL: URL,
        innerPath: String,
        password: String? = nil,
        forceGBK: Bool? = nil
    ) throws -> URL {
        let cleanURL = archiveURL.standardizedFileURL
        let resolvedGBK = forceGBK ?? ArchiveBackendManager.shared.isForceGBK(for: cleanURL)
        let attrs = try? FileManager.default.attributesOfItem(atPath: cleanURL.path)
        let inode = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let modDate = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let mtimeMs = Int64((modDate * 1000).rounded())
        let key = "\(cleanURL.path)|ino:\(inode)|mt:\(mtimeMs)|gbk:\(resolvedGBK ? 1 : 0)|\(innerPath)"

        lock.lock()
        if var existing = cachedFiles[key], FileManager.default.fileExists(atPath: existing.url.path) {
            existing.lastAccess = Date()
            cachedFiles[key] = existing
            lock.unlock()
            return existing.url
        }
        lock.unlock()

        let fileName = (innerPath as NSString).lastPathComponent
        let hash = Self.stableSHA256Hex(for: key)
        let dir = baseDirectory.appendingPathComponent(hash, isDirectory: true)
        let destination = dir.appendingPathComponent(fileName)

        try ArchiveBackendManager.shared.extractEntry(
            archiveURL: cleanURL,
            innerPath: innerPath,
            to: destination,
            password: password,
            forceGBK: resolvedGBK
        )

        let extractedSize = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0

        lock.lock()
        cachedFiles[key] = CacheRecord(url: destination, sizeBytes: extractedSize, lastAccess: Date())
        evictIfNeededLocked()
        lock.unlock()
        return destination
    }

    public func cleanup() {
        lock.lock()
        cachedFiles.removeAll()
        lock.unlock()
        try? FileManager.default.removeItem(at: baseDirectory)
    }

    private func evictIfNeededLocked() {
        var totalBytes = cachedFiles.values.reduce(Int64(0)) { $0 + $1.sizeBytes }
        guard cachedFiles.count > Self.maxEntries || totalBytes > Self.maxTotalBytes else { return }

        let sortedKeys = cachedFiles.sorted { $0.value.lastAccess < $1.value.lastAccess }.map(\.key)
        for key in sortedKeys {
            guard cachedFiles.count > Self.maxEntries || totalBytes > Self.maxTotalBytes else { break }
            if let removed = cachedFiles.removeValue(forKey: key) {
                totalBytes -= removed.sizeBytes
                try? FileManager.default.removeItem(at: removed.url.deletingLastPathComponent())
            }
        }
    }

    private static func stableSHA256Hex(for value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
