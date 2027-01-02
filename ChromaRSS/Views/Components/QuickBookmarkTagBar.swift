import SwiftUI
import ChromaRSSCore

/// Compact floating bottom bar for 1-tap tag selection immediately after quick-bookmarking.
struct QuickBookmarkTagBar: View {
    let bookmark: BookmarkItem
    let headline: String
    let suggestedTags: [String]
    var showRemoveButton: Bool = false
    var highlightSuggestedTag: Bool = false
    let onToggleTag: (String) -> Void
    let onEditMore: () -> Void
    var onRemove: (() -> Void)? = nil
    let onDismiss: () -> Void

    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent

    private var displayedTags: [String] {
        BookmarkMergeLogic.mergeTags(bookmark.tags, suggestedTags)
    }

    var body: some View {
        let activeTagLowers = Set(bookmark.tags.map { $0.lowercased() })

        VStack(alignment: .leading, spacing: ChromaSpacing.xs) {
            HStack(spacing: ChromaSpacing.xs) {
                Image(systemName: "bookmark.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ChromaPalette.starAmber)

                Text(headline)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if !bookmark.tags.isEmpty {
                    Text("\(bookmark.tags.count)")
                        .font(.caption2.bold())
                        .foregroundStyle(accent.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.color.opacity(0.14), in: Capsule())
                }

                Spacer(minLength: 4)

                Button("Edit…") {
                    onEditMore()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent.color)
                .buttonStyle(.plain)

                if showRemoveButton, let onRemove {
                    Button {
                        onRemove()
                    } label: {
                        Image(systemName: "bookmark.slash")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ChromaPalette.coral)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove Bookmark")
                }

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(displayedTags.enumerated()), id: \.element) { index, tag in
                        let isSelected = activeTagLowers.contains(tag.lowercased())
                        Button {
                            onToggleTag(tag)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isSelected ? "checkmark" : "plus")
                                    .font(.caption2.bold())
                                Text(isSelected ? "#\(tag)" : tag)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(isSelected ? .white : .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? AnyShapeStyle(accent.color) : AnyShapeStyle(theme.elevatedColor),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        isSelected ? accent.color : theme.borderColor,
                                        lineWidth: 1
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .guideFocus(highlightSuggestedTag && index == 0)
                    }
                }
                .padding(.vertical, highlightSuggestedTag ? 4 : 0)
                .padding(.horizontal, highlightSuggestedTag ? 2 : 0)
            }
        }
        .padding(.horizontal, ChromaSpacing.s)
        .padding(.vertical, ChromaSpacing.s)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
        .overlay(
            RoundedRectangle(cornerRadius: ChromaRadius.l)
                .strokeBorder(accent.color.opacity(0.28), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
    }
}
