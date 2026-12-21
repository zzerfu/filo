import FiloCore
import SwiftUI

struct StatusBarView: View {
    let itemCount: Int
    let selectedCount: Int
    let isArchive: Bool
    let isSearchActive: Bool

    var body: some View {
        Text(summaryText)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 8)
            .frame(width: 96, height: DesignTokens.statusBarHeight)
            .filoGlassCapsule(interactive: false)
    }

    private var summaryText: String {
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
}
