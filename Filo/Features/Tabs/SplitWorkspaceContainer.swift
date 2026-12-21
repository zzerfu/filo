import FiloCore
import SwiftUI

struct SplitWorkspaceContainer<PaneContent: View>: View {
    @ObservedObject var tabManager: TabManager
    let topOverlayInset: CGFloat
    @ViewBuilder let makePane: (BrowserTab, Int, Bool, CGFloat) -> PaneContent

    var body: some View {
        let panes = tabManager.paneTabs
        let activeIdx = tabManager.activePaneIndex

        Group {
            switch tabManager.splitLayout {
            case .single:
                if let p0 = panes.first {
                    makePane(p0, 0, true, topOverlayInset)
                }

            case .twoHorizontal:
                HSplitView {
                    paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                    paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: topOverlayInset)
                }

            case .twoVertical:
                VSplitView {
                    paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                    paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: 4)
                }

            case .twoLeftWide:
                HSplitView {
                    paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                        .frame(minWidth: 150, idealWidth: 520)
                    paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: topOverlayInset)
                        .frame(minWidth: 150, idealWidth: 260)
                }

            case .twoRightWide:
                HSplitView {
                    paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                        .frame(minWidth: 150, idealWidth: 260)
                    paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: topOverlayInset)
                        .frame(minWidth: 150, idealWidth: 520)
                }

            case .threeColumns:
                HSplitView {
                    paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                    paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: topOverlayInset)
                    paneSlot(panes, index: 2, activeIdx: activeIdx, topInset: topOverlayInset)
                }

            case .threeRows:
                VSplitView {
                    paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                    paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: 4)
                    paneSlot(panes, index: 2, activeIdx: activeIdx, topInset: 4)
                }

            case .leftOneRightTwo:
                HSplitView {
                    paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                    VSplitView {
                        paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: topOverlayInset)
                        paneSlot(panes, index: 2, activeIdx: activeIdx, topInset: 4)
                    }
                }

            case .leftTwoRightOne:
                HSplitView {
                    VSplitView {
                        paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                        paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: 4)
                    }
                    paneSlot(panes, index: 2, activeIdx: activeIdx, topInset: topOverlayInset)
                }

            case .topOneBottomTwo:
                VSplitView {
                    paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                    HSplitView {
                        paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: 4)
                        paneSlot(panes, index: 2, activeIdx: activeIdx, topInset: 4)
                    }
                }

            case .topTwoBottomOne:
                VSplitView {
                    HSplitView {
                        paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                        paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: topOverlayInset)
                    }
                    paneSlot(panes, index: 2, activeIdx: activeIdx, topInset: 4)
                }

            case .gridFour:
                VSplitView {
                    HSplitView {
                        paneSlot(panes, index: 0, activeIdx: activeIdx, topInset: topOverlayInset)
                        paneSlot(panes, index: 1, activeIdx: activeIdx, topInset: topOverlayInset)
                    }
                    HSplitView {
                        paneSlot(panes, index: 2, activeIdx: activeIdx, topInset: 4)
                        paneSlot(panes, index: 3, activeIdx: activeIdx, topInset: 4)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func paneSlot(_ panes: [BrowserTab], index: Int, activeIdx: Int, topInset: CGFloat) -> some View {
        if index < panes.count {
            let tab = panes[index]
            let isActive = (index == activeIdx)
            makePane(tab, index, isActive, topInset)
                .frame(minWidth: 140, minHeight: 130)
                .clipped()
                .simultaneousGesture(
                    TapGesture().onEnded {
                        tabManager.activatePane(index: index)
                    }
                )
        }
    }
}

/// Visual 12-layout picker popover for toolbar.
struct SplitLayoutPickerPopover: View {
    @Binding var selectedLayout: SplitLayout
    let onSelect: () -> Void

    private let columns = [
        GridItem(.fixed(68), spacing: 8),
        GridItem(.fixed(68), spacing: 8),
        GridItem(.fixed(68), spacing: 8),
        GridItem(.fixed(68), spacing: 8)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("分屏布局（12 种）")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(SplitLayout.allCases) { layout in
                    let active = (layout == selectedLayout)
                    Button {
                        selectedLayout = layout
                        onSelect()
                    } label: {
                        VStack(spacing: 4) {
                            SplitLayoutSchematic(layout: layout, active: active)
                                .frame(width: 48, height: 32)
                            Text(layout.title)
                                .font(.system(size: 10, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? Color.accentColor : .primary)
                                .lineLimit(1)
                        }
                        .frame(width: 68, height: 54)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(active ? Color.accentColor : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
    }
}

private struct SplitLayoutSchematic: View {
    let layout: SplitLayout
    let active: Bool

    private var fill: Color {
        active ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.24)
    }
    private var stroke: Color {
        active ? Color.accentColor : Color.secondary.opacity(0.5)
    }

    var body: some View {
        Group {
            switch layout {
            case .single:
                box
            case .twoHorizontal:
                HStack(spacing: 2) { box; box }
            case .twoVertical:
                VStack(spacing: 2) { box; box }
            case .twoLeftWide:
                HStack(spacing: 2) { box.frame(width: 30); box }
            case .twoRightWide:
                HStack(spacing: 2) { box; box.frame(width: 30) }
            case .threeColumns:
                HStack(spacing: 2) { box; box; box }
            case .threeRows:
                VStack(spacing: 2) { box; box; box }
            case .leftOneRightTwo:
                HStack(spacing: 2) { box; VStack(spacing: 2) { box; box } }
            case .leftTwoRightOne:
                HStack(spacing: 2) { VStack(spacing: 2) { box; box }; box }
            case .topOneBottomTwo:
                VStack(spacing: 2) { box; HStack(spacing: 2) { box; box } }
            case .topTwoBottomOne:
                VStack(spacing: 2) { HStack(spacing: 2) { box; box }; box }
            case .gridFour:
                VStack(spacing: 2) {
                    HStack(spacing: 2) { box; box }
                    HStack(spacing: 2) { box; box }
                }
            }
        }
    }

    private var box: some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(fill)
            .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(stroke, lineWidth: 0.7))
    }
}
