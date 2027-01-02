import SwiftUI

struct FeedAvatarView: View {
    let title: String
    let siteURL: String?
    let feedURL: String
    var iconURL: String?
    var size: CGFloat = 24

    @Environment(\.isGuidePractice) private var practicing

    var body: some View {
        Group {
            if !practicing, let url = resolvedIconURL {
                CachedAsyncImage(url: url, maxPixelSize: Int(max(48, size * 3))) {
                    monogram
                }
                .background(.white)
            } else {
                monogram
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28))
        .accessibilityHidden(true)
    }

    private var monogram: some View {
        let pair = ChromaPalette.gradientColors(for: feedURL)
        return ZStack {
            LinearGradient(colors: [pair.0, pair.1], startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(initial)
                .font(.system(size: max(10, size * 0.5), weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }

    private var initial: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "R" }
        return String(first).uppercased()
    }

    private var resolvedIconURL: URL? {
        if let iconURL, let url = URL(string: iconURL), url.scheme?.hasPrefix("http") == true {
            return url
        }
        let candidate = siteURL ?? feedURL
        guard let candidateURL = URL(string: candidate),
              let scheme = candidateURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = candidateURL.host,
              host.contains("."),
              host != "127.0.0.1",
              host != "localhost" else { return nil }
        return URL(string: "https://icons.duckduckgo.com/ip3/\(host).ico")
    }
}
