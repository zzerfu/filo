import Foundation

public enum ArchiveFormatCategory: String, Hashable, Sendable {
    case archive
    case diskImage
    case installer
    case stream
    case ebook
    case payload
    case dmg
}

public enum ArchiveEngineKind: String, Hashable, Sendable {
    case nativeZip
    case sevenZip
    case nativeTar
    case dmgMounter
    case payloadParser
}

public struct ArchiveFormatDescriptor: Identifiable, Hashable, Sendable {
    public let id: String
    public let extensions: Set<String>
    public let displayName: String
    public let sfSymbol: String
    public let category: ArchiveFormatCategory
    public let primaryEngine: ArchiveEngineKind
    public let canBrowse: Bool
    public let canExtract: Bool
    public let canCompress: Bool
    public let sevenZipFormatTokens: Set<String>

    public init(
        id: String,
        extensions: Set<String>,
        displayName: String,
        sfSymbol: String,
        category: ArchiveFormatCategory,
        primaryEngine: ArchiveEngineKind,
        canBrowse: Bool,
        canExtract: Bool,
        canCompress: Bool = false,
        sevenZipFormatTokens: Set<String> = []
    ) {
        self.id = id
        self.extensions = extensions
        self.displayName = displayName
        self.sfSymbol = sfSymbol
        self.category = category
        self.primaryEngine = primaryEngine
        self.canBrowse = canBrowse
        self.canExtract = canExtract
        self.canCompress = canCompress
        self.sevenZipFormatTokens = sevenZipFormatTokens
    }

    public var isDiskImage: Bool {
        category == .diskImage
    }

    public var isDmg: Bool {
        category == .dmg
    }

    public var isZipContainer: Bool {
        primaryEngine == .nativeZip
    }

    public var isPayload: Bool {
        category == .payload
    }
}

public struct ArchiveCapability: Sendable {
    public let descriptor: ArchiveFormatDescriptor?
    public let canBrowse: Bool
    public let canExtract: Bool
    public let canCompress: Bool
    public let isDiskImage: Bool
    public let isDmg: Bool
    public let isZipContainer: Bool
    public let isPayload: Bool
    public let displayName: String?
    public let sfSymbol: String?
    public let engineUnavailableReason: String?

    public static let none = ArchiveCapability(
        descriptor: nil,
        canBrowse: false,
        canExtract: false,
        canCompress: false,
        isDiskImage: false,
        isDmg: false,
        isZipContainer: false,
        isPayload: false,
        displayName: nil,
        sfSymbol: nil,
        engineUnavailableReason: nil
    )
}

public struct SplitVolumeResolution: Sendable {
    public let firstVolumeURL: URL
    public let allPresentVolumes: [URL]
    public let missingVolumeNames: [String]
    public let isSplitVolume: Bool

    public var hasMissingVolumes: Bool {
        !missingVolumeNames.isEmpty
    }
}

/// Single source of truth for archive, disk-image, installer, stream, ebook, DMG, and Android payload formats.
/// - Fast path (`descriptor(forFileName:)`, `isArchiveExtension(_:)`, etc.) is O(1) with zero disk I/O.
/// - Full detection (`capability(for:)`, `detectMagicFormat(at:)`) reads only bounded header/offset windows.
/// - Dynamically caches `7zz i` format support keyed by the installed `7zz` version banner.
public final class ArchiveFormatRegistry: @unchecked Sendable {
    public static let shared = ArchiveFormatRegistry()

    public let descriptors: [ArchiveFormatDescriptor]
    public let allRegisteredExtensions: Set<String>
    public let extractableExtensions: Set<String>
    public let browseableExtensions: Set<String>
    public let zipContainerExtensions: Set<String>

    private let singleExtensionMap: [String: ArchiveFormatDescriptor]
    private let compoundSuffixes: [(suffix: String, descriptor: ArchiveFormatDescriptor)]
    private let descriptorByID: [String: ArchiveFormatDescriptor]

    private let lock = NSLock()
    private var cachedSevenZipTokens: Set<String>?
    private var cachedSevenZipBanner: String?
    private let capabilityDefaultsKeyPrefix = "filo.sevenzip.capabilities."

    public init() {
        let all: [ArchiveFormatDescriptor] = [
            // Zip-based containers (fast in-process ZipArchiveReader + 7zz fallback for AES-256)
            ArchiveFormatDescriptor(
                id: "zip",
                extensions: ["zip", "z01"],
                displayName: "ZIP 归档",
                sfSymbol: "doc.zipper",
                category: .archive,
                primaryEngine: .nativeZip,
                canBrowse: true,
                canExtract: true,
                canCompress: true,
                sevenZipFormatTokens: ["zip"]
            ),
            ArchiveFormatDescriptor(
                id: "cbz",
                extensions: ["cbz"],
                displayName: "CBZ 漫画归档",
                sfSymbol: "book.closed",
                category: .ebook,
                primaryEngine: .nativeZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["zip"]
            ),
            ArchiveFormatDescriptor(
                id: "epub",
                extensions: ["epub"],
                displayName: "EPUB 电子书",
                sfSymbol: "book.closed",
                category: .ebook,
                primaryEngine: .nativeZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["zip"]
            ),
            ArchiveFormatDescriptor(
                id: "jar",
                extensions: ["jar", "war", "apk", "ipa", "xpi", "appx"],
                displayName: "Java / 应用归档包",
                sfSymbol: "shippingbox",
                category: .installer,
                primaryEngine: .nativeZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["zip"]
            ),

            // Core archives powered by 7zz / native tar
            ArchiveFormatDescriptor(
                id: "7z",
                extensions: ["7z", "001"],
                displayName: "7-Zip 归档",
                sfSymbol: "doc.zipper",
                category: .archive,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                canCompress: true,
                sevenZipFormatTokens: ["7z", "split"]
            ),
            ArchiveFormatDescriptor(
                id: "rar",
                extensions: ["rar", "r00"],
                displayName: "RAR 归档",
                sfSymbol: "doc.zipper",
                category: .archive,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["rar", "rar5"]
            ),
            ArchiveFormatDescriptor(
                id: "wim",
                extensions: ["wim", "swm", "esd"],
                displayName: "WIM 镜像归档",
                sfSymbol: "opticaldiscdrive",
                category: .archive,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                canCompress: true,
                sevenZipFormatTokens: ["wim"]
            ),
            ArchiveFormatDescriptor(
                id: "tar",
                extensions: ["tar", "ova"],
                displayName: "TAR 归档",
                sfSymbol: "doc.zipper",
                category: .archive,
                primaryEngine: .nativeTar,
                canBrowse: true,
                canExtract: true,
                canCompress: true,
                sevenZipFormatTokens: ["tar"]
            ),
            ArchiveFormatDescriptor(
                id: "tar_gz",
                extensions: ["tar.gz", "tgz", "tpz"],
                displayName: "TAR.GZ 归档",
                sfSymbol: "doc.zipper",
                category: .archive,
                primaryEngine: .nativeTar,
                canBrowse: true,
                canExtract: true,
                canCompress: true,
                sevenZipFormatTokens: ["gzip", "tar"]
            ),
            ArchiveFormatDescriptor(
                id: "tar_xz",
                extensions: ["tar.xz", "txz"],
                displayName: "TAR.XZ 归档",
                sfSymbol: "doc.zipper",
                category: .archive,
                primaryEngine: .nativeTar,
                canBrowse: true,
                canExtract: true,
                canCompress: true,
                sevenZipFormatTokens: ["xz", "tar"]
            ),
            ArchiveFormatDescriptor(
                id: "tar_bz2",
                extensions: ["tar.bz2", "tbz", "tbz2"],
                displayName: "TAR.BZ2 归档",
                sfSymbol: "doc.zipper",
                category: .archive,
                primaryEngine: .nativeTar,
                canBrowse: true,
                canExtract: true,
                canCompress: true,
                sevenZipFormatTokens: ["bzip2", "tar"]
            ),
            ArchiveFormatDescriptor(
                id: "tar_zst",
                extensions: ["tar.zst", "tzst"],
                displayName: "TAR.ZST 归档",
                sfSymbol: "doc.zipper",
                category: .archive,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["zstd", "tar"]
            ),

            // Comics / Ebooks (non-ZIP)
            ArchiveFormatDescriptor(
                id: "cb7",
                extensions: ["cb7"],
                displayName: "CB7 漫画归档",
                sfSymbol: "book.closed",
                category: .ebook,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["7z"]
            ),
            ArchiveFormatDescriptor(
                id: "cbr",
                extensions: ["cbr"],
                displayName: "CBR 漫画归档",
                sfSymbol: "book.closed",
                category: .ebook,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["rar", "rar5"]
            ),
            ArchiveFormatDescriptor(
                id: "cbt",
                extensions: ["cbt"],
                displayName: "CBT 漫画归档",
                sfSymbol: "book.closed",
                category: .ebook,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["tar"]
            ),

            // macOS native DMG (mounted via hdiutil, NOT 7zz)
            ArchiveFormatDescriptor(
                id: "dmg",
                extensions: ["dmg"],
                displayName: "DMG 磁盘映像",
                sfSymbol: "externaldrive",
                category: .dmg,
                primaryEngine: .dmgMounter,
                canBrowse: true,
                canExtract: false
            ),

            // Disk & filesystem images (browsable via 7zz without mounting)
            ArchiveFormatDescriptor(
                id: "iso",
                extensions: ["iso", "udf"],
                displayName: "ISO 光盘镜像",
                sfSymbol: "opticaldisc",
                category: .diskImage,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["iso", "udf"]
            ),
            ArchiveFormatDescriptor(
                id: "img",
                extensions: ["img", "simg", "ext", "ext2", "ext3", "ext4", "fat", "ntfs", "hfs", "hfsx", "apfs"],
                displayName: "磁盘文件系统镜像",
                sfSymbol: "internaldrive",
                category: .diskImage,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["ext", "fat", "ntfs", "hfs", "apfs", "sparse", "iso", "udf", "gpt", "lp"]
            ),
            ArchiveFormatDescriptor(
                id: "squashfs",
                extensions: ["squashfs", "sqfs"],
                displayName: "SquashFS 镜像",
                sfSymbol: "internaldrive",
                category: .diskImage,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["squashfs"]
            ),
            ArchiveFormatDescriptor(
                id: "vm_disk",
                extensions: ["vhd", "vhdx", "avhdx", "vmdk", "qcow2", "qcow", "vdi", "sparseimage"],
                displayName: "虚拟磁盘镜像",
                sfSymbol: "externaldrive",
                category: .diskImage,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["vhd", "vhdx", "vmdk", "qcow", "vdi"]
            ),

            // Installers & package archives
            ArchiveFormatDescriptor(
                id: "deb",
                extensions: ["deb", "udeb", "ar"],
                displayName: "Debian / AR 安装包",
                sfSymbol: "shippingbox",
                category: .installer,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["ar"]
            ),
            ArchiveFormatDescriptor(
                id: "rpm",
                extensions: ["rpm"],
                displayName: "RPM 安装包",
                sfSymbol: "shippingbox",
                category: .installer,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["rpm"]
            ),
            ArchiveFormatDescriptor(
                id: "pkg",
                extensions: ["pkg", "xip", "xar"],
                displayName: "macOS 安装包 / XAR",
                sfSymbol: "shippingbox",
                category: .installer,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["xar"]
            ),
            ArchiveFormatDescriptor(
                id: "msi",
                extensions: ["msi", "msp"],
                displayName: "Windows 安装包 (MSI)",
                sfSymbol: "shippingbox",
                category: .installer,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["compound"]
            ),
            ArchiveFormatDescriptor(
                id: "cab",
                extensions: ["cab"],
                displayName: "CAB 安装归档",
                sfSymbol: "shippingbox",
                category: .installer,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["cab"]
            ),
            ArchiveFormatDescriptor(
                id: "lzh",
                extensions: ["lzh", "lha"],
                displayName: "LZH 归档",
                sfSymbol: "doc.zipper",
                category: .installer,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["lzh"]
            ),
            ArchiveFormatDescriptor(
                id: "arj",
                extensions: ["arj"],
                displayName: "ARJ 归档",
                sfSymbol: "doc.zipper",
                category: .installer,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["arj"]
            ),
            ArchiveFormatDescriptor(
                id: "chm",
                extensions: ["chm"],
                displayName: "CHM 帮助文档包",
                sfSymbol: "doc.text",
                category: .installer,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["chm"]
            ),

            // Compression streams & cpio
            ArchiveFormatDescriptor(
                id: "cpio",
                extensions: ["cpio"],
                displayName: "CPIO 归档",
                sfSymbol: "doc.zipper",
                category: .stream,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["cpio"]
            ),
            ArchiveFormatDescriptor(
                id: "cpio_gz",
                extensions: ["cpio.gz"],
                displayName: "CPIO.GZ 归档",
                sfSymbol: "doc.zipper",
                category: .stream,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["gzip", "cpio"]
            ),
            ArchiveFormatDescriptor(
                id: "cpio_xz",
                extensions: ["cpio.xz"],
                displayName: "CPIO.XZ 归档",
                sfSymbol: "doc.zipper",
                category: .stream,
                primaryEngine: .sevenZip,
                canBrowse: true,
                canExtract: true,
                sevenZipFormatTokens: ["xz", "cpio"]
            ),
            ArchiveFormatDescriptor(
                id: "gz",
                extensions: ["gz"],
                displayName: "GZip 压缩流",
                sfSymbol: "doc.zipper",
                category: .stream,
                primaryEngine: .sevenZip,
                canBrowse: false,
                canExtract: true,
                sevenZipFormatTokens: ["gzip"]
            ),
            ArchiveFormatDescriptor(
                id: "bz2",
                extensions: ["bz2"],
                displayName: "BZip2 压缩流",
                sfSymbol: "doc.zipper",
                category: .stream,
                primaryEngine: .sevenZip,
                canBrowse: false,
                canExtract: true,
                sevenZipFormatTokens: ["bzip2"]
            ),
            ArchiveFormatDescriptor(
                id: "xz",
                extensions: ["xz"],
                displayName: "XZ 压缩流",
                sfSymbol: "doc.zipper",
                category: .stream,
                primaryEngine: .sevenZip,
                canBrowse: false,
                canExtract: true,
                sevenZipFormatTokens: ["xz"]
            ),
            ArchiveFormatDescriptor(
                id: "zst",
                extensions: ["zst"],
                displayName: "Zstandard 压缩流",
                sfSymbol: "doc.zipper",
                category: .stream,
                primaryEngine: .sevenZip,
                canBrowse: false,
                canExtract: true,
                sevenZipFormatTokens: ["zstd"]
            ),
            ArchiveFormatDescriptor(
                id: "lzma",
                extensions: ["lzma"],
                displayName: "LZMA 压缩流",
                sfSymbol: "doc.zipper",
                category: .stream,
                primaryEngine: .sevenZip,
                canBrowse: false,
                canExtract: true,
                sevenZipFormatTokens: ["lzma"]
            ),
            ArchiveFormatDescriptor(
                id: "z_compress",
                extensions: ["z"],
                displayName: "UNIX Compress 压缩流",
                sfSymbol: "doc.zipper",
                category: .stream,
                primaryEngine: .sevenZip,
                canBrowse: false,
                canExtract: true,
                sevenZipFormatTokens: ["z"]
            ),
            ArchiveFormatDescriptor(
                id: "pmd",
                extensions: ["pmd"],
                displayName: "PPMd 压缩流",
                sfSymbol: "doc.zipper",
                category: .stream,
                primaryEngine: .sevenZip,
                canBrowse: false,
                canExtract: true,
                sevenZipFormatTokens: ["ppmd"]
            ),

            // Android OTA Payload (detected via CrAU magic)
            ArchiveFormatDescriptor(
                id: "payload",
                extensions: [],
                displayName: "Android OTA Payload",
                sfSymbol: "cpu",
                category: .payload,
                primaryEngine: .payloadParser,
                canBrowse: false,
                canExtract: false
            )
        ]

        self.descriptors = all
        var extMap: [String: ArchiveFormatDescriptor] = [:]
        var compounds: [(String, ArchiveFormatDescriptor)] = []
        var byID: [String: ArchiveFormatDescriptor] = [:]
        var allExts = Set<String>()
        var extractable = Set<String>()
        var browseable = Set<String>()
        var zipContainers = Set<String>()

        for desc in all {
            byID[desc.id] = desc
            for ext in desc.extensions {
                let lower = ext.lowercased()
                allExts.insert(lower)
                if lower.contains(".") {
                    compounds.append((".\(lower)", desc))
                } else {
                    extMap[lower] = desc
                }
                if desc.canExtract { extractable.insert(lower) }
                if desc.canBrowse { browseable.insert(lower) }
                if desc.isZipContainer { zipContainers.insert(lower) }
            }
        }

        // Longest compound suffix first (e.g. `.cpio.gz` before `.gz`).
        compounds.sort { $0.0.count > $1.0.count }

        self.singleExtensionMap = extMap
        self.compoundSuffixes = compounds
        self.descriptorByID = byID
        self.allRegisteredExtensions = allExts
        self.extractableExtensions = extractable
        self.browseableExtensions = browseable
        self.zipContainerExtensions = zipContainers
    }

    // MARK: - Fast O(1) Extension Lookup (Zero Disk I/O)

    public func descriptor(forID id: String) -> ArchiveFormatDescriptor? {
        descriptorByID[id]
    }

    public func descriptor(forExtension ext: String) -> ArchiveFormatDescriptor? {
        let lower = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !lower.isEmpty else { return nil }
        return singleExtensionMap[lower]
    }

    public func descriptor(forFileName fileName: String) -> ArchiveFormatDescriptor? {
        let lower = fileName.lowercased()
        for (suffix, desc) in compoundSuffixes where lower.hasSuffix(suffix) {
            return desc
        }
        if Self.matchesPartRarPattern(lower) {
            return descriptorByID["rar"]
        }
        if Self.matchesNumericSplitPattern(lower) {
            return descriptorByID["7z"]
        }
        let ext = (lower as NSString).pathExtension
        guard !ext.isEmpty else { return nil }
        return singleExtensionMap[ext]
    }

    public func isArchiveExtension(_ ext: String) -> Bool {
        let lower = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return allRegisteredExtensions.contains(lower)
    }

    public func isArchiveFileName(_ fileName: String) -> Bool {
        descriptor(forFileName: fileName) != nil
    }

    public func isBrowseableExtension(_ ext: String) -> Bool {
        let lower = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return browseableExtensions.contains(lower)
    }

    public func isBrowseableFileName(_ fileName: String) -> Bool {
        descriptor(forFileName: fileName)?.canBrowse ?? false
    }

    public func isExtractableFileName(_ fileName: String) -> Bool {
        descriptor(forFileName: fileName)?.canExtract ?? false
    }

    public func isZipContainerExtension(_ ext: String) -> Bool {
        let lower = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return zipContainerExtensions.contains(lower)
    }

    // MARK: - Bounded Magic-Byte Detection

    /// Probes only bounded header/offset windows (never reads the whole file into memory).
    public func detectMagicFormat(at url: URL) -> ArchiveFormatDescriptor? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
        guard fileSize >= 4 else { return nil }

        guard let head = try? handle.read(upToCount: 512), head.count >= 4 else { return nil }

        // Offset 0 magic signatures
        if head.startsWith([0x43, 0x72, 0x41, 0x55]) { // "CrAU"
            return descriptorByID["payload"]
        }
        if head.startsWith([0x68, 0x73, 0x71, 0x73]) // "hsqs"
            || head.startsWith([0x73, 0x71, 0x73, 0x68]) // "sqsh"
            || head.startsWith([0x73, 0x68, 0x73, 0x71]) // "shsq"
            || head.startsWith([0x71, 0x73, 0x68, 0x73]) { // "qshs"
            return descriptorByID["squashfs"]
        }
        if head.startsWith([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { // 7z
            return descriptorByID["7z"]
        }
        if head.startsWith([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) { // Rar! (v4 & v5)
            return descriptorByID["rar"]
        }
        if head.startsWith([0x50, 0x4B, 0x03, 0x04])
            || head.startsWith([0x50, 0x4B, 0x05, 0x06])
            || head.startsWith([0x50, 0x4B, 0x07, 0x08]) {
            return descriptorByID["zip"]
        }
        if head.startsWith([0x1F, 0x8B, 0x08]) {
            return descriptorByID["gz"]
        }
        if head.startsWith([0x42, 0x5A, 0x68]) {
            return descriptorByID["bz2"]
        }
        if head.startsWith([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) {
            return descriptorByID["xz"]
        }
        if head.startsWith([0x28, 0xB5, 0x2F, 0xFD]) {
            return descriptorByID["zst"]
        }
        if head.startsWith([0x4D, 0x53, 0x43, 0x46]) { // MSCF
            return descriptorByID["cab"]
        }
        if head.startsWith([0x78, 0x61, 0x72, 0x21]) { // xar!
            return descriptorByID["pkg"]
        }
        if head.startsWith([0x21, 0x3C, 0x61, 0x72, 0x63, 0x68, 0x3E, 0x0A]) { // !<arch>\n
            return descriptorByID["deb"]
        }
        if head.startsWith([0xED, 0xAB, 0xEE, 0xDB]) {
            return descriptorByID["rpm"]
        }
        if head.startsWith([0x49, 0x54, 0x53, 0x46]) { // ITSF
            return descriptorByID["chm"]
        }
        if head.startsWith([0x4D, 0x53, 0x57, 0x49, 0x4D, 0x00]) { // MSWIM
            return descriptorByID["wim"]
        }
        if head.startsWith([0x4B, 0x44, 0x4D, 0x56]) // KDMV (VMDK)
            || head.startsWith([0x51, 0x46, 0x49, 0xFB]) // QCOW2
            || head.startsWith([0x63, 0x6F, 0x6E, 0x65, 0x63, 0x74, 0x69, 0x78]) // conectix (VHD)
            || head.startsWith([0x76, 0x68, 0x64, 0x78, 0x66, 0x69, 0x6C, 0x65]) { // vhdxfile
            return descriptorByID["vm_disk"]
        }
        if head.startsWith([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) {
            return descriptorByID["msi"]
        }
        if head.startsWith([0x30, 0x37, 0x30, 0x37, 0x30]) { // 07070 (cpio)
            return descriptorByID["cpio"]
        }
        if head.count >= 6, head.matches([0x2D, 0x6C, 0x68], at: 2) { // -lh (lzh)
            return descriptorByID["lzh"]
        }
        if head.startsWith([0x3A, 0xFF, 0x26, 0xED]) { // Android sparse image (.simg/.img)
            return descriptorByID["img"]
        }
        if head.count >= 11, head.matches([0x4E, 0x54, 0x46, 0x53, 0x20, 0x20, 0x20, 0x20], at: 3) {
            return descriptorByID["img"]
        }
        if head.count >= 36, head.matches([0x4E, 0x58, 0x53, 0x42], at: 32) { // APFS NXSB
            return descriptorByID["img"]
        }
        if head.count >= 262, head.matches([0x75, 0x73, 0x74, 0x61, 0x72], at: 257) { // ustar@257
            return descriptorByID["tar"]
        }
        if head.count >= 68, head.matches([0x7F, 0x10, 0xDA, 0xBE], at: 64) { // VDI
            return descriptorByID["vm_disk"]
        }
        if head.count >= 512, head.matches([0x55, 0xAA], at: 510) { // FAT / MBR boot signature
            return descriptorByID["img"]
        }

        // Targeted offset windows (only a few bytes each)
        if fileSize >= 520, let slice = Self.readBytes(from: handle, offset: 512, count: 8),
           slice.startsWith([0x45, 0x46, 0x49, 0x20, 0x50, 0x41, 0x52, 0x54]) { // EFI PART
            return descriptorByID["img"]
        }
        if fileSize >= 1030, let slice = Self.readBytes(from: handle, offset: 1024, count: 4),
           slice.startsWith([0x48, 0x2B]) || slice.startsWith([0x48, 0x58]) || slice.startsWith([0x42, 0x44]) {
            return descriptorByID["img"]
        }
        if fileSize >= 1082, let slice = Self.readBytes(from: handle, offset: 1080, count: 2),
           slice.startsWith([0x53, 0xEF]) { // ext2/3/4 superblock magic at 1080
            return descriptorByID["img"]
        }
        if fileSize >= 32775, let slice = Self.readBytes(from: handle, offset: 32768, count: 7) {
            if slice.matches([0x43, 0x44, 0x30, 0x30, 0x31], at: 1)
                || slice.startsWith([0x00, 0x42, 0x45, 0x41, 0x30, 0x31]) {
                return descriptorByID["iso"]
            }
        }
        if fileSize >= 512, let tail = Self.readBytes(from: handle, offset: fileSize - 512, count: 4),
           tail.startsWith([0x6B, 0x6F, 0x6C, 0x79]) { // koly (DMG UDIF trailer)
            return descriptorByID["dmg"]
        }

        return nil
    }

    /// Dual extension + bounded magic check with dynamic 7zz engine capability validation.
    public func capability(for url: URL) -> ArchiveCapability {
        let cleanURL = url.standardizedFileURL
        let extDesc = descriptor(forFileName: cleanURL.lastPathComponent)
        let ext = cleanURL.pathExtension.lowercased()

        // Prefer magic detection when extension is unknown, generic (`.bin`), or matches CrAU payload.
        let resolved: ArchiveFormatDescriptor?
        if let extDesc {
            resolved = extDesc
        } else if ext.isEmpty || ext == "bin" || ext == "dat" || ext == "image" {
            resolved = detectMagicFormat(at: cleanURL)
        } else {
            resolved = nil
        }

        // Special-case `payload.bin` / CrAU magic inside any extensionless or `.bin` file
        guard let desc = resolved else {
            return .none
        }

        var unavailableReason: String?
        if desc.primaryEngine == .sevenZip && !desc.sevenZipFormatTokens.isEmpty {
            let tokens = supportedSevenZipTokens
            if tokens.isEmpty {
                unavailableReason = "未检测到内置 7-Zip（7zz），无法打开 \(desc.displayName)"
            } else if desc.sevenZipFormatTokens.isDisjoint(with: tokens) {
                unavailableReason = "当前 7-Zip 版本暂不支持 \(desc.displayName)，可能需要升级 7zz"
            }
        }

        return ArchiveCapability(
            descriptor: desc,
            canBrowse: desc.canBrowse && unavailableReason == nil,
            canExtract: desc.canExtract && unavailableReason == nil,
            canCompress: desc.canCompress,
            isDiskImage: desc.isDiskImage,
            isDmg: desc.isDmg,
            isZipContainer: desc.isZipContainer,
            isPayload: desc.isPayload,
            displayName: desc.displayName,
            sfSymbol: desc.sfSymbol,
            engineUnavailableReason: unavailableReason
        )
    }

    // MARK: - Dynamic `7zz i` Capability Probe (C2)

    public var supportedSevenZipTokens: Set<String> {
        lock.lock()
        if let cached = cachedSevenZipTokens {
            lock.unlock()
            return cached
        }
        lock.unlock()
        return refreshSevenZipCapabilities()
    }

    public var detectedSevenZipBanner: String? {
        lock.lock()
        defer { lock.unlock() }
        return cachedSevenZipBanner
    }

    @discardableResult
    public func refreshSevenZipCapabilities() -> Set<String> {
        guard let sevenZip = ArchiveCompressor.sevenZipExecutableURL() else {
            lock.lock()
            cachedSevenZipTokens = []
            cachedSevenZipBanner = nil
            lock.unlock()
            return []
        }

        let proc = Process()
        proc.executableURL = sevenZip
        proc.arguments = ["i"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()

        guard (try? proc.run()) != nil else {
            return []
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return [] }

        let text = String(decoding: data, as: UTF8.self)
        let banner = Self.parseSevenZipBanner(from: text) ?? "unknown"
        let cacheKey = capabilityDefaultsKeyPrefix + banner

        let tokens: Set<String>
        if let saved = UserDefaults.standard.array(forKey: cacheKey) as? [String], !saved.isEmpty {
            tokens = Set(saved)
        } else {
            tokens = Self.parseSevenZipFormats(from: text)
            if !tokens.isEmpty {
                UserDefaults.standard.set(Array(tokens).sorted(), forKey: cacheKey)
            }
        }

        lock.lock()
        cachedSevenZipBanner = banner
        cachedSevenZipTokens = tokens
        lock.unlock()
        return tokens
    }

    private static func parseSevenZipBanner(from output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("7-Zip") {
                return line.split(separator: ":").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? line
            }
        }
        return nil
    }

    private static func parseSevenZipFormats(from output: String) -> Set<String> {
        var tokens = Set<String>()
        var inFormats = false
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed == "Formats:" {
                inFormats = true
                continue
            }
            guard inFormats else { continue }
            if trimmed.isEmpty || trimmed == "Codecs:" || trimmed == "Hashers:" {
                if trimmed == "Codecs:" || trimmed == "Hashers:" { break }
                continue
            }
            let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            // Line format: `<flags>  <FormatName>  <ext1> <ext2> ...`
            if parts.count >= 2 {
                tokens.insert(parts[1].lowercased())
            }
        }
        return tokens
    }

    // MARK: - Split-Volume Resolution (B4)

    public func resolveSplitVolume(for url: URL) -> SplitVolumeResolution {
        let clean = url.standardizedFileURL
        let dir = clean.deletingLastPathComponent()
        let name = clean.lastPathComponent
        let lower = name.lowercased()
        let fm = FileManager.default

        // 1. Numeric split: `<base>.001`, `<base>.002`, ... (e.g. `archive.7z.001`)
        if let regex = try? NSRegularExpression(pattern: #"^(.+)\.(\d{3})$"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
           let baseRange = Range(match.range(at: 1), in: name),
           let numRange = Range(match.range(at: 2), in: name),
           let currentNum = Int(name[numRange]), currentNum >= 1 {
            let base = String(name[baseRange])
            let firstURL = dir.appendingPathComponent("\(base).001")
            let siblings = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            var found: [Int: URL] = [:]
            for s in siblings {
                let sLower = s.lowercased()
                let prefix = base.lowercased() + "."
                if sLower.hasPrefix(prefix), s.count == base.count + 4 {
                    let suffix = String(s.dropFirst(prefix.count))
                    if let idx = Int(suffix), idx >= 1 {
                        found[idx] = dir.appendingPathComponent(s)
                    }
                }
            }
            if found.count > 1 || currentNum > 1 {
                let maxIdx = found.keys.max() ?? currentNum
                var missing: [String] = []
                for i in 1...maxIdx where found[i] == nil {
                    missing.append(String(format: "%@.%03d", base, i))
                }
                let present = found.keys.sorted().compactMap { found[$0] }
                return SplitVolumeResolution(
                    firstVolumeURL: found[1] ?? firstURL,
                    allPresentVolumes: present,
                    missingVolumeNames: missing,
                    isSplitVolume: true
                )
            }
        }

        // 2. RAR partN: `<base>.part1.rar`, `<base>.part01.rar`, ...
        if let regex = try? NSRegularExpression(pattern: #"^(.+)\.part(\d+)\.rar$"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
           let baseRange = Range(match.range(at: 1), in: name),
           let numRange = Range(match.range(at: 2), in: name),
           let currentNum = Int(name[numRange]), currentNum >= 1 {
            let base = String(name[baseRange])
            let width = name[numRange].count
            let siblings = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            var found: [Int: URL] = [:]
            for s in siblings {
                if let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                   let bR = Range(m.range(at: 1), in: s),
                   let nR = Range(m.range(at: 2), in: s),
                   s[bR].lowercased() == base.lowercased(),
                   let idx = Int(s[nR]), idx >= 1 {
                    found[idx] = dir.appendingPathComponent(s)
                }
            }
            let firstExpectedName = "\(base).part\(String(format: "%0*d", width, 1)).rar"
            let maxIdx = found.keys.max() ?? currentNum
            var missing: [String] = []
            for i in 1...maxIdx where found[i] == nil {
                missing.append("\(base).part\(String(format: "%0*d", width, i)).rar")
            }
            return SplitVolumeResolution(
                firstVolumeURL: found[1] ?? dir.appendingPathComponent(firstExpectedName),
                allPresentVolumes: found.keys.sorted().compactMap { found[$0] },
                missingVolumeNames: missing,
                isSplitVolume: true
            )
        }

        // 3. Old-style RAR split: `<base>.rar` + `<base>.r00`, `<base>.r01`, ...
        if lower.hasSuffix(".rar") || Self.matchesSuffixPattern(lower, pattern: #"\.r\d{2}$"#) {
            let base = (name as NSString).deletingPathExtension
            let rarURL = dir.appendingPathComponent("\(base).rar")
            let siblings = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            var parts: [Int: URL] = [:]
            for s in siblings {
                let sLower = s.lowercased()
                let prefix = base.lowercased() + ".r"
                if sLower.hasPrefix(prefix), s.count == base.count + 4 {
                    let tail = String(s.dropFirst(prefix.count))
                    if let idx = Int(tail) {
                        parts[idx] = dir.appendingPathComponent(s)
                    }
                }
            }
            if !parts.isEmpty || !lower.hasSuffix(".rar") {
                var missing: [String] = []
                if !fm.fileExists(atPath: rarURL.path) {
                    missing.append("\(base).rar")
                }
                if let maxIdx = parts.keys.max() {
                    for i in 0...maxIdx where parts[i] == nil {
                        missing.append(String(format: "%@.r%02d", base, i))
                    }
                }
                var present: [URL] = []
                if fm.fileExists(atPath: rarURL.path) { present.append(rarURL) }
                present.append(contentsOf: parts.keys.sorted().compactMap { parts[$0] })
                return SplitVolumeResolution(
                    firstVolumeURL: rarURL,
                    allPresentVolumes: present,
                    missingVolumeNames: missing,
                    isSplitVolume: true
                )
            }
        }

        // 4. ZIP split: `<base>.zip` + `<base>.z01`, `<base>.z02`, ...
        if lower.hasSuffix(".zip") || Self.matchesSuffixPattern(lower, pattern: #"\.z\d{2}$"#) {
            let base = (name as NSString).deletingPathExtension
            let zipURL = dir.appendingPathComponent("\(base).zip")
            let siblings = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            var parts: [Int: URL] = [:]
            for s in siblings {
                let sLower = s.lowercased()
                let prefix = base.lowercased() + ".z"
                if sLower.hasPrefix(prefix), s.count == base.count + 4 {
                    let tail = String(s.dropFirst(prefix.count))
                    if let idx = Int(tail), idx >= 1 {
                        parts[idx] = dir.appendingPathComponent(s)
                    }
                }
            }
            if !parts.isEmpty || !lower.hasSuffix(".zip") {
                var missing: [String] = []
                if !fm.fileExists(atPath: zipURL.path) {
                    missing.append("\(base).zip")
                }
                if let maxIdx = parts.keys.max() {
                    for i in 1...maxIdx where parts[i] == nil {
                        missing.append(String(format: "%@.z%02d", base, i))
                    }
                }
                var present = parts.keys.sorted().compactMap { parts[$0] }
                if fm.fileExists(atPath: zipURL.path) { present.append(zipURL) }
                return SplitVolumeResolution(
                    firstVolumeURL: zipURL,
                    allPresentVolumes: present,
                    missingVolumeNames: missing,
                    isSplitVolume: true
                )
            }
        }

        return SplitVolumeResolution(
            firstVolumeURL: clean,
            allPresentVolumes: [clean],
            missingVolumeNames: [],
            isSplitVolume: false
        )
    }

    // MARK: - Helpers

    private static func readBytes(from handle: FileHandle, offset: UInt64, count: Int) -> Data? {
        do {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else { return nil }
            return data
        } catch {
            return nil
        }
    }

    private static func matchesSuffixPattern(_ text: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return false
        }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func matchesPartRarPattern(_ lowerName: String) -> Bool {
        matchesSuffixPattern(lowerName, pattern: #"\.part\d+\.rar$"#)
    }

    private static func matchesNumericSplitPattern(_ lowerName: String) -> Bool {
        matchesSuffixPattern(lowerName, pattern: #"\.\d{3}$"#)
    }
}

private extension Data {
    func startsWith(_ bytes: [UInt8]) -> Bool {
        matches(bytes, at: 0)
    }

    func matches(_ bytes: [UInt8], at offset: Int) -> Bool {
        guard offset >= 0, offset + bytes.count <= count else { return false }
        let start = startIndex + offset
        for i in 0..<bytes.count where self[start + i] != bytes[i] {
            return false
        }
        return true
    }
}
