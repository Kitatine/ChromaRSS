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

    func testThumbArcRightSwipeOpensActions() {
        XCTAssertTrue(
            FeedRowSwipePolicy.shouldToggleActions(dx: 52, dy: 40, predictedDX: 60, isCurrentlyOpen: false)
        )
        XCTAssertTrue(
            FeedRowSwipePolicy.shouldToggleActions(dx: 70, dy: 50, predictedDX: 80, isCurrentlyOpen: false)
        )
    }

    func testMostlyVerticalReleaseDoesNotOpen() {
        XCTAssertFalse(
            FeedRowSwipePolicy.shouldToggleActions(dx: 40, dy: 60, predictedDX: 50, isCurrentlyOpen: false)
        )
    }

    func testShortRightSwipeStillDoesNotOpen() {
        XCTAssertFalse(
            FeedRowSwipePolicy.shouldToggleActions(dx: 30, dy: 2, predictedDX: 40, isCurrentlyOpen: false)
        )
        XCTAssertFalse(
            FeedRowSwipePolicy.shouldToggleActions(dx: 20, dy: 2, predictedDX: 120, isCurrentlyOpen: false)
        )
    }

    func testCommitProgress() {
        XCTAssertEqual(FeedRowSwipePolicy.commitProgress(dx: 22, isCurrentlyOpen: false), 0.5, accuracy: 0.0001)
        XCTAssertEqual(FeedRowSwipePolicy.commitProgress(dx: -100, isCurrentlyOpen: false), 1, accuracy: 0.0001)
        XCTAssertEqual(FeedRowSwipePolicy.commitProgress(dx: 14, isCurrentlyOpen: true), 0.5, accuracy: 0.0001)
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
