import Foundation

/// 习惯卡片上的文字。内容来自 Core 已算好的状态，这里只负责转成中文。
enum HabitTexts {
    /// 卡片右上角：需要打卡时显示周期，不需要时显示原因。
    static func side(_ habit: HabitItem) -> String {
        if habit.isDue { return schedule(habit) }
        switch habit.hintKind {
        case "STARTS_IN": return habit.daysUntil.map { String(localized: "\($0) 天后开始") } ?? String(localized: "尚未开始")
        case "NEXT_REVIEW_IN": return habit.daysUntil.map { String(localized: "\($0) 天后复习") } ?? String(localized: "今天不需复习")
        case "COMPLETED_CYCLE": return String(localized: "本轮已完成")
        default: break
        }
        switch habit.dueReason {
        case "BEFORE_START": return String(localized: "尚未开始")
        case "AFTER_END": return String(localized: "已结束")
        case "WEEKDAY_NOT_SELECTED": return String(localized: "今天不需打卡")
        case "ALGORITHM_NOT_DUE": return String(localized: "今天不需复习")
        default: return ""
        }
    }

    /// 今天为什么不用打卡、下次是哪天（「全部习惯」和搜索结果）；要打卡时为 nil。天数由 Core 给出。
    static func reason(_ habit: HabitItem) -> String? {
        guard !habit.isDue else { return nil }
        let days = habit.daysUntil
        switch habit.dueReason {
        case "BEFORE_START":
            guard let days else { return String(localized: "尚未开始") }
            return days == 1 ? String(localized: "还没开始，明天第一次打卡") : String(localized: "还没开始，\(days) 天后第一次打卡")
        case "AFTER_END":
            return String(localized: "已结束")
        case "WEEKDAY_NOT_SELECTED":
            guard let days else { return String(localized: "今天不用打卡，之后也没有打卡日") }
            return days == 1 ? String(localized: "今天不用打卡，下次是明天") : String(localized: "今天不用打卡，下次在 \(days) 天后")
        case "ALGORITHM_NOT_DUE":
            guard let days else {
                return habit.scheduleKind == .once ? String(localized: "打卡日期已过") : String(localized: "复习日期都已过")
            }
            return days == 1 ? String(localized: "今天不用复习，下次是明天") : String(localized: "今天不用复习，下次在 \(days) 天后")
        default:
            return String(localized: "今天不用打卡")
        }
    }

    /// `reason` 的短写法，窄卡片用：先写还有几天。
    static func shortReason(_ habit: HabitItem) -> String? {
        guard !habit.isDue else { return nil }
        switch (habit.dueReason, habit.daysUntil) {
        case ("BEFORE_START", let days?): return days == 1 ? String(localized: "明天开始") : String(localized: "\(days) 天后开始")
        case ("WEEKDAY_NOT_SELECTED", let days?): return days == 1 ? String(localized: "下次是明天") : String(localized: "下次在 \(days) 天后")
        case ("WEEKDAY_NOT_SELECTED", nil): return String(localized: "没有打卡日了")
        case ("ALGORITHM_NOT_DUE", let days?): return days == 1 ? String(localized: "明天复习") : String(localized: "\(days) 天后复习")
        case ("ALGORITHM_NOT_DUE", nil): return habit.scheduleKind == .once ? String(localized: "日期已过") : String(localized: "没有复习了")
        default: return reason(habit)
        }
    }

    /// 周期的短写法，窄卡片用：选了两天以上就写「每周 N 天」，其他与 `schedule` 相同。
    static func shortSchedule(_ habit: HabitItem) -> String {
        guard habit.scheduleKind == .weeklyDays, let mask = habit.weekdaysMask, mask.nonzeroBitCount > 1, ![0b111_1111, 0b001_1111].contains(mask) else { return schedule(habit) }
        return String(localized: "每周 \(mask.nonzeroBitCount) 天")
    }

    static func schedule(_ habit: HabitItem) -> String { schedule(habit.scheduleKind, mask: habit.weekdaysMask) }

    static func schedule(_ kind: HabitItem.ScheduleKind, mask: Int?) -> String {
        switch kind {
        case .once: return String(localized: "一次")
        case .algorithm: return String(localized: "复习计划")
        case .weeklyDays:
            guard let mask, mask != 0, mask != 0b111_1111 else { return String(localized: "每天") }
            // 中文「每周一、三」，英文「Every Mon, Wed」。
            let names = AppLanguage.isEnglish ? AppLanguage.weekdays(.short) : AppLanguage.weekdays()
            let days = names.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
            return mask == 0b001_1111 ? String(localized: "工作日")
                : String(localized: "每周") + (AppLanguage.isEnglish ? " " : "") + days.joined(separator: AppLanguage.listSeparator)
        }
    }

    /// 目标进度的百分比，最窄的卡片用。用整数算：0.58 × 100 的小数结果略小于 58；没到目标时不会写成 100%，有进度时不会写成 0%。
    static func percent(_ habit: HabitItem) -> String {
        let percent = min(100, habit.doneCount * 100 / max(1, habit.targetCount))
        return percent == 0 && habit.doneCount > 0 ? "<1%" : "\(percent)%"
    }

    /// 目标进度，例如「本周 2/3 次」「1500/2000 ml」。`short` 时不写「本周」等范围。
    static func progress(_ habit: HabitItem, short: Bool = false) -> String {
        let unit = habit.unit.map { " \($0)" } ?? (habit.actionKind == .checkOff ? String(localized: " 次") : "")
        let prefix: String = switch habit.goalWindow {
        case _ where short: ""
        case .scheduledDay: ""
        case .week: String(localized: "本周 ")
        case .month: String(localized: "本月 ")
        case .lifetime: String(localized: "累计 ")
        }
        return "\(prefix)\(habit.doneCount)/\(habit.targetCount)\(unit)"
    }

    /// 打卡按钮的说明。
    static func actionHelp(_ habit: HabitItem) -> String {
        if !habit.canApplyPrimaryAction { return habit.isDue ? String(localized: "这一天不能打卡") : side(habit) }
        if habit.isCompleted { return String(localized: "再次点击会清除这一周期的记录") }
        return habit.actionKind == .addQuantity ? String(localized: "记录 +\(habit.actionAmount)\(habit.unit ?? "")") : String(localized: "打卡")
    }
}
