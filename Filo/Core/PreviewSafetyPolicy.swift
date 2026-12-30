import Darwin
import Foundation
import UniformTypeIdentifiers

/// Guards all image decoders, QuickLook previews, thumbnail generators, and auto-archive browsers
/// against huge files, virtual disk images, and non-camera `.raw` dumps (e.g. OrbStack `data.img.raw`)
/// that would otherwise make `ImageIO` / `RawCamera` / `QuickLook` exhaust unified memory and stall macOS.
public enum PreviewSafetyPolicy {
    public static let maxImageDecodeBytes: Int64 = 80 * 1024 * 1024          // 80 MB
    public static let maxInlineSearchImageBytes: Int64 = 20 * 1024 * 1024    // 20 MB
    public static let maxPDFPreviewBytes: Int64 = 200 * 1024 * 1024          // 200 MB
    public static let maxThumbnailFileBytes: Int64 = 256 * 1024 * 1024       // 256 MB
    public static let maxQuickLookOpaqueBytes: Int64 = 512 * 1024 * 1024     // 512 MB
    public static let maxAutoBrowseDiskImageBytes: Int64 = 512 * 1024 * 1024  // 512 MB

    /// Compound suffixes that always identify virtual/raw disk images even when their final extension is `.raw`.
    private static let compoundDiskImageSuffixes: [String] = [
        ".img.raw", ".disk.raw", ".vm.raw", ".fs.raw", ".drive.raw", ".vol.raw", ".ext4.raw", ".apfs.raw"
    ]

    /// Extensions representing disk images, VM volumes, firmware blobs, or raw memory dumps that should never
    /// be passed to `NSImage`, `QLPreviewView`, `QLPreviewPanel`, or `QLThumbnailGenerator`.
    private static let unsafeBinaryOrDiskExtensions: Set<String> = [
        "img", "simg", "iso", "udf", "dmg", "cdr", "toast", "ndif",
        "vmdk", "qcow", "qcow2", "vhd", "vhdx", "avhdx", "vdi",
        "sparseimage", "sparsebundle", "ova", "ovf",
        "ext", "ext2", "ext3", "ext4", "fat", "ntfs", "hfs", "hfsx", "apfs",
        "squashfs", "sqfs", "dd", "bin", "rom", "ipsw", "pkg", "xip",
        "vmem", "vmsn", "nvram", "swap", "swapfile", "hiberfil", "pagefile"
    ]

    /// Returns true if the filename or size indicates a virtual disk image, VM blob, or unsafe raw binary.
    public static func isDiskOrRawImageFile(
        fileName: String,
        fileSize: Int64?,
        url: URL? = nil
    ) -> Bool {
        let lower = fileName.lowercased()
        for suffix in compoundDiskImageSuffixes where lower.hasSuffix(suffix) {
            return true
        }
        let ext = (lower as NSString).pathExtension
        if unsafeBinaryOrDiskExtensions.contains(ext) {
            return true
        }
        if ext == "raw" {
            // macOS maps `.raw` to `com.panasonic.raw-image` (conforms to `.image`).
            // Only treat `.raw` as a camera photo if it is small AND actually starts with camera RAW magic bytes.
            if let fileSize, fileSize > maxImageDecodeBytes {
                return true
            }
            if let url {
                return !hasCameraRawMagic(at: url)
            }
            return true
        }
        return false
    }

    /// Reads at most 12 header bytes to distinguish genuine camera RAW files (TIFF/EXIF/RW2/RAF/ORF)
    /// from arbitrary `.raw` virtual disk or firmware images.
    public static func hasCameraRawMagic(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 12), header.count >= 4 else { return false }
        let b = [UInt8](header)
        // Little-endian TIFF (II*\0), Big-endian TIFF (MM\0*), Panasonic RW2 (IIU\0), Olympus ORF (IIRO / IIRS)
        if b[0] == 0x49 && b[1] == 0x49 && ((b[2] == 0x2A && b[3] == 0x00) || (b[2] == 0x55 && b[3] == 0x00) || (b[2] == 0x52 && (b[3] == 0x4F || b[3] == 0x53))) {
            return true
        }
        if b[0] == 0x4D && b[1] == 0x4D && b[2] == 0x00 && b[3] == 0x2A {
            return true
        }
        // Fujifilm RAF ("FUJIFILM")
        if b.count >= 8 && b[0] == 0x46 && b[1] == 0x55 && b[2] == 0x4A && b[3] == 0x49
            && b[4] == 0x46 && b[5] == 0x49 && b[6] == 0x4C && b[7] == 0x4D {
            return true
        }
        return false
    }

    /// Returns whether it is safe to decode `url` directly with `NSImage` / `CGImageSource`.
    public static func canDecodeAsImage(
        url: URL?,
        fileName: String,
        fileSize: Int64?,
        contentType: UTType?,
        maxBytes: Int64 = maxImageDecodeBytes
    ) -> Bool {
        let effectiveSize = resolvedLogicalSize(provided: fileSize, url: url)
        if let effectiveSize, effectiveSize > maxBytes {
            return false
        }
        if isDiskOrRawImageFile(fileName: fileName, fileSize: effectiveSize, url: url) {
            return false
        }
        if let contentType {
            return contentType.conforms(to: .image)
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, let ut = UTType(filenameExtension: ext) else { return false }
        return ut.conforms(to: .image)
    }

    public static func canDecodeAsImage(for item: FileItem, maxBytes: Int64 = maxImageDecodeBytes) -> Bool {
        guard !item.isDirectory else { return false }
        return canDecodeAsImage(
            url: item.url,
            fileName: item.name,
            fileSize: item.fileSize,
            contentType: item.contentType,
            maxBytes: maxBytes
        )
    }

    public static func canLoadPDF(fileSize: Int64?, url: URL? = nil, maxBytes: Int64 = maxPDFPreviewBytes) -> Bool {
        if let effectiveSize = resolvedLogicalSize(provided: fileSize, url: url), effectiveSize > maxBytes {
            return false
        }
        return true
    }

    /// Returns whether it is safe to request a system `QLThumbnailGenerator` thumbnail for this file.
    public static func canGenerateThumbnail(
        url: URL?,
        fileName: String,
        fileSize: Int64?,
        contentType: UTType?
    ) -> Bool {
        let effectiveSize = resolvedLogicalSize(provided: fileSize, url: url)
        if isDiskOrRawImageFile(fileName: fileName, fileSize: effectiveSize, url: url) {
            return false
        }
        let isMedia = isStreamingMedia(contentType: contentType)
        if let effectiveSize {
            if contentType?.conforms(to: .image) == true && effectiveSize > maxImageDecodeBytes {
                return false
            }
            if contentType?.conforms(to: .pdf) == true && effectiveSize > maxPDFPreviewBytes {
                return false
            }
            if !isMedia && effectiveSize > maxThumbnailFileBytes {
                return false
            }
        }
        return true
    }

    public static func canGenerateThumbnail(for item: FileItem) -> Bool {
        guard !item.isDirectory else { return false }
        return canGenerateThumbnail(
            url: item.url,
            fileName: item.name,
            fileSize: item.fileSize,
            contentType: item.contentType
        )
    }

    /// Returns whether it is safe to hand a file to macOS `QLPreviewView` or `QLPreviewPanel`.
    public static func canUseQuickLook(
        url: URL?,
        fileName: String,
        fileSize: Int64?,
        contentType: UTType?
    ) -> Bool {
        let effectiveSize = resolvedLogicalSize(provided: fileSize, url: url)
        if isDiskOrRawImageFile(fileName: fileName, fileSize: effectiveSize, url: url) {
            return false
        }
        let isMedia = isStreamingMedia(contentType: contentType)
        if let effectiveSize {
            if contentType?.conforms(to: .image) == true && effectiveSize > maxImageDecodeBytes {
                return false
            }
            if contentType?.conforms(to: .pdf) == true && effectiveSize > maxPDFPreviewBytes {
                return false
            }
            if !isMedia && effectiveSize > maxQuickLookOpaqueBytes {
                return false
            }
        }
        return true
    }

    public static func canUseQuickLook(for item: FileItem) -> Bool {
        guard !item.isDirectory else { return true }
        return canUseQuickLook(
            url: item.url,
            fileName: item.name,
            fileSize: item.fileSize,
            contentType: item.contentType
        )
    }

    /// Avoids automatically spawning `7zz l` when the user single-clicks a large or non-filesystem disk image
    /// (such as a 1 GB OrbStack `swap.img` Linux swapfile) in the inspector.
    public static func canAutoBrowseArchive(for item: FileItem) -> Bool {
        guard item.isBrowseableArchive, !item.isDmg else { return false }
        let effectiveSize = resolvedLogicalSize(provided: item.fileSize, url: item.url)
        if item.isDiskImage {
            if let effectiveSize, effectiveSize >= maxAutoBrowseDiskImageBytes {
                return false
            }
            if let url = item.url, ArchiveFormatRegistry.shared.detectMagicFormat(at: url) == nil {
                return false
            }
        }
        return true
    }

    /// Returns a clear user-facing explanation when previewing a file is skipped for system stability.
    public static func blockedPreviewMessage(for item: FileItem) -> String {
        let effectiveSize = resolvedLogicalSize(provided: item.fileSize, url: item.url)
        let sizePart = effectiveSize.map { "（\(FileFormatting.formatSize($0))）" } ?? ""
        if isDiskOrRawImageFile(fileName: item.name, fileSize: effectiveSize, url: item.url) {
            return "「\(item.displayName)」为磁盘/原始镜像文件\(sizePart)，已跳过自动预览以避免内存占用过高导致系统卡顿"
        }
        return "「\(item.displayName)」体积过大\(sizePart)，已跳过自动解码预览以保持系统流畅"
    }

    /// Pure `lstat(2)` metadata readout (zero file bytes read) returning `(allocatedBytes, logicalBytes)`.
    public static func allocatedAndLogicalSize(for url: URL) -> (allocated: Int64, logical: Int64)? {
        var st = stat()
        guard lstat(url.standardizedFileURL.path, &st) == 0 else { return nil }
        let logical = Int64(max(0, st.st_size))
        let blockBytes = Int64(max(0, st.st_blocks)) * 512
        let isDataless = (st.st_flags & 0x4000_0000) != 0
        let allocated: Int64 = isDataless ? 0 : (blockBytes > 0 ? blockBytes : logical)
        return (allocated, logical)
    }

    private static func resolvedLogicalSize(provided: Int64?, url: URL?) -> Int64? {
        if let provided { return provided }
        guard let url else { return nil }
        return allocatedAndLogicalSize(for: url)?.logical
    }

    private static func isStreamingMedia(contentType: UTType?) -> Bool {
        guard let contentType else { return false }
        return contentType.conforms(to: .audiovisualContent)
            || contentType.conforms(to: .movie)
            || contentType.conforms(to: .video)
            || contentType.conforms(to: .audio)
    }
}
