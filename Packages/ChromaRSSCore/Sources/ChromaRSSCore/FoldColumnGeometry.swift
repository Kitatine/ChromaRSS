import Foundation

/// Pure value snapshot of a system division region (such as an iPhone Duo fold)
/// in the coordinate space of the laying-out container.
public struct VerticalFoldDivision: Equatable, Sendable {
    public let minX: Double
    public let width: Double
    public let height: Double
    public let isActive: Bool

    public var isVertical: Bool {
        height > width
    }

    public init(minX: Double, width: Double, height: Double, isActive: Bool) {
        self.minX = minX
        self.width = width
        self.height = height
        self.isActive = isActive
    }
}

/// Column widths and center gutter computed for a 1- or 2-column fold-aware card layout.
public struct TwoColumnSplitMetrics: Equatable, Sendable {
    public let columnCount: Int
    public let leadingWidth: Double
    public let trailingWidth: Double
    public let gutterWidth: Double

    public init(columnCount: Int, leadingWidth: Double, trailingWidth: Double, gutterWidth: Double) {
        self.columnCount = columnCount
        self.leadingWidth = leadingWidth
        self.trailingWidth = trailingWidth
        self.gutterWidth = gutterWidth
    }
}

public enum FoldColumnGeometry {
    /// Computes single- or two-column widths, aligning the gutter over an active vertical fold
    /// while ignoring horizontal folds and preserving single-column layout at accessibility text sizes.
    public static func resolve(
        containerWidth: Double,
        baseSpacing: Double = 12,
        twoColumnMinWidth: Double = 560,
        isAccessibilityTextSize: Bool = false,
        division: VerticalFoldDivision? = nil
    ) -> TwoColumnSplitMetrics {
        let clampedWidth = max(0, containerWidth)
        let spacing = max(0, baseSpacing)

        guard !isAccessibilityTextSize, clampedWidth >= twoColumnMinWidth else {
            return TwoColumnSplitMetrics(
                columnCount: 1,
                leadingWidth: clampedWidth,
                trailingWidth: 0,
                gutterWidth: 0
            )
        }

        if let div = division, div.isVertical, div.isActive, div.width > 0 {
            let gutter = max(spacing, div.width + spacing)
            let minSide: Double = 140
            let leading = max(minSide, div.minX - spacing * 0.5)
            let trailing = max(minSide, clampedWidth - leading - gutter)
            if leading + gutter + trailing <= clampedWidth + 1 {
                return TwoColumnSplitMetrics(
                    columnCount: 2,
                    leadingWidth: leading,
                    trailingWidth: trailing,
                    gutterWidth: gutter
                )
            }
            let evenHalf = max(0, (clampedWidth - gutter) * 0.5)
            return TwoColumnSplitMetrics(
                columnCount: 2,
                leadingWidth: evenHalf,
                trailingWidth: evenHalf,
                gutterWidth: gutter
            )
        }

        let evenHalf = max(0, (clampedWidth - spacing) * 0.5)
        return TwoColumnSplitMetrics(
            columnCount: 2,
            leadingWidth: evenHalf,
            trailingWidth: evenHalf,
            gutterWidth: spacing
        )
    }
}
