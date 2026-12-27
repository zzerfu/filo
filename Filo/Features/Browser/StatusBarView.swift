import FiloCore
import SwiftUI

/// Status readout supporting both DuoGit inline footer readout and Liquid Glass floating pill.
struct StatusBarView: View {
    let itemCount: Int
    let selectedCount: Int
    let isArchive: Bool
    let isSearchActive: Bool
    var theme: AppTheme = .duoGit

    var body: some View {
        if theme == .liquidGlass {
            Text(glassSummaryText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 8)
                .frame(width: 96, height: DesignTokens.liquidGlassStatusBarHeight)
                .filoGlassCapsule(interactive: false)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if selectedCount > 0 {
                    Text("已选")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textTertiary)
                    Text("\(selectedCount)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FiloTheme.accent)
                        .monospacedDigit()
                    Text("/ \(itemCount) 项")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textTertiary)
                        .monospacedDigit()
                } else {
                    Text("\(itemCount)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FiloTheme.textSecondary)
                        .monospacedDigit()
                    Text(suffixText)
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textTertiary)
                }
            }
            .lineLimit(1)
            .fixedSize()
        }
    }

    private var glassSummaryText: String {
        if selectedCount > 0 {
            return "已选 \(selectedCount)/\(itemCount)"
        }
        if isSearchActive {
            return "找到 \(itemCount) 项"
        }
        if isArchive {
            return "\(itemCount) 项 · ZIP"
        }
        return "\(itemCount) 项"
    }

    private var suffixText: String {
        if isSearchActive {
            return "项匹配"
        }
        if isArchive {
            return "项 · 只读"
        }
        return "项"
    }
}
