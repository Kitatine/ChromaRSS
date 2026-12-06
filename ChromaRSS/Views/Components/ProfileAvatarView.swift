import SwiftUI

/// Displays a reading profile's custom uploaded avatar image, falling back cleanly to its SF Symbol badge.
struct ProfileAvatarView: View {
    let profile: FeedProfile?
    var size: CGFloat = 32
    var cornerRadius: CGFloat? = nil
    var overrideImageData: Data? = nil
    var overrideIcon: String? = nil
    var overrideAccent: AccentStyle? = nil
    var isFilledBadge: Bool = false

    @Environment(ProfileManager.self) private var profileManager
    @Environment(\.chromaTheme) private var theme

    private var resolvedAccent: AccentStyle {
        overrideAccent ?? profile?.accentStyle ?? .indigo
    }

    private var resolvedIcon: String {
        overrideIcon ?? profile?.icon ?? "person.crop.circle.fill"
    }

    private var customImage: Image? {
        if let overrideImageData, let image = ProfileManager.swiftUIImage(from: overrideImageData) {
            return image
        }
        if let profile, let image = profileManager.avatarImage(for: profile) {
            return image
        }
        return nil
    }

    var body: some View {
        Group {
            if let cornerRadius {
                avatarContent(shape: RoundedRectangle(cornerRadius: cornerRadius))
            } else {
                avatarContent(shape: Circle())
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func avatarContent<S: InsettableShape>(shape: S) -> some View {
        if let customImage {
            customImage
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.45), lineWidth: max(0.8, size * 0.025))
                )
                .overlay(
                    shape.strokeBorder(theme.borderColor, lineWidth: 0.5)
                )
        } else {
            ZStack {
                if isFilledBadge {
                    shape.fill(
                        LinearGradient(
                            colors: [resolvedAccent.color, resolvedAccent.secondaryColor],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                } else {
                    shape.fill(resolvedAccent.color.opacity(0.18))
                }

                Image(systemName: resolvedIcon)
                    .font(.system(size: size * (isFilledBadge ? 0.48 : 0.46), weight: .semibold))
                    .foregroundStyle(isFilledBadge ? AnyShapeStyle(Color.white) : AnyShapeStyle(resolvedAccent.color))
            }
            .frame(width: size, height: size)
        }
    }
}
