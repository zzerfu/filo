import AppKit
import FiloCore
import SwiftUI
import UniformTypeIdentifiers

enum CustomIconOverlayKind: String, CaseIterable, Identifiable {
    case symbol = "符号"
    case text = "文字 / Emoji"
    case image = "自定义图片"

    var id: String { rawValue }
}

struct CustomFolderIconSheet: View {
    let folderURL: URL
    let onCompleted: (String) -> Void
    let onClose: () -> Void

    @State private var folderTint: Color = Color(nsColor: .systemBlue)
    @State private var overlayKind: CustomIconOverlayKind = .symbol
    @State private var symbolName: String = "star.fill"
    @State private var overlayText: String = "🚀"
    @State private var customImageURL: URL?

    private let colorPresets: [(String, Color)] = [
        ("访达蓝", Color(calibratedRed: 0.25, green: 0.65, blue: 0.98)),
        ("靛紫", Color(nsColor: .systemIndigo)),
        ("珊瑚红", Color(nsColor: .systemRed)),
        ("琥珀橙", Color(nsColor: .systemOrange)),
        ("明黄", Color(nsColor: .systemYellow)),
        ("森绿", Color(nsColor: .systemGreen)),
        ("青碧", Color(nsColor: .systemTeal)),
        ("玫瑰粉", Color(nsColor: .systemPink)),
        ("石墨灰", Color(nsColor: .systemGray))
    ]

    private let symbolPresets = [
        "star.fill", "heart.fill", "bolt.fill", "flame.fill", "folder.fill",
        "doc.text.fill", "photo.fill", "music.note", "film.fill", "terminal.fill",
        "chevron.left.forwardslash.chevron.right", "paintbrush.fill", "briefcase.fill",
        "book.fill", "gamecontroller.fill", "cloud.fill", "lock.fill", "tray.full.fill"
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("自定义文件夹图标：\(folderURL.lastPathComponent)", systemImage: "folder.badge.gearshape")
                    .font(FiloFont.title)
                Spacer()
            }
            .padding(14)

            Divider()

            HSplitView {
                // Live preview
                VStack(spacing: 12) {
                    Image(nsImage: renderFolderIcon(size: 256))
                        .resizable()
                        .frame(width: 148, height: 148)
                        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                    Text(folderURL.lastPathComponent)
                        .font(FiloFont.title)
                        .lineLimit(1)
                    Text("直接写入 macOS 文件夹图标，访达同步可见")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .frame(minWidth: 220, maxWidth: 250, maxHeight: .infinity)

                Form {
                    Section("文件夹配色") {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 9), spacing: 8) {
                            ForEach(colorPresets, id: \.0) { name, color in
                                Button {
                                    folderTint = color
                                } label: {
                                    Circle()
                                        .fill(color)
                                        .frame(width: 22, height: 22)
                                        .overlay(Circle().strokeBorder(FiloTheme.hairlineStrong, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .help(name)
                            }
                        }
                        ColorPicker("自定义颜色", selection: $folderTint, supportsOpacity: false)
                    }

                    Section("图标徽标") {
                        Picker("类型", selection: $overlayKind) {
                            ForEach(CustomIconOverlayKind.allCases) { k in Text(k.rawValue).tag(k) }
                        }
                        .pickerStyle(.segmented)

                        switch overlayKind {
                        case .symbol:
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 6) {
                                ForEach(symbolPresets, id: \.self) { sym in
                                    Button {
                                        symbolName = sym
                                    } label: {
                                        Image(systemName: sym)
                                            .font(FiloFont.title)
                                            .frame(width: 30, height: 26)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6)
                                                    .fill(symbolName == sym ? FiloTheme.accent.opacity(0.22) : FiloTheme.surfaceSubtle)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            TextField("任意 SF Symbol 名称", text: $symbolName)

                        case .text:
                            TextField("输入 1~4 个文字或 Emoji", text: $overlayText)

                        case .image:
                            HStack {
                                Text(customImageURL?.lastPathComponent ?? "未选择图片")
                                    .foregroundStyle(FiloTheme.textSecondary)
                                    .lineLimit(1)
                                Spacer()
                                Button("选择图片…") {
                                    let panel = NSOpenPanel()
                                    panel.allowedContentTypes = [.image]
                                    if panel.runModal() == .OK { customImageURL = panel.url }
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }

            Divider()

            HStack {
                Button("恢复默认图标") {
                    NSWorkspace.shared.setIcon(nil, forFile: folderURL.path, options: [])
                    onCompleted("已恢复「\(folderURL.lastPathComponent)」的默认图标")
                    onClose()
                }
                .filoButton()

                Spacer()
                Button("取消", action: onClose).filoButton()
                Button("应用图标") {
                    let finalIcon = renderFolderIcon(size: 512)
                    let ok = NSWorkspace.shared.setIcon(finalIcon, forFile: folderURL.path, options: [])
                    onCompleted(ok ? "已更新「\(folderURL.lastPathComponent)」的文件夹图标" : "设置图标失败")
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
                .filoButton(prominent: true)
            }
            .padding(12)
        }
        .frame(width: 680, height: 460)
        .background(FiloTheme.canvas)
    }

    private func renderFolderIcon(size: Int) -> NSImage {
        let s = CGFloat(size)
        let img = NSImage(size: NSSize(width: s, height: s))
        img.lockFocus()
        guard let ctx = NSGraphicsContext.current?.cgContext else {
            img.unlockFocus()
            return img
        }
        ctx.setAllowsAntialiasing(true)
        let baseColor = NSColor(folderTint).usingColorSpace(.deviceRGB) ?? .systemBlue
        let darker = baseColor.blended(withFraction: 0.25, of: .black) ?? baseColor
        let lighter = baseColor.blended(withFraction: 0.22, of: .white) ?? baseColor

        let x = s * 0.08
        let w = s * 0.84
        let bottom = s * 0.14
        let h = s * 0.68
        let top = bottom + h
        let r = s * 0.06

        // Back folder shape
        let back = CGMutablePath()
        back.move(to: CGPoint(x: x + r, y: bottom))
        back.addArc(tangent1End: CGPoint(x: x + w, y: bottom), tangent2End: CGPoint(x: x + w, y: top), radius: r)
        back.addArc(tangent1End: CGPoint(x: x + w, y: top - h * 0.14), tangent2End: CGPoint(x: x, y: top - h * 0.14), radius: r)
        back.addLine(to: CGPoint(x: x + w * 0.44, y: top - h * 0.14))
        back.addCurve(to: CGPoint(x: x + w * 0.34, y: top), control1: CGPoint(x: x + w * 0.40, y: top - h * 0.14), control2: CGPoint(x: x + w * 0.38, y: top))
        back.addArc(tangent1End: CGPoint(x: x, y: top), tangent2End: CGPoint(x: x, y: bottom), radius: r * 0.8)
        back.addArc(tangent1End: CGPoint(x: x, y: bottom), tangent2End: CGPoint(x: x + w, y: bottom), radius: r)
        back.closeSubpath()

        ctx.saveGState()
        ctx.setFillColor(darker.cgColor)
        ctx.addPath(back)
        ctx.fillPath()
        ctx.restoreGState()

        // Front flap gradient
        let frontRect = CGRect(x: x, y: bottom, width: w, height: h * 0.78)
        let frontPath = CGPath(roundedRect: frontRect, cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.04, color: NSColor.black.withAlphaComponent(0.22).cgColor)
        ctx.addPath(frontPath)
        ctx.clip()
        let cs = CGColorSpaceCreateDeviceRGB()
        if let grad = CGGradient(colorsSpace: cs, colors: [lighter.cgColor, baseColor.cgColor] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: frontRect.midX, y: frontRect.maxY), end: CGPoint(x: frontRect.midX, y: frontRect.minY), options: [])
        }
        ctx.restoreGState()

        // Center badge overlay
        let badgeBox = CGRect(
            x: frontRect.midX - frontRect.width * 0.22,
            y: frontRect.midY - frontRect.height * 0.28,
            width: frontRect.width * 0.44,
            height: frontRect.height * 0.56
        )

        switch overlayKind {
        case .symbol:
            if let sym = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
                let cfg = NSImage.SymbolConfiguration(pointSize: badgeBox.height * 0.75, weight: .semibold)
                    .applying(.init(paletteColors: [NSColor.white.withAlphaComponent(0.92)]))
                if let configured = sym.withSymbolConfiguration(cfg) {
                    let sz = configured.size
                    let drawRect = CGRect(
                        x: badgeBox.midX - sz.width / 2,
                        y: badgeBox.midY - sz.height / 2,
                        width: sz.width,
                        height: sz.height
                    )
                    configured.draw(in: drawRect)
                }
            }

        case .text:
            let txt = String(overlayText.prefix(4)) as NSString
            let fontSize = txt.length <= 2 ? s * 0.24 : s * 0.14
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.95)
            ]
            let sz = txt.size(withAttributes: attrs)
            txt.draw(at: NSPoint(x: badgeBox.midX - sz.width / 2, y: badgeBox.midY - sz.height / 2), withAttributes: attrs)

        case .image:
            if let customImageURL, let custom = NSImage(contentsOf: customImageURL) {
                let clipRect = CGRect(x: badgeBox.midX - badgeBox.height / 2, y: badgeBox.minY, width: badgeBox.height, height: badgeBox.height)
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: clipRect, cornerWidth: clipRect.width * 0.2, cornerHeight: clipRect.width * 0.2, transform: nil))
                ctx.clip()
                custom.draw(in: clipRect)
                ctx.restoreGState()
            }
        }

        img.unlockFocus()
        return img
    }
}

private extension Color {
    init(calibratedRed r: CGFloat, green g: CGFloat, blue b: CGFloat) {
        self.init(nsColor: NSColor(calibratedRed: r, green: g, blue: b, alpha: 1.0))
    }
}
