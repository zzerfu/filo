import AppKit
import Foundation

/// The built-in Finder icon-view layout stored inside a mounted DMG volume
/// (root `.DS_Store`: `icvp` icon-view plist, `bwsp` window plist, per-file `Iloc`).
/// Used to present installer-style DMG windows (background art + positioned icons).
public struct DmgVolumeLayout: Sendable {
    public struct BackgroundColor: Sendable {
        public let red: Double
        public let green: Double
        public let blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    public let volumeRoot: URL
    /// Natural content size of the styled window (from `bwsp` WindowBounds, or icon extents).
    public let canvasSize: CGSize
    public let iconSize: CGFloat
    public let textSize: CGFloat
    public let labelOnBottom: Bool
    public let backgroundImageURL: URL?
    public let backgroundColor: BackgroundColor?
    /// Icon center per filename (centerX, centerY in top-left origin, matching Finder .DS_Store Iloc).
    public let iconPositions: [String: CGPoint]

    public init(
        volumeRoot: URL,
        canvasSize: CGSize,
        iconSize: CGFloat,
        textSize: CGFloat,
        labelOnBottom: Bool,
        backgroundImageURL: URL?,
        backgroundColor: BackgroundColor?,
        iconPositions: [String: CGPoint]
    ) {
        self.volumeRoot = volumeRoot
        self.canvasSize = canvasSize
        self.iconSize = iconSize
        self.textSize = textSize
        self.labelOnBottom = labelOnBottom
        self.backgroundImageURL = backgroundImageURL
        self.backgroundColor = backgroundColor
        self.iconPositions = iconPositions
    }

    /// Returns nil when the volume has no usable icon-view styling (plain DMG → normal browser).
    public static func read(volumeRoot: URL) -> DmgVolumeLayout? {
        let root = volumeRoot.standardizedFileURL
        guard let records = try? DSStoreReader.read(url: root.appendingPathComponent(".DS_Store")) else {
            return nil
        }

        var rootRecords: [String: DSStoreReader.Value] = [:]
        var positions: [String: CGPoint] = [:]
        for record in records {
            if record.filename == "." {
                rootRecords[record.key] = record.value
            }
            if record.key == "Iloc", case .blob(let data) = record.value, data.count >= 8 {
                let bytes = [UInt8](data)
                let x = be32(bytes, 0)
                let y = be32(bytes, 4)
                // 0xFFFFFFFF marks "not positioned".
                guard x != UInt32.max, y != UInt32.max, x < 20_000, y < 20_000 else { continue }
                guard !record.filename.hasPrefix("."), record.filename != "." else { continue }
                positions[record.filename] = CGPoint(x: CGFloat(x), y: CGFloat(y))
            }
        }

        // Only icon view carries a meaningful installer layout.
        if case .typeCode(let style)? = rootRecords["vstl"], style != "icnv" {
            return nil
        }

        var iconSize: CGFloat = 96
        var textSize: CGFloat = 12
        var labelOnBottom = true
        var backgroundType = 0
        var backgroundColor: BackgroundColor?
        var backgroundAlias: Data?

        if case .blob(let data)? = rootRecords["icvp"],
           let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] {
            if let size = (plist["iconSize"] as? NSNumber)?.doubleValue, size >= 16 {
                iconSize = min(max(CGFloat(size), 32), 256)
            }
            if let size = (plist["textSize"] as? NSNumber)?.doubleValue, size > 0 {
                textSize = min(max(CGFloat(size), 9), 18)
            }
            if let bottom = plist["labelOnBottom"] as? Bool {
                labelOnBottom = bottom
            }
            backgroundType = (plist["backgroundType"] as? NSNumber)?.intValue ?? 0
            if backgroundType == 1 {
                backgroundColor = BackgroundColor(
                    red: (plist["backgroundColorRed"] as? NSNumber)?.doubleValue ?? 1,
                    green: (plist["backgroundColorGreen"] as? NSNumber)?.doubleValue ?? 1,
                    blue: (plist["backgroundColorBlue"] as? NSNumber)?.doubleValue ?? 1
                )
            }
            if let alias = plist["backgroundImageAlias"] as? Data, !alias.isEmpty {
                backgroundAlias = alias
            }
        }

        // Legacy solid background color: "." `BKGD` = "ClrB" + 3 big-endian UInt16 RGB components.
        if backgroundColor == nil,
           case .blob(let bkgd)? = rootRecords["BKGD"],
           bkgd.count >= 10,
           String(decoding: bkgd.prefix(4), as: UTF8.self) == "ClrB" {
            let bytes = [UInt8](bkgd)
            let r = Double(be16(bytes, 4)) / 65535.0
            let g = Double(be16(bytes, 6)) / 65535.0
            let b = Double(be16(bytes, 8)) / 65535.0
            backgroundColor = BackgroundColor(red: r, green: g, blue: b)
        }

        // Legacy background: "." `pict` alias record, advertised by `BKGD` = PctB.
        if backgroundAlias == nil, case .blob(let data)? = rootRecords["pict"], !data.isEmpty {
            backgroundAlias = data
            if backgroundType == 0 { backgroundType = 2 }
        }

        var backgroundURL: URL?
        if backgroundType == 2, let alias = backgroundAlias {
            backgroundURL = resolveBackground(aliasData: alias, volumeRoot: root)
                ?? scanBackgroundFolder(volumeRoot: root)
        }

        guard !positions.isEmpty || backgroundURL != nil else { return nil }

        // Window size from `bwsp` WindowBounds "{{x, y}, {w, h}}".
        var windowSize: CGSize?
        if case .blob(let data)? = rootRecords["bwsp"],
           let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
           let boundsString = plist["WindowBounds"] as? String {
            let rect = NSRectFromString(boundsString)
            if rect.width >= 200, rect.height >= 150, rect.width <= 4000, rect.height <= 4000 {
                windowSize = rect.size
            }
        }

        if let bgURL = backgroundURL,
           let imageSize = NSImage(contentsOf: bgURL)?.size,
           imageSize.width >= 200,
           imageSize.height >= 150 {
            if let currentWindow = windowSize {
                // Finder stores WindowBounds including the titlebar height (~22-44pt).
                let widthClose = abs(imageSize.width - currentWindow.width) <= 4
                let titlebarDelta = currentWindow.height - imageSize.height
                if widthClose && titlebarDelta >= 0 && titlebarDelta <= 44 {
                    windowSize = imageSize
                }
            } else {
                windowSize = imageSize
            }
        }

        let itemHalfW = max(iconSize + 36, 100) / 2
        let labelH = ceil(textSize * 1.35) * 2 + 16
        var extentW: CGFloat = 0
        var extentH: CGFloat = 0
        for point in positions.values {
            extentW = max(extentW, point.x + itemHalfW + 12)
            extentH = max(extentH, point.y + iconSize / 2 + labelH)
        }
        let canvas = CGSize(
            width: max(windowSize?.width ?? 0, extentW, 420),
            height: max(windowSize?.height ?? 0, extentH, 300)
        )

        return DmgVolumeLayout(
            volumeRoot: root,
            canvasSize: canvas,
            iconSize: iconSize,
            textSize: textSize,
            labelOnBottom: labelOnBottom,
            backgroundImageURL: backgroundURL,
            backgroundColor: backgroundColor,
            iconPositions: positions
        )
    }

    // MARK: - Background resolution

    /// Resolves a modern macOS bookmark ("book") or legacy Carbon Alias Record v2 to the
    /// background artwork without calling deprecated Carbon Alias Manager APIs.
    /// DMG paths recorded against the authoring machine's mount point are remapped onto `volumeRoot`.
    private static func resolveBackground(aliasData: Data, volumeRoot: URL) -> URL? {
        if aliasData.count >= 4, String(decoding: aliasData.prefix(4), as: UTF8.self) == "book" {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: aliasData,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), let usable = usableBackground(url, volumeRoot: volumeRoot) {
                return usable
            }
        }

        let fm = FileManager.default
        for relativePath in parseCarbonAliasRelativePaths(aliasData) {
            let candidate = volumeRoot.appendingPathComponent(relativePath).standardizedFileURL
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    /// Extracts candidate volume-relative paths from a Carbon Alias Record v2 blob.
    private static func parseCarbonAliasRelativePaths(_ data: Data) -> [String] {
        let bytes = [UInt8](data)
        guard bytes.count >= 150, be16(bytes, 6) == 2 else { return [] }

        var candidates: [String] = []
        var pos = 150
        while pos + 4 <= bytes.count {
            let tag = be16(bytes, pos)
            let len = Int(be16(bytes, pos + 2))
            pos += 4
            if tag == 0xFFFF { break }
            guard len >= 0, pos + len <= bytes.count else { break }
            let slice = bytes[pos ..< pos + len]

            switch tag {
            case 0x0012: // UTF-8 POSIX path relative to volume root
                let raw = String(decoding: slice, as: UTF8.self)
                let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/\0"))
                if !trimmed.isEmpty {
                    candidates.append(trimmed)
                }
            case 0x0002: // Carbon colon-separated path ("VolName:.background:bg.png")
                let raw = String(data: Data(slice), encoding: .macOSRoman) ?? String(decoding: slice, as: UTF8.self)
                let parts = raw.split(separator: ":").map(String.init)
                if parts.count >= 2 {
                    let rel = parts.dropFirst().joined(separator: "/").trimmingCharacters(in: CharacterSet(charactersIn: "/\0"))
                    if !rel.isEmpty {
                        candidates.append(rel)
                    }
                }
            case 0x000E: // UTF-16BE filename with 2-byte character count prefix
                if len >= 2 {
                    let charCount = Int(be16(bytes, pos))
                    let byteCount = charCount * 2
                    if byteCount > 0, 2 + byteCount <= len,
                       let name = String(data: Data(bytes[pos + 2 ..< pos + 2 + byteCount]), encoding: .utf16BigEndian),
                       !name.isEmpty {
                        candidates.append(".background/\(name)")
                        candidates.append(name)
                    }
                }
            default:
                break
            }

            pos += len + (len & 1) // TLV payloads are padded to even length.
        }

        // Fixed header offset 50: Pascal filename (1-byte length <= 63).
        let pascalLen = Int(bytes[50])
        if pascalLen > 0, pascalLen <= 63, 51 + pascalLen <= bytes.count {
            let name = String(decoding: bytes[51 ..< 51 + pascalLen], as: UTF8.self)
            if !name.isEmpty {
                candidates.append(".background/\(name)")
                candidates.append(name)
            }
        }

        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    private static func usableBackground(_ url: URL, volumeRoot: URL) -> URL? {
        let fm = FileManager.default
        let clean = url.standardizedFileURL
        if fm.fileExists(atPath: clean.path) { return clean }
        // Remap /Volumes/<other-name>/sub/path → <current mount>/sub/path.
        let components = clean.pathComponents
        if components.count >= 4, components[0] == "/", components[1] == "Volumes" {
            let relative = components.dropFirst(3).joined(separator: "/")
            let remapped = volumeRoot.appendingPathComponent(relative).standardizedFileURL
            if fm.fileExists(atPath: remapped.path) { return remapped }
        }
        return nil
    }

    /// Convention fallback: most installer DMGs keep art in a hidden `.background` folder.
    private static func scanBackgroundFolder(volumeRoot: URL) -> URL? {
        let fm = FileManager.default
        let imageExtensions: Set<String> = ["png", "tiff", "tif", "jpg", "jpeg", "gif", "heic"]
        for folderName in [".background", "background", ".bg"] {
            let folder = volumeRoot.appendingPathComponent(folderName)
            guard let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: []) else {
                continue
            }
            let images = children
                .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            if let first = images.first { return first }
        }
        return nil
    }

    private static func be16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func be32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }
}