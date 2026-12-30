import SwiftUI
import SwiftData

/// Only installed on the disposable practice drawer and its bookmark list.
@MainActor @Observable
final class SidebarLesson {
    enum Step { case edge, expand, swipe, pin, find, filter, tag, noMatch, finished }
    var step = Step.edge
    var snippetID: UUID?
    var snippetTag: String?
    var isExample = false
    let target = GuideStory.preset?.feeds.first

    var hint: String {
        switch step {
        case .edge: "In Stream, swipe right from the left edge or tap the menu. In an article, that swipe goes back."
        case .expand: "Tap the arrow to expand \(target?.folder ?? "the group"). Tapping its name opens all its articles."
        case .swipe:
            #if os(macOS)
            "On iPhone, swipe either way on a feed. Here, click Show Actions. On Mac, right-click a feed to pin it."
            #else
            "Swipe left or right on the highlighted feed to reveal its actions."
            #endif
        case .pin: "Tap Pin to keep this feed at the top. A second swipe closes the actions."
        case .find: "Pinned. Tap Bookmarks to find \(isExample ? "a sample snippet" : "what you saved")."
        case .filter: "Choose Snippets to see just the words you saved. Pages shows entire articles."
        case .tag: "Tap #\(snippetTag ?? "") to filter by tag."
        case .noMatch: "Clear the search or reset the filters to bring your snippet back."
        case .finished: "You found the snippet. Replay any lesson from Settings."
        }
    }

    func revealActions(_ open: Bool) {
        if step == .swipe || step == .pin { step = open ? .pin : .swipe }
    }
}

struct SidebarGuide: View {
    let story: GuideStory
    let close: () -> Void
    @Environment(ProfileManager.self) private var profiles
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lesson = SidebarLesson()
    @State private var isOpen = false
    @State private var selection = WorkspaceSidebarItem.all
    @State private var prepared = false
    @State private var selected: BookmarkItem?
    @State private var drawerCueStep: SidebarLesson.Step?

    private var barInfo: (title: String, number: Int, total: Int) {
        let findTotal = lesson.snippetTag == nil ? 2 : 3
        return switch lesson.step {
        case .edge: ("Sidebar", 1, 4)
        case .expand: ("Sidebar", 2, 4)
        case .swipe: ("Sidebar", 3, 4)
        case .pin: ("Sidebar", 4, 4)
        case .find: ("Find Snippet", 1, findTotal)
        case .filter: ("Find Snippet", 2, findTotal)
        case .tag, .noMatch, .finished: ("Find Snippet", findTotal, findTotal)
        }
    }

    private var streamOrDrawerCue: GuideCue? {
        if !isOpen {
            guard lesson.step == .edge else { return nil }
            #if os(macOS)
            return GuideCue(message: "Click the menu button to open Sidebar", shade: 0.55)
            #else
            return GuideCue(
                message: "Swipe from the left edge to open Sidebar",
                symbol: "arrow.right",
                shade: 0.55,
                alternative: "Or tap the menu",
                perform: openDrawer
            )
            #endif
        }
        return switch drawerCueStep {
        case .expand:
            GuideCue(
                message: "Tap the arrow to expand \(lesson.target?.folder ?? "the group")",
                shade: 0.55
            )
        case .swipe:
            #if os(macOS)
            GuideCue(
                message: "Click Show Actions to reveal feed controls",
                shade: 0.55,
                prefersAbove: true,
                alternative: "Show Actions",
                perform: { lesson.step = .pin }
            )
            #else
            GuideCue(
                message: "Swipe left or right on this feed",
                symbol: "hand.draw",
                shade: 0.55,
                prefersAbove: true,
                alternative: "Show Actions",
                perform: { lesson.step = .pin }
            )
            #endif
        case .pin:
            GuideCue(message: "Tap Pin to keep this feed at the top", shade: 0.55)
        case .find:
            GuideCue(
                message: lesson.isExample
                    ? "Pinned! Tap Bookmarks to find a sample snippet"
                    : "Pinned! Tap Bookmarks to find your snippet",
                shade: 0.55
            )
        default:
            nil
        }
    }

    private var bookmarksCue: GuideCue? {
        switch lesson.step {
        case .filter:
            GuideCue(message: "Tap Snippets to show only saved quotes", shade: 0.50)
        case .tag:
            GuideCue(message: "Tap #\(lesson.snippetTag ?? "") to filter by tag", shade: 0.38)
        case .noMatch:
            GuideCue(message: "Tap Reset Filters to bring your snippet back", shade: 0.35)
        default:
            nil
        }
    }

    var body: some View {
        let bar = barInfo
        VStack(spacing: 0) {
            GuideBar(
                title: bar.title,
                number: bar.number,
                total: bar.total,
                finished: lesson.step == .finished,
                close: close
            )
            if selection == .saved {
                if lesson.step == .finished {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(ChromaPalette.emerald)
                        Text("Found your snippet. Replay any lesson anytime in Settings.")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(ChromaPalette.emerald.opacity(0.12))
                    .overlay(alignment: .bottom) { Divider() }
                }
                NavigationStack {
                    BookmarksView(profileID: profiles.activeProfileID, selectedBookmark: $selected)
                        .guideSpotlight(bookmarksCue)
                }
            } else {
                practiceStream
            }
        }
        .chromaCanvasBackground()
        .environment(lesson)
        .onAppear(perform: prepare)
        .onChange(of: lesson.step) { _, _ in
            AccessibilityNotification.Announcement(lesson.hint).post()
        }
    }

    private var practiceStream: some View {
        let openAction: (() -> Void)? = isOpen ? nil : { openDrawer() }
        return GeometryReader { proxy in
            ScrollViewReader { scroll in
                ZStack(alignment: .leading) {
                    PracticeStream(openDrawer: openAction)
                        .accessibilityHidden(isOpen)

                    if isOpen {
                        Color.black.opacity(0.4)
                            .onTapGesture(perform: closeDrawer)
                        DrawerOverlayHost(
                            drawerWidth: min(proxy.size.width * 0.84, 340),
                            streamSelection: $selection,
                            isDrawerOpen: $isOpen,
                            onSelectTab: { _ in },
                            onClose: { closeDrawer() }
                        )
                    } else {
                        DrawerOpenGestureZone(openDrawer: { openDrawer() })
                            .overlay {
                                Image(systemName: "arrow.right.circle.fill")
                                    .font(.title)
                                    .foregroundStyle(.white, Color.accentColor)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                    }
                }
                .guideSpotlight(streamOrDrawerCue)
                .task(id: "\(isOpen)|\(lesson.step)") {
                    await updateDrawerCue(using: scroll)
                }
            }
        }
    }

    private func updateDrawerCue(using scroll: ScrollViewProxy) async {
        if !isOpen {
            drawerCueStep = lesson.step == .edge ? .edge : nil
            return
        }
        let target = lesson.step
        switch target {
        case .expand, .swipe, .pin, .find:
            break
        default:
            drawerCueStep = nil
            return
        }
        drawerCueStep = nil
        do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        let animation: Animation? = reduceMotion ? nil : .snappy(duration: 0.22)
        withAnimation(animation) {
            scroll.scrollTo(target, anchor: .center)
        }
        do { try await Task.sleep(for: .milliseconds(reduceMotion ? 40 : 240)) } catch { return }
        drawerCueStep = target
    }

    private func openDrawer() {
        guard !isOpen else { return }
        let pinned = lesson.target.map { profiles.isFeedPinned($0.url) } ?? false
        lesson.step = pinned ? .find : .expand
        withAnimation(.snappy) { isOpen = true }
    }

    private func closeDrawer() {
        withAnimation(.snappy) { isOpen = false }
        lesson.step = .edge
    }

    private func prepare() {
        guard !prepared else { return }
        prepared = true
        let latest = FetchDescriptor<BookmarkItem>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        if let snippet = (try? context.fetch(latest))?.first(where: \.isSnippet) {
            lesson.snippetID = snippet.id
            lesson.snippetTag = snippet.tags.first
        } else {
            // Direct entry from the Sidebar shortcut still needs a quote to find.
            let example = BookmarkItem(
                url: story.url.absoluteString, title: story.title, sourceName: story.source,
                snippetText: story.paragraphs.first?.first, tags: ["Read Later"],
                profileID: profiles.activeProfileID
            )
            context.insert(example)
            try? context.save()
            lesson.isExample = true
            lesson.snippetID = example.id
            lesson.snippetTag = example.tags.first
        }
    }
}

extension View {
    @ViewBuilder
    func sidebarTarget(_ step: SidebarLesson.Step, active: Bool) -> some View {
        if active {
            guideFocus(true).id(step)
        } else {
            self
        }
    }
}
