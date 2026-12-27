import FiloCore
import SwiftUI

/// Animated 12-layout split container with stable pane identity, spring morphing between layouts,
/// subtle draggable dividers, and crisp non-harsh active-pane differentiation.
struct SplitWorkspaceContainer<PaneContent: View>: View {
    @ObservedObject var tabManager: TabManager
    let topOverlayInset: CGFloat
    var theme: AppTheme = .duoGit
    @ViewBuilder let makePane: (BrowserTab, Int, Bool, CGFloat) -> PaneContent

    // Optional per-layout ratio overrides (primary split & secondary split).
    @State private var primaryRatios: [SplitLayout: CGFloat] = [:]
    @State private var secondaryRatios: [SplitLayout: CGFloat] = [:]

    var body: some View {
        let layout = tabManager.splitLayout
        let panes = tabManager.paneTabs
        let activeIdx = tabManager.activePaneIndex
        let isSplit = (layout != .single)
        let isGlass = (theme == .liquidGlass)
        let gap: CGFloat = isSplit ? (isGlass ? 8 : 10) : 0

        GeometryReader { proxy in
            let containerSize = proxy.size
            let plan = computePlan(
                layout: layout,
                size: containerSize,
                gap: gap,
                topInset: topOverlayInset
            )

            ZStack(alignment: .topLeading) {
                // Key by pane slot index so switching tabs in the top bar reuses the live AppKit
                // scroll/table/grid views instantaneously instead of tearing down & recreating them.
                ForEach(0..<min(panes.count, plan.frames.count), id: \.self) { index in
                    let tab = panes[index]
                    let rect = plan.frames[index]
                    let isActive = !isSplit || (index == activeIdx)
                    let inset = plan.topInsets[index]

                    paneContainer(
                        tab: tab,
                        index: index,
                        isSplit: isSplit,
                        isActive: isActive,
                        topInset: inset,
                        size: rect.size
                    )
                    .position(x: rect.midX, y: rect.midY)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.92).combined(with: .opacity),
                        removal: .scale(scale: 0.90).combined(with: .opacity)
                    ))
                }

                if isSplit {
                    ForEach(plan.dividers) { divider in
                        SplitDragDivider(
                            spec: divider,
                            containerSize: containerSize,
                            onDrag: { newRatio in
                                let clamped = min(max(0.22, newRatio), 0.78)
                                if divider.isSecondary {
                                    secondaryRatios[layout] = clamped
                                } else {
                                    primaryRatios[layout] = clamped
                                }
                            }
                        )
                    }
                }
            }
            .padding(.horizontal, (isGlass && isSplit) ? 6 : 0)
            .padding(.bottom, (isGlass && isSplit) ? 6 : 0)
            .frame(width: containerSize.width, height: containerSize.height, alignment: .topLeading)
            .background(isGlass ? Color.clear : FiloTheme.canvas)
            .animation(DesignTokens.springBouncy, value: layout)
            .animation(DesignTokens.springBouncy, value: activeIdx)
        }
    }

    @ViewBuilder
    private func paneContainer(
        tab: BrowserTab,
        index: Int,
        isSplit: Bool,
        isActive: Bool,
        topInset: CGFloat,
        size: CGSize
    ) -> some View {
        let isGlass = (theme == .liquidGlass)
        let cornerRadius: CGFloat = isSplit ? 14 : 0
        makePane(tab, index, isActive, topInset)
            .frame(width: max(120, size.width), height: max(110, size.height))
            .overlay {
                if isGlass && isSplit && !isActive {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.24))
                        .allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: isGlass ? cornerRadius : 0, style: .continuous))
            .overlay {
                if isGlass && isSplit {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            isActive ? Color.primary.opacity(0.20) : Color.primary.opacity(0.07),
                            lineWidth: isActive ? 1.0 : 0.6
                        )
                        .allowsHitTesting(false)
                }
            }
            .shadow(
                color: (isGlass && isSplit && isActive) ? Color.black.opacity(0.14) : Color.clear,
                radius: (isGlass && isActive) ? 10 : 0,
                y: (isGlass && isActive) ? 3 : 0
            )
            .scaleEffect((isSplit && !isActive) ? 0.992 : 1.0)
            .simultaneousGesture(
                TapGesture().onEnded {
                    withAnimation(DesignTokens.springBouncy) {
                        tabManager.activatePane(index: index)
                    }
                }
            )
    }

    private struct LayoutPlan {
        let frames: [CGRect]
        let topInsets: [CGFloat]
        let dividers: [SplitDividerSpec]
    }

    private func computePlan(
        layout: SplitLayout,
        size: CGSize,
        gap: CGFloat,
        topInset: CGFloat
    ) -> LayoutPlan {
        let isGlass = (theme == .liquidGlass)
        let padX: CGFloat = (isGlass && layout != .single) ? 6 : 0
        let padBottom: CGFloat = (isGlass && layout != .single) ? 6 : 0
        let fullW = max(120, size.width - padX * 2)
        let fullH = max(110, size.height - padBottom)
        let topAreaY = layout == .single ? 0 : topInset
        let splitH = max(110, fullH - topAreaY)

        let p = primaryRatios[layout] ?? defaultPrimaryRatio(for: layout)
        let s = secondaryRatios[layout] ?? 0.5

        func hSplit(_ rect: CGRect, ratio: CGFloat) -> (left: CGRect, right: CGRect, xMid: CGFloat) {
            let leftW = (rect.width - gap) * ratio
            let left = CGRect(x: rect.minX, y: rect.minY, width: leftW, height: rect.height)
            let right = CGRect(x: rect.minX + leftW + gap, y: rect.minY, width: rect.width - leftW - gap, height: rect.height)
            return (left, right, rect.minX + leftW + gap / 2)
        }

        func vSplit(_ rect: CGRect, ratio: CGFloat) -> (top: CGRect, bottom: CGRect, yMid: CGFloat) {
            let topH = (rect.height - gap) * ratio
            let top = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: topH)
            let bottom = CGRect(x: rect.minX, y: rect.minY + topH + gap, width: rect.width, height: rect.height - topH - gap)
            return (top, bottom, rect.minY + topH + gap / 2)
        }

        let work = CGRect(x: 0, y: topAreaY, width: fullW, height: splitH)

        switch layout {
        case .single:
            return LayoutPlan(frames: [CGRect(origin: .zero, size: size)], topInsets: [topInset], dividers: [])

        case .twoHorizontal, .twoLeftWide, .twoRightWide:
            let (l, r, xm) = hSplit(work, ratio: p)
            let div = SplitDividerSpec(id: "p", isHorizontalAxis: true, isSecondary: false, position: xm, spanStart: work.minY, spanLength: work.height, originRect: work)
            return LayoutPlan(frames: [l, r], topInsets: [4, 4], dividers: [div])

        case .twoVertical:
            let (t, b, ym) = vSplit(work, ratio: p)
            let div = SplitDividerSpec(id: "p", isHorizontalAxis: false, isSecondary: false, position: ym, spanStart: work.minX, spanLength: work.width, originRect: work)
            return LayoutPlan(frames: [t, b], topInsets: [4, 4], dividers: [div])

        case .threeColumns:
            let w = (work.width - gap * 2) / 3
            let f0 = CGRect(x: work.minX, y: work.minY, width: w, height: work.height)
            let f1 = CGRect(x: work.minX + w + gap, y: work.minY, width: w, height: work.height)
            let f2 = CGRect(x: work.minX + (w + gap) * 2, y: work.minY, width: w, height: work.height)
            return LayoutPlan(frames: [f0, f1, f2], topInsets: [4, 4, 4], dividers: [])

        case .threeRows:
            let h = (work.height - gap * 2) / 3
            let f0 = CGRect(x: work.minX, y: work.minY, width: work.width, height: h)
            let f1 = CGRect(x: work.minX, y: work.minY + h + gap, width: work.width, height: h)
            let f2 = CGRect(x: work.minX, y: work.minY + (h + gap) * 2, width: work.width, height: h)
            return LayoutPlan(frames: [f0, f1, f2], topInsets: [4, 4, 4], dividers: [])

        case .leftOneRightTwo:
            let (l, r, xm) = hSplit(work, ratio: p)
            let (rt, rb, ym) = vSplit(r, ratio: s)
            return LayoutPlan(
                frames: [l, rt, rb],
                topInsets: [4, 4, 4],
                dividers: [
                    SplitDividerSpec(id: "p", isHorizontalAxis: true, isSecondary: false, position: xm, spanStart: work.minY, spanLength: work.height, originRect: work),
                    SplitDividerSpec(id: "s", isHorizontalAxis: false, isSecondary: true, position: ym, spanStart: r.minX, spanLength: r.width, originRect: r)
                ]
            )

        case .leftTwoRightOne:
            let (l, r, xm) = hSplit(work, ratio: p)
            let (lt, lb, ym) = vSplit(l, ratio: s)
            return LayoutPlan(
                frames: [lt, lb, r],
                topInsets: [4, 4, 4],
                dividers: [
                    SplitDividerSpec(id: "p", isHorizontalAxis: true, isSecondary: false, position: xm, spanStart: work.minY, spanLength: work.height, originRect: work),
                    SplitDividerSpec(id: "s", isHorizontalAxis: false, isSecondary: true, position: ym, spanStart: l.minX, spanLength: l.width, originRect: l)
                ]
            )

        case .topOneBottomTwo:
            let (t, b, ym) = vSplit(work, ratio: p)
            let (bl, br, xm) = hSplit(b, ratio: s)
            return LayoutPlan(
                frames: [t, bl, br],
                topInsets: [4, 4, 4],
                dividers: [
                    SplitDividerSpec(id: "p", isHorizontalAxis: false, isSecondary: false, position: ym, spanStart: work.minX, spanLength: work.width, originRect: work),
                    SplitDividerSpec(id: "s", isHorizontalAxis: true, isSecondary: true, position: xm, spanStart: b.minY, spanLength: b.height, originRect: b)
                ]
            )

        case .topTwoBottomOne:
            let (t, b, ym) = vSplit(work, ratio: p)
            let (tl, tr, xm) = hSplit(t, ratio: s)
            return LayoutPlan(
                frames: [tl, tr, b],
                topInsets: [4, 4, 4],
                dividers: [
                    SplitDividerSpec(id: "p", isHorizontalAxis: false, isSecondary: false, position: ym, spanStart: work.minX, spanLength: work.width, originRect: work),
                    SplitDividerSpec(id: "s", isHorizontalAxis: true, isSecondary: true, position: xm, spanStart: t.minY, spanLength: t.height, originRect: t)
                ]
            )

        case .gridFour:
            let (t, b, ym) = vSplit(work, ratio: p)
            let (tl, tr, xm1) = hSplit(t, ratio: s)
            let (bl, br, _) = hSplit(b, ratio: s)
            return LayoutPlan(
                frames: [tl, tr, bl, br],
                topInsets: [4, 4, 4, 4],
                dividers: [
                    SplitDividerSpec(id: "p", isHorizontalAxis: false, isSecondary: false, position: ym, spanStart: work.minX, spanLength: work.width, originRect: work),
                    SplitDividerSpec(id: "s", isHorizontalAxis: true, isSecondary: true, position: xm1, spanStart: work.minY, spanLength: work.height, originRect: work)
                ]
            )
        }
    }

    private func defaultPrimaryRatio(for layout: SplitLayout) -> CGFloat {
        switch layout {
        case .twoLeftWide: return 0.65
        case .twoRightWide: return 0.35
        default: return 0.5
        }
    }
}

private struct SplitDividerSpec: Identifiable {
    let id: String
    let isHorizontalAxis: Bool // true = vertical bar dragged horizontally
    let isSecondary: Bool
    let position: CGFloat
    let spanStart: CGFloat
    let spanLength: CGFloat
    let originRect: CGRect
}

private struct SplitDragDivider: View {
    let spec: SplitDividerSpec
    let containerSize: CGSize
    let onDrag: (CGFloat) -> Void

    @State private var isHovering = false
    @State private var cursorPushed = false

    var body: some View {
        let hitThickness: CGFloat = 10
        Group {
            if spec.isHorizontalAxis {
                Capsule()
                    .fill(isHovering ? FiloTheme.accent.opacity(0.6) : Color.clear)
                    .frame(width: isHovering ? 3 : 2, height: max(24, spec.spanLength * 0.45))
                    .frame(width: hitThickness, height: spec.spanLength)
                    .contentShape(Rectangle())
                    .position(x: spec.position, y: spec.spanStart + spec.spanLength / 2)
                    .onHover { hover in
                        isHovering = hover
                        updateCursor(hover: hover, cursor: .resizeLeftRight)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { val in
                                let ratio = (val.location.x - spec.originRect.minX) / max(1, spec.originRect.width)
                                onDrag(ratio)
                            }
                    )
            } else {
                Capsule()
                    .fill(isHovering ? FiloTheme.accent.opacity(0.6) : Color.clear)
                    .frame(width: max(24, spec.spanLength * 0.45), height: isHovering ? 3 : 2)
                    .frame(width: spec.spanLength, height: hitThickness)
                    .contentShape(Rectangle())
                    .position(x: spec.spanStart + spec.spanLength / 2, y: spec.position)
                    .onHover { hover in
                        isHovering = hover
                        updateCursor(hover: hover, cursor: .resizeUpDown)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { val in
                                let ratio = (val.location.y - spec.originRect.minY) / max(1, spec.originRect.height)
                                onDrag(ratio)
                            }
                    )
            }
        }
        .onDisappear {
            if cursorPushed {
                cursorPushed = false
                NSCursor.pop()
            }
        }
        .animation(DesignTokens.springSnappy, value: isHovering)
    }

    private func updateCursor(hover: Bool, cursor: NSCursor) {
        if hover && !cursorPushed {
            cursorPushed = true
            cursor.push()
        } else if !hover && cursorPushed {
            cursorPushed = false
            NSCursor.pop()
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
                .font(FiloFont.label)
                .foregroundStyle(FiloTheme.textSecondary)

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(SplitLayout.allCases) { layout in
                    let active = (layout == selectedLayout)
                    Button {
                        withAnimation(DesignTokens.springBouncy) {
                            selectedLayout = layout
                        }
                        onSelect()
                    } label: {
                        VStack(spacing: 4) {
                            SplitLayoutSchematic(layout: layout, active: active)
                                .frame(width: 48, height: 32)
                            Text(layout.title)
                                .font(.system(size: 10, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? FiloTheme.accent : FiloTheme.textSecondary)
                                .lineLimit(1)
                        }
                        .frame(width: 68, height: 54)
                        .background(
                            RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
                                .fill(active ? FiloTheme.accentSoft : FiloTheme.surfaceSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: FiloTheme.radiusControl, style: .continuous)
                                .strokeBorder(active ? FiloTheme.accentBorder : FiloTheme.hairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(FiloJellyButtonStyle(scaleDown: 0.92))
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
        active ? FiloTheme.accent.opacity(0.28) : FiloTheme.statusIdle.opacity(0.28)
    }
    private var stroke: Color {
        active ? FiloTheme.accent : FiloTheme.statusIdle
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
