import XCTest
@testable import ChromaRSSCore

final class FoldColumnGeometryTests: XCTestCase {
    func testCompactWidthUsesSingleColumn() {
        let metrics = FoldColumnGeometry.resolve(containerWidth: 390, baseSpacing: 12, twoColumnMinWidth: 560)
        XCTAssertEqual(metrics.columnCount, 1)
        XCTAssertEqual(metrics.leadingWidth, 390, accuracy: 0.01)
        XCTAssertEqual(metrics.trailingWidth, 0, accuracy: 0.01)
        XCTAssertEqual(metrics.gutterWidth, 0, accuracy: 0.01)
    }

    func testAccessibilityTextSizeForcesSingleColumnOnWideDisplay() {
        let metrics = FoldColumnGeometry.resolve(
            containerWidth: 900,
            baseSpacing: 12,
            twoColumnMinWidth: 560,
            isAccessibilityTextSize: true
        )
        XCTAssertEqual(metrics.columnCount, 1)
        XCTAssertEqual(metrics.leadingWidth, 900, accuracy: 0.01)
    }

    func testFlatWideDisplayUsesEvenTwoColumns() {
        let metrics = FoldColumnGeometry.resolve(containerWidth: 760, baseSpacing: 12, twoColumnMinWidth: 560)
        XCTAssertEqual(metrics.columnCount, 2)
        XCTAssertEqual(metrics.gutterWidth, 12, accuracy: 0.01)
        XCTAssertEqual(metrics.leadingWidth, 374, accuracy: 0.01)
        XCTAssertEqual(metrics.trailingWidth, 374, accuracy: 0.01)
    }

    func testActiveVerticalFoldPlacesGutterOverFold() {
        let fold = VerticalFoldDivision(minX: 370, width: 24, height: 800, isActive: true)
        let metrics = FoldColumnGeometry.resolve(
            containerWidth: 760,
            baseSpacing: 12,
            twoColumnMinWidth: 560,
            division: fold
        )
        XCTAssertEqual(metrics.columnCount, 2)
        XCTAssertGreaterThanOrEqual(metrics.gutterWidth, 36)
        XCTAssertEqual(metrics.leadingWidth, 364, accuracy: 0.01)
        XCTAssertEqual(metrics.trailingWidth, 360, accuracy: 0.01)
        XCTAssertEqual(metrics.leadingWidth + metrics.gutterWidth + metrics.trailingWidth, 760, accuracy: 0.01)
    }

    func testInactiveVerticalFoldKeepsEvenSplitWithoutJumping() {
        let fold = VerticalFoldDivision(minX: 0, width: 0, height: 800, isActive: false)
        let metrics = FoldColumnGeometry.resolve(
            containerWidth: 760,
            baseSpacing: 12,
            twoColumnMinWidth: 560,
            division: fold
        )
        XCTAssertEqual(metrics.columnCount, 2)
        XCTAssertEqual(metrics.gutterWidth, 12, accuracy: 0.01)
        XCTAssertEqual(metrics.leadingWidth, metrics.trailingWidth, accuracy: 0.01)
    }

    func testHorizontalFoldIsIgnoredForColumns() {
        let fold = VerticalFoldDivision(minX: 0, width: 800, height: 24, isActive: true)
        let metrics = FoldColumnGeometry.resolve(
            containerWidth: 760,
            baseSpacing: 12,
            twoColumnMinWidth: 560,
            division: fold
        )
        XCTAssertEqual(metrics.columnCount, 2)
        XCTAssertEqual(metrics.gutterWidth, 12, accuracy: 0.01)
        XCTAssertEqual(metrics.leadingWidth, 374, accuracy: 0.01)
        XCTAssertEqual(metrics.trailingWidth, 374, accuracy: 0.01)
    }
}
