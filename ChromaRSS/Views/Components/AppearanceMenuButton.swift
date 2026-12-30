import SwiftUI

struct AppearanceMenuButton: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        Menu {
            Picker("Material", selection: $s.surfaceStyle) {
                ForEach(SurfaceStyle.allCases) { style in
                    Label(style.title, systemImage: style.systemImage).tag(style)
                }
            }
            Picker("Accent Color", selection: $s.accentStyle) {
                ForEach(AccentStyle.allCases) { accent in
                    Label(accent.title, systemImage: "circle.fill")
                        .tint(accent.color)
                        .tag(accent)
                }
            }
            Divider()
            Picker("Layout", selection: $s.streamLayout) {
                ForEach(StreamLayoutMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.systemImage).tag(mode)
                }
            }
            Picker("Typography", selection: $s.headlineDesign) {
                ForEach(HeadlineDesign.allCases) { design in
                    Text(design.title).tag(design)
                }
            }
            Picker("Theme", selection: $s.readerTheme) {
                ForEach(ReaderTheme.allCases) { theme in
                    Label(theme.title, systemImage: theme.systemImage).tag(theme)
                }
            }
        } label: {
            Label("Appearance", systemImage: "sparkles")
                .labelStyle(.iconOnly)
        }
    }
}

enum StreamFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unread = "Unread"
    case saved = "Saved"
    case today = "Today"

    var id: String { rawValue }
}

struct FilterPillBar: View {
    @Binding var selection: StreamFilter
    let unreadCount: Int
    var onMarkAllRead: (() -> Void)? = nil
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ChromaSpacing.xs) {
                ForEach(StreamFilter.allCases) { item in
                    let isSelected = selection == item
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            selection = item
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(item.rawValue)
                            if item == .unread && unreadCount > 0 {
                                Text("\(unreadCount)")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(isSelected ? Color.white.opacity(0.24) : accent.color.opacity(0.16),
                                                in: Capsule())
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .chromaPillSurface(theme: theme, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                }

                if unreadCount > 0, let onMarkAllRead {
                    Button(action: onMarkAllRead) {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle")
                                .foregroundStyle(accent.color)
                            Text("Read All")
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .chromaPillSurface(theme: theme, isSelected: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Mark all as read")
                }
            }
            .padding(.horizontal, ChromaSpacing.m)
            .padding(.vertical, ChromaSpacing.xs)
        }
        .clipped()
    }
}
