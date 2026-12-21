import Foundation

public enum RenameCaseMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case lowercase
    case uppercase
    case capitalized

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .lowercase: return "全部小写"
        case .uppercase: return "全部大写"
        case .capitalized: return "词首大写"
        }
    }
}

public enum RenameAffixPosition: String, CaseIterable, Identifiable, Codable, Sendable {
    case prefix
    case suffix

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .prefix: return "前缀"
        case .suffix: return "后缀（扩展名前）"
        }
    }
}

public struct RenameRule: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: Hashable, Codable, Sendable {
        case replace(find: String, replaceWith: String, caseSensitive: Bool, useRegex: Bool)
        case affix(text: String, position: RenameAffixPosition)
        case sequence(start: Int, step: Int, padding: Int, separator: String, position: RenameAffixPosition)
        case changeCase(mode: RenameCaseMode)
        case dateStamp(format: String, separator: String, position: RenameAffixPosition, useModificationDate: Bool)
        case changeExtension(newExtension: String)
    }

    public let id: UUID
    public var isEnabled: Bool
    public var kind: Kind

    public init(id: UUID = UUID(), isEnabled: Bool = true, kind: Kind) {
        self.id = id
        self.isEnabled = isEnabled
        self.kind = kind
    }

    public var title: String {
        switch kind {
        case .replace: return "查找并替换"
        case .affix(_, let pos): return pos == .prefix ? "添加前缀" : "添加后缀"
        case .sequence: return "添加序号"
        case .changeCase: return "大小写转换"
        case .dateStamp: return "添加日期"
        case .changeExtension: return "修改扩展名"
        }
    }
}

public struct BatchRenamePreviewRow: Identifiable, Hashable, Sendable {
    public let id: String
    public let sourceURL: URL
    public let originalName: String
    public let proposedName: String
    public let isChanged: Bool
    public let error: String?
}

public enum BatchRenameEngine {
    public static func preview(urls: [URL], rules: [RenameRule]) -> [BatchRenamePreviewRow] {
        var proposedNames: [String] = []
        proposedNames.reserveCapacity(urls.count)

        for (index, url) in urls.enumerated() {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            let original = url.lastPathComponent
            let next = applyRules(
                to: original,
                isDirectory: isDir,
                index: index,
                modificationDate: modDate,
                rules: rules
            )
            proposedNames.append(next)
        }

        // Detect conflicts within the batch and against existing files outside the batch.
        let batchLowerPaths = Set(urls.map { $0.standardizedFileURL.path.lowercased() })
        var targetCounts: [String: Int] = [:]
        for (idx, url) in urls.enumerated() {
            let dest = url.deletingLastPathComponent().appendingPathComponent(proposedNames[idx]).standardizedFileURL.path.lowercased()
            targetCounts[dest, default: 0] += 1
        }

        let fm = FileManager.default
        return urls.enumerated().map { idx, url in
            let original = url.lastPathComponent
            let proposed = proposedNames[idx]
            let destURL = url.deletingLastPathComponent().appendingPathComponent(proposed).standardizedFileURL
            let destKey = destURL.path.lowercased()

            var error: String?
            if proposed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                error = "名称为空"
            } else if proposed.contains("/") || proposed.contains(":") {
                error = "包含非法字符 / 或 :"
            } else if (targetCounts[destKey] ?? 0) > 1 {
                error = "批内重名冲突"
            } else if destKey != url.standardizedFileURL.path.lowercased()
                        && !batchLowerPaths.contains(destKey)
                        && fm.fileExists(atPath: destURL.path) {
                error = "目标文件已存在"
            }

            return BatchRenamePreviewRow(
                id: url.standardizedFileURL.path,
                sourceURL: url,
                originalName: original,
                proposedName: proposed,
                isChanged: proposed != original,
                error: error
            )
        }
    }

    public static func apply(rows: [BatchRenamePreviewRow]) throws -> Int {
        let validChanges = rows.filter { $0.isChanged && $0.error == nil }
        guard !validChanges.isEmpty else { return 0 }

        let fm = FileManager.default
        // Two-phase rename via unique temporary names so swap/chain renames (e.g. a->b, b->c) never collide!
        var staged: [(tempURL: URL, finalURL: URL)] = []
        do {
            for row in validChanges {
                let dir = row.sourceURL.deletingLastPathComponent()
                let tempName = ".filo_rename_\(UUID().uuidString)_\(row.originalName)"
                let tempURL = dir.appendingPathComponent(tempName)
                let finalURL = dir.appendingPathComponent(row.proposedName)
                try fm.moveItem(at: row.sourceURL, to: tempURL)
                staged.append((tempURL, finalURL))
            }
            for item in staged {
                try fm.moveItem(at: item.tempURL, to: item.finalURL)
            }
            return staged.count
        } catch {
            // Rollback any staged items if an error occurs
            for (idx, item) in staged.enumerated() {
                if fm.fileExists(atPath: item.tempURL.path) {
                    try? fm.moveItem(at: item.tempURL, to: validChanges[idx].sourceURL)
                }
            }
            throw error
        }
    }

    public static func applyRules(
        to fileName: String,
        isDirectory: Bool,
        index: Int,
        modificationDate: Date,
        rules: [RenameRule]
    ) -> String {
        let ns = fileName as NSString
        var ext = isDirectory ? "" : ns.pathExtension
        var stem = (!isDirectory && !ext.isEmpty) ? ns.deletingPathExtension : fileName

        for rule in rules where rule.isEnabled {
            switch rule.kind {
            case .replace(let find, let replaceWith, let caseSensitive, let useRegex):
                guard !find.isEmpty else { continue }
                if useRegex {
                    let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
                    if let regex = try? NSRegularExpression(pattern: find, options: options) {
                        let range = NSRange(stem.startIndex..., in: stem)
                        stem = regex.stringByReplacingMatches(in: stem, options: [], range: range, withTemplate: replaceWith)
                    }
                } else {
                    let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
                    stem = stem.replacingOccurrences(of: find, with: replaceWith, options: options)
                }

            case .affix(let text, let position):
                guard !text.isEmpty else { continue }
                switch position {
                case .prefix: stem = text + stem
                case .suffix: stem = stem + text
                }

            case .sequence(let start, let step, let padding, let separator, let position):
                let number = start + index * step
                let formatted = String(format: "%0\(max(1, padding))d", number)
                switch position {
                case .prefix: stem = "\(formatted)\(separator)\(stem)"
                case .suffix: stem = "\(stem)\(separator)\(formatted)"
                }

            case .changeCase(let mode):
                switch mode {
                case .lowercase: stem = stem.lowercased()
                case .uppercase: stem = stem.uppercased()
                case .capitalized: stem = stem.capitalized
                }

            case .dateStamp(let format, let separator, let position, let useModDate):
                let formatter = DateFormatter()
                formatter.dateFormat = format.isEmpty ? "yyyyMMdd" : format
                let stamp = formatter.string(from: useModDate ? modificationDate : Date())
                switch position {
                case .prefix: stem = "\(stamp)\(separator)\(stem)"
                case .suffix: stem = "\(stem)\(separator)\(stamp)"
                }

            case .changeExtension(let newExt):
                guard !isDirectory else { continue }
                let cleaned = newExt.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if !cleaned.isEmpty {
                    ext = cleaned
                }
            }
        }

        if !isDirectory && !ext.isEmpty {
            return "\(stem).\(ext)"
        }
        return stem
    }
}
