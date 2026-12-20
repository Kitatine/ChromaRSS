import SwiftUI
import Observation

/// Shared navigation state owned above the compact/regular size-class boundary so folding,
/// unfolding, rotating, or resizing preserves the active stream, article, and bookmark.
@MainActor
@Observable
final class WorkspaceNavigationState {
    var sidebarSelection: WorkspaceSidebarItem
    var lastStreamSelection: WorkspaceSidebarItem
    var activeArticle: Article?
    var activeBookmark: BookmarkItem?
    var splitColumnVisibility: NavigationSplitViewVisibility

    init(initialSelection: WorkspaceSidebarItem = .all) {
        self.sidebarSelection = initialSelection
        self.lastStreamSelection = Self.isStreamItem(initialSelection) ? initialSelection : .all
        #if os(macOS)
        self.splitColumnVisibility = .all
        #else
        self.splitColumnVisibility = .doubleColumn
        #endif
    }

    static func isStreamItem(_ item: WorkspaceSidebarItem) -> Bool {
        switch item {
        case .unread, .today, .all, .folder, .feed:
            return true
        case .saved, .extensions, .settings:
            return false
        }
    }

    func syncFromCompactTab(_ tab: String) {
        switch tab {
        case "bookmarks":
            sidebarSelection = .saved
        case "plugins":
            sidebarSelection = .extensions
        case "settings":
            sidebarSelection = .settings
        case "stream":
            if !Self.isStreamItem(sidebarSelection) {
                sidebarSelection = lastStreamSelection
            }
        default:
            break
        }
    }

    func syncToCompactTab(for selection: WorkspaceSidebarItem, profileManager: ProfileManager) {
        switch selection {
        case .saved:
            if profileManager.activeTab != "bookmarks" {
                profileManager.activeTab = "bookmarks"
            }
        case .extensions:
            if profileManager.activeTab != "plugins" {
                profileManager.activeTab = "plugins"
            }
        case .settings:
            if profileManager.activeTab != "settings" {
                profileManager.activeTab = "settings"
            }
        case .unread, .today, .all, .folder, .feed:
            lastStreamSelection = selection
            if profileManager.activeTab != "stream" {
                profileManager.activeTab = "stream"
            }
        }
    }
}
