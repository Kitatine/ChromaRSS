import Foundation

/// Pure gesture math & thresholds for expanding/dismissing feed action trays in the drawer.
public enum FeedRowSwipePolicy {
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

        if isCurrentlyOpen {
            guard absDX > absDY * 1.15, absDY < 56 else { return false }
            return absDX >= 28 || (absDX >= 16 && absPredicted >= 64)
        } else {
            guard absDX > absDY * 1.35, absDY < 48 else { return false }
            return absDX >= 44 || (absDX >= 24 && absPredicted >= 88)
        }
    }
}
