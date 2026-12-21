import Foundation

public enum FinderFavoritesImporter {
    /// Imports macOS Finder sidebar favorites (from LSSharedFileList .sfl3/.sfl2 when readable,
    /// with graceful fallback to standard user Finder favorite folders).
    public static func discoverFinderFavorites() -> [URL] {
        var discovered: [URL] = []
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        let sflBase = home.appendingPathComponent("Library/Application Support/com.apple.sharedfilelist")
        let candidates = [
            sflBase.appendingPathComponent("com.apple.LSSharedFileList.FavoriteItems.sfl3"),
            sflBase.appendingPathComponent("com.apple.LSSharedFileList.FavoriteItems.sfl2")
        ]

        for sflURL in candidates where fm.isReadableFile(atPath: sflURL.path) {
            if let data = try? Data(contentsOf: sflURL),
               let plist = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: [NSDictionary.self, NSArray.self, NSData.self, NSString.self, NSNumber.self, NSURL.self], from: data) as? [String: Any],
               let items = plist["items"] as? [[String: Any]] {
                for entry in items {
                    if let bookmarkData = entry["Bookmark"] as? Data {
                        var isStale = false
                        if let resolved = try? URL(
                            resolvingBookmarkData: bookmarkData,
                            options: [.withoutUI, .withoutMounting],
                            relativeTo: nil,
                            bookmarkDataIsStale: &isStale
                        ) {
                            let clean = resolved.standardizedFileURL
                            var isDir: ObjCBool = false
                            if fm.fileExists(atPath: clean.path, isDirectory: &isDir), isDir.boolValue {
                                if !discovered.contains(where: { $0.path == clean.path }) {
                                    discovered.append(clean)
                                }
                            }
                        }
                    }
                }
            }
            if !discovered.isEmpty { break }
        }

        // Fallback to standard macOS Finder favorites if sfl is restricted by TCC/sandbox
        if discovered.isEmpty {
            let defaults = [
                home.appendingPathComponent("Desktop"),
                home.appendingPathComponent("Downloads"),
                home.appendingPathComponent("Documents"),
                home.appendingPathComponent("Pictures"),
                home.appendingPathComponent("Movies"),
                home.appendingPathComponent("Music"),
                URL(fileURLWithPath: "/Applications")
            ]
            for url in defaults where fm.fileExists(atPath: url.path) {
                discovered.append(url.standardizedFileURL)
            }
        }

        return discovered
    }
}
