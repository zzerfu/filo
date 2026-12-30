import Foundation

// MARK: - Interface Theme & Appearance

public enum AppTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case duoGit
    case liquidGlass

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .duoGit: return "极简卡片（DuoGit）"
        case .liquidGlass: return "液态玻璃（原生）"
        }
    }

    public var shortTitle: String {
        switch self {
        case .duoGit: return "极简卡片"
        case .liquidGlass: return "液态玻璃"
        }
    }

    public var subtitle: String {
        switch self {
        case .duoGit: return "一体化无边界画布、纯色圆角主卡与轻盈表格细线"
        case .liquidGlass: return "macOS 26 液态玻璃侧栏、统一工具栏与悬浮玻璃胶囊"
        }
    }
}

public enum AppAppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

// MARK: - 12 Split Pane Layouts

public enum SplitLayout: String, CaseIterable, Identifiable, Codable, Sendable {
    case single
    case twoHorizontal
    case twoVertical
    case twoLeftWide
    case twoRightWide
    case threeColumns
    case threeRows
    case leftOneRightTwo
    case leftTwoRightOne
    case topOneBottomTwo
    case topTwoBottomOne
    case gridFour

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .single: return "单窗格"
        case .twoHorizontal: return "左右等分"
        case .twoVertical: return "上下等分"
        case .twoLeftWide: return "左宽右窄"
        case .twoRightWide: return "左窄右宽"
        case .threeColumns: return "三列并排"
        case .threeRows: return "三行堆叠"
        case .leftOneRightTwo: return "左一右二"
        case .leftTwoRightOne: return "左二右一"
        case .topOneBottomTwo: return "上一二下"
        case .topTwoBottomOne: return "上二下一"
        case .gridFour: return "四宫格"
        }
    }

    public var paneCount: Int {
        switch self {
        case .single: return 1
        case .twoHorizontal, .twoVertical, .twoLeftWide, .twoRightWide: return 2
        case .threeColumns, .threeRows, .leftOneRightTwo, .leftTwoRightOne, .topOneBottomTwo, .topTwoBottomOne: return 3
        case .gridFour: return 4
        }
    }
}

// MARK: - Colored Tab Groups

public struct TabGroup: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var color: FinderTag
    public var isCollapsed: Bool

    public init(id: UUID = UUID(), name: String, color: FinderTag = .blue, isCollapsed: Bool = false) {
        self.id = id
        self.name = name
        self.color = color
        self.isCollapsed = isCollapsed
    }
}

// MARK: - Saved Workspaces

public struct WorkspaceSnapshot: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var tabs: [CodableTabSnapshot]
    public var tabGroups: [TabGroup]
    public var splitLayout: SplitLayout
    public var paneLocations: [BrowserLocation]
    public var dateSaved: Date

    public init(
        id: UUID = UUID(),
        name: String,
        tabs: [CodableTabSnapshot],
        tabGroups: [TabGroup],
        splitLayout: SplitLayout,
        paneLocations: [BrowserLocation],
        dateSaved: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.tabs = tabs
        self.tabGroups = tabGroups
        self.splitLayout = splitLayout
        self.paneLocations = paneLocations
        self.dateSaved = dateSaved
    }
}

// MARK: - Floating Shelf & Global Shortcuts

public enum FloatingEdge: String, CaseIterable, Identifiable, Codable, Sendable {
    case topNotch
    case left
    case right

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .topNotch: return "屏幕顶部 / 刘海"
        case .left: return "屏幕左侧边缘"
        case .right: return "屏幕右侧边缘"
        }
    }
}

public enum GlobalSearchShortcut: String, CaseIterable, Identifiable, Codable, Sendable {
    case optionSpace
    case commandShiftSpace
    case controlSpace
    case disabled

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .optionSpace: return "⌥ Space"
        case .commandShiftSpace: return "⇧⌘ Space"
        case .controlSpace: return "⌃ Space"
        case .disabled: return "关闭全局快捷键"
        }
    }
}

// MARK: - Customizable Context Menu

public enum ContextMenuActionID: String, CaseIterable, Identifiable, Codable, Sendable {
    case open
    case quickLook
    case revealInFinder
    case share
    case copyTo
    case rename
    case batchRename
    case compressArchive
    case parsePayload
    case customFolderIcon
    case compareFolders
    case analyzeDiskUsage
    case addToTransit
    case duplicate
    case copy
    case cut
    case copyPath
    case showInfo
    case trash
    case finderTags

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .open: return "打开 / 新标签页打开"
        case .quickLook: return "快速查看"
        case .revealInFinder: return "在访达中显示"
        case .share: return "分享…"
        case .copyTo: return "复制到…"
        case .rename: return "重新命名"
        case .batchRename: return "批量重命名…"
        case .compressArchive: return "压缩"
        case .parsePayload: return "解析 Payload…"
        case .customFolderIcon: return "自定义文件夹图标…"
        case .compareFolders: return "文件夹对比同步…"
        case .analyzeDiskUsage: return "分析磁盘占用…"
        case .addToTransit: return "发送到暂存区"
        case .duplicate: return "复制副本"
        case .copy: return "拷贝"
        case .cut: return "剪切（准备移动）"
        case .copyPath: return "拷贝路径 / 名称"
        case .showInfo: return "显示简介"
        case .trash: return "移到废纸篓"
        case .finderTags: return "标签颜色选择器"
        }
    }

    public static var defaultOrder: [ContextMenuActionID] {
        allCases
    }
}

// MARK: - Desktop Organizer & Network Bookmarks

public struct DesktopCustomBin: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var extensions: [String]
    public var color: FinderTag

    public init(id: UUID = UUID(), name: String, extensions: [String], color: FinderTag = .blue) {
        self.id = id
        self.name = name
        self.extensions = extensions
        self.color = color
    }
}

public struct NetworkServerBookmark: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var address: String
    public var dateAdded: Date

    public init(id: UUID = UUID(), name: String, address: String, dateAdded: Date = Date()) {
        self.id = id
        self.name = name
        self.address = address
        self.dateAdded = dateAdded
    }
}
