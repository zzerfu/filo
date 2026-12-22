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
}
