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
        #expect(parsed.minBytes == 2 * 1024 * 1024)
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
}
