import Foundation

/// Pure gesture math & thresholds for expanding/dismissing feed action trays in the drawer.
public enum FeedRowSwipePolicy {
    /// Horizontal travel needed to open the action tray on release.
    public static let openDistance: Double = 44
    /// Horizontal travel needed to close an open action tray on release.
    public static let closeDistance: Double = 28

    /// Returns a rubber-banded horizontal offset for an active horizontal drag, or `nil`
    /// if the gesture is still within deadzone or predominantly vertical.
    public static func horizontalOffset(dx: Double, dy: Double) -> Double? {
        let absDX = abs(dx)
        let absDY = abs(dy)
        guard absDX >= 12, absDX > absDY * 1.35, absDY < 44 else {
            return nil
        }
        let effective = absDX - 12
        let magnitude = min(56.0, effective * 0.62)
        return dx >= 0 ? magnitude : -magnitude
    }

    /// Determines whether releasing a drag should toggle the feed action tray.
    /// The pan recognizer already locked to a horizontal direction when it began, so on release
    /// only gestures that turned clearly vertical are rejected; a natural thumb arc still counts.
    /// Closing (`isCurrentlyOpen == true`) is intentionally more forgiving so a second
    /// quick left or right swipe always dismisses the actions naturally.
    public static func shouldToggleActions(
        dx: Double,
        dy: Double,
        predictedDX: Double,
        isCurrentlyOpen: Bool
    ) -> Bool {
        let absDX = abs(dx)
        let absDY = abs(dy)
        let absPredicted = abs(predictedDX)

        guard absDX >= absDY else { return false }
        if isCurrentlyOpen {
            return absDX >= closeDistance || (absDX >= 16 && absPredicted >= 64)
        } else {
            return absDX >= openDistance || (absDX >= 24 && absPredicted >= 88)
        }
    }

    /// 0...1 progress toward the release distance that toggles the tray, so the swipe hint
    /// only reads fully opaque once letting go will actually act.
    public static func commitProgress(dx: Double, isCurrentlyOpen: Bool) -> Double {
        min(1, abs(dx) / (isCurrentlyOpen ? closeDistance : openDistance))
    }
}
