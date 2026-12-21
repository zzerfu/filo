import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import FiloCore
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import Vision

enum ImageToolTab: String, CaseIterable, Identifiable {
    case transform = "裁切与旋转"
    case convert = "转换与压缩"
    case watermark = "水印"
    case annotate = "马赛克与贴纸"
    case privacyBG = "去背景 / 去定位"
    case toPDF = "生成 PDF"

    var id: String { rawValue }
}

enum ImageExportFormat: String, CaseIterable, Identifiable {
    case jpeg = "JPEG"
    case png = "PNG"
    case heic = "HEIC"
    case tiff = "TIFF"

    var id: String { rawValue }

    var utType: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }
}

enum ImageCropPreset: String, CaseIterable, Identifiable {
    case none = "原图不裁切"
    case square = "1:1 正方形"
    case ratio4x3 = "4:3"
    case ratio16x9 = "16:9"
    case ratio3x4 = "3:4 竖版"

    var id: String { rawValue }

    var aspectRatio: CGFloat? {
        switch self {
        case .none: return nil
        case .square: return 1.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio16x9: return 16.0 / 9.0
        case .ratio3x4: return 3.0 / 4.0
        }
    }
}

struct MosaicRect: Identifiable {
    let id = UUID()
    /// Normalized coordinates (0...1) in top-left image space
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat
}

struct ImageSticker: Identifiable {
    let id = UUID()
    var emoji: String
    /// Normalized center (0...1) in top-left image space
    var x: CGFloat
    var y: CGFloat
    var sizeRatio: CGFloat
}

struct ImageToolsSheet: View {
    let urls: [URL]
    let onCompleted: (String) -> Void
    let onClose: () -> Void

    @State private var activeTab: ImageToolTab = .transform
    @State private var rotationDegrees: Int = 0
    @State private var flipH = false
    @State private var flipV = false
    @State private var cropPreset: ImageCropPreset = .none

    @State private var exportFormat: ImageExportFormat = .jpeg
    @State private var quality: Double = 0.85
    @State private var scalePercent: Double = 100

    @State private var watermarkText: String = "Filo"
    @State private var watermarkOpacity: Double = 0.45
    @State private var watermarkFontSize: Double = 36
    @State private var watermarkTiled: Bool = false

    @State private var mosaicRects: [MosaicRect] = []
    @State private var stickers: [ImageSticker] = []
    @State private var selectedStickerEmoji: String = "⭐️"
    @State private var annotateModeIsMosaic: Bool = true
    @State private var mosaicBlockScale: Double = 24

    @State private var removeBackground = false
    @State private var stripGPS = true

    @State private var previewImage: NSImage?
    @State private var isProcessing = false
    @State private var statusText: String?

    private let stickerChoices = ["⭐️", "🔥", "✅", "❤️", "📌", "🔒", "🎉", "😎", "💡", "🏷️"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("图片工具箱（已选 \(urls.count) 张）", systemImage: "photo.on.rectangle.angled")
                    .font(.headline)
                Spacer()
                Picker("", selection: $activeTab) {
                    ForEach(ImageToolTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 520)
            }
            .padding(14)

            Divider()

            HSplitView {
                // Left Live Preview Canvas
                VStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(0.05))

                        if let previewImage {
                            GeometryReader { geo in
                                let fitted = fittedRect(imageSize: previewImage.size, in: geo.size)
                                ZStack(alignment: .topLeading) {
                                    Image(nsImage: previewImage)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: fitted.width, height: fitted.height)
                                        .position(x: fitted.midX, y: fitted.midY)

                                    if activeTab == .annotate {
                                        Color.clear
                                            .frame(width: fitted.width, height: fitted.height)
                                            .contentShape(Rectangle())
                                            .position(x: fitted.midX, y: fitted.midY)
                                            .gesture(
                                                DragGesture(minimumDistance: 0)
                                                    .onEnded { value in
                                                        let nx = (value.location.x) / max(1, fitted.width)
                                                        let ny = (value.location.y) / max(1, fitted.height)
                                                        if annotateModeIsMosaic {
                                                            let sx = min(value.startLocation.x, value.location.x) / max(1, fitted.width)
                                                            let sy = min(value.startLocation.y, value.location.y) / max(1, fitted.height)
                                                            let w = max(0.08, abs(value.location.x - value.startLocation.x) / max(1, fitted.width))
                                                            let h = max(0.08, abs(value.location.y - value.startLocation.y) / max(1, fitted.height))
                                                            mosaicRects.append(MosaicRect(x: max(0, sx), y: max(0, sy), width: min(1 - sx, w), height: min(1 - sy, h)))
                                                        } else {
                                                            stickers.append(ImageSticker(emoji: selectedStickerEmoji, x: min(max(0.05, nx), 0.95), y: min(max(0.05, ny), 0.95), sizeRatio: 0.14))
                                                        }
                                                        refreshPreview()
                                                    }
                                            )
                                    }
                                }
                            }
                            .padding(12)
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if let first = urls.first {
                        Text(activeTab == .annotate
                             ? (annotateModeIsMosaic ? "在预览图上拖框添加马赛克区域" : "点击预览图放置贴纸「\(selectedStickerEmoji)」")
                             : "预览首张：\(first.lastPathComponent)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .frame(minWidth: 380)

                // Right Controls
                Form {
                    controlsForActiveTab
                }
                .formStyle(.grouped)
                .frame(minWidth: 300, idealWidth: 320, maxWidth: 360)
            }

            Divider()

            HStack {
                if isProcessing {
                    ProgressView().controlSize(.small)
                }
                if let statusText {
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消", action: onClose)
                    .filoGlassButton()
                Button(primaryActionTitle) {
                    runExport()
                }
                .disabled(isProcessing || urls.isEmpty)
                .keyboardShortcut(.defaultAction)
                .filoGlassButton(prominent: true)
            }
            .padding(12)
        }
        .frame(width: 820, height: 560)
        .onAppear { refreshPreview() }
        .onChange(of: rotationDegrees) { _, _ in refreshPreview() }
        .onChange(of: flipH) { _, _ in refreshPreview() }
        .onChange(of: flipV) { _, _ in refreshPreview() }
        .onChange(of: cropPreset) { _, _ in refreshPreview() }
        .onChange(of: watermarkText) { _, _ in refreshPreview() }
        .onChange(of: watermarkOpacity) { _, _ in refreshPreview() }
        .onChange(of: watermarkFontSize) { _, _ in refreshPreview() }
        .onChange(of: watermarkTiled) { _, _ in refreshPreview() }
        .onChange(of: removeBackground) { _, _ in refreshPreview() }
        .onChange(of: mosaicBlockScale) { _, _ in refreshPreview() }
    }

    private var primaryActionTitle: String {
        switch activeTab {
        case .toPDF: return "合并导出为 PDF…"
        case .privacyBG: return removeBackground ? "导出处理结果…" : "清除定位并导出…"
        default: return urls.count == 1 ? "保存处理后的图片…" : "批量导出到文件夹…"
        }
    }

    @ViewBuilder
    private var controlsForActiveTab: some View {
        switch activeTab {
        case .transform:
            Section("旋转与翻转") {
                HStack(spacing: 8) {
                    Button("左转 90°") { rotationDegrees = (rotationDegrees + 270) % 360 }
                    Button("右转 90°") { rotationDegrees = (rotationDegrees + 90) % 360 }
                    Button("重置") {
                        rotationDegrees = 0; flipH = false; flipV = false; cropPreset = .none
                    }
                }
                Toggle("水平翻转", isOn: $flipH)
                Toggle("垂直翻转", isOn: $flipV)
            }
            Section("居中裁切比例") {
                Picker("裁切比例", selection: $cropPreset) {
                    ForEach(ImageCropPreset.allCases) { p in Text(p.rawValue).tag(p) }
                }
            }

        case .convert:
            Section("导出格式与压缩") {
                Picker("输出格式", selection: $exportFormat) {
                    ForEach(ImageExportFormat.allCases) { fmt in Text(fmt.rawValue).tag(fmt) }
                }
                if exportFormat == .jpeg || exportFormat == .heic {
                    Slider(value: $quality, in: 0.2...1.0, step: 0.05) {
                        Text("质量 \(Int(quality * 100))%")
                    }
                }
                Slider(value: $scalePercent, in: 10...100, step: 5) {
                    Text("尺寸缩放 \(Int(scalePercent))%")
                }
            }

        case .watermark:
            Section("文字水印") {
                TextField("水印文字", text: $watermarkText)
                Slider(value: $watermarkFontSize, in: 14...96, step: 2) {
                    Text("字号 \(Int(watermarkFontSize))")
                }
                Slider(value: $watermarkOpacity, in: 0.1...1.0, step: 0.05) {
                    Text("透明度 \(Int(watermarkOpacity * 100))%")
                }
                Toggle("全图平铺水印", isOn: $watermarkTiled)
            }

        case .annotate:
            Section("标注工具") {
                Picker("模式", selection: $annotateModeIsMosaic) {
                    Text("马赛克打码").tag(true)
                    Text("贴纸").tag(false)
                }
                .pickerStyle(.segmented)

                if annotateModeIsMosaic {
                    Slider(value: $mosaicBlockScale, in: 8...60, step: 2) {
                        Text("马赛克颗粒 \(Int(mosaicBlockScale))")
                    }
                    Text("已添加 \(mosaicRects.count) 处马赛克（在左侧图上拖框添加）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 6) {
                        ForEach(stickerChoices, id: \.self) { emoji in
                            Button(emoji) { selectedStickerEmoji = emoji }
                                .font(.title3)
                                .buttonStyle(.plain)
                                .padding(4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(selectedStickerEmoji == emoji ? Color.accentColor.opacity(0.22) : Color.clear)
                                )
                        }
                    }
                    Text("已添加 \(stickers.count) 枚贴纸（点击左侧预览图放置）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button("清空马赛克与贴纸") {
                    mosaicRects.removeAll()
                    stickers.removeAll()
                    refreshPreview()
                }
                .disabled(mosaicRects.isEmpty && stickers.isEmpty)
            }

        case .privacyBG:
            Section("智能抠图（本机 Vision）") {
                Toggle("移除图片背景（输出透明 PNG）", isOn: $removeBackground)
                Text("基于 macOS 原生 Vision 前景掩码引擎，全本机处理不联网。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("隐私清理") {
                Toggle("移除 GPS 位置与拍摄 EXIF 数据", isOn: $stripGPS)
            }

        case .toPDF:
            Section("多图合成 PDF") {
                Text("将选中的 \(urls.count) 张图片按当前顺序合并为一份 PDF 文档。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(urls, id: \.self) { u in
                    Text("• \(u.lastPathComponent)")
                        .font(.caption)
                        .lineLimit(1)
                }
            }
        }
    }

    private func fittedRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0 && imageSize.height > 0 else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
    }

    private func refreshPreview() {
        guard let first = urls.first else { return }
        let params = currentParams
        Task.detached(priority: .userInitiated) {
            let processed = ImageProcessor.processImage(url: first, params: params, maxPreviewDimension: 960)
            await MainActor.run {
                self.previewImage = processed.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            }
        }
    }

    private var currentParams: ImageProcessParams {
        ImageProcessParams(
            rotationDegrees: rotationDegrees,
            flipH: flipH,
            flipV: flipV,
            cropAspect: cropPreset.aspectRatio,
            scalePercent: scalePercent / 100.0,
            watermarkText: activeTab == .watermark ? watermarkText : "",
            watermarkFontSize: CGFloat(watermarkFontSize),
            watermarkOpacity: CGFloat(watermarkOpacity),
            watermarkTiled: watermarkTiled,
            mosaicRects: mosaicRects,
            mosaicScale: CGFloat(mosaicBlockScale),
            stickers: stickers,
            removeBackground: removeBackground,
            stripGPS: stripGPS,
            format: removeBackground ? .png : exportFormat,
            quality: quality
        )
    }

    private func runExport() {
        if activeTab == .toPDF {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "合并图片.pdf"
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            isProcessing = true
            let sourceURLs = urls
            Task.detached(priority: .userInitiated) {
                let doc = PDFDocument()
                for (idx, u) in sourceURLs.enumerated() {
                    if let img = NSImage(contentsOf: u), let page = PDFPage(image: img) {
                        doc.insert(page, at: idx)
                    }
                }
                let ok = doc.write(to: dest)
                await MainActor.run {
                    isProcessing = false
                    if ok {
                        onCompleted("已生成 PDF：\(dest.lastPathComponent)")
                        onClose()
                    } else {
                        statusText = "生成 PDF 失败"
                    }
                }
            }
            return
        }

        let params = currentParams
        if urls.count == 1, let src = urls.first {
            let panel = NSSavePanel()
            let stem = (src.lastPathComponent as NSString).deletingPathExtension
            panel.nameFieldStringValue = "\(stem)_filo.\(params.format.fileExtension)"
            panel.allowedContentTypes = [params.format.utType]
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            isProcessing = true
            Task.detached(priority: .userInitiated) {
                let ok = ImageProcessor.exportImage(from: src, to: dest, params: params)
                await MainActor.run {
                    isProcessing = false
                    if ok {
                        onCompleted("已导出图片：\(dest.lastPathComponent)")
                        onClose()
                    } else {
                        statusText = "导出失败"
                    }
                }
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "导出到此文件夹"
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            isProcessing = true
            let sourceURLs = urls
            Task.detached(priority: .userInitiated) {
                var count = 0
                for src in sourceURLs {
                    let stem = (src.lastPathComponent as NSString).deletingPathExtension
                    let dest = FileOperations.uniqueURL(
                        in: dir,
                        preferredName: "\(stem)_filo.\(params.format.fileExtension)",
                        isCopy: false
                    )
                    if ImageProcessor.exportImage(from: src, to: dest, params: params) {
                        count += 1
                    }
                }
                let exportedCount = count
                await MainActor.run {
                    isProcessing = false
                    onCompleted("已批量导出 \(exportedCount) 张图片")
                    onClose()
                }
            }
        }
    }
}

private struct ImageProcessParams {
    let rotationDegrees: Int
    let flipH: Bool
    let flipV: Bool
    let cropAspect: CGFloat?
    let scalePercent: Double
    let watermarkText: String
    let watermarkFontSize: CGFloat
    let watermarkOpacity: CGFloat
    let watermarkTiled: Bool
    let mosaicRects: [MosaicRect]
    let mosaicScale: CGFloat
    let stickers: [ImageSticker]
    let removeBackground: Bool
    let stripGPS: Bool
    let format: ImageExportFormat
    let quality: Double
}

private enum ImageProcessor {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    static func processImage(url: URL, params: ImageProcessParams, maxPreviewDimension: CGFloat? = nil) -> CGImage? {
        guard var ciImage = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }

        // Optional background removal using macOS 14+ Vision Foreground Instance Mask
        if params.removeBackground {
            if let masked = removeForegroundBackground(from: ciImage) {
                ciImage = masked
            }
        }

        // Transform: flip & rotate
        if params.flipH {
            ciImage = ciImage.oriented(.upMirrored)
        }
        if params.flipV {
            ciImage = ciImage.oriented(.downMirrored)
        }
        switch params.rotationDegrees % 360 {
        case 90: ciImage = ciImage.oriented(.right)
        case 180: ciImage = ciImage.oriented(.down)
        case 270: ciImage = ciImage.oriented(.left)
        default: break
        }
        ciImage = ciImage.transformed(by: CGAffineTransform(translationX: -ciImage.extent.origin.x, y: -ciImage.extent.origin.y))

        // Center crop
        if let aspect = params.cropAspect {
            let ext = ciImage.extent
            let current = ext.width / max(1, ext.height)
            let cropRect: CGRect
            if current > aspect {
                let targetW = ext.height * aspect
                cropRect = CGRect(x: ext.midX - targetW / 2, y: ext.minY, width: targetW, height: ext.height)
            } else {
                let targetH = ext.width / aspect
                cropRect = CGRect(x: ext.minX, y: ext.midY - targetH / 2, width: ext.width, height: targetH)
            }
            ciImage = ciImage.cropped(to: cropRect)
                .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))
        }

        // Scale
        var factor = CGFloat(params.scalePercent)
        if let maxDim = maxPreviewDimension {
            let longest = max(ciImage.extent.width, ciImage.extent.height)
            if longest > maxDim {
                factor = min(factor, maxDim / longest)
            }
        }
        if factor < 0.999 {
            ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        }

        // Mosaic regions via CIPixellate compositing
        if !params.mosaicRects.isEmpty {
            let ext = ciImage.extent
            let pixFilter = CIFilter.pixellate()
            pixFilter.inputImage = ciImage
            pixFilter.scale = Float(max(4, params.mosaicScale * factor))
            if let pixellated = pixFilter.outputImage?.cropped(to: ext) {
                for rect in params.mosaicRects {
                    let ciRect = CGRect(
                        x: ext.minX + rect.x * ext.width,
                        y: ext.maxY - (rect.y + rect.height) * ext.height,
                        width: rect.width * ext.width,
                        height: rect.height * ext.height
                    )
                    let patch = pixellated.cropped(to: ciRect)
                    ciImage = patch.composited(over: ciImage)
                }
            }
        }

        guard let baseCG = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return nil }

        // Watermark or stickers via CoreGraphics/AppKit overlay
        if params.watermarkText.trimmingCharacters(in: .whitespaces).isEmpty && params.stickers.isEmpty {
            return baseCG
        }
        return drawOverlays(on: baseCG, params: params) ?? baseCG
    }

    static func exportImage(from src: URL, to dest: URL, params: ImageProcessParams) -> Bool {
        guard let cgImage = processImage(url: src, params: params, maxPreviewDimension: nil) else {
            return false
        }
        guard let destination = CGImageDestinationCreateWithURL(
            dest as CFURL,
            params.format.utType.identifier as CFString,
            1,
            nil
        ) else {
            return false
        }
        var props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: params.quality
        ]
        if params.stripGPS {
            props[kCGImagePropertyGPSDictionary] = kCFNull
            props[kCGImagePropertyExifDictionary] = kCFNull
        }
        CGImageDestinationAddImage(destination, cgImage, props as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    private static func removeForegroundBackground(from image: CIImage) -> CIImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first else { return nil }
            let maskBuffer = try observation.generateScaledMaskForImage(
                forInstances: observation.allInstances,
                from: handler
            )
            let maskCI = CIImage(cvPixelBuffer: maskBuffer)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = image
            blend.backgroundImage = CIImage.empty()
            blend.maskImage = maskCI
            return blend.outputImage?.cropped(to: image.extent)
        } catch {
            return nil
        }
    }

    private static func drawOverlays(on base: CGImage, params: ImageProcessParams) -> CGImage? {
        let width = base.width
        let height = base.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))

        let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics

        // Draw stickers
        for sticker in params.stickers {
            let fontSize = max(18, min(CGFloat(width), CGFloat(height)) * sticker.sizeRatio)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize)]
            let nsStr = sticker.emoji as NSString
            let sz = nsStr.size(withAttributes: attrs)
            let px = sticker.x * CGFloat(width) - sz.width / 2
            let py = (1.0 - sticker.y) * CGFloat(height) - sz.height / 2
            nsStr.draw(at: NSPoint(x: px, y: py), withAttributes: attrs)
        }

        // Draw watermark
        let wm = params.watermarkText.trimmingCharacters(in: .whitespaces)
        if !wm.isEmpty {
            let scaledFont = max(12, params.watermarkFontSize * CGFloat(width) / 800.0)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35 * params.watermarkOpacity)
            shadow.shadowBlurRadius = 4
            shadow.shadowOffset = NSSize(width: 1, height: -1)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: scaledFont, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(params.watermarkOpacity),
                .shadow: shadow
            ]
            let nsStr = wm as NSString
            let sz = nsStr.size(withAttributes: attrs)

            if params.watermarkTiled {
                let stepX = max(sz.width + 80, CGFloat(width) / 3.2)
                let stepY = max(sz.height + 70, CGFloat(height) / 3.2)
                var y: CGFloat = 24
                while y < CGFloat(height) {
                    var x: CGFloat = 24
                    while x < CGFloat(width) {
                        nsStr.draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
                        x += stepX
                    }
                    y += stepY
                }
            } else {
                nsStr.draw(
                    at: NSPoint(x: CGFloat(width) - sz.width - 24, y: 20),
                    withAttributes: attrs
                )
            }
        }

        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}
