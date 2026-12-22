import Shared
import SwiftUI
import XCTest
@testable import DeadlinerTestHost

final class TaskStatusTests: XCTestCase {
    func testCoreDateParsingMatchesCanonicalClockIncludingRepeatedHours() throws {
        for zone in ["Europe/Berlin", "Australia/Lord_Howe", "America/New_York", "Asia/Kathmandu", "UTC"] {
            let timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            for text in ["2026-10-25T02:30:00", "2026-10-25T02:30", "2026-04-05T01:45:00", "2026-11-01T01:30:00", "2024-02-29T23:59:59", "2026-05-04T12:15"] {
                formatter.dateFormat = text.count == 16 ? "yyyy-MM-dd'T'HH:mm" : "yyyy-MM-dd'T'HH:mm:ss"
                XCTAssertEqual(CoreDates.parseLocal(text, timeZone: timeZone), formatter.date(from: text), "\(zone) \(text)")
            }
        }
        for text in ["2026-02-29T10:20:30","2026-05-01T24:61","2026-02-28T1x:22:05","2026-04-31T12:00:00Z",
                     "2026-04-30T12:00:00.1b3Z","2026-12-19T17:61:23.001Z"] {
            XCTAssertNil(CoreDates.parseLocal(text), text)
        }
    }

    /// 延期可能正好落在夏令时跳过的那一小时：顺延跳过的时长，与 Core 排提醒的时刻相同，不能当成没有时间。
    func testSkippedLocalTimesMoveForwardLikeCore() throws {
        for (zone, text, utc) in [("Europe/Berlin", "2027-03-28T02:30:00", "2027-03-28T01:30:00Z"), ("Europe/Berlin", "2027-03-28T02:30", "2027-03-28T01:30:00Z"),
                                  ("Europe/Berlin", "2027-03-28T02:30:00.5", "2027-03-28T01:30:00Z"),
                                  ("Australia/Lord_Howe", "2026-10-04T02:15:00", "2026-10-03T15:45:00Z"),
                                  ("America/New_York", "2026-03-08T02:31:00", "2026-03-08T07:31:00Z"),
                                  ("America/Santiago", "2026-09-06T00:10:00", "2026-09-06T04:10:00Z")] {
            let date = try XCTUnwrap(CoreDates.parseLocal(text, timeZone: XCTUnwrap(TimeZone(identifier: zone))), "\(zone) \(text)")
            XCTAssertEqual(date, CoreDates.parseInstant(utc), "\(zone) \(text)")
            let core = try XCTUnwrap(NotificationMetadataPlanner.shared.instant(raw: text, zone: Kotlinx_datetimeTimeZone.companion.of(zoneId: zone)))
            XCTAssertEqual(date.timeIntervalSince1970.rounded(.down), Double(core.epochSeconds), "\(zone) \(text)")
        }
    }

    func testInstantRejectsTrailingGarbageAndMalformedOffsets() throws {
        for suffix in ["+0860", "+2400", "+0800abc", "+08:", "+0", "Zabc", "Z\n", "+18:01",
                       "-18:30", ".1234567891Z", ".000Zx", ".Z", "-00:60"] {
            let invalid = "2026-12-11T03:05:00" + suffix
            XCTAssertNil(CoreDates.parseLocal(invalid), invalid)
        }
        for suffix in [".999Z", ".000000001Z", ".1+00", ".123-02:00"] {
            XCTAssertNil(CoreDates.parseInstant("2026-12-11T24:00:00" + suffix), suffix)
        }
        for (input, utc) in [("03:05:00+08", "2026-12-10T19:05:00Z"),
                             ("03:05:00+0830", "2026-12-10T18:35:00Z"),
                             ("03:05:00.12345-08:30", "2026-12-11T11:35:00.123Z"),
                             ("03:05:00.123456789Z", "2026-12-11T03:05:00.123Z"),
                             ("03:05:00+18:00", "2026-12-10T09:05:00Z"),
                             ("24:00:00.000Z", "2026-12-12T00:00:00Z")] {
            XCTAssertEqual(try XCTUnwrap(CoreDates.parseInstant("2026-12-11T" + input)), try XCTUnwrap(CoreDates.parseInstant(utc)), input)
        }
    }

    func testLegacyDatesStillMatchAllDesktopConsumers() throws {
        let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        XCTAssertEqual(try XCTUnwrap(CoreDates.parseLocal("2026-2-8T1:2:3", timeZone: berlin)),
                       try XCTUnwrap(CoreDates.parseInstant("2026-02-08T00:02:03.000Z")))
        XCTAssertEqual(try XCTUnwrap(CoreDates.parseInstant("2026-12-15T24:00:00Z")),
                       try XCTUnwrap(CoreDates.parseInstant("2026-12-16T00:00:00.000Z")))
        XCTAssertNil(CoreDates.parseLocal("2026-12-15T24:00:00"))
        // 安卓快速添加的默认开始时间：本地时间，带小数秒，不带时区。
        for fraction in [".3", ".345", ".345678", ".345678901"] {
            XCTAssertEqual(try XCTUnwrap(CoreDates.parseLocal("2026-12-22T10:11:12" + fraction, timeZone: berlin)),
                           try XCTUnwrap(CoreDates.parseInstant("2026-12-22T09:11:12Z")), fraction)
        }
        for bad in [".", ".1234567890", ".12a"] { XCTAssertNil(CoreDates.parseLocal("2026-12-22T10:11:12" + bad), bad) }
        XCTAssertNil(CoreDates.parseInstant("2026-02-30T12:05:42+02:00"))
        XCTAssertNil(CoreDates.parseInstant("2026-12-15T24:01:00Z"))
    }

    func testCanonicalUTCMillisecondsPreserveLegacyPrecision() throws {
        let legacy = ISO8601DateFormatter()
        legacy.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for ms in 0...999 {
            let stamp = String(format: "2026-12-19T17:53:55.%03dZ", ms)
            XCTAssertEqual(try XCTUnwrap(CoreDates.parseInstant(stamp)), try XCTUnwrap(legacy.date(from: stamp)))
        }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func task(state: TaskItem.State = .active, start: TimeInterval? = nil, due: TimeInterval?, created: TimeInterval = -86400 * 10) -> TaskItem {
        TaskItem(
            id: "t", title: "t", note: "", startAt: start.map { now.addingTimeInterval($0) },
            dueAt: due.map { now.addingTimeInterval($0) }, state: state, isStarred: false, categoryId: nil,
            subtaskDone: 0, subtaskTotal: 0, createdAt: now.addingTimeInterval(created), updatedAt: nil
        )
    }

    func testIndicatorStatus() {
        XCTAssertEqual(TaskStatus.indicator(task(due: nil), now: now), .undergo)
        XCTAssertEqual(TaskStatus.indicator(task(due: 86400 * 3), now: now), .undergo)
        XCTAssertEqual(TaskStatus.indicator(task(due: 3600), now: now), .near)
        XCTAssertEqual(TaskStatus.indicator(task(due: -60), now: now), .passed)
        XCTAssertEqual(TaskStatus.indicator(task(state: .completed, due: -60), now: now), .completed)
        XCTAssertEqual(TaskStatus.indicator(task(state: .abandoned, due: 60), now: now), .abandoned)
        XCTAssertEqual(TaskStatus.indicator(task(start: 3600, due: 7200), now: now), .notStarted)
        XCTAssertEqual(TaskStatus.indicator(task(start: -3600, due: 86400 * 3), now: now), .undergo)
        XCTAssertEqual(TaskStatus.indicator(task(state: .completed, start: 3600, due: 7200), now: now), .completed)
    }

    /// 进度动画只在新的一轮（打开 / 切回任务页）时全部重播，编辑保存时只换被编辑的那张。
    func testCardSweepKeys() {
        var sweep = CardSweep()
        XCTAssertEqual(sweep.key(for: "a"), "0-0")
        sweep.edited["a", default: 0] += 1
        XCTAssertEqual(sweep.key(for: "a"), "0-1")
        XCTAssertEqual(sweep.key(for: "b"), "0-0")  // 其他卡片不变
        sweep.generation += 1
        XCTAssertEqual(sweep.key(for: "b"), "1-0")  // 切回任务页：全部换新
    }

    func testCustomStatusColorsRoundTripAndReset() {
        var raw = StatusColorSettings.updating("", .passed, to: Color(hex: 0x12AB34))
        raw = StatusColorSettings.updating(raw, .notStarted, to: Color(hex: 0xFFFFFF))
        XCTAssertEqual(raw, "notStarted=#FFFFFF;passed=#12AB34")
        let decoded = StatusColorSettings.decode(raw + ";bogus=#000000;near=zzz")
        XCTAssertEqual(Set(decoded.keys), [.notStarted, .passed])
        XCTAssertEqual(StatusColorSettings.hex(decoded[.passed]!), "#12AB34")

        var palette = DeadlinerPalette.light
        palette.statusOverrides = decoded
        XCTAssertEqual(StatusColorSettings.hex(IndicatorStatus.passed.solid(palette)), "#12AB34")
        XCTAssertEqual(StatusColorSettings.hex(IndicatorStatus.near.solid(palette)),
                       StatusColorSettings.hex(IndicatorStatus.near.defaultColor(palette)))

        XCTAssertEqual(StatusColorSettings.updating(raw, .notStarted, to: nil), "passed=#12AB34")
        XCTAssertEqual(StatusColorSettings.updating("passed=#12AB34", .passed, to: nil), "")
    }

    func testRemainingProgressIsRemainingFraction() {
        XCTAssertEqual(TaskStatus.remainingProgress(task(due: 86400 * 10, created: -86400 * 10), now: now), 0.5, accuracy: 0.001)
        XCTAssertEqual(TaskStatus.remainingProgress(task(start: 3600, due: 7200), now: now), 1)
        XCTAssertEqual(TaskStatus.remainingProgress(task(due: -1), now: now), 0)
        XCTAssertEqual(TaskStatus.remainingProgress(task(due: nil), now: now), 0)
        XCTAssertEqual(TaskStatus.remainingProgress(task(state: .completed, due: 3600), now: now), 0)
    }

    func testCompactRemainingTimeUsesLargestUnitInEveryState() {
        let span: TimeInterval = 2 * 86400 + 3 * 3600
        XCTAssertEqual(TaskStatus.remainingText(task(start: span, due: span + 3600), now: now, detailed: false),
                       localizedExpectation("2天后开始", "Starts in 2d"))
        XCTAssertEqual(TaskStatus.remainingText(task(due: -span), now: now, detailed: false),
                       localizedExpectation("已逾期 2天", "Overdue by 2d"))
        XCTAssertEqual(TaskStatus.remainingText(task(due: span), now: now, detailed: true),
                       localizedExpectation("2天 3小时", "2d 3h"))
    }

    func testRemainingText() {
        XCTAssertEqual(TaskStatus.remainingText(task(due: 86400 * 2 + 3600 * 5), now: now), localizedExpectation("2天 5小时", "2d 5h"))
        XCTAssertEqual(TaskStatus.remainingText(task(due: 3600 * 3), now: now), localizedExpectation("3小时", "3h"))
        XCTAssertEqual(TaskStatus.remainingText(task(due: 600), now: now), localizedExpectation("10分钟", "10 min"))
        XCTAssertEqual(TaskStatus.remainingText(task(due: -86400), now: now), localizedExpectation("已逾期 1天", "Overdue by 1d"))
        XCTAssertEqual(TaskStatus.remainingText(task(start: 7200, due: 86400), now: now), localizedExpectation("2小时后开始", "Starts in 2h"))
        XCTAssertEqual(TaskStatus.remainingText(task(state: .completed, due: 60), now: now), localizedExpectation("已完成", "Completed"))
        XCTAssertEqual(TaskStatus.remainingText(task(due: nil), now: now), "")
    }

    func testSyncedTaskProgressWithOffsetDates() throws {
        var item = task(due: nil)
        item.startAt = CoreDates.parseLocal("2026-11-23T09:30:00+08:00")
        item.dueAt = CoreDates.parseLocal("2026-11-23T18:30:00+08:00")
        let sample = try XCTUnwrap(CoreDates.parseInstant("2026-11-23T03:58:00Z"))

        XCTAssertEqual(TaskStatus.displayedProgress(item, now: sample, forward: false), 392.0 / 540, accuracy: 0.000001)
        XCTAssertEqual(TaskStatus.displayedProgress(item, now: sample, forward: true), 148.0 / 540, accuracy: 0.000001)
    }

    func testTaskDateTimeZones() throws {
        let utc = try XCTUnwrap(CoreDates.parseInstant("2026-11-23T01:30:00.125Z"))
        XCTAssertEqual(CoreDates.parseLocal("2026-11-23T01:30:00.125Z"), utc)
        XCTAssertEqual(CoreDates.parseLocal("2026-11-22T17:30:00.125-08:00"), utc)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let local = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 9, minute: 30)))
        XCTAssertEqual(CoreDates.parseLocal("2026-11-23T09:30:00"), local)
        XCTAssertEqual(CoreDates.parseLocal("2026-11-23T09:30"), local)
    }

    func testCoreDateFormats() {
        XCTAssertNotNil(CoreDates.parseLocal("2026-11-20T09:00:00"))
        XCTAssertNotNil(CoreDates.parseLocal("2026-11-20T09:00"))
        XCTAssertNil(CoreDates.parseLocal("2026-11-20"))
        XCTAssertNotNil(CoreDates.parseInstant("2026-10-31T08:39:12.345Z"))
        XCTAssertNotNil(CoreDates.parseInstant("2026-10-31T08:39:12Z"))
    }
}
