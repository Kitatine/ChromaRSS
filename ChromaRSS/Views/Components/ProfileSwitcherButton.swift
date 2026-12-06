import SwiftUI

/// Compact pill menu for switching between isolated reading profiles or creating a blank profile.
struct ProfileSwitcherButton: View {
    @Environment(ProfileManager.self) private var profileManager
    @Environment(\.chromaTheme) private var theme

    var body: some View {
        let active = profileManager.activeProfile
        Menu {
            Section("Reading Profiles") {
                ForEach(profileManager.profiles) { profile in
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            profileManager.select(profile)
                        }
                    } label: {
                        if profile.id == profileManager.activeProfileID {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Label(profile.name, systemImage: profile.icon)
                        }
                    }
                }
            }

            Divider()

            Button {
                profileManager.presentedSheetMode = .createBlank
            } label: {
                Label("New Blank Profile…", systemImage: "person.crop.circle.badge.plus")
            }

            Button {
                profileManager.presentedSheetMode = .manage
            } label: {
                Label("Manage Profiles…", systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: active.icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active.accentStyle.color)
                Text(active.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: 150)
            .chromaPillSurface(theme: theme, isSelected: false)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Switch Reading Profile (\(active.name))")
    }
}
