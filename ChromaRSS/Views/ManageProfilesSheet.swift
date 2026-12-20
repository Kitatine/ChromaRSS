import SwiftUI
import SwiftData
import PhotosUI
import UniformTypeIdentifiers
import ChromaRSSCore

struct ManageProfilesSheet: View {
    let initialMode: ManageProfilesMode

    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(FeedSyncService.self) private var syncService
    @Environment(ProfileManager.self) private var profileManager
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent

    @State private var newName = ""
    @State private var newIcon = "briefcase.fill"
    @State private var newColorName = AccentStyle.ocean.rawValue
    @State private var newPhotoItem: PhotosPickerItem?
    @State private var newAvatarData: Data?

    @State private var editingProfile: FeedProfile?
    @State private var editName = ""
    @State private var editIcon = FeedProfile.iconOptions[0]
    @State private var editColorName = AccentStyle.indigo.rawValue
    @State private var editPhotoItem: PhotosPickerItem?
    @State private var editAvatarData: Data?
    @State private var editRemoveAvatar = false

    @State private var showFileImporter = false
    @State private var fileImporterForEdit = false
    @State private var importError: String?
    @State private var pendingDeleteProfile: FeedProfile?
    @State private var cachedFeedCounts: [String: Int] = [:]
    @State private var hasAppliedInitialFocus = false
    @FocusState private var isNewNameFocused: Bool

    private let suggestions = ["Work", "AI Lab", "Foreign News", "Design", "Finance"]

    private var trimmedNewName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedNewAccent: AccentStyle {
        AccentStyle(rawValue: newColorName) ?? .ocean
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ChromaSpacing.l) {
                    if let editing = editingProfile {
                        editProfileCard(editing)
                    } else if initialMode == .createBlank {
                        createBlankCard
                        presetProfilesCard
                        profilesListCard
                    } else {
                        profilesListCard
                        presetProfilesCard
                        createBlankCard
                    }
                }
                .padding(ChromaSpacing.m)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .chromaCanvasBackground()
            .navigationTitle(editingProfile != nil ? "Edit Profile" : (initialMode == .createBlank ? "New Blank Profile" : "Reading Profiles"))
            .chromaInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if editingProfile != nil {
                        Button("Back") {
                            withAnimation(.snappy(duration: 0.2)) {
                                editingProfile = nil
                            }
                        }
                    } else {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .alert(
                "Delete Profile?",
                isPresented: Binding(
                    get: { pendingDeleteProfile != nil },
                    set: { if !$0 { pendingDeleteProfile = nil } }
                ),
                presenting: pendingDeleteProfile
            ) { profile in
                Button("Delete \"\(profile.name)\"", role: .destructive) {
                    let targetID = profile.id
                    pendingDeleteProfile = nil
                    profileManager.deleteProfile(id: targetID)
                    cachedFeedCounts.removeValue(forKey: targetID)
                    reloadFeedCounts()
                }
                Button("Cancel", role: .cancel) {
                    pendingDeleteProfile = nil
                }
            } message: { profile in
                Text("Delete Profile \"\(profile.name)\"? All feeds and folders inside this profile will be permanently deleted. Your Chrome extensions stay intact.")
            }
            .alert(
                "Unable to Load Image",
                isPresented: Binding(
                    get: { importError != nil },
                    set: { if !$0 { importError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image]) { result in
                loadAvatarFromFile(result, forEditing: fileImporterForEdit)
            }
            .onChange(of: newPhotoItem) { _, item in
                guard let item else { return }
                Task { @MainActor in
                    await loadAvatarFromPhotoPicker(item, forEditing: false)
                }
            }
            .onChange(of: editPhotoItem) { _, item in
                guard let item else { return }
                Task { @MainActor in
                    await loadAvatarFromPhotoPicker(item, forEditing: true)
                }
            }
            .onAppear {
                reloadFeedCounts()
                guard !hasAppliedInitialFocus else { return }
                hasAppliedInitialFocus = true
                if initialMode == .createBlank {
                    isNewNameFocused = true
                }
            }
            .onChange(of: profileManager.profiles.map(\.id)) { _, _ in
                reloadFeedCounts()
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 560)
        #else
        .presentationDetents([.large])
        #endif
    }

    private var presetProfilesCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            HStack {
                Label("Preset Profiles", systemImage: "sparkles.rectangle.stack")
                    .font(.headline)
                Spacer()
                Button("Browse All…") {
                    dismiss()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        profileManager.isShowingOnboarding = true
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent.color)
                .buttonStyle(.plain)
            }

            Text("One-tap curated profiles with organized folders and starter feeds.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ChromaSpacing.s) {
                    ForEach(ProfilePreset.all) { preset in
                        let presetAccent = AccentStyle(rawValue: preset.accentStyleName) ?? .indigo
                        Button {
                            let created = profileManager.createPresetProfile(
                                from: preset,
                                preferExtensionBrowser: settings.defaultOpenInExtensionBrowser,
                                switchImmediately: true
                            )
                            let targetContext = profileManager.container(for: created).mainContext
                            let pid = created.id
                            Task {
                                let feeds = (try? targetContext.fetch(FetchDescriptor<Feed>(predicate: #Predicate { $0.profileID == pid }))) ?? []
                                await syncService.refreshAll(feeds: feeds, in: targetContext)
                            }
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: preset.icon)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 26, height: 26)
                                        .background(presetAccent.color.gradient, in: RoundedRectangle(cornerRadius: 7))
                                    Text(preset.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if preset.badge != nil {
                                        Spacer(minLength: 2)
                                        Image(systemName: "star.fill")
                                            .font(.caption2)
                                            .foregroundStyle(presetAccent.color)
                                    }
                                }
                                Text("\(preset.feeds.count) feeds · \(preset.folderNames.count) groups")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(presetAccent.color)
                                Text(preset.tagline)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(width: 176, alignment: .leading)
                            .padding(ChromaSpacing.s)
                            .background(theme.elevatedColor.opacity(0.72), in: RoundedRectangle(cornerRadius: ChromaRadius.m))
                            .overlay(
                                RoundedRectangle(cornerRadius: ChromaRadius.m)
                                    .strokeBorder(presetAccent.color.opacity(0.28), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private var createBlankCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            HStack(spacing: ChromaSpacing.xs) {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.headline)
                    .foregroundStyle(selectedNewAccent.color)
                Text("New Blank Profile")
                    .font(.headline)
            }

            Text("Starts completely empty (0 feeds, 0 folders). Your Chrome extensions stay available in every profile.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack(spacing: ChromaSpacing.xs) {
                Image(systemName: newIcon)
                    .foregroundStyle(selectedNewAccent.color)
                TextField("Profile name", text: $newName, prompt: Text("e.g. Work, AI Research, 外语精读"))
                    .textFieldStyle(.plain)
                    .focused($isNewNameFocused)
            }
            .padding(.horizontal, ChromaSpacing.s)
            .padding(.vertical, 10)
            .background(theme.elevatedColor.opacity(0.75), in: RoundedRectangle(cornerRadius: ChromaRadius.m))
            .overlay(
                RoundedRectangle(cornerRadius: ChromaRadius.m)
                    .strokeBorder(theme.borderColor, lineWidth: 1)
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ChromaSpacing.xs) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        let isSelected = newName == suggestion
                        Button {
                            newName = suggestion
                        } label: {
                            Text(suggestion)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .chromaPillSurface(theme: theme, isSelected: isSelected)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            avatarPickerSection(
                profile: nil,
                previewIcon: newIcon,
                previewAccent: selectedNewAccent,
                pickedData: newAvatarData,
                isRemoved: false,
                photoSelection: $newPhotoItem,
                onChooseFile: {
                    fileImporterForEdit = false
                    showFileImporter = true
                },
                onRemove: {
                    newAvatarData = nil
                    newPhotoItem = nil
                }
            )

            iconAndColorPickers(selectedIcon: $newIcon, selectedColorName: $newColorName)

            Button {
                profileManager.createBlankProfile(
                    name: trimmedNewName,
                    icon: newIcon,
                    colorName: newColorName,
                    avatarData: newAvatarData,
                    switchImmediately: true
                )
                dismiss()
            } label: {
                Label("Create Blank Profile & Switch", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(selectedNewAccent.color)
            .controlSize(.large)
            .disabled(trimmedNewName.isEmpty)
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private var profilesListCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            HStack {
                Text("Your Profiles")
                    .font(.headline)
                Spacer()
                Text("\(profileManager.profiles.count) total")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                ForEach(Array(profileManager.profiles.enumerated()), id: \.element.id) { index, profile in
                    profileRow(profile)
                    if index < profileManager.profiles.count - 1 {
                        Divider().padding(.leading, 48)
                    }
                }
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func reloadFeedCounts() {
        var counts: [String: Int] = [:]
        for profile in profileManager.profiles {
            counts[profile.id] = profileManager.feedCount(for: profile)
        }
        cachedFeedCounts = counts
    }

    private func profileRow(_ profile: FeedProfile) -> some View {
        let isActive = profile.id == profileManager.activeProfileID
        let count = cachedFeedCounts[profile.id] ?? 0

        return HStack(spacing: ChromaSpacing.s) {
            Button {
                profileManager.select(profile)
                dismiss()
            } label: {
                HStack(spacing: ChromaSpacing.s) {
                    ProfileAvatarView(profile: profile, size: 38)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(profile.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            if isActive {
                                Text("Active")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(profile.accentStyle.color, in: Capsule())
                            }
                        }

                        Text(count == 0 ? "Blank · 0 feeds" : "\(count) \(count == 1 ? "feed" : "feeds")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                editName = profile.name
                editIcon = profile.icon
                editColorName = profile.colorName
                editPhotoItem = nil
                editAvatarData = nil
                editRemoveAvatar = false
                withAnimation(.snappy(duration: 0.2)) {
                    editingProfile = profile
                }
            } label: {
                Image(systemName: "pencil.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit \(profile.name)")

            Button(role: .destructive) {
                pendingDeleteProfile = profile
            } label: {
                Image(systemName: "trash.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(profileManager.profiles.count <= 1 ? Color.secondary.opacity(0.3) : ChromaPalette.coral)
            }
            .buttonStyle(.plain)
            .disabled(profileManager.profiles.count <= 1)
            .accessibilityLabel("Delete \(profile.name)")
        }
        .padding(.vertical, ChromaSpacing.xs)
    }

    private func editProfileCard(_ profile: FeedProfile) -> some View {
        let trimmedEdit = editName.trimmingCharacters(in: .whitespacesAndNewlines)
        let editAccent = AccentStyle(rawValue: editColorName) ?? profile.accentStyle

        return VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            Text("Edit \"\(profile.name)\"")
                .font(.headline)

            HStack(spacing: ChromaSpacing.xs) {
                Image(systemName: editIcon)
                    .foregroundStyle(editAccent.color)
                TextField("Profile name", text: $editName)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, ChromaSpacing.s)
            .padding(.vertical, 10)
            .background(theme.elevatedColor.opacity(0.75), in: RoundedRectangle(cornerRadius: ChromaRadius.m))
            .overlay(
                RoundedRectangle(cornerRadius: ChromaRadius.m)
                    .strokeBorder(theme.borderColor, lineWidth: 1)
            )

            avatarPickerSection(
                profile: profile,
                previewIcon: editIcon,
                previewAccent: editAccent,
                pickedData: editAvatarData,
                isRemoved: editRemoveAvatar,
                photoSelection: $editPhotoItem,
                onChooseFile: {
                    fileImporterForEdit = true
                    showFileImporter = true
                },
                onRemove: {
                    editAvatarData = nil
                    editPhotoItem = nil
                    editRemoveAvatar = true
                }
            )

            iconAndColorPickers(selectedIcon: $editIcon, selectedColorName: $editColorName)

            HStack(spacing: ChromaSpacing.s) {
                Button("Cancel") {
                    withAnimation(.snappy(duration: 0.2)) {
                        editingProfile = nil
                    }
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)

                Button("Save Changes") {
                    let avatarUpdate: ProfileAvatarUpdate
                    if let editAvatarData {
                        avatarUpdate = .set(editAvatarData)
                    } else if editRemoveAvatar {
                        avatarUpdate = .remove
                    } else {
                        avatarUpdate = .keep
                    }
                    profileManager.updateProfile(
                        id: profile.id,
                        name: trimmedEdit,
                        icon: editIcon,
                        colorName: editColorName,
                        avatarUpdate: avatarUpdate
                    )
                    withAnimation(.snappy(duration: 0.2)) {
                        editingProfile = nil
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(editAccent.color)
                .frame(maxWidth: .infinity)
                .disabled(trimmedEdit.isEmpty)
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func iconAndColorPickers(selectedIcon: Binding<String>, selectedColorName: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            Text("Icon")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ChromaSpacing.xs) {
                    ForEach(FeedProfile.iconOptions, id: \.self) { iconName in
                        let isSelected = selectedIcon.wrappedValue == iconName
                        let activeTint = AccentStyle(rawValue: selectedColorName.wrappedValue)?.color ?? accent.color
                        Button {
                            selectedIcon.wrappedValue = iconName
                        } label: {
                            Image(systemName: iconName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .frame(width: 34, height: 34)
                                .background(
                                    isSelected ? AnyShapeStyle(activeTint) : AnyShapeStyle(theme.elevatedColor.opacity(0.85)),
                                    in: RoundedRectangle(cornerRadius: ChromaRadius.s)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ChromaRadius.s)
                                        .strokeBorder(isSelected ? activeTint : theme.borderColor, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Text("Accent Color")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: ChromaSpacing.s) {
                ForEach(AccentStyle.allCases) { style in
                    let isSelected = selectedColorName.wrappedValue == style.rawValue
                    Button {
                        selectedColorName.wrappedValue = style.rawValue
                    } label: {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [style.color, style.secondaryColor],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 28, height: 28)
                            .overlay {
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.white)
                                }
                            }
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.primary.opacity(isSelected ? 0.35 : 0.12), lineWidth: isSelected ? 2 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(style.title)
                }
            }
        }
    }

    private func avatarPickerSection(
        profile: FeedProfile?,
        previewIcon: String,
        previewAccent: AccentStyle,
        pickedData: Data?,
        isRemoved: Bool,
        photoSelection: Binding<PhotosPickerItem?>,
        onChooseFile: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        let hasCustomPhoto = pickedData != nil || (!isRemoved && profile.flatMap { profileManager.avatarImage(for: $0) } != nil)

        return HStack(spacing: ChromaSpacing.m) {
            ProfileAvatarView(
                profile: isRemoved ? nil : profile,
                size: 58,
                overrideImageData: pickedData,
                overrideIcon: previewIcon,
                overrideAccent: previewAccent
            )

            VStack(alignment: .leading, spacing: 6) {
                Text("Profile Photo")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("Custom image or pick an icon below")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack(spacing: ChromaSpacing.xs) {
                    PhotosPicker(selection: photoSelection, matching: .images, photoLibrary: .shared()) {
                        Label("Photos", systemImage: "photo.on.rectangle.angled")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        onChooseFile()
                    } label: {
                        Label("Files", systemImage: "folder")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if hasCustomPhoto {
                        Button(role: .destructive) {
                            onRemove()
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Remove Profile Photo")
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private func loadAvatarFromPhotoPicker(_ item: PhotosPickerItem, forEditing: Bool) async {
        do {
            guard let rawData = try await item.loadTransferable(type: Data.self) else {
                importError = "The selected photo could not be read."
                return
            }
            guard let normalized = ProfileManager.normalizeAvatarData(rawData) else {
                importError = "The selected photo format is not supported."
                return
            }
            if forEditing {
                editAvatarData = normalized
                editRemoveAvatar = false
                editPhotoItem = nil
            } else {
                newAvatarData = normalized
                newPhotoItem = nil
            }
        } catch {
            importError = error.localizedDescription
        }
    }

    private func loadAvatarFromFile(_ result: Result<URL, Error>, forEditing: Bool) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let rawData = try Data(contentsOf: url)
            guard let normalized = ProfileManager.normalizeAvatarData(rawData) else {
                importError = "Selected file is not a valid image."
                return
            }
            if forEditing {
                editAvatarData = normalized
                editRemoveAvatar = false
            } else {
                newAvatarData = normalized
            }
        } catch {
            if (error as NSError).code != NSUserCancelledError {
                importError = error.localizedDescription
            }
        }
    }
}

#Preview {
    ManageProfilesSheet(initialMode: .manage)
        .chromaPreviewEnvironment()
}
