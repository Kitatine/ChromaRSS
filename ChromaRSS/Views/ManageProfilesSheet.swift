import SwiftUI

struct ManageProfilesSheet: View {
    let initialMode: ManageProfilesMode

    @Environment(\.dismiss) private var dismiss
    @Environment(ProfileManager.self) private var profileManager
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent

    @State private var newName = ""
    @State private var newIcon = "briefcase.fill"
    @State private var newColorName = AccentStyle.ocean.rawValue
    @State private var editingProfile: FeedProfile?
    @State private var editName = ""
    @State private var editIcon = FeedProfile.iconOptions[0]
    @State private var editColorName = AccentStyle.indigo.rawValue
    @State private var pendingDeleteProfile: FeedProfile?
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
                        profilesListCard
                    } else {
                        profilesListCard
                        createBlankCard
                    }
                }
                .padding(ChromaSpacing.m)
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
                    withAnimation(.snappy(duration: 0.2)) {
                        profileManager.deleteProfile(id: profile.id)
                    }
                    pendingDeleteProfile = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingDeleteProfile = nil
                }
            } message: { profile in
                Text("Delete Profile \"\(profile.name)\"? All feeds and folders inside this profile will be permanently deleted. Your Chrome extensions stay intact.")
            }
            .onAppear {
                guard !hasAppliedInitialFocus else { return }
                hasAppliedInitialFocus = true
                if initialMode == .createBlank {
                    isNewNameFocused = true
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 560)
        #else
        .presentationDetents([.large])
        #endif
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

            iconAndColorPickers(selectedIcon: $newIcon, selectedColorName: $newColorName)

            Button {
                profileManager.createBlankProfile(
                    name: trimmedNewName,
                    icon: newIcon,
                    colorName: newColorName,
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

    private func profileRow(_ profile: FeedProfile) -> some View {
        let isActive = profile.id == profileManager.activeProfileID
        let count = profileManager.feedCount(for: profile)

        return HStack(spacing: ChromaSpacing.s) {
            Button {
                profileManager.select(profile)
                dismiss()
            } label: {
                HStack(spacing: ChromaSpacing.s) {
                    ZStack {
                        Circle()
                            .fill(profile.accentStyle.color.opacity(0.18))
                            .frame(width: 36, height: 36)
                        Image(systemName: profile.icon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(profile.accentStyle.color)
                    }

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
                    profileManager.updateProfile(
                        id: profile.id,
                        name: trimmedEdit,
                        icon: editIcon,
                        colorName: editColorName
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
}

#Preview {
    ManageProfilesSheet(initialMode: .manage)
        .chromaPreviewEnvironment()
}
