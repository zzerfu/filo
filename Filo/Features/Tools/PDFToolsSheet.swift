import AppKit
import FiloCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum PDFToolMode: String, CaseIterable, Identifiable {
    case merge = "合并"
    case split = "拆分"
    case extract = "提取页面"
    case rotate = "旋转"
    case compress = "压缩"
    case exportImages = "导出图片"

    var id: String { rawValue }
}

struct PDFToolsSheet: View {
    @State var pdfURLs: [URL]
    let onCompleted: (String) -> Void
    let onClose: () -> Void

    @State private var mode: PDFToolMode
    @State private var pageRangeText: String = "1-3"
    @State private var splitEveryPage: Bool = false
    @State private var rotateAngle: Int = 90
    @State private var compressDPI: Double = 120
    @State private var compressQuality: Double = 0.65
    @State private var exportDPI: Double = 150
    @State private var exportAsPNG: Bool = true
    @State private var isProcessing = false
    @State private var statusMessage: String?

    init(urls: [URL], onCompleted: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self._pdfURLs = State(initialValue: urls)
        self._mode = State(initialValue: urls.count > 1 ? .merge : .split)
        self.onCompleted = onCompleted
        self.onClose = onClose
    }

    private var primaryPageCount: Int {
        guard let first = pdfURLs.first, let doc = PDFDocument(url: first) else { return 0 }
        return doc.pageCount
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("PDF 工具箱（已选 \(pdfURLs.count) 份）", systemImage: "doc.richtext")
                    .font(.headline)
                Spacer()
                Picker("", selection: $mode) {
                    ForEach(PDFToolMode.allCases) { m in Text(m.rawValue).tag(m) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 440)
            }
            .padding(14)

            Divider()

            Form {
                Section("目标文件") {
                    ForEach(Array(pdfURLs.enumerated()), id: \.element) { idx, url in
                        HStack {
                            Image(systemName: "doc.fill")
                                .foregroundStyle(.red)
                            Text("\(idx + 1). \(url.lastPathComponent)")
                                .lineLimit(1)
                            Spacer()
                            if let count = PDFDocument(url: url)?.pageCount {
                                Text("\(count) 页")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if mode == .merge && pdfURLs.count > 1 {
                                Button {
                                    if idx > 0 { pdfURLs.swapAt(idx, idx - 1) }
                                } label: { Image(systemName: "chevron.up") }
                                .buttonStyle(.plain)
                                .disabled(idx == 0)
                                Button {
                                    if idx < pdfURLs.count - 1 { pdfURLs.swapAt(idx, idx + 1) }
                                } label: { Image(systemName: "chevron.down") }
                                .buttonStyle(.plain)
                                .disabled(idx == pdfURLs.count - 1)
                            }
                        }
                    }

                    Button("添加更多 PDF 文件…", systemImage: "plus") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.pdf]
                        panel.allowsMultipleSelection = true
                        if panel.runModal() == .OK {
                            for u in panel.urls where !pdfURLs.contains(u) {
                                pdfURLs.append(u)
                            }
                        }
                    }
                }

                switch mode {
                case .merge:
                    Section("合并设置") {
                        Text("将上述 \(pdfURLs.count) 份 PDF 按列表顺序合并为一个新文件。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                case .split:
                    Section("拆分设置（共 \(primaryPageCount) 页）") {
                        Toggle("每页拆分为独立 PDF", isOn: $splitEveryPage)
                        if !splitEveryPage {
                            TextField("页码范围（如：1-3, 5, 7-9）", text: $pageRangeText)
                        }
                    }

                case .extract:
                    Section("提取页面（共 \(primaryPageCount) 页）") {
                        TextField("要提取的页码（如：1, 3-5, 8）", text: $pageRangeText)
                    }

                case .rotate:
                    Section("旋转页面（共 \(primaryPageCount) 页）") {
                        Picker("旋转角度", selection: $rotateAngle) {
                            Text("顺时针 90°").tag(90)
                            Text("旋转 180°").tag(180)
                            Text("逆时针 90°").tag(270)
                        }
                        .pickerStyle(.segmented)
                        TextField("页码范围（留空则旋转全部页面）", text: $pageRangeText)
                    }

                case .compress:
                    Section("压缩参数") {
                        Slider(value: $compressDPI, in: 72...200, step: 12) {
                            Text("目标分辨率 \(Int(compressDPI)) DPI")
                        }
                        Slider(value: $compressQuality, in: 0.3...0.9, step: 0.05) {
                            Text("图像压缩质量 \(Int(compressQuality * 100))%")
                        }
                        Text("通过重采样页面降低嵌入图像体积，适合扫描件或大图 PDF。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                case .exportImages:
                    Section("导出页面为图片（共 \(primaryPageCount) 页）") {
                        Picker("格式", selection: $exportAsPNG) {
                            Text("PNG").tag(true)
                            Text("JPEG").tag(false)
                        }
                        .pickerStyle(.segmented)
                        Slider(value: $exportDPI, in: 72...300, step: 18) {
                            Text("清晰度 \(Int(exportDPI)) DPI")
                        }
                        TextField("页码范围（留空则导出全部）", text: $pageRangeText)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if isProcessing { ProgressView().controlSize(.small) }
                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消", action: onClose)
                    .filoGlassButton()
                Button("执行\(mode.rawValue)…") {
                    execute()
                }
                .disabled(isProcessing || pdfURLs.isEmpty)
                .keyboardShortcut(.defaultAction)
                .filoGlassButton(prominent: true)
            }
            .padding(12)
        }
        .frame(width: 680, height: 470)
        .onAppear {
            if primaryPageCount > 0 {
                pageRangeText = "1-\(min(primaryPageCount, 3))"
            }
        }
    }

    private func execute() {
        switch mode {
        case .merge:
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "合并文档.pdf"
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            let sources = pdfURLs
            runAsync {
                let output = PDFDocument()
                var insertIdx = 0
                for src in sources {
                    guard let doc = PDFDocument(url: src) else { continue }
                    for i in 0..<doc.pageCount {
                        if let page = doc.page(at: i) {
                            output.insert(page, at: insertIdx)
                            insertIdx += 1
                        }
                    }
                }
                return output.write(to: dest) ? "已合并 \(insertIdx) 页到 \(dest.lastPathComponent)" : nil
            }

        case .split:
            guard let src = pdfURLs.first else { return }
            if splitEveryPage {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                panel.prompt = "拆分到此文件夹"
                guard panel.runModal() == .OK, let dir = panel.url else { return }
                let stem = (src.lastPathComponent as NSString).deletingPathExtension
                runAsync {
                    guard let doc = PDFDocument(url: src) else { return nil }
                    for i in 0..<doc.pageCount {
                        guard let page = doc.page(at: i) else { continue }
                        let single = PDFDocument()
                        single.insert(page, at: 0)
                        let out = dir.appendingPathComponent("\(stem)_第\(i + 1)页.pdf")
                        single.write(to: out)
                    }
                    return "已将 \(doc.pageCount) 页拆分为独立 PDF"
                }
            } else {
                extractPages(from: src, defaultName: "拆分文档.pdf")
            }

        case .extract:
            guard let src = pdfURLs.first else { return }
            extractPages(from: src, defaultName: "提取页面.pdf")

        case .rotate:
            guard let src = pdfURLs.first else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            let stem = (src.lastPathComponent as NSString).deletingPathExtension
            panel.nameFieldStringValue = "\(stem)_旋转.pdf"
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            let angle = rotateAngle
            let rangeSpec = pageRangeText
            runAsync {
                guard let doc = PDFDocument(url: src) else { return nil }
                let indices = Self.parsePageIndices(rangeSpec, maxPages: doc.pageCount, defaultAll: true)
                for idx in indices {
                    if let page = doc.page(at: idx) {
                        page.rotation = (page.rotation + angle) % 360
                    }
                }
                return doc.write(to: dest) ? "已旋转 \(indices.count) 页并保存" : nil
            }

        case .compress:
            guard let src = pdfURLs.first else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            let stem = (src.lastPathComponent as NSString).deletingPathExtension
            panel.nameFieldStringValue = "\(stem)_压缩.pdf"
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            let dpi = compressDPI
            let q = compressQuality
            runAsync {
                guard let doc = PDFDocument(url: src) else { return nil }
                let out = PDFDocument()
                let scale = CGFloat(dpi / 72.0)
                for i in 0..<doc.pageCount {
                    guard let page = doc.page(at: i) else { continue }
                    let bounds = page.bounds(for: .mediaBox)
                    let pxSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                    let thumb = page.thumbnail(of: pxSize, for: .mediaBox)
                    if let tiff = thumb.tiffRepresentation,
                       let rep = NSBitmapImageRep(data: tiff),
                       let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: q]),
                       let compressedImg = NSImage(data: jpegData),
                       let newPage = PDFPage(image: compressedImg) {
                        out.insert(newPage, at: i)
                    }
                }
                return out.write(to: dest) ? "已压缩保存为 \(dest.lastPathComponent)" : nil
            }

        case .exportImages:
            guard let src = pdfURLs.first else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
            panel.prompt = "导出图片到此文件夹"
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            let stem = (src.lastPathComponent as NSString).deletingPathExtension
            let dpi = exportDPI
            let png = exportAsPNG
            let spec = pageRangeText
            runAsync {
                guard let doc = PDFDocument(url: src) else { return nil }
                let indices = Self.parsePageIndices(spec, maxPages: doc.pageCount, defaultAll: true)
                let scale = CGFloat(dpi / 72.0)
                var count = 0
                for idx in indices {
                    guard let page = doc.page(at: idx) else { continue }
                    let bounds = page.bounds(for: .mediaBox)
                    let thumb = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
                    guard let tiff = thumb.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { continue }
                    let data = png
                        ? rep.representation(using: .png, properties: [:])
                        : rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
                    let ext = png ? "png" : "jpg"
                    let out = dir.appendingPathComponent("\(stem)_p\(idx + 1).\(ext)")
                    if let data, (try? data.write(to: out)) != nil {
                        count += 1
                    }
                }
                return "已导出 \(count) 张 PDF 页面图片"
            }
        }
    }

    private func extractPages(from src: URL, defaultName: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = defaultName
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let spec = pageRangeText
        runAsync {
            guard let doc = PDFDocument(url: src) else { return nil }
            let indices = Self.parsePageIndices(spec, maxPages: doc.pageCount, defaultAll: false)
            guard !indices.isEmpty else { return nil }
            let out = PDFDocument()
            for (newIdx, oldIdx) in indices.enumerated() {
                if let page = doc.page(at: oldIdx) {
                    out.insert(page, at: newIdx)
                }
            }
            return out.write(to: dest) ? "已导出 \(indices.count) 页到 \(dest.lastPathComponent)" : nil
        }
    }

    private func runAsync(_ work: @escaping @Sendable () -> String?) {
        isProcessing = true
        statusMessage = "正在处理…"
        Task.detached(priority: .userInitiated) {
            let result = work()
            await MainActor.run {
                isProcessing = false
                if let result {
                    onCompleted(result)
                    onClose()
                } else {
                    statusMessage = "处理失败，请检查页码范围或文件权限"
                }
            }
        }
    }

    static func parsePageIndices(_ spec: String, maxPages: Int, defaultAll: Bool) -> [Int] {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return defaultAll ? Array(0..<maxPages) : []
        }
        var result: [Int] = []
        for token in trimmed.split(separator: ",") {
            let part = token.trimmingCharacters(in: .whitespaces)
            if part.contains("-") {
                let bounds = part.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                if bounds.count == 2 {
                    let lo = max(1, min(bounds[0], bounds[1]))
                    let hi = min(maxPages, max(bounds[0], bounds[1]))
                    if lo <= hi {
                        for p in lo...hi where !result.contains(p - 1) { result.append(p - 1) }
                    }
                }
            } else if let p = Int(part), p >= 1 && p <= maxPages {
                if !result.contains(p - 1) { result.append(p - 1) }
            }
        }
        return result
    }
}
