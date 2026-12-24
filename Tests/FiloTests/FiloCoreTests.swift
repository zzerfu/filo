import CryptoKit
import Foundation
import Testing
@testable import FiloCore

@Suite("FiloCore Demo Tests")
struct FiloCoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FiloTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("BrowserLocation normalizes archive paths and computes parents")
    func browserLocationParents() {
        let zipURL = URL(fileURLWithPath: "/tmp/demo.zip")
        let nested = BrowserLocation.archive(archiveURL: zipURL, innerPath: "/docs//sub/folder/")
        #expect(nested.displayName == "folder")
        #expect(nested.parent == .archive(archiveURL: zipURL, innerPath: "docs/sub"))
        #expect(nested.archivePathSegments.map(\.title) == ["demo.zip", "docs", "sub", "folder"])

        let rootZip = BrowserLocation.archive(archiveURL: zipURL, innerPath: "")
        #expect(rootZip.displayName == "demo.zip")
        #expect(rootZip.parent == .directory(URL(fileURLWithPath: "/tmp")))

        #expect(BrowserLocation.directory(BrowserLocation.iCloudDriveURL).displayName == "iCloud 云盘")
    }

    @Test("FinderTag resolves Chinese and English macOS tag names")
    func finderTagResolution() {
        #expect(FinderTag.from(tagName: "红色") == .red)
        #expect(FinderTag.from(tagName: "Blue") == .blue)
        #expect(FinderTag.from(tagName: "Grey") == .gray)
        #expect(FinderTag.resolveTags(from: ["Red", "绿色", "Red"]) == [.red, .green])
    }

    @Test("FileItem sorting uses localized numeric order and folders first")
    func sortingBehavior() {
        let f10 = FileItem(
            id: "10", source: .disk(URL(fileURLWithPath: "/a/file10.txt")),
            name: "file10.txt", displayName: "file10.txt",
            isDirectory: false, fileSize: 100, modificationDate: Date(timeIntervalSince1970: 10),
            creationDate: nil, kindDescription: "文稿", contentTypeIdentifier: nil, parentPath: "/a"
        )
        let f2 = FileItem(
            id: "2", source: .disk(URL(fileURLWithPath: "/a/file2.txt")),
            name: "file2.txt", displayName: "file2.txt",
            isDirectory: false, fileSize: 500, modificationDate: Date(timeIntervalSince1970: 20),
            creationDate: nil, kindDescription: "文稿", contentTypeIdentifier: nil, parentPath: "/a"
        )
        let dir = FileItem(
            id: "dir", source: .disk(URL(fileURLWithPath: "/a/z_folder")),
            name: "z_folder", displayName: "z_folder",
            isDirectory: true, fileSize: nil, modificationDate: Date(timeIntervalSince1970: 5),
            creationDate: nil, kindDescription: "文件夹", contentTypeIdentifier: nil, parentPath: "/a"
        )

        let byName = FileItem.sort([f10, f2, dir], by: .name, order: .ascending, foldersFirst: true)
        #expect(byName.map(\.name) == ["z_folder", "file2.txt", "file10.txt"])

        let bySizeDesc = FileItem.sort([f10, f2, dir], by: .size, order: .descending, foldersFirst: false)
        #expect(bySizeDesc.map(\.name) == ["file2.txt", "file10.txt", "z_folder"])
    }

    @Test("FileOperations handles create, conflict copy, rename validation, and self-move guard")
    func fileOperationsLifecycle() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder1 = try FileOperations.createNewFolder(in: root)
        let folder2 = try FileOperations.createNewFolder(in: root)
        #expect(folder1.lastPathComponent == "未命名文件夹")
        #expect(folder2.lastPathComponent == "未命名文件夹 2")

        let createdFile1 = try FileOperations.createNewFile(in: root)
        let createdFile2 = try FileOperations.createNewFile(in: root, preferredName: "未命名文件.txt", contents: "hi")
        #expect(createdFile1.lastPathComponent == "未命名文件.txt")
        #expect(createdFile2.lastPathComponent == "未命名文件 2.txt")
        #expect(try String(contentsOf: createdFile2, encoding: .utf8) == "hi")

        let fileA = root.appendingPathComponent("note.txt")
        try "hello".write(to: fileA, atomically: true, encoding: .utf8)

        let copies = try FileOperations.copyItems([fileA], to: root)
        #expect(copies.first?.lastPathComponent == "note 拷贝.txt")

        let renamed = try FileOperations.renameItem(at: fileA, to: "renamed.txt")
        #expect(renamed.lastPathComponent == "renamed.txt")

        #expect(throws: FileOperationError.self) {
            _ = try FileOperations.renameItem(at: renamed, to: "bad/name.txt")
        }

        let sub = folder1.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let movedIntoSelf = try FileOperations.moveItems([folder1], to: sub)
        #expect(movedIntoSelf.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder1.path))
    }

    @Test("ZipArchiveReader lists nested entries and reads deflated/stored content without extracting")
    func zipInPlaceBrowseAndPreview() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let zipURL = root.appendingPathComponent("sample.zip")
        let script = """
        import zipfile
        with zipfile.ZipFile(r"\(zipURL.path)", "w") as zf:
            zf.writestr("readme.md", "# Filo ZIP 测试\\n你好世界！", compress_type=zipfile.ZIP_DEFLATED)
            zf.writestr("docs/guide.txt", "Stored content 123456", compress_type=zipfile.ZIP_STORED)
            zf.writestr("docs/sub/中文说明.txt", "UTF-8 entry inside nested dir", compress_type=zipfile.ZIP_DEFLATED)
            zf.writestr("__MACOSX/._hidden", "ignored", compress_type=zipfile.ZIP_STORED)
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", script]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let reader = ZipArchiveReader()
        let rootItems = try reader.listDirectory(archiveURL: zipURL, innerPath: "", showHidden: false)
        #expect(Set(rootItems.map(\.name)) == Set(["readme.md", "docs"]))

        let docItems = try reader.listDirectory(archiveURL: zipURL, innerPath: "docs", showHidden: false)
        #expect(Set(docItems.map(\.name)) == Set(["guide.txt", "sub"]))

        let mdData = try reader.readEntryData(archiveURL: zipURL, innerPath: "readme.md")
        #expect(String(data: mdData, encoding: .utf8) == "# Filo ZIP 测试\n你好世界！")

        let truncated = try reader.readEntryData(archiveURL: zipURL, innerPath: "docs/guide.txt", maxBytes: 6)
        #expect(String(data: truncated, encoding: .utf8) == "Stored")

        let nestedData = try reader.readEntryData(archiveURL: zipURL, innerPath: "docs/sub/中文说明.txt")
        #expect(String(data: nestedData, encoding: .utf8) == "UTF-8 entry inside nested dir")

        let summary = try reader.summary(from: zipURL)
        #expect(summary.fileCount == 3)
        #expect(!summary.hasEncryptedEntries)

        let searchHits = try FileSearchService.searchArchive(
            archiveURL: zipURL,
            innerRoot: "",
            query: "中文",
            showHidden: false
        )
        #expect(searchHits.count == 1)
        #expect(searchHits.first?.name == "中文说明.txt")
    }

    @Test("FileSearchService matches multi-token queries across name and path")
    func searchMatching() {
        #expect(FileSearchService.matches(name: "Report_2026.pdf", path: "/Users/a/Documents/Report_2026.pdf", query: "doc report"))
        #expect(!FileSearchService.matches(name: "Report_2026.pdf", path: "/Users/a/Documents/Report_2026.pdf", query: "report missing"))
    }

    @Test("AppSettings persists preferences in isolated UserDefaults")
    @MainActor
    func settingsPersistence() {
        let suiteName = "app.filo.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.viewMode = .icon
        settings.iconSize = 96
        settings.showHiddenFiles = true
        settings.sortField = .size
        settings.sortOrder = .descending
        settings.savedTabs = [CodableTabSnapshot(location: .directory(URL(fileURLWithPath: "/tmp")))]

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.viewMode == .icon)
        #expect(reloaded.iconSize == 96)
        #expect(reloaded.showHiddenFiles == true)
        #expect(reloaded.sortField == .size)
        #expect(reloaded.sortOrder == .descending)
        #expect(reloaded.savedTabs.count == 1)
    }

    @Test("BatchRenameEngine chains rules, detects conflicts, and safely swaps names")
    func batchRenameEngineWorks() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let a = root.appendingPathComponent("IMG_01.JPG")
        let b = root.appendingPathComponent("IMG_02.JPG")
        try "a".write(to: a, atomically: true, encoding: .utf8)
        try "b".write(to: b, atomically: true, encoding: .utf8)

        let rules: [RenameRule] = [
            RenameRule(kind: .replace(find: "IMG", replaceWith: "Trip", caseSensitive: false, useRegex: false)),
            RenameRule(kind: .changeCase(mode: .lowercase)),
            RenameRule(kind: .sequence(start: 1, step: 1, padding: 2, separator: "-", position: .suffix)),
            RenameRule(kind: .changeExtension(newExtension: "jpg"))
        ]
        let rows = BatchRenameEngine.preview(urls: [a, b], rules: rules)
        #expect(rows.map(\.proposedName) == ["trip_01-01.jpg", "trip_02-02.jpg"])
        #expect(rows.allSatisfy { $0.error == nil })

        let changed = try BatchRenameEngine.apply(rows: rows)
        #expect(changed == 2)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("trip_01-01.jpg").path))
    }

    @Test("FolderCompareEngine diffs and mirrors directories safely")
    func folderCompareAndSync() throws {
        let left = try makeTempDir()
        let right = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: left)
            try? FileManager.default.removeItem(at: right)
        }

        try "only-left".write(to: left.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "only-right".write(to: right.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)

        let diff = FolderCompareEngine.compare(leftRoot: left, rightRoot: right)
        #expect(diff.count == 2)
        let actions = FolderCompareEngine.planSync(entries: diff, leftRoot: left, rightRoot: right, scheme: .copyMissingBothWays)
        #expect(actions.count == 2)
        let done = try FolderCompareEngine.executeSync(actions: actions)
        #expect(done == 2)
        #expect(FileManager.default.fileExists(atPath: left.appendingPathComponent("b.txt").path))
        #expect(FileManager.default.fileExists(atPath: right.appendingPathComponent("a.txt").path))
    }

    @Test("LightningSearch parses expressions and searches file content locally")
    func lightningSearchExpressionsAndContent() throws {
        let parsed = ParsedLightningQuery.parse("report ext:pdf,md size:>2mb in:docs tag:红色 content:预算")
        #expect(parsed.freeTerms == ["report"])
        #expect(parsed.extensions == Set(["pdf", "md"]))
        let expectedMinBytes: Int64 = 2 * 1024 * 1024
        #expect(parsed.minBytes == expectedMinBytes)
        #expect(parsed.pathFilters == ["docs"])
        #expect(parsed.tagFilters == ["红色"])
        #expect(parsed.contentTerms == ["预算"])

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let note = root.appendingPathComponent("plan.md")
        try "2026 年度预算方案如下".write(to: note, atomically: true, encoding: .utf8)

        let entry = IndexedFileEntry(
            id: note.path, url: note, name: "plan.md", path: note.path, ext: "md",
            isDirectory: false, fileSize: 32, modificationDate: Date(), tagNames: [], category: .document
        )
        let hits = LocalFileIndex.filter(entries: [entry], rawQuery: "content:预算", category: .all, searchContent: false)
        #expect(hits.count == 1)
        #expect(hits.first?.snippet?.contains("预算") == true)
    }

    @Test("SplitLayout defines all 12 layouts with valid pane counts")
    func splitLayoutsTwelveCount() {
        #expect(SplitLayout.allCases.count == 12)
        #expect(SplitLayout.single.paneCount == 1)
        #expect(SplitLayout.twoHorizontal.paneCount == 2)
        #expect(SplitLayout.leftOneRightTwo.paneCount == 3)
        #expect(SplitLayout.gridFour.paneCount == 4)
    }

    @Test("FileOperations supports move tracking, pair restore, and trash/restore round-trip")
    func fileOperationsUndoPrimitives() throws {
        let root = try makeTempDir()
        let dest = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: dest)
        }

        let fileA = root.appendingPathComponent("alpha.txt")
        try "hello undo".write(to: fileA, atomically: true, encoding: .utf8)

        let movedPairs = try FileOperations.moveItemsTrackingPairs([fileA], to: dest)
        #expect(movedPairs.count == 1)
        #expect(movedPairs[0].from.standardizedFileURL.path == fileA.standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: movedPairs[0].to.path))
        #expect(!FileManager.default.fileExists(atPath: fileA.path))

        // Undo move via movePairs
        let restored = try FileOperations.movePairs(movedPairs.map { (from: $0.to, to: $0.from) })
        #expect(restored.count == 1)
        #expect(FileManager.default.fileExists(atPath: fileA.path))

        // Trash & restore round-trip (skipped gracefully if test runner sandbox denies ~/.Trash access)
        do {
            let trashedPairs = try FileOperations.trashItemsReturningLocations([fileA])
            #expect(trashedPairs.count == 1)
            #expect(!FileManager.default.fileExists(atPath: fileA.path))
            #expect(FileManager.default.fileExists(atPath: trashedPairs[0].trashed.path))

            let unTrashed = try FileOperations.movePairs(trashedPairs.map { (from: $0.trashed, to: $0.original) })
            #expect(unTrashed.count == 1)
            #expect(FileManager.default.fileExists(atPath: fileA.path))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteNoPermissionError {
            // Sandboxed CLI test runners cannot write to ~/.Trash; movePairs/moveItemsTrackingPairs above already verified.
        }
    }

    @Test("LocalFileIndex supports incremental upsert, move, and remove")
    @MainActor
    func localFileIndexIncrementalUpdates() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let file1 = root.appendingPathComponent("unique_filo_inc_1.txt")
        let file2 = root.appendingPathComponent("unique_filo_inc_2.txt")
        try "v1".write(to: file1, atomically: true, encoding: .utf8)

        let index = LocalFileIndex.shared
        await index.upsert(urls: [file1]).value
        #expect(LocalFileIndex.filter(entries: index.entries, rawQuery: "unique_filo_inc_1", category: .all, searchContent: false).contains {
            $0.entry.url.standardizedFileURL.path == file1.standardizedFileURL.path
        })

        try FileManager.default.moveItem(at: file1, to: file2)
        index.move(pairs: [(from: file1, to: file2)])
        #expect(!LocalFileIndex.filter(entries: index.entries, rawQuery: "unique_filo_inc_1", category: .all, searchContent: false).contains {
            $0.entry.url.standardizedFileURL.path == file1.standardizedFileURL.path
        })
        #expect(LocalFileIndex.filter(entries: index.entries, rawQuery: "unique_filo_inc_2", category: .all, searchContent: false).contains {
            $0.entry.url.standardizedFileURL.path == file2.standardizedFileURL.path
        })

        index.remove(urls: [file2])
        #expect(!LocalFileIndex.filter(entries: index.entries, rawQuery: "unique_filo_inc_2", category: .all, searchContent: false).contains {
            $0.entry.url.standardizedFileURL.path == file2.standardizedFileURL.path
        })
    }

    @Test("FileOperations reports progress and respects task cancellation")
    func fileOperationsProgressAndCancellation() async throws {
        let root = try makeTempDir()
        let dest = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: dest)
        }

        let f1 = root.appendingPathComponent("p1.txt")
        let f2 = root.appendingPathComponent("p2.txt")
        try "1".write(to: f1, atomically: true, encoding: .utf8)
        try "2".write(to: f2, atomically: true, encoding: .utf8)

        final class ProgressRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var events: [(Int, Int)] = []
            func append(_ pair: (Int, Int)) {
                lock.lock()
                events.append(pair)
                lock.unlock()
            }
            func snapshot() -> [(Int, Int)] {
                lock.lock()
                defer { lock.unlock() }
                return events
            }
        }
        let recorder = ProgressRecorder()
        let copied = try FileOperations.copyItems(
            [f1, f2],
            to: dest,
            onProgress: { completed, total, _ in
                recorder.append((completed, total))
            }
        )
        let reported = recorder.snapshot()
        #expect(copied.count == 2)
        #expect(reported.count >= 2)
        #expect(reported.last?.0 == 2 && reported.last?.1 == 2)

        // Verify cancelled task aborts deterministically with CancellationError
        let (gateStream, gateContinuation) = AsyncStream<Void>.makeStream()
        let cancelledTask = Task {
            for await _ in gateStream { break }
            return try FileOperations.copyItems([f1, f2], to: dest)
        }
        cancelledTask.cancel()
        gateContinuation.finish()
        do {
            _ = try await cancelledTask.value
            Issue.record("Expected copyItems on a cancelled task to throw CancellationError")
        } catch is CancellationError {
            // Expected cancellation path
        }
    }

    @Test("FileOperations movePairs reports progress and skips identical src/dest")
    func fileOperationsMovePairsGuardAndProgress() throws {
        let root = try makeTempDir()
        let dest = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: dest)
        }

        let file = root.appendingPathComponent("same.txt")
        try "content".write(to: file, atomically: true, encoding: .utf8)

        // Identical source and destination must be a no-op (never rename to "same 2.txt").
        let skipped = try FileOperations.movePairs([(from: file, to: file)])
        #expect(skipped.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("same 2.txt").path))

        let movedTarget = dest.appendingPathComponent("same.txt")
        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            var progressEvents = 0
            var completedItems = 0
            func incProgress() { lock.lock(); progressEvents += 1; lock.unlock() }
            func incCompleted() { lock.lock(); completedItems += 1; lock.unlock() }
        }
        let counts = CounterBox()
        let moved = try FileOperations.movePairs(
            [(from: file, to: movedTarget)],
            onItemCompleted: { _, _ in counts.incCompleted() },
            onProgress: { _, _, _ in counts.incProgress() }
        )
        #expect(moved.count == 1)
        #expect(counts.completedItems == 1)
        #expect(counts.progressEvents >= 2)
        #expect(FileManager.default.fileExists(atPath: movedTarget.path))
    }

    @Test("LocalFileIndex handles duplicate-ID upsert, overlapping moves, and upsert-remove race")
    @MainActor
    func localFileIndexSafetyAndRaces() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let a = root.appendingPathComponent("race_a.txt")
        let b = root.appendingPathComponent("race_b.txt")
        let c = root.appendingPathComponent("race_c.txt")
        try "a".write(to: a, atomically: true, encoding: .utf8)
        try "b".write(to: b, atomically: true, encoding: .utf8)

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: a.path)

        let index = LocalFileIndex.shared
        defer { index.remove(urls: [a, b, c]) }

        await index.upsert(urls: [a, b]).value
        let origMtime = index.entries.first(where: { $0.path == a.standardizedFileURL.path })?.modificationDate

        // Overlapping move pairs: a -> b and b -> c must happen in a single pass (a ends at b, NOT c).
        index.move(pairs: [(from: a, to: b), (from: b, to: c)])
        #expect(!index.entries.contains(where: { $0.path == a.standardizedFileURL.path }))
        #expect(index.entries.filter { $0.path == b.standardizedFileURL.path }.count == 1)
        #expect(index.entries.filter { $0.path == c.standardizedFileURL.path }.count == 1)

        let movedEntry = index.entries.first(where: { $0.path == b.standardizedFileURL.path })
        #expect(movedEntry?.modificationDate == origMtime)

        // Calling upsert right after overlapping move must never trap on duplicate keys.
        await index.upsert(urls: [a, b]).value

        // Starting upsert and immediately removing must not resurrect the removed entry.
        let d = root.appendingPathComponent("race_d.txt")
        try "d".write(to: d, atomically: true, encoding: .utf8)
        let pending = index.upsert(urls: [d])
        index.remove(urls: [d])
        await pending.value
        #expect(!index.entries.contains(where: { $0.path == d.standardizedFileURL.path }))
    }

    @Test("ArchiveCompressor handles plain, encrypted PTY, dash filenames, and preserves target on failure")
    func archiveCompressorEndToEnd() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let dashFile = root.appendingPathComponent("-secret.txt")
        let payload = "filo-secret-payload"
        try payload.write(to: dashFile, atomically: true, encoding: .utf8)

        let plainZip = root.appendingPathComponent("plain.zip")
        try ArchiveCompressor.compress(
            sources: [dashFile],
            baseDirectory: root,
            destination: plainZip,
            password: nil
        )
        #expect(FileManager.default.fileExists(atPath: plainZip.path))
        let plainList = try ZipArchiveReader().listDirectory(archiveURL: plainZip, innerPath: "", showHidden: false)
        #expect(plainList.contains { $0.name == "-secret.txt" })

        // Invalid password characters must fail before replacing an existing archive.
        try "sentinel".write(to: plainZip, atomically: true, encoding: .utf8)
        #expect(throws: ArchiveCompressError.self) {
            try ArchiveCompressor.compress(
                sources: [dashFile],
                baseDirectory: root,
                destination: plainZip,
                password: "bad\rpassword"
            )
        }
        #expect((try String(contentsOf: plainZip, encoding: .utf8)) == "sentinel")

        // Encrypted archive via forkpty must complete cleanly (no hang) and decrypt with unzip.
        let encryptedZip = root.appendingPathComponent("encrypted.zip")
        let testPassword = "Filo!Pty#2026"
        try ArchiveCompressor.compress(
            sources: [dashFile],
            baseDirectory: root,
            destination: encryptedZip,
            password: testPassword,
            timeoutSeconds: 15
        )
        #expect(FileManager.default.fileExists(atPath: encryptedZip.path))

        let entries = try ZipArchiveReader().listDirectory(archiveURL: encryptedZip, innerPath: "", showHidden: false)
        #expect(entries.first?.archiveInfo?.isEncrypted == true)

        // Verify unzip can extract with the exact password and payload matches.
        let extractDir = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", "-P", testPassword, encryptedZip.path, "-d", extractDir.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
        let extracted = try String(contentsOf: extractDir.appendingPathComponent("-secret.txt"), encoding: .utf8)
        #expect(extracted == payload)

        // No leftover temp archives.
        let leftover = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".filo-tmp-") }
        #expect(leftover.isEmpty)

        // Multi-format tar.gz via native tar
        let tarGz = root.appendingPathComponent("archive.tar.gz")
        try ArchiveCompressor.compress(
            sources: [dashFile],
            baseDirectory: root,
            destination: tarGz,
            format: .tarGz,
            password: nil
        )
        #expect(FileManager.default.fileExists(atPath: tarGz.path))
        #expect(ArchiveFormat.strippingArchiveExtension(from: "backup.tar.gz") == "backup")
        #expect(ArchiveFormat.strippingArchiveExtension(from: "notes.7z") == "notes")

        // 7-Zip multi-format & AES-256 encrypted header tests when 7zz is available
        if let sevenZipURL = ArchiveCompressor.sevenZipExecutableURL() {
            let enc7z = root.appendingPathComponent("secure.7z")
            try ArchiveCompressor.compress(
                sources: [dashFile],
                baseDirectory: root,
                destination: enc7z,
                format: .sevenZ,
                level: .normal,
                password: testPassword,
                encryptHeaders: true,
                timeoutSeconds: 15
            )
            #expect(FileManager.default.fileExists(atPath: enc7z.path))

            let tester = Process()
            tester.executableURL = sevenZipURL
            tester.arguments = ["t", "-y", enc7z.path]
            let inPipe = Pipe()
            let outPipe = Pipe()
            tester.standardInput = inPipe
            tester.standardOutput = outPipe
            tester.standardError = outPipe
            try tester.run()
            inPipe.fileHandleForWriting.write(Data("\(testPassword)\n".utf8))
            try? inPipe.fileHandleForWriting.close()
            tester.waitUntilExit()
            #expect(tester.terminationStatus == 0)

            let aesZip = root.appendingPathComponent("aes.zip")
            try ArchiveCompressor.compress(
                sources: [dashFile],
                baseDirectory: root,
                destination: aesZip,
                format: .zip,
                level: .fast,
                password: testPassword,
                zipUseAES256: true,
                timeoutSeconds: 15
            )
            #expect(FileManager.default.fileExists(atPath: aesZip.path))
        }
    }

    @Test("AppSettings migrates legacy removed contextMenuActionIDs without losing ordering")
    @MainActor
    func appSettingsMigratesRemovedMenuActions() throws {
        let suiteName = "app.filo.menu.migration.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyOrder = ["trash", "imageTools", "pdfTools", "compressArchive", "open"]
        let encodedOrder = try JSONEncoder().encode(legacyOrder)
        defaults.set(encodedOrder, forKey: "filo.settings.contextMenuOrder")

        let legacyHidden = ["imageTools", "quickLook"]
        defaults.set(try JSONEncoder().encode(legacyHidden), forKey: "filo.settings.hiddenContextMenuActions")

        let settings = AppSettings(defaults: defaults)
        #expect(settings.contextMenuOrder.prefix(3) == [.trash, .compressArchive, .open])
        #expect(settings.hiddenContextMenuActions.contains(.quickLook))
    }

    @Test("AppSettings reorders visible favorites while preserving non-existent tail entries")
    @MainActor
    func appSettingsMoveFavorites() throws {
        let suiteName = "app.filo.fav.reorder.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.favoritePaths = ["/a", "/b", "/c", "/missing"]
        settings.moveFavorites(visiblePaths: ["/a", "/b", "/c"], fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(settings.favoritePaths == ["/c", "/a", "/b", "/missing"])

        settings.moveFavorites(visiblePaths: ["/c", "/a", "/b"], fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(settings.favoritePaths == ["/a", "/b", "/c", "/missing"])
    }

    @Test("ArchiveExtractor inspects root entries, wraps multi-item archives, and extracts tar.gz & encrypted 7z")
    func archiveExtractorEndToEnd() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let f1 = root.appendingPathComponent("one.txt")
        let f2 = root.appendingPathComponent("two.txt")
        try "hello 1".write(to: f1, atomically: true, encoding: .utf8)
        try "hello 2".write(to: f2, atomically: true, encoding: .utf8)

        let singleDir = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: singleDir, withIntermediateDirectories: true)
        try "inside".write(to: singleDir.appendingPathComponent("nested.txt"), atomically: true, encoding: .utf8)

        // Single-file archive -> hasMultipleTopLevelItems == false
        let singleZip = root.appendingPathComponent("single.zip")
        try ArchiveCompressor.compress(sources: [f1], baseDirectory: root, destination: singleZip, format: .zip, password: nil)
        let singleInspect = try ArchiveExtractor.inspectRoot(archiveURL: singleZip)
        #expect(!singleInspect.isEncrypted)
        #expect(!singleInspect.hasMultipleTopLevelItems)
        #expect(singleInspect.topLevelNames == ["one.txt"])

        // Multi-file archive -> hasMultipleTopLevelItems == true
        let multiZip = root.appendingPathComponent("multi.zip")
        try ArchiveCompressor.compress(sources: [f1, f2], baseDirectory: root, destination: multiZip, format: .zip, password: nil)
        let multiInspect = try ArchiveExtractor.inspectRoot(archiveURL: multiZip)
        #expect(multiInspect.hasMultipleTopLevelItems)
        #expect(Set(multiInspect.topLevelNames) == Set(["one.txt", "two.txt"]))

        let outMulti = root.appendingPathComponent("out-multi", isDirectory: true)
        let wrappedDir = try ArchiveExtractor.extract(archiveURL: multiZip, to: outMulti, wrapInSubfolder: true)
        #expect(wrappedDir.lastPathComponent == "multi")
        #expect(FileManager.default.fileExists(atPath: wrappedDir.appendingPathComponent("one.txt").path))
        #expect(FileManager.default.fileExists(atPath: wrappedDir.appendingPathComponent("two.txt").path))

        // Single-folder tar.gz -> hasMultipleTopLevelItems == false and extracts cleanly
        let tarGz = root.appendingPathComponent("single.tar.gz")
        try ArchiveCompressor.compress(sources: [singleDir], baseDirectory: root, destination: tarGz, format: .tarGz, password: nil)
        let tarInspect = try ArchiveExtractor.inspectRoot(archiveURL: tarGz)
        #expect(!tarInspect.hasMultipleTopLevelItems)
        #expect(tarInspect.topLevelNames == ["bundle"])
        let outTar = root.appendingPathComponent("out-tar", isDirectory: true)
        _ = try ArchiveExtractor.extract(archiveURL: tarGz, to: outTar, wrapInSubfolder: false)
        #expect(FileManager.default.fileExists(atPath: outTar.appendingPathComponent("bundle/nested.txt").path))

        // Encrypted header 7z detection + extraction when 7zz exists
        if ArchiveCompressor.isSevenZipAvailable {
            let enc7z = root.appendingPathComponent("secret.7z")
            try ArchiveCompressor.compress(
                sources: [f1, f2],
                baseDirectory: root,
                destination: enc7z,
                format: .sevenZ,
                password: "Test!7zPwd",
                encryptHeaders: true
            )
            let encInspect = try ArchiveExtractor.inspectRoot(archiveURL: enc7z)
            #expect(encInspect.isEncrypted)

            let decInspect = try ArchiveExtractor.inspectRoot(archiveURL: enc7z, password: "Test!7zPwd")
            #expect(decInspect.hasMultipleTopLevelItems)

            let out7z = root.appendingPathComponent("out-7z", isDirectory: true)
            let wrapped7z = try ArchiveExtractor.extract(archiveURL: enc7z, to: out7z, wrapInSubfolder: true, password: "Test!7zPwd")
            #expect(FileManager.default.fileExists(atPath: wrapped7z.appendingPathComponent("one.txt").path))
        }
    }

    @Test("SecurityScopeManager manages multi-URL access tokens idempotently")
    @MainActor
    func securityScopeTokenLifecycle() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "app.filo.scope.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = SecurityScopeManager(defaults: defaults)
        let token = manager.beginAccess(to: [root, root])
        token.endAccess()
        token.endAccess() // Idempotent second call must not crash

        let count = manager.withAccess(to: [root]) { urls in
            urls.count
        }
        #expect(count == 1)
    }

    @Test("ZipArchiveReader throws on invalid archive data")
    func zipArchiveInvalidInputThrows() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let badZip = root.appendingPathComponent("corrupt.zip")
        try "not a zip archive".write(to: badZip, atomically: true, encoding: .utf8)

        let reader = ZipArchiveReader()
        #expect(throws: (any Error).self) {
            _ = try reader.listDirectory(archiveURL: badZip, innerPath: "", showHidden: false)
        }
    }

    @Test("PayloadParser parses CrAU manifest, extracts RAW/BZ2/XZ/ZSTD/ZERO partitions from bin and STORED OTA zip, and validates SHA-256")
    func payloadParserEndToEnd() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        func appendVarint(_ v: UInt64, to out: inout Data) {
            var value = v
            while true {
                var byte = UInt8(value & 0x7F)
                value >>= 7
                if value != 0 {
                    byte |= 0x80
                    out.append(byte)
                } else {
                    out.append(byte)
                    break
                }
            }
        }

        func pbVarint(field: UInt64, value: UInt64) -> Data {
            var d = Data()
            appendVarint((field << 3) | 0, to: &d)
            appendVarint(value, to: &d)
            return d
        }

        func pbBytes(field: UInt64, payload: Data) -> Data {
            var d = Data()
            appendVarint((field << 3) | 2, to: &d)
            appendVarint(UInt64(payload.count), to: &d)
            d.append(payload)
            return d
        }

        func pbString(field: UInt64, value: String) -> Data {
            pbBytes(field: field, payload: Data(value.utf8))
        }

        func pbExtent(startBlock: UInt64, numBlocks: UInt64) -> Data {
            var d = Data()
            d.append(pbVarint(field: 1, value: startBlock))
            d.append(pbVarint(field: 2, value: numBlocks))
            return d
        }

        func pbOp(
            type: PayloadOperationType,
            dataOffset: UInt64,
            dataLength: UInt64,
            extents: [(UInt64, UInt64)],
            dataHash: Data?
        ) -> Data {
            var d = Data()
            d.append(pbVarint(field: 1, value: UInt64(type.rawValue)))
            if dataLength > 0 || type == .replace {
                d.append(pbVarint(field: 2, value: dataOffset))
                d.append(pbVarint(field: 3, value: dataLength))
            }
            for (s, n) in extents {
                d.append(pbBytes(field: 6, payload: pbExtent(startBlock: s, numBlocks: n)))
            }
            if let dataHash {
                d.append(pbBytes(field: 8, payload: dataHash))
            }
            return d
        }

        func pbPartition(name: String, size: UInt64, hash: Data, ops: [Data]) -> Data {
            var info = Data()
            info.append(pbVarint(field: 1, value: size))
            info.append(pbBytes(field: 2, payload: hash))

            var d = Data()
            d.append(pbString(field: 1, value: name))
            d.append(pbBytes(field: 7, payload: info))
            for op in ops {
                d.append(pbBytes(field: 8, payload: op))
            }
            return d
        }

        func runTool(_ exe: String, _ args: [String], stdin: Data? = nil) throws -> Data {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            let out = Pipe()
            let err = Pipe()
            p.standardOutput = out
            p.standardError = err
            if let stdin {
                let inp = Pipe()
                p.standardInput = inp
                try p.run()
                try inp.fileHandleForWriting.write(contentsOf: stdin)
                try inp.fileHandleForWriting.close()
            } else {
                try p.run()
            }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                throw NSError(domain: "PayloadTest", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: msg])
            }
            return data
        }

        func appendBE64(_ v: UInt64, to out: inout Data) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }

        func appendBE32(_ v: UInt32, to out: inout Data) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }

        let blockSize = 4096

        // 1. boot: non-block-aligned (8192 + 512 bytes) across REPLACE + ZERO + REPLACE
        let bootBlock0 = Data((0..<blockSize).map { UInt8(($0 * 7) & 0xFF) })
        let bootBlock1 = Data(count: blockSize)
        let bootTail512 = Data((0..<512).map { UInt8(($0 + 0x5A) & 0xFF) })
        let bootTailPadded = bootTail512 + Data(count: blockSize - 512)
        let bootExpected = bootBlock0 + bootBlock1 + bootTail512
        let bootHash = Data(SHA256.hash(data: bootExpected))

        // 2. vendor_boot: REPLACE_BZ via /usr/bin/bzip2
        let vendorExpected = Data((0..<6144).map { UInt8(($0 * 13 + 3) & 0xFF) })
        let vendorHash = Data(SHA256.hash(data: vendorExpected))
        let vendorBZ2 = try runTool("/usr/bin/bzip2", ["-c"], stdin: vendorExpected)

        var dataBlob = Data()
        var partitionsPB: [Data] = []

        let bootOp0Offset = UInt64(dataBlob.count)
        dataBlob.append(bootBlock0)
        let bootOp2Offset = UInt64(dataBlob.count)
        dataBlob.append(bootTailPadded)
        partitionsPB.append(pbPartition(
            name: "boot",
            size: UInt64(bootExpected.count),
            hash: bootHash,
            ops: [
                pbOp(type: .replace, dataOffset: bootOp0Offset, dataLength: UInt64(bootBlock0.count), extents: [(0, 1)], dataHash: Data(SHA256.hash(data: bootBlock0))),
                pbOp(type: .zero, dataOffset: 0, dataLength: 0, extents: [(1, 1)], dataHash: nil),
                pbOp(type: .replace, dataOffset: bootOp2Offset, dataLength: UInt64(bootTailPadded.count), extents: [(2, 1)], dataHash: Data(SHA256.hash(data: bootTailPadded)))
            ]
        ))

        let vendorOffset = UInt64(dataBlob.count)
        dataBlob.append(vendorBZ2)
        partitionsPB.append(pbPartition(
            name: "vendor_boot",
            size: UInt64(vendorExpected.count),
            hash: vendorHash,
            ops: [
                pbOp(type: .replaceBZ, dataOffset: vendorOffset, dataLength: UInt64(vendorBZ2.count), extents: [(0, 2)], dataHash: Data(SHA256.hash(data: vendorBZ2)))
            ]
        ))

        // 3. init_boot (XZ) & dtbo (ZSTD) when 7zz is available
        var initExpected: Data?
        var dtboExpected: Data?
        if let sevenZip = ArchiveCompressor.sevenZipExecutableURL() {
            let initRaw = Data((0..<8192).map { UInt8(($0 * 3 + 11) & 0xFF) })
            let initFile = root.appendingPathComponent("init_src.bin")
            let initXZFile = root.appendingPathComponent("init_src.xz")
            try initRaw.write(to: initFile)
            _ = try runTool(sevenZip.path, ["a", "-txz", initXZFile.path, initFile.path, "-y"])
            let initXZ = try Data(contentsOf: initXZFile)
            let initOffset = UInt64(dataBlob.count)
            dataBlob.append(initXZ)
            initExpected = initRaw
            partitionsPB.append(pbPartition(
                name: "init_boot",
                size: UInt64(initRaw.count),
                hash: Data(SHA256.hash(data: initRaw)),
                ops: [
                    pbOp(type: .replaceXZ, dataOffset: initOffset, dataLength: UInt64(initXZ.count), extents: [(0, 2)], dataHash: Data(SHA256.hash(data: initXZ)))
                ]
            ))

            // Valid minimal ZSTD frame encoding "hello" (5 bytes).
            let zstFrame = Data([0x28, 0xb5, 0x2f, 0xfd, 0x20, 0x05, 0x29, 0x00, 0x00, 0x68, 0x65, 0x6c, 0x6c, 0x6f])
            let zstRaw = Data("hello".utf8)
            let dtboOffset = UInt64(dataBlob.count)
            dataBlob.append(zstFrame)
            dtboExpected = zstRaw
            partitionsPB.append(pbPartition(
                name: "dtbo",
                size: UInt64(zstRaw.count),
                hash: Data(SHA256.hash(data: zstRaw)),
                ops: [
                    pbOp(type: .replaceZstd, dataOffset: dtboOffset, dataLength: UInt64(zstFrame.count), extents: [(0, 1)], dataHash: Data(SHA256.hash(data: zstFrame)))
                ]
            ))
        }

        // 4. system_delta: incremental SOURCE_COPY op
        partitionsPB.append(pbPartition(
            name: "system_delta",
            size: UInt64(blockSize),
            hash: Data(),
            ops: [
                pbOp(type: .sourceCopy, dataOffset: 0, dataLength: 0, extents: [(0, 1)], dataHash: nil)
            ]
        ))

        var manifestPB = Data()
        manifestPB.append(pbVarint(field: 3, value: UInt64(blockSize)))
        manifestPB.append(pbVarint(field: 12, value: 0))
        for p in partitionsPB {
            manifestPB.append(pbBytes(field: 13, payload: p))
        }
        manifestPB.append(pbString(field: 18, value: "2026-03-05"))

        var metadataSig = Data([0xDE, 0xAD, 0xBE, 0xEF])
        var payloadBytes = Data("CrAU".utf8)
        appendBE64(2, to: &payloadBytes)
        appendBE64(UInt64(manifestPB.count), to: &payloadBytes)
        appendBE32(UInt32(metadataSig.count), to: &payloadBytes)
        payloadBytes.append(manifestPB)
        payloadBytes.append(metadataSig)
        payloadBytes.append(dataBlob)
        metadataSig.removeAll()

        let payloadURL = root.appendingPathComponent("payload.bin")
        try payloadBytes.write(to: payloadURL)

        // Inspect standalone payload.bin
        let manifest = try PayloadParser.inspect(url: payloadURL)
        #expect(manifest.version == 2)
        #expect(manifest.blockSize == 4096)
        #expect(manifest.securityPatchLevel == "2026-03-05")
        #expect(manifest.partitions.first(where: { $0.name == "system_delta" })?.isIncrementalOnly == true)
        #expect(manifest.partitions.first(where: { $0.name == "boot" })?.isIncrementalOnly == false)

        // Incremental partition must fail cleanly before writing anything
        let incOut = root.appendingPathComponent("inc-out", isDirectory: true)
        #expect(throws: PayloadError.self) {
            _ = try PayloadParser.extract(manifest: manifest, partitionNames: ["system_delta"], to: incOut, verifyHash: true)
        }

        // Extract standalone full partitions
        let extractNames = manifest.extractablePartitions.map(\.name)
        let outBin = root.appendingPathComponent("out-bin", isDirectory: true)
        let resBin = try PayloadParser.extract(manifest: manifest, partitionNames: extractNames, to: outBin, verifyHash: true)
        #expect(resBin.extractedFiles.count == extractNames.count)
        #expect(resBin.verifiedCount == extractNames.count)
        #expect(try Data(contentsOf: outBin.appendingPathComponent("boot.img")) == bootExpected)
        #expect(try Data(contentsOf: outBin.appendingPathComponent("vendor_boot.img")) == vendorExpected)
        if let initExpected {
            #expect(try Data(contentsOf: outBin.appendingPathComponent("init_boot.img")) == initExpected)
        }
        if let dtboExpected {
            #expect(try Data(contentsOf: outBin.appendingPathComponent("dtbo.img")) == dtboExpected)
        }

        // Pack payload.bin with STORED (-0) into ota.zip and test zero-copy inspect + extract
        let storedZip = root.appendingPathComponent("ota.zip")
        _ = try runTool("/usr/bin/zip", ["-j", "-0", storedZip.path, payloadURL.path])
        #expect(PayloadParser.findPayloadEntryInZip(archiveURL: storedZip) != nil)
        let zipManifest = try PayloadParser.inspect(url: storedZip)
        let outZip = root.appendingPathComponent("out-zip", isDirectory: true)
        let resZip = try PayloadParser.extract(manifest: zipManifest, partitionNames: ["boot", "vendor_boot"], to: outZip, verifyHash: true)
        #expect(resZip.extractedFiles.count == 2)
        #expect(try Data(contentsOf: outZip.appendingPathComponent("boot.img")) == bootExpected)
        #expect(try Data(contentsOf: outZip.appendingPathComponent("vendor_boot.img")) == vendorExpected)

        // DEFLATED (-9) payload.bin inside ZIP must throw compressedZipEntryNotSupported
        let deflatedZip = root.appendingPathComponent("compressed-ota.zip")
        _ = try runTool("/usr/bin/zip", ["-j", "-9", deflatedZip.path, payloadURL.path])
        do {
            _ = try PayloadParser.inspect(url: deflatedZip)
            Issue.record("Expected compressedZipEntryNotSupported error")
        } catch let error as PayloadError {
            if case .compressedZipEntryNotSupported = error {
                // Expected
            } else {
                Issue.record("Unexpected PayloadError: \(error)")
            }
        }

        // Corrupt 1 byte in boot data blob -> hashMismatch and zero leftover temp files
        var corrupted = payloadBytes
        let flipIndex = 24 + manifestPB.count + 4 + Int(bootOp0Offset) + 10
        corrupted[flipIndex] ^= 0xFF
        let corruptURL = root.appendingPathComponent("corrupt-payload.bin")
        try corrupted.write(to: corruptURL)
        let corruptManifest = try PayloadParser.inspect(url: corruptURL)
        let corruptOut = root.appendingPathComponent("out-corrupt", isDirectory: true)
        do {
            _ = try PayloadParser.extract(manifest: corruptManifest, partitionNames: ["boot"], to: corruptOut, verifyHash: true)
            Issue.record("Expected hashMismatch error")
        } catch let error as PayloadError {
            if case .hashMismatch = error {
                // Expected
            } else {
                Issue.record("Unexpected PayloadError: \(error)")
            }
        }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: corruptOut.path)) ?? []
        #expect(leftovers.filter { $0.contains(".filo-tmp-") }.isEmpty)

        // Invalid magic throws invalidMagic
        let badMagic = root.appendingPathComponent("bad.bin")
        try Data("NOT_CRAU_AT_ALL_1234567890".utf8).write(to: badMagic)
        do {
            _ = try PayloadParser.inspect(url: badMagic)
            Issue.record("Expected invalidMagic error")
        } catch let error as PayloadError {
            if case .invalidMagic = error {
                // Expected
            } else {
                Issue.record("Unexpected PayloadError: \(error)")
            }
        }
    }

    @Test("ArchiveFormatRegistry detects magic signatures, resolves split volumes, and probes 7zz capabilities")
    func archiveFormatRegistryAndMagic() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let registry = ArchiveFormatRegistry.shared
        #expect(registry.allRegisteredExtensions.count >= 35)
        #expect(registry.isArchiveExtension("iso"))
        #expect(registry.isArchiveExtension("zst"))
        #expect(registry.isArchiveExtension("deb"))
        #expect(registry.isArchiveExtension("epub"))
        #expect(registry.isArchiveExtension("vhd"))
        #expect(registry.isArchiveExtension("cb7"))
        #expect(registry.isBrowseableFileName("book.epub"))
        #expect(registry.isBrowseableFileName("disk.iso"))
        #expect(registry.isBrowseableFileName("comic.cbr"))
        #expect(LightningFileCategory.classify(ext: "iso", isDirectory: false) == .archive)
        #expect(LightningFileCategory.classify(ext: "epub", isDirectory: false) == .archive)
        #expect(LightningFileCategory.classify(ext: "zst", isDirectory: false) == .archive)

        // Magic tests (A1)
        func writeFile(_ name: String, _ bytes: Data) throws -> URL {
            let u = root.appendingPathComponent(name)
            try bytes.write(to: u)
            return u
        }
        #expect(registry.detectMagicFormat(at: try writeFile("m_crau", Data("CrAU\u{0}\u{0}\u{0}\u{2}".utf8)))?.id == "payload")
        #expect(registry.detectMagicFormat(at: try writeFile("m_sqfs", Data("hsqs01234567".utf8)))?.id == "squashfs")
        #expect(registry.detectMagicFormat(at: try writeFile("m_7z", Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00, 0x04])))?.id == "7z")
        #expect(registry.detectMagicFormat(at: try writeFile("m_rar", Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00])))?.id == "rar")

        var tarHeader = Data(count: 512)
        tarHeader.replaceSubrange(257..<262, with: Data("ustar".utf8))
        #expect(registry.detectMagicFormat(at: try writeFile("m_tar", tarHeader))?.id == "tar")

        var extHeader = Data(count: 2048)
        extHeader[1080] = 0x53
        extHeader[1081] = 0xEF
        #expect(registry.detectMagicFormat(at: try writeFile("m_ext", extHeader))?.id == "img")

        // Unknown .bin must NOT be flagged as extractable
        let randomBin = try writeFile("unknown.bin", Data("plain random binary data 12345".utf8))
        #expect(!registry.capability(for: randomBin).canExtract)
        #expect(!registry.capability(for: randomBin).canBrowse)

        // Dynamic 7zz capability probe (C2)
        if ArchiveCompressor.isSevenZipAvailable {
            let tokens = registry.refreshSevenZipCapabilities()
            #expect(tokens.contains("7z"))
            #expect(tokens.contains("iso"))
        }

        // Split-volume resolution (B4)
        let s1 = try writeFile("bundle.7z.001", Data([1]))
        let s3 = try writeFile("bundle.7z.003", Data([3]))
        let split7z = registry.resolveSplitVolume(for: s3)
        #expect(split7z.isSplitVolume)
        #expect(split7z.firstVolumeURL.lastPathComponent == s1.lastPathComponent)
        #expect(split7z.missingVolumeNames == ["bundle.7z.002"])

        let p2 = try writeFile("movie.part2.rar", Data([2]))
        let splitRar = registry.resolveSplitVolume(for: p2)
        #expect(splitRar.isSplitVolume)
        #expect(splitRar.firstVolumeURL.lastPathComponent == "movie.part1.rar")
        #expect(splitRar.missingVolumeNames == ["movie.part1.rar"])

        let r00 = try writeFile("old.r00", Data([0]))
        let splitOld = registry.resolveSplitVolume(for: r00)
        #expect(splitOld.isSplitVolume)
        #expect(splitOld.missingVolumeNames == ["old.rar"])

        let z01 = try writeFile("pack.z01", Data([0]))
        let splitZip = registry.resolveSplitVolume(for: z01)
        #expect(splitZip.isSplitVolume)
        #expect(splitZip.missingVolumeNames == ["pack.zip"])
    }

    @Test("ArchiveBackend browses EPUB, 7z, ISO, encrypted 7z, and decodes GBK ZIP filenames")
    func archiveBackendsAndGBK() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        func run(_ exe: String, _ args: [String], cwd: URL? = nil) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.currentDirectoryURL = cwd
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                throw NSError(domain: "TestCmd", code: Int(p.terminationStatus))
            }
        }

        // 1. Synthetic EPUB (stored mimetype + chapter)
        let epubSrc = root.appendingPathComponent("epub_src", isDirectory: true)
        try FileManager.default.createDirectory(at: epubSrc.appendingPathComponent("OEBPS"), withIntermediateDirectories: true)
        try "application/epub+zip".write(to: epubSrc.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)
        try "<html><body>Chapter 1</body></html>".write(to: epubSrc.appendingPathComponent("OEBPS/ch1.xhtml"), atomically: true, encoding: .utf8)
        let epubURL = root.appendingPathComponent("sample.epub")
        try run("/usr/bin/zip", ["-0", "-X", epubURL.path, "mimetype"], cwd: epubSrc)
        try run("/usr/bin/zip", ["-r", epubURL.path, "OEBPS"], cwd: epubSrc)
        let epubRoot = try ArchiveBackendManager.shared.listDirectory(archiveURL: epubURL, innerPath: "", showHidden: false)
        #expect(epubRoot.contains(where: { $0.name == "mimetype" }))
        #expect(epubRoot.contains(where: { $0.name == "OEBPS" && $0.isDirectory }))
        let mimeData = try ArchiveBackendManager.shared.readEntryData(archiveURL: epubURL, innerPath: "mimetype")
        #expect(String(data: mimeData, encoding: .utf8) == "application/epub+zip")

        // 2. GBK-encoded Chinese filename in ZIP (UTF-8 flag 0x0800 cleared)
        let gbEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        let chineseName = "中文测试.txt"
        let nameBytes = chineseName.data(using: String.Encoding(rawValue: gbEnc))!
        let filePayload = Data("gbk-ok".utf8)
        var zip = Data()
        func appendLE16(_ v: UInt16, to d: inout Data) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func appendLE32(_ v: UInt32, to d: inout Data) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        // Local file header
        appendLE32(0x04034b50, to: &zip); appendLE16(20, to: &zip); appendLE16(0, to: &zip); appendLE16(0, to: &zip)
        appendLE16(0, to: &zip); appendLE16(0, to: &zip); appendLE32(0, to: &zip)
        appendLE32(UInt32(filePayload.count), to: &zip); appendLE32(UInt32(filePayload.count), to: &zip)
        appendLE16(UInt16(nameBytes.count), to: &zip); appendLE16(0, to: &zip)
        zip.append(nameBytes); zip.append(filePayload)
        let cdOffset = UInt32(zip.count)
        // Central directory header
        appendLE32(0x02014b50, to: &zip); appendLE16(20, to: &zip); appendLE16(20, to: &zip); appendLE16(0, to: &zip)
        appendLE16(0, to: &zip); appendLE16(0, to: &zip); appendLE16(0, to: &zip); appendLE32(0, to: &zip)
        appendLE32(UInt32(filePayload.count), to: &zip); appendLE32(UInt32(filePayload.count), to: &zip)
        appendLE16(UInt16(nameBytes.count), to: &zip); appendLE16(0, to: &zip); appendLE16(0, to: &zip)
        appendLE16(0, to: &zip); appendLE16(0, to: &zip); appendLE32(0, to: &zip); appendLE32(0, to: &zip)
        zip.append(nameBytes)
        let cdSize = UInt32(zip.count) - cdOffset
        // EOCD
        appendLE32(0x06054b50, to: &zip); appendLE16(0, to: &zip); appendLE16(0, to: &zip)
        appendLE16(1, to: &zip); appendLE16(1, to: &zip); appendLE32(cdSize, to: &zip); appendLE32(cdOffset, to: &zip)
        appendLE16(0, to: &zip)
        let gbkZip = root.appendingPathComponent("gbk.zip")
        try zip.write(to: gbkZip)
        let gbkEntries = try ZipArchiveReader.shared.readEntries(from: gbkZip, forceGBK: true)
        #expect(gbkEntries.first?.name == chineseName)

        // 3. SevenZipBackend browsing + encrypted 7z + ISO browsing (when 7zz available)
        if ArchiveCompressor.isSevenZipAvailable {
            let srcDir = root.appendingPathComponent("arc_src", isDirectory: true)
            try FileManager.default.createDirectory(at: srcDir.appendingPathComponent("nested"), withIntermediateDirectories: true)
            try "nested hello".write(to: srcDir.appendingPathComponent("nested/note.txt"), atomically: true, encoding: .utf8)

            let sevenZ = root.appendingPathComponent("browse.7z")
            try ArchiveCompressor.compress(sources: [srcDir.appendingPathComponent("nested")], baseDirectory: srcDir, destination: sevenZ, format: .sevenZ, password: nil)
            let top7z = try ArchiveBackendManager.shared.listDirectory(archiveURL: sevenZ, innerPath: "", showHidden: false)
            #expect(top7z.contains(where: { $0.name == "nested" && $0.isDirectory }))
            let nested7z = try ArchiveBackendManager.shared.listDirectory(archiveURL: sevenZ, innerPath: "nested", showHidden: false)
            #expect(nested7z.contains(where: { $0.name == "note.txt" }))
            let noteData = try ArchiveBackendManager.shared.readEntryData(archiveURL: sevenZ, innerPath: "nested/note.txt")
            #expect(String(data: noteData, encoding: .utf8) == "nested hello")

            // Header-encrypted 7z browse requires password, then unlocks cleanly
            let enc7z = root.appendingPathComponent("locked.7z")
            try ArchiveCompressor.compress(sources: [srcDir.appendingPathComponent("nested")], baseDirectory: srcDir, destination: enc7z, format: .sevenZ, password: "Open!7z", encryptHeaders: true)
            do {
                _ = try SevenZipBackend.shared.listDirectory(archiveURL: enc7z, innerPath: "", showHidden: false, password: nil, forceGBK: false)
                Issue.record("Expected passwordRequired")
            } catch ArchiveBackendError.passwordRequired {
                // Expected
            }
            let unlocked = try SevenZipBackend.shared.listDirectory(archiveURL: enc7z, innerPath: "nested", showHidden: false, password: "Open!7z", forceGBK: false)
            #expect(unlocked.contains(where: { $0.name == "note.txt" }))

            // ISO browse without mounting
            let isoURL = root.appendingPathComponent("disc.iso")
            try run("/usr/bin/hdiutil", ["makehybrid", "-iso", "-joliet", "-o", isoURL.path, srcDir.path])
            let isoEntries = try ArchiveBackendManager.shared.listDirectory(archiveURL: isoURL, innerPath: "nested", showHidden: false)
            #expect(isoEntries.contains(where: { $0.name.lowercased() == "note.txt" }))
        }
    }

    @Test("DmgMounter mounts read-only DMG and detaches cleanly")
    func dmgMountAndDetach() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let src = root.appendingPathComponent("dmg_src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try "hello dmg".write(to: src.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)

        let dmgURL = root.appendingPathComponent("probe.dmg")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["create", "-volname", "FiloUnitDMG", "-srcfolder", src.path, "-ov", "-format", "UDZO", dmgURL.path]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)

        let info = try DmgMounter.shared.mount(dmgURL: dmgURL)
        defer { try? DmgMounter.shared.detach(dmgURL: dmgURL) }

        let mountedText = try String(contentsOf: info.mountPoint.appendingPathComponent("readme.txt"), encoding: .utf8)
        #expect(mountedText == "hello dmg")
        #expect(DmgMounter.shared.isMountedByFilo(mountPoint: info.mountPoint) != nil)

        try DmgMounter.shared.detach(dmgURL: dmgURL)
        #expect(DmgMounter.shared.isMountedByFilo(mountPoint: info.mountPoint) == nil)
    }

    @Test("ArchiveExtractor rejects path traversal, absolute paths, symlink escapes, and zip bombs")
    func archiveExtractorSecurityGuards() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let outDir = root.appendingPathComponent("safe_out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        func makeTar(entryName: String, content: Data = Data("evil".utf8), typeFlag: UInt8 = 0x30, linkTarget: String = "") -> Data {
            var header = Data(count: 512)
            let nameData = Data(entryName.utf8.prefix(100))
            header.replaceSubrange(0..<nameData.count, with: nameData)
            let mode = Data("0000644\0".utf8); header.replaceSubrange(100..<108, with: mode)
            let uid = Data("0000000\0".utf8); header.replaceSubrange(108..<116, with: uid)
            let gid = Data("0000000\0".utf8); header.replaceSubrange(116..<124, with: gid)
            let sizeStr = String(format: "%011o\0", typeFlag == 0x32 ? 0 : content.count)
            header.replaceSubrange(124..<136, with: Data(sizeStr.utf8))
            let mtime = Data("00000000000\0".utf8); header.replaceSubrange(136..<148, with: mtime)
            header.replaceSubrange(148..<156, with: Data(repeating: 0x20, count: 8))
            header[156] = typeFlag
            if !linkTarget.isEmpty {
                let linkBytes = Data(linkTarget.utf8.prefix(100))
                header.replaceSubrange(157..<(157 + linkBytes.count), with: linkBytes)
            }
            header.replaceSubrange(257..<263, with: Data("ustar\0".utf8))
            header.replaceSubrange(263..<265, with: Data("00".utf8))
            let sum = header.reduce(0) { $0 + Int($1) }
            let sumStr = String(format: "%06o\0 ", sum)
            header.replaceSubrange(148..<156, with: Data(sumStr.utf8))

            var tar = header
            if typeFlag != 0x32 && !content.isEmpty {
                tar.append(content)
                let rem = content.count % 512
                if rem != 0 { tar.append(Data(count: 512 - rem)) }
            }
            tar.append(Data(count: 1024)) // end-of-archive blocks
            return tar
        }

        // 1. Path traversal `../../etc/passwd`
        let travTar = root.appendingPathComponent("trav.tar")
        try makeTar(entryName: "../../etc/passwd").write(to: travTar)
        do {
            _ = try ArchiveExtractor.extract(archiveURL: travTar, to: outDir, wrapInSubfolder: false)
            Issue.record("Expected unsafeEntryPath for traversal")
        } catch ArchiveExtractError.unsafeEntryPath {
            // Expected
        }

        // 2. Absolute path `/tmp/evil.txt`
        let absTar = root.appendingPathComponent("abs.tar")
        try makeTar(entryName: "/tmp/evil.txt").write(to: absTar)
        do {
            _ = try ArchiveExtractor.extract(archiveURL: absTar, to: outDir, wrapInSubfolder: false)
            Issue.record("Expected unsafeEntryPath for absolute path")
        } catch ArchiveExtractError.unsafeEntryPath {
            // Expected
        }

        // 3. Symlink escape `evil_link -> /etc/hosts`
        let symTar = root.appendingPathComponent("sym.tar")
        try makeTar(entryName: "evil_link", typeFlag: 0x32, linkTarget: "/etc/hosts").write(to: symTar)
        do {
            _ = try ArchiveExtractor.extract(archiveURL: symTar, to: outDir, wrapInSubfolder: false)
            Issue.record("Expected unsafeSymlinkEscape")
        } catch ArchiveExtractError.unsafeSymlinkEscape {
            // Expected
        }

        // 4. Zip bomb (64 MB all zeros compressed to tiny archive, ratio > 1000:1)
        if ArchiveCompressor.isSevenZipAvailable {
            let zeroFile = root.appendingPathComponent("zeros.bin")
            let oneMB = Data(count: 1024 * 1024)
            FileManager.default.createFile(atPath: zeroFile.path, contents: nil)
            let h = try FileHandle(forWritingTo: zeroFile)
            for _ in 0..<64 { try h.write(contentsOf: oneMB) }
            try h.close()

            let bombZip = root.appendingPathComponent("bomb.7z")
            try ArchiveCompressor.compress(sources: [zeroFile], baseDirectory: root, destination: bombZip, format: .sevenZ, level: .ultra, password: nil)
            do {
                _ = try ArchiveExtractor.extract(archiveURL: bombZip, to: outDir, wrapInSubfolder: true)
                Issue.record("Expected zipBombSuspected")
            } catch ArchiveExtractError.zipBombSuspected {
                // Expected
            }
        }
    }
}
