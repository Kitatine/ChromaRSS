import Foundation

/// Intensity buckets modeled after GitHub's 5-step contribution heatmap.
public enum ReadingIntensityLevel: Int, CaseIterable, Codable, Sendable {
    case none = 0
    case level1 = 1
    case level2 = 2
    case level3 = 3
    case level4 = 4

    public static func level(for count: Int) -> ReadingIntensityLevel {
        switch count {
        case ...0: .none
        case 1: .level1
        case 2...3: .level2
        case 4...6: .level3
        default: .level4
        }
    }
}

public struct ReadingDayCell: Identifiable, Hashable, Sendable {
    public let id: String
    public let date: Date
    public let count: Int
    public let level: ReadingIntensityLevel
    public let isToday: Bool
    public let isFuture: Bool

    public init(
        id: String,
        date: Date,
        count: Int,
        level: ReadingIntensityLevel,
        isToday: Bool,
        isFuture: Bool
    ) {
        self.id = id
        self.date = date
        self.count = count
        self.level = level
        self.isToday = isToday
        self.isFuture = isFuture
    }
}

public struct ReadingWeekColumn: Identifiable, Hashable, Sendable {
    public let id: Int
    public let days: [ReadingDayCell]
    public let monthLabel: String?

    public init(id: Int, days: [ReadingDayCell], monthLabel: String?) {
        self.id = id
        self.days = days
        self.monthLabel = monthLabel
    }
}

public struct ReadingHeatmapSummary: Equatable, Sendable {
    public let todayKey: String
    public let todayCount: Int
    public let checkedInToday: Bool
    public let totalReadsInRange: Int
    public let allTimeReads: Int
    public let activeDaysInRange: Int
    public let currentStreak: Int
    public let longestStreak: Int
    public let bestDayCount: Int
    public let columns: [ReadingWeekColumn]

    public init(
        todayKey: String,
        todayCount: Int,
        checkedInToday: Bool,
        totalReadsInRange: Int,
        allTimeReads: Int,
        activeDaysInRange: Int,
        currentStreak: Int,
        longestStreak: Int,
        bestDayCount: Int,
        columns: [ReadingWeekColumn]
    ) {
        self.todayKey = todayKey
        self.todayCount = todayCount
        self.checkedInToday = checkedInToday
        self.totalReadsInRange = totalReadsInRange
        self.allTimeReads = allTimeReads
        self.activeDaysInRange = activeDaysInRange
        self.currentStreak = currentStreak
        self.longestStreak = longestStreak
        self.bestDayCount = bestDayCount
        self.columns = columns
    }
}

/// Pure, calendar-aware builder that maps `yyyy-MM-dd -> readCount` into a GitHub-style
/// Sunday–Saturday contribution grid plus current/longest streak statistics.
public enum ReadingHeatmapBuilder {
    private static let shortMonths = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    ]

    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func date(from dayKey: String, calendar: Calendar = .current) -> Date? {
        let parts = dayKey.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        return calendar.date(from: comps)
    }

    public static func build(
        countsByDayKey: [String: Int],
        weeks: Int = 26,
        endingOn referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> ReadingHeatmapSummary {
        let clampedWeeks = max(1, weeks)
        let todayStart = calendar.startOfDay(for: referenceDate)
        let todayKey = dayKey(for: todayStart, calendar: calendar)

        // Gregorian weekday is 1 (Sun) ... 7 (Sat); map to 0...6 row index.
        let todayWeekdayZeroBased = (calendar.component(.weekday, from: todayStart) + 6 - (calendar.firstWeekday - 1)) % 7
        // Align rows strictly Sunday (0) ... Saturday (6) to match standard GitHub contribution graphs.
        let sundayOffset = calendar.component(.weekday, from: todayStart) - 1
        _ = todayWeekdayZeroBased

        let currentWeekSunday = calendar.date(byAdding: .day, value: -sundayOffset, to: todayStart) ?? todayStart
        let firstSunday = calendar.date(byAdding: .day, value: -(clampedWeeks - 1) * 7, to: currentWeekSunday) ?? currentWeekSunday

        var columns: [ReadingWeekColumn] = []
        columns.reserveCapacity(clampedWeeks)

        var totalReadsInRange = 0
        var activeDaysInRange = 0
        var bestDayCountInRange = 0
        var lastLabeledMonthIndex: Int?

        for weekIndex in 0..<clampedWeeks {
            let weekStart = calendar.date(byAdding: .day, value: weekIndex * 7, to: firstSunday) ?? firstSunday
            var dayCells: [ReadingDayCell] = []
            dayCells.reserveCapacity(7)

            var labelForWeek: String?
            for dayOffset in 0..<7 {
                let cellDate = calendar.date(byAdding: .day, value: dayOffset, to: weekStart) ?? weekStart
                let cellStart = calendar.startOfDay(for: cellDate)
                let cellKey = dayKey(for: cellStart, calendar: calendar)
                let isFuture = cellStart > todayStart
                let isToday = cellKey == todayKey
                let rawCount = isFuture ? 0 : max(0, countsByDayKey[cellKey] ?? 0)
                let level = ReadingIntensityLevel.level(for: rawCount)

                if !isFuture {
                    totalReadsInRange += rawCount
                    if rawCount > 0 {
                        activeDaysInRange += 1
                    }
                    if rawCount > bestDayCountInRange {
                        bestDayCountInRange = rawCount
                    }
                }

                let dayOfMonth = calendar.component(.day, from: cellStart)
                let monthNumber = calendar.component(.month, from: cellStart)
                if !isFuture, dayOfMonth == 1 {
                    let canShow = lastLabeledMonthIndex.map { weekIndex - $0 >= 2 } ?? true
                    if canShow, (1...12).contains(monthNumber) {
                        labelForWeek = shortMonths[monthNumber - 1]
                        lastLabeledMonthIndex = weekIndex
                    }
                }

                dayCells.append(
                    ReadingDayCell(
                        id: cellKey,
                        date: cellStart,
                        count: rawCount,
                        level: level,
                        isToday: isToday,
                        isFuture: isFuture
                    )
                )
            }

            // Ensure leading column displays its month if it won't crowd the second column's month change.
            if weekIndex == 0, labelForWeek == nil, let firstDay = dayCells.first {
                let nextWeekHasDayOne = (1...7).contains { offset in
                    guard let d = calendar.date(byAdding: .day, value: offset + 6, to: firstSunday) else { return false }
                    return calendar.component(.day, from: d) <= 7
                }
                if !nextWeekHasDayOne {
                    let m = calendar.component(.month, from: firstDay.date)
                    if (1...12).contains(m) {
                        labelForWeek = shortMonths[m - 1]
                        lastLabeledMonthIndex = 0
                    }
                }
            }

            columns.append(ReadingWeekColumn(id: weekIndex, days: dayCells, monthLabel: labelForWeek))
        }

        let positiveCounts = countsByDayKey.filter { $0.value > 0 }
        let allTimeReads = positiveCounts.values.reduce(0, +)
        let allTimeBest = positiveCounts.values.max() ?? 0
        let bestDayCount = max(bestDayCountInRange, allTimeBest)
        let todayCount = max(0, countsByDayKey[todayKey] ?? 0)

        let currentStreak = computeCurrentStreak(
            positiveCounts: positiveCounts,
            todayStart: todayStart,
            todayKey: todayKey,
            calendar: calendar
        )
        let longestStreak = computeLongestStreak(
            positiveCounts: positiveCounts,
            todayStart: todayStart,
            calendar: calendar
        )

        return ReadingHeatmapSummary(
            todayKey: todayKey,
            todayCount: todayCount,
            checkedInToday: todayCount > 0,
            totalReadsInRange: totalReadsInRange,
            allTimeReads: allTimeReads,
            activeDaysInRange: activeDaysInRange,
            currentStreak: currentStreak,
            longestStreak: longestStreak,
            bestDayCount: bestDayCount,
            columns: columns
        )
    }

    private static func computeCurrentStreak(
        positiveCounts: [String: Int],
        todayStart: Date,
        todayKey: String,
        calendar: Calendar
    ) -> Int {
        var cursor: Date?
        if (positiveCounts[todayKey] ?? 0) > 0 {
            cursor = todayStart
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: todayStart),
                  (positiveCounts[dayKey(for: yesterday, calendar: calendar)] ?? 0) > 0 {
            cursor = yesterday
        } else {
            return 0
        }

        var streak = 0
        while let current = cursor {
            let key = dayKey(for: current, calendar: calendar)
            guard (positiveCounts[key] ?? 0) > 0 else { break }
            streak += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: current)
        }
        return streak
    }

    private static func computeLongestStreak(
        positiveCounts: [String: Int],
        todayStart: Date,
        calendar: Calendar
    ) -> Int {
        let sortedDays = positiveCounts.keys
            .compactMap { date(from: $0, calendar: calendar) }
            .filter { $0 <= todayStart }
            .sorted()

        guard !sortedDays.isEmpty else { return 0 }

        var longest = 1
        var run = 1
        for idx in 1..<sortedDays.count {
            let prev = sortedDays[idx - 1]
            let curr = sortedDays[idx]
            if let expectedNext = calendar.date(byAdding: .day, value: 1, to: prev),
               calendar.isDate(curr, inSameDayAs: expectedNext) {
                run += 1
                if run > longest { longest = run }
            } else if !calendar.isDate(curr, inSameDayAs: prev) {
                run = 1
            }
        }
        return longest
    }
}
