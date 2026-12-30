import SwiftUI
import ChromaRSSCore

/// Two-column card layout that keeps a single column on narrow widths or accessibility text sizes,
/// reflows into two columns when space allows, and aligns the gutter over an active vertical fold.
struct FoldAwareTwoColumnLayout: Layout {
    var baseSpacing: CGFloat = ChromaSpacing.s
    var rowSpacing: CGFloat = ChromaSpacing.s
    var twoColumnMinWidth: CGFloat = 560
    var isAccessibilityTextSize: Bool = false
    var division: VerticalFoldDivision? = nil
    var uniformRowHeights: Bool = false

    nonisolated func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let containerWidth = proposal.width ?? twoColumnMinWidth
        let metrics = FoldColumnGeometry.resolve(
            containerWidth: Double(containerWidth),
            baseSpacing: Double(baseSpacing),
            twoColumnMinWidth: Double(twoColumnMinWidth),
            isAccessibilityTextSize: isAccessibilityTextSize,
            division: division
        )

        if metrics.columnCount == 1 {
            let colWidth = CGFloat(metrics.leadingWidth)
            var totalHeight: CGFloat = 0
            for (index, subview) in subviews.enumerated() {
                let size = subview.sizeThatFits(ProposedViewSize(width: colWidth, height: nil))
                totalHeight += size.height
                if index < subviews.count - 1 {
                    totalHeight += rowSpacing
                }
            }
            return CGSize(width: containerWidth, height: totalHeight)
        }

        let leadingWidth = CGFloat(metrics.leadingWidth)
        let trailingWidth = CGFloat(metrics.trailingWidth)

        if uniformRowHeights {
            var totalHeight: CGFloat = 0
            let rowCount = (subviews.count + 1) / 2
            for row in 0..<rowCount {
                let leftIndex = row * 2
                let rightIndex = leftIndex + 1
                var rowHeight = subviews[leftIndex].sizeThatFits(ProposedViewSize(width: leadingWidth, height: nil)).height
                if rightIndex < subviews.count {
                    let rightHeight = subviews[rightIndex].sizeThatFits(ProposedViewSize(width: trailingWidth, height: nil)).height
                    rowHeight = max(rowHeight, rightHeight)
                }
                totalHeight += rowHeight
                if row < rowCount - 1 {
                    totalHeight += rowSpacing
                }
            }
            return CGSize(width: containerWidth, height: totalHeight)
        }

        var leftHeight: CGFloat = 0
        var rightHeight: CGFloat = 0
        var leftCount = 0
        var rightCount = 0
        for subview in subviews {
            if leftHeight <= rightHeight {
                let h = subview.sizeThatFits(ProposedViewSize(width: leadingWidth, height: nil)).height
                leftHeight += (leftCount > 0 ? rowSpacing : 0) + h
                leftCount += 1
            } else {
                let h = subview.sizeThatFits(ProposedViewSize(width: trailingWidth, height: nil)).height
                rightHeight += (rightCount > 0 ? rowSpacing : 0) + h
                rightCount += 1
            }
        }
        return CGSize(width: containerWidth, height: max(leftHeight, rightHeight))
    }

    nonisolated func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard !subviews.isEmpty else { return }
        let metrics = FoldColumnGeometry.resolve(
            containerWidth: Double(bounds.width),
            baseSpacing: Double(baseSpacing),
            twoColumnMinWidth: Double(twoColumnMinWidth),
            isAccessibilityTextSize: isAccessibilityTextSize,
            division: division
        )

        if metrics.columnCount == 1 {
            let colWidth = CGFloat(metrics.leadingWidth)
            var y = bounds.minY
            for (index, subview) in subviews.enumerated() {
                let size = subview.sizeThatFits(ProposedViewSize(width: colWidth, height: nil))
                subview.place(
                    at: CGPoint(x: bounds.minX, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: colWidth, height: size.height)
                )
                y += size.height
                if index < subviews.count - 1 {
                    y += rowSpacing
                }
            }
            return
        }

        let leadingWidth = CGFloat(metrics.leadingWidth)
        let trailingWidth = CGFloat(metrics.trailingWidth)
        let trailingX = bounds.minX + leadingWidth + CGFloat(metrics.gutterWidth)

        if uniformRowHeights {
            var y = bounds.minY
            let rowCount = (subviews.count + 1) / 2
            for row in 0..<rowCount {
                let leftIndex = row * 2
                let rightIndex = leftIndex + 1
                var rowHeight = subviews[leftIndex].sizeThatFits(ProposedViewSize(width: leadingWidth, height: nil)).height
                if rightIndex < subviews.count {
                    let rightHeight = subviews[rightIndex].sizeThatFits(ProposedViewSize(width: trailingWidth, height: nil)).height
                    rowHeight = max(rowHeight, rightHeight)
                }
                subviews[leftIndex].place(
                    at: CGPoint(x: bounds.minX, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: leadingWidth, height: rowHeight)
                )
                if rightIndex < subviews.count {
                    subviews[rightIndex].place(
                        at: CGPoint(x: trailingX, y: y),
                        anchor: .topLeading,
                        proposal: ProposedViewSize(width: trailingWidth, height: rowHeight)
                    )
                }
                y += rowHeight + rowSpacing
            }
            return
        }

        var leftY = bounds.minY
        var rightY = bounds.minY
        for subview in subviews {
            if leftY <= rightY {
                let h = subview.sizeThatFits(ProposedViewSize(width: leadingWidth, height: nil)).height
                subview.place(
                    at: CGPoint(x: bounds.minX, y: leftY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: leadingWidth, height: h)
                )
                leftY += h + rowSpacing
            } else {
                let h = subview.sizeThatFits(ProposedViewSize(width: trailingWidth, height: nil)).height
                subview.place(
                    at: CGPoint(x: trailingX, y: rightY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: trailingWidth, height: h)
                )
                rightY += h + rowSpacing
            }
        }
    }
}

/// Container that observes vertical fold divisions on iOS 27.1+ (such as iPhone Duo) and feeds
/// them into `FoldAwareTwoColumnLayout`, falling back to responsive width-based columns earlier.
struct FoldAwareCardGrid<Content: View>: View {
    var baseSpacing: CGFloat = ChromaSpacing.s
    var rowSpacing: CGFloat = ChromaSpacing.s
    var minTwoColumnWidth: CGFloat = 560
    var allowOnCompactWidth: Bool = false
    var uniformRowHeights: Bool = false
    @ViewBuilder var content: () -> Content

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var verticalDivision: VerticalFoldDivision?

    private var effectiveMinWidth: CGFloat {
        if !allowOnCompactWidth && horizontalSizeClass == .compact {
            return .greatestFiniteMagnitude
        }
        return minTwoColumnWidth
    }

    var body: some View {
        let layout = FoldAwareTwoColumnLayout(
            baseSpacing: baseSpacing,
            rowSpacing: rowSpacing,
            twoColumnMinWidth: effectiveMinWidth,
            isAccessibilityTextSize: dynamicTypeSize.isAccessibilitySize,
            division: verticalDivision,
            uniformRowHeights: uniformRowHeights
        )

        #if os(iOS)
        if #available(iOS 27.1, *) {
            layout {
                content()
            }
            .onGeometryChange(for: VerticalFoldDivision?.self) { proxy in
                let divisions = proxy.reservedRegions(kind: .division, options: .includeInactive)
                guard let firstVertical = divisions.first(where: { $0.frame.height > $0.frame.width }) else {
                    return nil
                }
                return VerticalFoldDivision(
                    minX: Double(firstVertical.frame.minX),
                    width: Double(firstVertical.frame.width),
                    height: Double(firstVertical.frame.height),
                    isActive: firstVertical.isActive
                )
            } action: { newValue in
                if verticalDivision != newValue {
                    verticalDivision = newValue
                }
            }
        } else {
            layout {
                content()
            }
        }
        #else
        layout {
            content()
        }
        #endif
    }
}
