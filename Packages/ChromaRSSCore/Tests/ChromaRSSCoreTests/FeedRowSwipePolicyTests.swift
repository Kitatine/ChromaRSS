import XCTest
@testable import ChromaRSSCore

final class FeedRowSwipePolicyTests: XCTestCase {
    func testFirstLeftSwipeOpensActions() {
        XCTAssertTrue(
            FeedRowSwipePolicy.shouldToggleActions(dx: -50, dy: 4, predictedDX: -70, isCurrentlyOpen: false)
        )
        XCTAssertTrue(
            FeedRowSwipePolicy.shouldToggleActions(dx: -28, dy: 3, predictedDX: -96, isCurrentlyOpen: false)
        )
    }

    func testSecondLeftSwipeClosesActions() {
        XCTAssertTrue(
            FeedRowSwipePolicy.shouldToggleActions(dx: -32, dy: 6, predictedDX: -40, isCurrentlyOpen: true)
        )
    }

    func testQuickSecondLeftFlickClosesActions() {
        XCTAssertTrue(
            FeedRowSwipePolicy.shouldToggleActions(dx: -20, dy: 5, predictedDX: -85, isCurrentlyOpen: true)
        )
    }

    func testSecondRightSwipeAlsoClosesActions() {
        XCTAssertTrue(
            FeedRowSwipePolicy.shouldToggleActions(dx: 34, dy: 4, predictedDX: 50, isCurrentlyOpen: true)
        )
    }

    func testVerticalScrollIsIgnoredInBothStates() {
        XCTAssertNil(FeedRowSwipePolicy.horizontalOffset(dx: -15, dy: -70))
        XCTAssertFalse(
            FeedRowSwipePolicy.shouldToggleActions(dx: -15, dy: -70, predictedDX: -30, isCurrentlyOpen: false)
        )
        XCTAssertFalse(
            FeedRowSwipePolicy.shouldToggleActions(dx: -15, dy: -70, predictedDX: -30, isCurrentlyOpen: true)
        )
    }
}
