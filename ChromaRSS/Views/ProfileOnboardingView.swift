import SwiftUI
import ChromaRSSCore

struct ProfileOnboardingView: View {
    var isFirstLaunch: Bool = true
    var onComplete: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileManager.self) private var profileManager
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent

    @State private var includePlugins = false
    @State private var browsingPresets = false
    @State private var guideClosed = false
    @State private var selectedPresetIDs: Set<String> = ["editors-pick"]
    @State private var expandedPresetID: String? = nil
    @State private var isApplying = false

    private var selectedPresets: [ProfilePreset] {
        ProfilePreset.all.filter { selectedPresetIDs.contains($0.id) }
    }

    private var primaryButtonTitle: String {
        if isApplying {
            return "Setting Up…"
        }
        let count = selectedPresets.count
        if count == 0 {
            return "Select a Profile to Continue"
        }
        if count == 1, let single = selectedPresets.first {
            return isFirstLaunch ? "Start with \(single.name)" : "Add \(single.name)"
        }
        return isFirstLaunch ? "Create \(count) Profiles & Start" : "Add \(count) Profiles"
    }

    var body: some View {
        NavigationStack {
            if isFirstLaunch && !guideClosed {
                ReadingGuide { guideClosed = true }
                    .environment(\.guideShowsPlugins, includePlugins)
            } else if isFirstLaunch && !browsingPresets {
                ScrollView {
                    VStack(alignment: .leading, spacing: ChromaSpacing.l) {
                        Text("Choose your feeds").font(.largeTitle.bold()).fontDesign(.serif)
                        Text("Start with a curated profile or choose your own. You can change it later.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let preset = selectedPresets.first {
                            DisclosureGroup {
                                ForEach(preset.folderNames, id: \.self) { name in
                                    let group = preset.feeds.filter { $0.folder == name }
                                    DisclosureGroup("\(name) · \(group.count)") {
                                        ForEach(group) { feed in
                                            Text(feed.title)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(.vertical, 3)
                                        }
                                    }
                                    .font(.subheadline)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(preset.name).font(.headline)
                                    Text("\(preset.feeds.count) feeds · \(preset.folderNames.count) groups")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Button("Browse all profiles…") { browsingPresets = true }
                        Toggle("Show plugin controls", isOn: $includePlugins)
                            .font(.subheadline)
                        Text("Change this anytime in Settings → Explore.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Replay Quick Guide") { guideClosed = false }
                    }
                    .padding(ChromaSpacing.l)
                    .frame(maxWidth: 540, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .chromaCanvasBackground()
                .chromaSafeAreaBar(edge: .bottom) { bottomActionBar }
            } else {
                presetPicker
            }
        }
        .interactiveDismissDisabled(isFirstLaunch)
        #if os(macOS)
        .frame(minWidth: 580, idealWidth: 660, minHeight: 560, idealHeight: 680)
        #endif
    }

    private var presetPicker: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ChromaSpacing.l) {
                heroHeader
                    .frame(maxWidth: 680, alignment: .leading)

                FoldAwareCardGrid(
                    baseSpacing: ChromaSpacing.s,
                    rowSpacing: ChromaSpacing.s,
                    minTwoColumnWidth: 560,
                    uniformRowHeights: false
                ) {
                    ForEach(ProfilePreset.all) { preset in
                        presetCard(preset)
                    }
                }
            }
            .padding(ChromaSpacing.m)
            .padding(.bottom, ChromaSpacing.s)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
        .chromaCanvasBackground()
        .chromaInlineTitle()
        .toolbar {
            if isFirstLaunch {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") {
                        selectedPresetIDs = ["editors-pick"]
                        browsingPresets = false
                    }
                }
            } else {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .chromaSafeAreaBar(edge: .bottom) {
            bottomActionBar
        }
    }

    private var heroHeader: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            ZStack {
                RoundedRectangle(cornerRadius: ChromaRadius.l)
                    .fill(ChromaPalette.heroGradient)
                    .frame(width: 54, height: 54)
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .shadow(color: accent.color.opacity(0.28), radius: 10, y: 4)

            Text("Preset Reading Profiles")
                .font(.largeTitle.bold())
                .fontDesign(.serif)

            Text("Choose one or more profiles. Each has its own feeds, folders and bookmarks.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, ChromaSpacing.xs)
    }

    private func presetCard(_ preset: ProfilePreset) -> some View {
        let isSelected = selectedPresetIDs.contains(preset.id)
        let isExpanded = expandedPresetID == preset.id
        let presetAccent = AccentStyle(rawValue: preset.accentStyleName) ?? .indigo

        return VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if isSelected {
                        selectedPresetIDs.remove(preset.id)
                    } else {
                        selectedPresetIDs.insert(preset.id)
                    }
                }
            } label: {
                HStack(alignment: .top, spacing: ChromaSpacing.s) {
                    ZStack {
                        RoundedRectangle(cornerRadius: ChromaRadius.m)
                            .fill(
                                LinearGradient(
                                    colors: [presetAccent.color, presetAccent.secondaryColor],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 44, height: 44)
                        Image(systemName: preset.icon)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(preset.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if let badge = preset.badge {
                                Text(badge)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(presetAccent.color, in: Capsule())
                            }
                            Text("\(preset.feeds.count) feeds · \(preset.folderNames.count) groups")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(presetAccent.color)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(presetAccent.color.opacity(0.14), in: Capsule())
                        }
                        Text(preset.tagline)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(preset.description)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(isSelected ? presetAccent.color : Color.secondary.opacity(0.45))
                        .padding(.top, 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: ChromaSpacing.xs) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(preset.folderNames, id: \.self) { folder in
                            Label(folder, systemImage: "folder.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(theme.elevatedColor, in: Capsule())
                        }
                    }
                }
                .clipped()

                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        expandedPresetID = isExpanded ? nil : preset.id
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(isExpanded ? "Hide" : "Preview feeds")
                            .font(.caption2.weight(.semibold))
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(presetAccent.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(presetAccent.color.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    Divider().opacity(0.5)
                    ForEach(preset.feeds) { feed in
                        HStack(spacing: ChromaSpacing.xs) {
                            Image(systemName: "dot.radiowaves.up.forward")
                                .font(.caption2)
                                .foregroundStyle(presetAccent.color)
                            Text(feed.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(feed.folder)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l, isSelected: isSelected)
    }

    private var bottomActionBar: some View {
        VStack(spacing: ChromaSpacing.xs) {
            if #unavailable(iOS 26.0, macOS 26.0) {
                Divider().opacity(0.5)
            }

            Button {
                applySelectedPresets()
            } label: {
                HStack(spacing: 8) {
                    if isApplying {
                        ProgressView().controlSize(.small)
                    }
                    Text(primaryButtonTitle)
                        .font(.headline)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    selectedPresets.isEmpty ? AnyShapeStyle(Color.secondary.opacity(0.45)) : AnyShapeStyle(ChromaPalette.heroGradient),
                    in: RoundedRectangle(cornerRadius: ChromaRadius.m)
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 520)
            .disabled(selectedPresets.isEmpty || isApplying)

            if isFirstLaunch {
                Button {
                    finish()
                } label: {
                    Text("Skip & Start Blank")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .disabled(isApplying)
            }
        }
        .padding(.horizontal, ChromaSpacing.m)
        .padding(.top, ChromaSpacing.xs)
        .padding(.bottom, ChromaSpacing.s)
        .background {
            if #unavailable(iOS 26.0, macOS 26.0) {
                Rectangle().fill(.ultraThinMaterial)
            }
        }
    }

    private func applySelectedPresets() {
        let chosen = selectedPresets
        guard !chosen.isEmpty else { return }
        isApplying = true
        profileManager.applyOnboardingPresets(
            chosen,
            preferExtensionBrowser: settings.defaultOpenInExtensionBrowser
        )
        finish()
    }

    private func finish() {
        if isFirstLaunch {
            settings.showPlugins = includePlugins
        }
        settings.hasSeededStarterFeeds = true
        settings.hasCompletedOnboarding = true
        onComplete()
        dismiss()
    }
}

#Preview {
    ProfileOnboardingView()
        .chromaPreviewEnvironment()
}
