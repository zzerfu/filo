import AppKit
import SwiftUI

public enum FinderTag: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case red
    case orange
    case yellow
    case green
    case blue
    case purple
    case gray

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .red: return "红色"
        case .orange: return "橙色"
        case .yellow: return "黄色"
        case .green: return "绿色"
        case .blue: return "蓝色"
        case .purple: return "紫色"
        case .gray: return "灰色"
        }
    }

    public var englishName: String {
        rawValue.capitalized
    }

    /// Names that macOS Finder may store in URLResourceValues.tagNames depending on locale.
    public var matchNames: Set<String> {
        switch self {
        case .red: return ["红色", "红", "Red"]
        case .orange: return ["橙色", "橙", "Orange"]
        case .yellow: return ["黄色", "黄", "Yellow"]
        case .green: return ["绿色", "绿", "Green"]
        case .blue: return ["蓝色", "蓝", "Blue"]
        case .purple: return ["紫色", "紫", "Purple"]
        case .gray: return ["灰色", "灰", "Gray", "Grey"]
        }
    }

    public var nsColor: NSColor {
        switch self {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .gray: return .systemGray
        }
    }

    public var color: Color {
        Color(nsColor: nsColor)
    }

    public static func from(tagName: String) -> FinderTag? {
        for tag in allCases where tag.matchNames.contains(tagName) {
            return tag
        }
        return nil
    }

    public static func resolveTags(from tagNames: [String]) -> [FinderTag] {
        var result: [FinderTag] = []
        for name in tagNames {
            if let tag = from(tagName: name), !result.contains(tag) {
                result.append(tag)
            }
        }
        return result
    }
}
