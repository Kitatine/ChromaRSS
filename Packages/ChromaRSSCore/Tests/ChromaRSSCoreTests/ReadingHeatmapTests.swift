import XCTest
@testable import ChromaRSSCore

final class ReadingHeatmapTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func makeDate(year: Int, month: Int, day: Int) -> Date {
        var comps = DateComponents()
        comps.calendar = utcCalendar
        comps.timeZone = utcCalendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        return comps.date!
    }

    func testIntensityLevels() {
        XCTAssertEqual(ReadingIntensityLevel.level(for: 0), .none)
        XCTAssertEqual(ReadingIntensityLevel.level(for: -2), .none)
        XCTAssertEqual(ReadingIntensityLevel.level(for: 1), .level1)
        XCTAssertEqual(ReadingIntensityLevel.level(for: 2), .level2)
        XCTAssertEqual(ReadingIntensityLevel.level(for: 3), .level2)
        XCTAssertEqual(ReadingIntensityLevel.level(for: 4), .level3)
        XCTAssertEqual(ReadingIntensityLevel.level(for: 6), .level3)
        XCTAssertEqual(ReadingIntensityLevel.level(for: 7), .level4)
        XCTAssertEqual(ReadingIntensityLevel.level(for: 25), .level4)
    }

    func testDayKeyRoundTrip() {
        let date = makeDate(year: 2026, month: 12, day: 6)
        let key = ReadingHeatmapBuilder.dayKey(for: date, calendar: utcCalendar)
        XCTAssertEqual(key, "2026-12-06")

        let parsed = ReadingHeatmapBuilder.date(from: key, calendar: utcCalendar)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(
            ReadingHeatmapBuilder.dayKey(for: parsed!, calendar: utcCalendar),
            "2026-12-06"
        )
    }

    func testGridGeometryTodayAndFutureCells() {
        // Dec 9, 2026 is a Wednesday -> Sunday..Wednesday valid, Thursday..Saturday are future.
        let ref = makeDate(year: 2026, month: 12, day: 9)
        let counts = [
            "2026-12-09": 5,
            "2026-12-10": 9 // future relative to Dec 9
        ]
        let summary = ReadingHeatmapBuilder.build(
            countsByDayKey: counts,
            weeks: 26,
            endingOn: ref,
            calendar: utcCalendar
        )

        XCTAssertEqual(summary.columns.count, 26)
        XCTAssertTrue(summary.columns.allSatisfy { $0.days.count == 7 })

        let lastWeek = summary.columns.last!
        let wednesday = lastWeek.days[3]
        XCTAssertEqual(wednesday.id, "2026-12-09")
        XCTAssertTrue(wednesday.isToday)
        XCTAssertFalse(wednesday.isFuture)
        XCTAssertEqual(wednesday.count, 5)
        XCTAssertEqual(wednesday.level, .level3)

        let thursday = lastWeek.days[4]
        XCTAssertEqual(thursday.id, "2026-12-10")
        XCTAssertTrue(thursday.isFuture)
        XCTAssertEqual(thursday.count, 0)
        XCTAssertEqual(thursday.level, .none)
    }

    func testStreaksCheckedInTodayPendingTodayAndBroken() {
        let ref = makeDate(year: 2026, month: 12, day: 6)

        // 1. Checked in today + previous 2 days => 3-day active streak.
        let activeCounts = [
            "2026-12-06": 2,
            "2026-12-05": 1,
            "2026-12-04": 4,
            "2026-11-10": 1,
            "2026-11-11": 2,
            "2026-11-12": 3,
            "2026-11-13": 7
        ]
        let activeSummary = ReadingHeatmapBuilder.build(
            countsByDayKey: activeCounts,
            weeks: 12,
            endingOn: ref,
            calendar: utcCalendar
        )
        XCTAssertTrue(activeSummary.checkedInToday)
        XCTAssertEqual(activeSummary.todayCount, 2)
        XCTAssertEqual(activeSummary.currentStreak, 3)
        XCTAssertEqual(activeSummary.longestStreak, 4)
        XCTAssertEqual(activeSummary.bestDayCount, 7)
        XCTAssertEqual(activeSummary.totalReadsInRange, 20)
        XCTAssertEqual(activeSummary.allTimeReads, 20)
        XCTAssertEqual(activeSummary.activeDaysInRange, 7)

        // 2. Pending today (yesterday checked in) keeps active streak alive.
        let pendingCounts = [
            "2026-12-05": 3,
            "2026-12-04": 1
        ]
        let pendingSummary = ReadingHeatmapBuilder.build(
            countsByDayKey: pendingCounts,
            weeks: 4,
            endingOn: ref,
            calendar: utcCalendar
        )
        XCTAssertFalse(pendingSummary.checkedInToday)
        XCTAssertEqual(pendingSummary.todayCount, 0)
        XCTAssertEqual(pendingSummary.currentStreak, 2)

        // 3. Gap yesterday resets current streak to 0.
        let brokenCounts = [
            "2026-12-04": 5,
            "2026-12-03": 2
        ]
        let brokenSummary = ReadingHeatmapBuilder.build(
            countsByDayKey: brokenCounts,
            weeks: 4,
            endingOn: ref,
            calendar: utcCalendar
        )
        XCTAssertEqual(brokenSummary.currentStreak, 0)
        XCTAssertEqual(brokenSummary.longestStreak, 2)
    }
}
