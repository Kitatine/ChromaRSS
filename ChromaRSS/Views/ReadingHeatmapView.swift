import SwiftUI
import ChromaRSSCore

/// GitHub-inspired contribution palette with separate tuned Light and Dark ramps.
enum ReadingHeatmapPalette {
    static func color(for level: ReadingIntensityLevel, isDark: Bool, isFuture: Bool = false) -> Color {
        if isFuture {
            return isDark ? Color.white.opacity(0.03) : Color.black.opacity(0.035)
        }
        switch (level, isDark) {
        case (.none, true):
            return Color(red: 0.086, green: 0.106, blue: 0.133) // #161B22
        case (.level1, true):
            return Color(red: 0.055, green: 0.267, blue: 0.161) // #0E4429
        case (.level2, true):
            return Color(red: 0.000, green: 0.427, blue: 0.196) // #006D32
        case (.level3, true):
            return Color(red: 0.149, green: 0.651, blue: 0.255) // #26A641
        case (.level4, true):
            return Color(red: 0.224, green: 0.827, blue: 0.325) // #39D353
        case (.none, false):
            return Color(red: 0.922, green: 0.929, blue: 0.941) // #EBEDF0
        case (.level1, false):
            return Color(red: 0.608, green: 0.914, blue: 0.659) // #9BE9A8
        case (.level2, false):
            return Color(red: 0.251, green: 0.769, blue: 0.388) // #40C463
        case (.level3, false):
            return Color(red: 0.188, green: 0.631, blue: 0.306) // #30A14E
        case (.level4, false):
            return Color(red: 0.129, green: 0.431, blue: 0.224) // #216E39
        }
    }

    static func borderColor(isDark: Bool) -> Color {
        isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.06)
    }

    static var vibrantGreen: Color {
        Color(red: 0.224, green: 0.827, blue: 0.325)
    }
}

/// Compact sidebar card showing a 12-week GitHub reading heatmap, daily check-in status, and streak.
struct ReadingHeatmapCompactCard: View {
    var onTap: () -> Void

    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(\.colorScheme) private var systemColorScheme

    private var isDark: Bool {
        theme == .dark || (theme == .system && systemColorScheme == .dark)
    }

    var body: some View {
        let store = ReadingActivityStore.shared
        let summary = store.summary(weeks: 18)
        let cellSize: CGFloat = 11.5
        let spacing: CGFloat = 3

        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: summary.checkedInToday ? "checkmark.seal.fill" : "square.grid.3x3.topleft.filled")
                        .font(.caption.bold())
                        .foregroundStyle(ReadingHeatmapPalette.color(for: .level3, isDark: isDark))

                    Text("Reading Check-In")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 4)

                    if summary.currentStreak > 0 {
                        Label("\(summary.currentStreak)d", systemImage: "flame.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(isDark ? ReadingHeatmapPalette.vibrantGreen : ReadingHeatmapPalette.color(for: .level3, isDark: false))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(ReadingHeatmapPalette.color(for: .level2, isDark: isDark).opacity(0.22), in: Capsule())
                    }

                    Text("Today \(summary.todayCount)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(summary.checkedInToday ? .primary : .secondary)
                }

                ScrollViewReader { scrollProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: spacing) {
                            ForEach(summary.columns) { column in
                                VStack(spacing: spacing) {
                                    ForEach(column.days) { cell in
                                        RoundedRectangle(cornerRadius: 2.2)
                                            .fill(ReadingHeatmapPalette.color(for: cell.level, isDark: isDark, isFuture: cell.isFuture))
                                            .frame(width: cellSize, height: cellSize)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 2.2)
                                                    .strokeBorder(
                                                        cell.isToday ? accent.color : ReadingHeatmapPalette.borderColor(isDark: isDark),
                                                        lineWidth: cell.isToday ? 1.1 : 0.5
                                                    )
                                            )
                                    }
                                }
                                .id(column.id)
                            }
                        }
                        .frame(height: 7 * cellSize + 6 * spacing)
                        .drawingGroup()
                    }
                    .onAppear {
                        if let lastID = summary.columns.last?.id {
                            scrollProxy.scrollTo(lastID, anchor: .trailing)
                        }
                    }
                }
                .frame(height: 7 * cellSize + 6 * spacing)

                HStack {
                    Text("\(summary.totalReadsInRange) read in 18w")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 2.5) {
                        Text("Less")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                        ForEach(ReadingIntensityLevel.allCases, id: \.rawValue) { level in
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(ReadingHeatmapPalette.color(for: level, isDark: isDark))
                                .frame(width: 8, height: 8)
                        }
                        Text("More")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(ChromaSpacing.s)
            .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.m)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open Reading Check-In Heatmap")
    }
}

/// Interactive full GitHub-style reading heatmap sheet with 26 weeks of activity,
/// streak summary cards, legend, and tap-to-inspect daily reading logs.
struct ReadingHeatmapSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(\.colorScheme) private var systemColorScheme

    @State private var selectedDayKey: String = ReadingHeatmapBuilder.dayKey(for: Date())

    private var isDark: Bool {
        theme == .dark || (theme == .system && systemColorScheme == .dark)
    }

    var body: some View {
        let store = ReadingActivityStore.shared
        let summary = store.summary(weeks: 26)
        let selectedCell = summary.columns
            .flatMap(\.days)
            .first(where: { $0.id == selectedDayKey })
        let selectedRecord = store.record(for: selectedDayKey)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ChromaSpacing.m) {
                    statsGrid(summary: summary)
                    contributionGraphCard(summary: summary)
                    selectedDayCard(cell: selectedCell, record: selectedRecord, summary: summary)
                }
                .padding(ChromaSpacing.m)
            }
            .chromaCanvasBackground()
            .navigationTitle("Reading Check-In")
            .chromaInlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                selectedDayKey = summary.todayKey
            }
        }
        #if os(macOS)
        .frame(minWidth: 580, idealWidth: 640, minHeight: 520)
        #else
        .presentationDetents([.large])
        #endif
    }

    private func statsGrid(summary: ReadingHeatmapSummary) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: ChromaSpacing.s), GridItem(.flexible(), spacing: ChromaSpacing.s)], spacing: ChromaSpacing.s) {
            statCard(
                title: "Today",
                value: "\(summary.todayCount)",
                subtitle: summary.checkedInToday ? "Checked in today" : "Read 1 article to check in",
                systemImage: summary.checkedInToday ? "checkmark.circle.fill" : "clock",
                highlight: summary.checkedInToday
            )
            statCard(
                title: "Current Streak",
                value: "\(summary.currentStreak)d",
                subtitle: "Best: \(summary.longestStreak)d streak",
                systemImage: "flame.fill",
                highlight: summary.currentStreak > 0
            )
            statCard(
                title: "Last 6 Months",
                value: "\(summary.totalReadsInRange)",
                subtitle: "\(summary.activeDaysInRange) active day(s)",
                systemImage: "calendar",
                highlight: false
            )
            statCard(
                title: "Peak Day",
                value: "\(summary.bestDayCount)",
                subtitle: "All-time: \(summary.allTimeReads) read",
                systemImage: "chart.bar.fill",
                highlight: false
            )
        }
    }

    private func statCard(title: String, value: String, subtitle: String, systemImage: String, highlight: Bool) -> some View {
        let highlightColor = isDark ? ReadingHeatmapPalette.vibrantGreen : ReadingHeatmapPalette.color(for: .level3, isDark: false)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption.bold())
                    .foregroundStyle(highlight ? highlightColor : .secondary)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title2.bold())
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(highlight ? highlightColor : .secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(ChromaSpacing.s)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.m)
    }

    private func contributionGraphCard(summary: ReadingHeatmapSummary) -> some View {
        let cellSize: CGFloat = 13.5
        let spacing: CGFloat = 3.5

        return VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            HStack {
                Text("\(summary.totalReadsInRange) article\(summary.totalReadsInRange == 1 ? "" : "s") read in the last 6 months")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("26 weeks")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 6) {
                // Weekday legend (Mon / Wed / Fri) aligned strictly with Sunday-Saturday 7 rows.
                VStack(alignment: .trailing, spacing: spacing) {
                    Color.clear.frame(width: 24, height: 14) // Align with month header row
                    ForEach(0..<7, id: \.self) { row in
                        Text(weekdayLabel(for: row))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: cellSize, alignment: .trailing)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)

                ScrollViewReader { scrollProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: spacing) {
                            ForEach(summary.columns) { column in
                                VStack(alignment: .leading, spacing: spacing) {
                                    Text(column.monthLabel ?? " ")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .frame(height: 14, alignment: .leading)

                                    ForEach(column.days) { cell in
                                        Button {
                                            if !cell.isFuture {
                                                selectedDayKey = cell.id
                                            }
                                        } label: {
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(ReadingHeatmapPalette.color(for: cell.level, isDark: isDark, isFuture: cell.isFuture))
                                                .frame(width: cellSize, height: cellSize)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 3)
                                                        .strokeBorder(
                                                            cellBorderColor(for: cell),
                                                            lineWidth: cell.id == selectedDayKey ? 1.8 : (cell.isToday ? 1.2 : 0.6)
                                                        )
                                                )
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(cell.isFuture)
                                        .accessibilityLabel("\(cell.id): \(cell.count) articles read")
                                    }
                                }
                                .id(column.id)
                            }
                        }
                        .padding(.vertical, 2)
                        .padding(.trailing, 2)
                    }
                    .onAppear {
                        if let lastID = summary.columns.last?.id {
                            scrollProxy.scrollTo(lastID, anchor: .trailing)
                        }
                    }
                }
            }

            HStack {
                Text("1 · 2–3 · 4–6 · 7+ articles")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 4) {
                    Text("Less")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(ReadingIntensityLevel.allCases, id: \.rawValue) { level in
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(ReadingHeatmapPalette.color(for: level, isDark: isDark))
                            .frame(width: 11, height: 11)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2.5)
                                    .strokeBorder(ReadingHeatmapPalette.borderColor(isDark: isDark), lineWidth: 0.5)
                            )
                    }
                    Text("More")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func selectedDayCard(
        cell: ReadingDayCell?,
        record: ReadingActivityStore.ReadingDayRecord?,
        summary: ReadingHeatmapSummary
    ) -> some View {
        let count = record?.count ?? cell?.count ?? 0
        let level = ReadingIntensityLevel.level(for: count)
        let dateText = formattedDayTitle(dayKey: selectedDayKey, fallbackDate: cell?.date)
        let isToday = selectedDayKey == summary.todayKey

        return VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            HStack(spacing: ChromaSpacing.xs) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(ReadingHeatmapPalette.color(for: level, isDark: isDark))
                    .frame(width: 14, height: 14)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(ReadingHeatmapPalette.borderColor(isDark: isDark), lineWidth: 0.6)
                    )

                Text(isToday ? "\(dateText) · Today" : dateText)
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Text("\(count) article\(count == 1 ? "" : "s")")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(count > 0 ? .primary : .secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(ReadingHeatmapPalette.color(for: level, isDark: isDark).opacity(count > 0 ? 0.25 : 0.6), in: Capsule())
            }

            if let titles = record?.recentTitles, !titles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(titles, id: \.self) { title in
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(isDark ? ReadingHeatmapPalette.vibrantGreen : ReadingHeatmapPalette.color(for: .level3, isDark: false))
                                .padding(.top, 2)
                            Text(title)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                    }
                }
            } else {
                Text(isToday ? "Open any article or bookmark to automatically record today's reading check-in." : "No reading activity logged on this day.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func cellBorderColor(for cell: ReadingDayCell) -> Color {
        if cell.id == selectedDayKey {
            return isDark ? .white : accent.color
        }
        if cell.isToday {
            return accent.color.opacity(0.8)
        }
        return ReadingHeatmapPalette.borderColor(isDark: isDark)
    }

    private func weekdayLabel(for row: Int) -> String {
        switch row {
        case 1: "Mon"
        case 3: "Wed"
        case 5: "Fri"
        default: ""
        }
    }

    private func formattedDayTitle(dayKey: String, fallbackDate: Date?) -> String {
        guard let date = fallbackDate ?? ReadingHeatmapBuilder.date(from: dayKey) else {
            return dayKey
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}

#Preview {
    ReadingHeatmapSheet()
        .chromaPreviewEnvironment()
}
