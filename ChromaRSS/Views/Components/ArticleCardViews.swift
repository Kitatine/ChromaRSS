import SwiftUI
import ChromaRSSCore

struct SmartStreamTile: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    let count: Int
    @Environment(\.chromaTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            HStack {
                Image(systemName: systemImage)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                Text("\(count)")
                    .font(.title2.bold())
                    .fontDesign(.rounded)
                    .foregroundStyle(.primary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(ChromaSpacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }
}

struct FeedDisplayMeta: Equatable, Sendable {
    let title: String
    let folderName: String?
    let siteURL: String?
    let iconURL: String?
}

struct MagazineArticleRow: View {
    let article: Article
    var feedMeta: FeedDisplayMeta? = nil
    var isSelected: Bool = false
    var isBookmarked: Bool = false
    var duplicateSources: [String] = []
    var hasComments: Bool = false
    var onQuickBookmark: (() -> Void)? = nil

    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaHeadlineDesign) private var headlineDesign

    var body: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.xs) {
            ArticleSourceLine(
                article: article,
                feedMeta: feedMeta,
                isBookmarked: isBookmarked,
                duplicateSources: duplicateSources,
                hasComments: hasComments,
                onQuickBookmark: onQuickBookmark
            )

            HStack(alignment: .top, spacing: ChromaSpacing.s) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(article.title)
                        .font(.headline)
                        .fontDesign(headlineDesign.fontDesign)
                        .foregroundStyle(article.isRead ? .secondary : .primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)

                    if let excerpt = articleExcerpt, !excerpt.isEmpty {
                        Text(excerpt)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let imageURL = article.imageURL, let url = URL(string: imageURL) {
                    ArticleThumbnail(url: url, seed: article.feedURL, width: 82, height: 82)
                }
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l, isSelected: isSelected)
        .contentShape(Rectangle())
    }

    private var articleExcerpt: String? {
        ArticleExcerptCache.shared.excerpt(for: article, maxLength: 180)
    }
}

struct HeroCardArticleView: View {
    let article: Article
    var feedMeta: FeedDisplayMeta? = nil
    var isSelected: Bool = false
    var isBookmarked: Bool = false
    var duplicateSources: [String] = []
    var hasComments: Bool = false
    var onOpen: (() -> Void)? = nil
    let onToggleRead: () -> Void
    let onToggleStar: () -> Void

    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaHeadlineDesign) private var headlineDesign
    @Environment(\.chromaAccent) private var accent

    private var effectiveBookmarked: Bool {
        isBookmarked || article.isStarred
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                onOpen?()
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    heroBanner
                    VStack(alignment: .leading, spacing: ChromaSpacing.xs) {
                        ArticleSourceLine(
                            article: article,
                            feedMeta: feedMeta,
                            duplicateSources: duplicateSources,
                            hasComments: hasComments
                        )

                        Text(article.title)
                            .font(.title3.bold())
                            .fontDesign(headlineDesign.fontDesign)
                            .foregroundStyle(article.isRead ? .secondary : .primary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)

                        if let excerpt = articleExcerpt, !excerpt.isEmpty {
                            Text(excerpt)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .padding([.top, .horizontal], ChromaSpacing.m)
                    .padding(.bottom, ChromaSpacing.xs)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider()
                .padding(.horizontal, ChromaSpacing.m)

            HStack(spacing: ChromaSpacing.m) {
                Button(effectiveBookmarked ? "Saved" : "Bookmark",
                       systemImage: effectiveBookmarked ? "bookmark.fill" : "bookmark",
                       action: onToggleStar)
                    .foregroundStyle(effectiveBookmarked ? ChromaPalette.starAmber : .secondary)
                Button(article.isRead ? "Mark Unread" : "Mark Read",
                       systemImage: article.isRead ? "circle" : "checkmark.circle",
                       action: onToggleRead)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onOpen?()
                } label: {
                    Label("Open + Plugins", systemImage: "puzzlepiece.extension")
                        .foregroundStyle(accent.color)
                }
            }
            .font(.caption.weight(.medium))
            .buttonStyle(.borderless)
            .padding(.horizontal, ChromaSpacing.m)
            .padding(.vertical, ChromaSpacing.s)
        }
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.xl, isSelected: isSelected)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var heroBanner: some View {
        if let imageURL = article.imageURL, let url = URL(string: imageURL) {
            CachedAsyncImage(url: url, maxPixelSize: 900) {
                gradientPlaceholder
            }
            .frame(height: 170)
            .frame(maxWidth: .infinity)
            .clipped()
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: ChromaRadius.xl, topTrailingRadius: ChromaRadius.xl))
        } else {
            let pair = ChromaPalette.gradientColors(for: article.feedURL)
            LinearGradient(colors: [pair.0.opacity(0.85), pair.1.opacity(0.65)], startPoint: .leading, endPoint: .trailing)
                .frame(height: 6)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: ChromaRadius.xl, topTrailingRadius: ChromaRadius.xl))
        }
    }

    private var gradientPlaceholder: some View {
        let pair = ChromaPalette.gradientColors(for: article.feedURL)
        return LinearGradient(colors: [pair.0.opacity(0.25), pair.1.opacity(0.15)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var articleExcerpt: String? {
        ArticleExcerptCache.shared.excerpt(for: article, maxLength: 240)
    }
}

struct CompactArticleRow: View {
    let article: Article
    var feedMeta: FeedDisplayMeta? = nil
    var isSelected: Bool = false
    var isBookmarked: Bool = false
    var duplicateSources: [String] = []
    var hasComments: Bool = false
    var onQuickBookmark: (() -> Void)? = nil

    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaHeadlineDesign) private var headlineDesign
    @Environment(\.chromaAccent) private var accent

    private var effectiveBookmarked: Bool {
        isBookmarked || article.isStarred
    }

    var body: some View {
        let resolvedTitle = feedMeta?.title ?? article.feed?.title ?? article.title
        let resolvedSiteURL = feedMeta?.siteURL ?? article.feed?.siteURL
        let resolvedIconURL = feedMeta?.iconURL ?? article.feed?.iconURL

        HStack(spacing: ChromaSpacing.s) {
            Circle()
                .fill(article.isRead ? Color.clear : accent.color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)

            FeedAvatarView(
                title: resolvedTitle,
                siteURL: resolvedSiteURL,
                feedURL: article.feedURL,
                iconURL: resolvedIconURL,
                size: 20
            )

            Text(article.title)
                .font(.subheadline.weight(article.isRead ? .regular : .semibold))
                .fontDesign(headlineDesign.fontDesign)
                .foregroundStyle(article.isRead ? .secondary : .primary)
                .lineLimit(1)

            Spacer(minLength: ChromaSpacing.xs)

            if !duplicateSources.isEmpty {
                Text("+\(duplicateSources.count)")
                    .font(.caption2.bold())
                    .foregroundStyle(accent.color)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(accent.color.opacity(0.12), in: Capsule())
                    .accessibilityLabel("Also on \(duplicateSources.joined(separator: ", "))")
            }

            if hasComments {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Has Community Discussion")
            }

            if let date = article.publishedAt {
                Text(CompactDateFormatter.relativeString(from: date))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            if let onQuickBookmark {
                QuickBookmarkRowButton(
                    isBookmarked: effectiveBookmarked,
                    action: onQuickBookmark
                )
            } else if effectiveBookmarked {
                Image(systemName: "bookmark.fill")
                    .font(.caption)
                    .foregroundStyle(ChromaPalette.starAmber)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, ChromaSpacing.m)
        .padding(.vertical, ChromaSpacing.s)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.m, isSelected: isSelected)
        .contentShape(Rectangle())
    }
}

private struct ArticleSourceLine: View {
    let article: Article
    var feedMeta: FeedDisplayMeta? = nil
    var isBookmarked: Bool = false
    var duplicateSources: [String] = []
    var hasComments: Bool = false
    var onQuickBookmark: (() -> Void)? = nil
    @Environment(\.chromaAccent) private var accent

    private var effectiveBookmarked: Bool {
        isBookmarked || article.isStarred
    }

    var body: some View {
        let resolvedTitle = feedMeta?.title ?? article.feed?.title ?? "Subscription"
        let resolvedFolder = feedMeta != nil ? feedMeta?.folderName : article.feed?.folderName
        let resolvedSiteURL = feedMeta != nil ? feedMeta?.siteURL : article.feed?.siteURL
        let resolvedIconURL = feedMeta != nil ? feedMeta?.iconURL : article.feed?.iconURL

        HStack(spacing: 6) {
            if !article.isRead {
                Circle()
                    .fill(accent.color)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            FeedAvatarView(
                title: resolvedTitle,
                siteURL: resolvedSiteURL,
                feedURL: article.feedURL,
                iconURL: resolvedIconURL,
                size: 18
            )
            Text(resolvedTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let folder = resolvedFolder, !folder.isEmpty {
                Text(folder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                    .lineLimit(1)
            }
            if !duplicateSources.isEmpty {
                Text("+\(duplicateSources.count)")
                    .font(.caption2.bold())
                    .foregroundStyle(accent.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent.color.opacity(0.12), in: Capsule())
                    .help("Also on \(duplicateSources.joined(separator: ", "))")
                    .accessibilityLabel("Also on \(duplicateSources.joined(separator: ", "))")
            }
            if hasComments {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Has Community Discussion")
            }
            Spacer(minLength: 0)
            if let date = article.publishedAt {
                Text(CompactDateFormatter.relativeString(from: date))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            if let onQuickBookmark {
                QuickBookmarkRowButton(
                    isBookmarked: effectiveBookmarked,
                    action: onQuickBookmark
                )
            } else if effectiveBookmarked {
                Image(systemName: "bookmark.fill")
                    .font(.caption)
                    .foregroundStyle(ChromaPalette.starAmber)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct QuickBookmarkRowButton: View {
    let isBookmarked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isBookmarked ? ChromaPalette.starAmber : .secondary)
                .frame(width: 26, height: 24)
                .background(
                    (isBookmarked ? ChromaPalette.starAmber.opacity(0.14) : Color.secondary.opacity(0.08)),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityLabel(isBookmarked ? "Remove Bookmark" : "Quick Bookmark")
    }
}

private struct ArticleThumbnail: View {
    let url: URL
    let seed: String
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        let pair = ChromaPalette.gradientColors(for: seed)
        CachedAsyncImage(url: url, maxPixelSize: Int(max(width, height) * 3)) {
            LinearGradient(colors: [pair.0.opacity(0.22), pair.1.opacity(0.14)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: ChromaRadius.m))
        .accessibilityHidden(true)
    }
}
