import SwiftUI
import SwiftData
import ChromaRSSCore

struct GuideStory: Codable, Identifiable {
    let feedURL: String
    let source: String
    let url: URL
    let title: String
    let translation: String
    let paragraphs: [[String]]
    var id: URL { url }

    static let preset = ProfilePreset.all.first { $0.id == "editors-pick" }
    var folder: String { Self.preset?.feeds.first { $0.url == feedURL }?.folder ?? "" }

    static let resources = Bundle.main.url(forResource: "bilingual-helper", withExtension: nil)
    static let all: [GuideStory] = {
        guard let file = resources?.appendingPathComponent("guide.json"),
              let data = try? Data(contentsOf: file),
              let stories = try? JSONDecoder().decode([GuideStory].self, from: data) else { return [] }
        return stories
    }()

    // Load the guide without recording reading progress or activity.
    @MainActor func readerHTML(settings: AppSettings) throws -> String {
        guard let resources = Self.resources else { throw CocoaError(.fileNoSuchFile) }
        func load(_ file: String) throws -> String {
            try String(contentsOf: resources.appendingPathComponent(file), encoding: .utf8)
        }
        let html = NativeReaderHTMLBuilder.buildHTML(
            title: title, sourceTitle: source, folderName: "Practice",
            author: nil, publishedAt: nil, summary: nil, imageURL: nil, baseURL: nil,
            bodyHTML: paragraphs.compactMap { $0.first }.map { "<p>\($0)</p>" }.joined(),
            theme: settings.readerTheme, headlineDesign: settings.headlineDesign,
            accent: settings.accentStyle, fontScale: settings.readerFontScale
        )
        let json = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
        let helper = """
        <style>
        \(try load("content.css"))
        .chroma-body.practice-select p:first-of-type {
            outline: 2px dashed rgba(58, 105, 240, .65);
            outline-offset: 4px;
            border-radius: 6px;
            background: rgba(58, 105, 240, .06);
        }
        ::highlight(practice) { background: #abcafa; color: #131831; }
        </style>
        <script>
        \(try load("guide.js"))
        const guide = guideRuntime(\(json));
        (function(chrome) {
        \(try load("content.js"))
        })(guide.chrome);
        </script>
        """
        return html.replacingOccurrences(of: "</body>", with: helper + "</body>")
    }
}

struct ReplayReadingGuideButton: View {
    @State private var showingGuide = false

    var body: some View {
        Button {
            showingGuide = true
        } label: {
            Label("Replay Quick Guide", systemImage: "questionmark.circle")
        }
        .sheet(isPresented: $showingGuide) {
            ReadingGuide { showingGuide = false }
                #if os(macOS)
                .frame(width: 540, height: 640)
                #endif
        }
    }
}

enum GuideChapter: String {
    case reading, saving, sidebar
}

extension EnvironmentValues {
    @Entry var isGuidePractice = false
    @Entry var guideShowsPlugins: Bool? = nil
}

@MainActor @Observable
final class GuideLessonRouter {
    var chapter: GuideChapter?
    var story: GuideStory? = GuideStory.all.first
    var sessionID = UUID()

    func choose(_ chapter: GuideChapter, _ selected: GuideStory? = nil) {
        if let selected { story = selected }
        self.chapter = chapter
        sessionID = UUID()
    }
}

/// Changing lessons always discards the old practice store, including when replaying
/// the same lesson. Finishing onboarding is handled by the parent outside that store.
struct ReadingGuide: View {
    let close: () -> Void
    @State private var router = GuideLessonRouter()
    @State private var appliedLaunchStory = false

    var body: some View {
        Group {
            if let chapter = router.chapter, let story = router.story {
                GuideSession(story: story, start: chapter, close: close)
                    .id(router.sessionID)
            } else if let first = GuideStory.all.first {
                VStack(spacing: 0) {
                    GuideBar(title: "Reading", number: 1, total: 4, close: close)
                    PracticeStream(openArticle: { router.choose(.reading, first) })
                        .guideSpotlight(GuideCue(
                            message: "Open this story",
                            detail: "Try bilingual reading in the app.",
                            emphasized: true
                        ))
                }
            } else {
                Button("Continue", action: close)
            }
        }
        .environment(\.isGuidePractice, true)
        .environment(router)
        .chromaCanvasBackground()
        #if DEBUG
        .onAppear {
            guard !appliedLaunchStory else { return }
            appliedLaunchStory = true
            if let value = AppSettings.launchValue("--sim-guide-story"),
               let index = Int(value), GuideStory.all.indices.contains(index) {
                router.choose(.reading, GuideStory.all[index])
            }
            if let value = AppSettings.launchValue("--sim-guide-chapter"),
               let lesson = GuideChapter(rawValue: value) {
                router.choose(lesson)
            }
        }
        #endif
    }
}

struct GuideBar: View {
    let title: String
    let number: Int
    let total: Int
    var finished = false
    let close: () -> Void
    @Environment(GuideLessonRouter.self) private var router: GuideLessonRouter?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                Section("Bilingual Reading") {
                    ForEach(GuideStory.all) { item in
                        Button(item.title) { router?.choose(.reading, item) }
                    }
                }
                Section("Practice with temporary saves") {
                    Button("Save & tag", systemImage: "text.quote") { router?.choose(.saving) }
                    Button("Sidebar", systemImage: "sidebar.left") { router?.choose(.sidebar) }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }
                .frame(minHeight: 44)
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Switch lesson")
            .accessibilityValue(title)
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 4) {
                    ForEach(0..<total, id: \.self) { n in
                        Capsule().fill(Color.accentColor.opacity(n < number ? 1 : 0.15))
                    }
                }
                .frame(maxWidth: 120, maxHeight: 4)
                .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            Text("\(number) / \(total)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityLabel("Step \(number) of \(total)")
            if finished {
                Button("Done", action: close).buttonStyle(.borderedProminent)
            } else {
                Button("Skip", action: close)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityHint("Exit the guide")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 3)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Keep the first and last Stream layouts identical, with a single actionable control.
struct PracticeStream: View {
    var openArticle: (() -> Void)?
    var openDrawer: (() -> Void)?
    @Environment(\.chromaTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Open Subscriptions Sidebar", systemImage: "line.3.horizontal") { openDrawer?() }
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .background(.background, in: Circle())
                    .contentShape(Circle())
                    .guideFocus(openDrawer != nil)
                    .disabled(openDrawer == nil)
                    .accessibilityHidden(openDrawer == nil)
                Spacer()
                Text("ChromaRSS").font(.headline)
                Spacer()
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if let preset = GuideStory.preset {
                        if !typeSize.isAccessibilitySize {
                            HStack(spacing: 6) {
                                Text("All \(preset.feeds.count)")
                                    .padding(.horizontal, 10).padding(.vertical, 8)
                                    .foregroundStyle(.white)
                                    .background(Color.accentColor, in: Capsule())
                                ForEach(preset.folderNames, id: \.self) { folder in
                                    Text("\(folder) \(preset.feeds.filter { $0.folder == folder }.count)")
                                        .padding(.horizontal, 9).padding(.vertical, 8)
                                        .background(.background, in: Capsule())
                                }
                            }
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .accessibilityHidden(true)
                        }
                        Text("\(preset.name) · Offline practice").foregroundStyle(.secondary).font(.caption)
                    }
                    ForEach(GuideStory.all) { item in
                        if let openArticle, item.id == GuideStory.all.first?.id {
                            Button(action: openArticle) { row(item, active: true) }
                                .buttonStyle(.plain)
                                .guideFocus(true)
                                .accessibilityHint("Open this story to try bilingual reading")
                        } else {
                            row(item, active: false).accessibilityHidden(true)
                        }
                    }
                }
                .padding(.horizontal, 19)
                .padding(.vertical, 9)
            }
            .scrollDisabled(!typeSize.isAccessibilitySize)

            HStack {
                Label("Stream", systemImage: "newspaper.fill")
                    .foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity)
                Label("Settings", systemImage: "gearshape.fill")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
            .font(.caption.weight(.medium))
            .padding(.vertical, 16)
            .background(.regularMaterial)
            .accessibilityHidden(true)
        }
        .chromaCanvasBackground()
    }

    private func row(_ story: GuideStory, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                FeedAvatarView(title: story.source, siteURL: nil, feedURL: story.feedURL)
                Text(story.source).font(.caption.bold()).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(story.title).font(.title3.bold()).fontDesign(.serif)
                    Text(story.paragraphs.first?.first ?? "")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if active {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.bold()).foregroundStyle(.tint)
                        .frame(width: 32, height: 32)
                        .background(Color.accentColor.opacity(0.1), in: Circle())
                }
            }
        }
        .multilineTextAlignment(.leading)
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 17))
        .contentShape(Rectangle())
    }
}

/// Scope the real bookmark sheets, tag filters and sidebar to a disposable store.
/// Keep the onboarding actions outside this subtree so Start applies to the actual library.
private struct GuideSession: View {
    let story: GuideStory
    let start: GuideChapter
    let close: () -> Void
    @State private var practice: ProfileManager?
    @State private var showSidebar = false

    var body: some View {
        Group {
            if let practice {
                Group {
                    if start == .sidebar || showSidebar {
                        SidebarGuide(story: story, close: close)
                    } else {
                        GuidedReader(
                            story: story, startWithSave: start == .saving,
                            onSidebar: { showSidebar = true }, close: close
                        )
                    }
                }
                .modelContainer(practice.sharedContainer)
                .environment(practice)
                .environment(\.isGuidePractice, true)
            } else {
                ProgressView()
            }
        }
        .task {
            guard practice == nil else { return }
            let manager = ProfileManager(inMemoryOnly: true)
            if let preset = GuideStory.preset {
                manager.applyOnboardingPresets([preset], preferExtensionBrowser: false)
                let context = manager.sharedContainer.mainContext
                for sample in GuideStory.all {
                    let article = Article(
                        feedURL: sample.feedURL, guid: sample.url.absoluteString,
                        title: sample.title, link: sample.url.absoluteString,
                        summary: sample.paragraphs.first?.first, profileID: manager.activeProfileID
                    )
                    context.insert(article)
                }
                try? context.save()
            }
            practice = manager
        }
        #if os(macOS)
        .frame(minWidth: 540, minHeight: 610)
        #endif
    }
}
