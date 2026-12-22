import Foundation

/// Core wall times keep their original local clock components. Timestamps with an offset represent instants.
enum CoreDates {
    static func parseLocal(_ value: String?) -> Date? {
        parseLocal(value, timeZone: .current)
    }

    static func parseLocal(_ value: String?, timeZone: TimeZone) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let length = value.utf8.count
        if length > 19 {
            // 安卓快速添加写的开始时间带小数秒、不带时区，例如 2026-12-22T10:11:12.345678。
            let tail = value.utf8.dropFirst(19)
            guard tail.first == 46, (2...10).contains(tail.count), tail.dropFirst().allSatisfy({ (48...57).contains($0) }) else {
                return parseInstant(value)
            }
            return parseLocal(String(value.prefix(19)), timeZone: timeZone)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // Earlier clients accepted non-padded components, for example 2026-2-8T1:2:3.
        // Keep that narrow compatibility path out of the hot loop for canonical timestamps.
        guard (length == 19 || length == 16), let local = canonical(value, calendar: calendar) else {
            guard (12...19).contains(length),
                  value.range(of: #"^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}T[0-9]{1,2}:[0-9]{1,2}(:[0-9]{1,2})?\z"#,
                              options: .regularExpression) != nil else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = value.filter { $0 == ":" }.count == 2 ? "yyyy-MM-dd'T'HH:mm:ss" : "yyyy-MM-dd'T'HH:mm"
            return formatter.date(from: value)
        }
        // DateFormatter picks the later occurrence in a repeated hour. Keep the existing choice
        // on transition days, including zones switching by half an hour or at midnight.
        if timeZone.secondsFromGMT(for: local - 86400) != timeZone.secondsFromGMT(for: local + 86400) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = value.utf8.count == 16 ? "yyyy-MM-dd'T'HH:mm" : "yyyy-MM-dd'T'HH:mm:ss"
            // 夏令时跳过的那一小时在当地不存在（例如延期后正好落在里面）：顺延跳过的时长，与 Core 排提醒时相同。
            return formatter.date(from: value) ?? local
        }
        return local
    }

    static func parseInstant(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        if value.hasSuffix("Z"), value.utf8.count == 20 || value.utf8.count == 24 {
            return canonical(value, calendar: utc)
        }
        // Foundation otherwise rolls invalid dates (for example February 30) into the next month.
        guard value.utf8.count <= 40, value.utf8.count >= 20 else { return nil }
        let base = String(value.prefix(19)) + "Z"
        guard base.utf8.count == 20, canonical(base, calendar: utc) != nil else { return nil }
        // ISO8601DateFormatter accepts partial suffixes and rolls overflow into hours. Validate
        // the complete tail first, preserving the historic +08, +0830 and +08:30 spellings.
        let tail = String(value.dropFirst(19))
        guard tail.range(of: #"^(?:\.[0-9]{1,9})?(?:Z|[+-](?:(?:0[0-9]|1[0-7])(?::?[0-5][0-9])?|18(?::?00)?))\z"#,
                         options: .regularExpression) != nil else { return nil }
        if base.hasSuffix("T24:00:00Z"), tail.first == ".",
           tail.dropFirst().prefix(while: { $0.isNumber }).contains(where: { $0 != "0" }) { return nil }
        return fallbackLock.withLock { instantFractional.date(from: value) ?? instant.date(from: value) }
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    /// The four formats written by Core dominate list refreshes. Parse the ASCII fields once,
    /// keeping Gregorian and DST validation in Foundation. Callers already checked the exact length.
    private static func canonical(_ value: String, calendar: Calendar) -> Date? {
        let bytes = Array(value.utf8)
        guard bytes[4] == 45, bytes[7] == 45, bytes[10] == 84, bytes[13] == 58,
              bytes.count == 16 || bytes[16] == 58 else { return nil }
        func digits(_ start: Int, _ count: Int) -> Int? {
            var n = 0
            for index in start..<(start + count) {
                guard (48...57).contains(bytes[index]) else { return nil }
                n = n * 10 + Int(bytes[index]) - 48
            }
            return n
        }
        guard let year = digits(0, 4), year > 0, let month = digits(5, 2), let day = digits(8, 2),
              let hour = digits(11, 2), let minute = digits(14, 2),
              let second = bytes.count == 16 ? 0 : digits(17, 2) else { return nil }
        let midnight = hour == 24 && minute == 0 && second == 0 && bytes.last == 90
        let components = DateComponents(year: year, month: month, day: day, hour: midnight ? 0 : hour,
                                        minute: minute, second: second)
        // 用 UTC 检查日期是否有效：当地时区里被夏令时跳过的时刻也会判为无效。
        guard components.isValidDate(in: utc), let start = calendar.date(from: components) else { return nil }
        let date = midnight ? start.addingTimeInterval(86400) : start
        guard bytes.count == 24 else { return date }
        guard bytes[19] == 46, let ms = digits(20, 3), !midnight || ms == 0 else { return nil }
        return Date(timeIntervalSince1970: date.timeIntervalSince1970 + Double(ms) / 1000)
    }

    private static let fallbackLock = NSLock()
    nonisolated(unsafe) private static let instant: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    nonisolated(unsafe) private static let instantFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
