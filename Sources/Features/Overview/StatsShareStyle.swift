import SwiftUI

// 分享卡片的外观与内容选项：排版（比例与结构）、风格（版式与字体）、配色，以及勾选要放进图片的数据。

/// 排版：比例与放哪些部分。原始值保存在设置里（`overview.share.layout`）。
enum StatsShareLayout: String, CaseIterable, Identifiable {
    case summary, activity, report
    var id: String { rawValue }

    var title: String {
        switch self {
        case .summary: String(localized: "概要")
        case .activity: String(localized: "活动")
        case .report: String(localized: "长图")
        }
    }

    /// 卡片高度（宽 360）；长图随内容变高。
    var height: CGFloat? {
        switch self {
        case .summary: 360
        case .activity: 480
        case .report: nil
        }
    }

    var ratio: String {
        switch self {
        case .summary: "1:1"
        case .activity: "3:4"
        case .report: String(localized: "高度随内容")
        }
    }

    /// 最多放几个数字（固定比例的排版空间有限）；长图不限。
    var capacity: Int? {
        switch self {
        case .summary, .activity: 3
        case .report: nil
        }
    }
}

/// 风格：版式与字体（与配色无关）。原始值保存在设置里（`overview.share.style`）。
enum StatsShareStyle: String, CaseIterable, Identifiable {
    case cards, minimal, editorial, receipt
    var id: String { rawValue }

    var title: String {
        switch self {
        case .cards: String(localized: "卡片")
        case .minimal: String(localized: "极简")
        case .editorial: String(localized: "杂志")
        case .receipt: String(localized: "票据")
        }
    }

    var design: Font.Design {
        switch self {
        case .cards: .rounded
        case .minimal: .default
        case .editorial: .serif
        case .receipt: .monospaced
        }
    }

    /// 格子、色块的圆角。
    var corner: CGFloat {
        switch self {
        case .cards: 14
        case .minimal: 3
        case .editorial: 0
        case .receipt: 2
        }
    }
}

/// 配色。原始值保存在设置里（`overview.share.palette`）。
enum StatsSharePalette: String, CaseIterable, Identifiable {
    case fresh, night, vivid, paper, forest, sunset, ink
    var id: String { rawValue }

    var title: String {
        switch self {
        case .fresh: String(localized: "清新")
        case .night: String(localized: "夜幕")
        case .vivid: String(localized: "炫彩")
        case .paper: String(localized: "纸本")
        case .forest: String(localized: "森林")
        case .sunset: String(localized: "落日")
        case .ink: String(localized: "墨黑")
        }
    }

    var isDark: Bool { self == .night || self == .vivid || self == .ink }

    var theme: StatsShareTheme {
        switch self {
        case .fresh:
            StatsShareTheme(text: Color(hex: 0x0F172A), secondary: Color(hex: 0x64748B), accent: Color(hex: 0x2563EB),
                            negative: Color(hex: 0xE5484D), panel: .white.opacity(0.78), panelBorder: Color(hex: 0x2563EB).opacity(0.12),
                            surface: .white, track: Color(hex: 0x2563EB).opacity(0.08), heat: Color(hex: 0x2563EB), onHeat: .white,
                            series: [Color(hex: 0x6366F1), Color(hex: 0x14B8A6), Color(hex: 0x10B981), Color(hex: 0xE5484D)],
                            chart: [Color(hex: 0x2563EB), Color(hex: 0x14B8A6), Color(hex: 0xF59E0B), Color(hex: 0xEC4899), Color(hex: 0x8B5CF6), Color(hex: 0x10B981),
                                    Color(hex: 0xF97316), Color(hex: 0x0EA5E9), Color(hex: 0xE11D48), Color(hex: 0x84CC16), Color(hex: 0x6366F1)])
        case .night:
            StatsShareTheme(text: .white, secondary: .white.opacity(0.62), accent: Color(hex: 0x5EEAD4),
                            negative: Color(hex: 0xFB7185), panel: .white.opacity(0.07), panelBorder: .white.opacity(0.12),
                            surface: Color(hex: 0x172036), track: .white.opacity(0.07), heat: Color(hex: 0x34D399), onHeat: Color(hex: 0x052E2B),
                            series: [Color(hex: 0xA78BFA), Color(hex: 0x22D3EE), Color(hex: 0x34D399), Color(hex: 0xFB7185)],
                            chart: [Color(hex: 0x5EEAD4), Color(hex: 0x818CF8), Color(hex: 0xFBBF24), Color(hex: 0xF472B6), Color(hex: 0x60A5FA), Color(hex: 0xA3E635),
                                    Color(hex: 0xFB923C), Color(hex: 0xC084FC), Color(hex: 0x34D399), Color(hex: 0xF87171), Color(hex: 0x22D3EE)])
        case .vivid:
            StatsShareTheme(text: .white, secondary: .white.opacity(0.78), accent: .white,
                            negative: Color(hex: 0xFFE4E6), panel: .white.opacity(0.16), panelBorder: .white.opacity(0.24),
                            surface: .white.opacity(0.16), track: .white.opacity(0.14), heat: .white, onHeat: Color(hex: 0x7C3AED),
                            series: [.white, .white.opacity(0.75), .white.opacity(0.5), Color(hex: 0xFDA4AF)],
                            chart: [Color(hex: 0xFFFFFF), Color(hex: 0xFDE68A), Color(hex: 0x99F6E4), Color(hex: 0xFBCFE8), Color(hex: 0xBAE6FD), Color(hex: 0xD9F99D),
                                    Color(hex: 0xFED7AA), Color(hex: 0xC7D2FE), Color(hex: 0xA7F3D0), Color(hex: 0xFECACA), Color(hex: 0xE9D5FF)])
        case .paper:
            StatsShareTheme(text: Color(hex: 0x1C1917), secondary: Color(hex: 0x78716C), accent: Color(hex: 0xB4441E),
                            negative: Color(hex: 0xB4441E), panel: Color(hex: 0x1C1917).opacity(0.03), panelBorder: Color(hex: 0x1C1917).opacity(0.18),
                            surface: Color(hex: 0xFBF8F2), track: Color(hex: 0x1C1917).opacity(0.06), heat: Color(hex: 0x1C1917), onHeat: Color(hex: 0xF4EFE6),
                            series: [Color(hex: 0x1C1917), Color(hex: 0x57534E), Color(hex: 0xA8A29E), Color(hex: 0xB4441E)],
                            chart: [Color(hex: 0x1C1917), Color(hex: 0xB4441E), Color(hex: 0x2F5D62), Color(hex: 0xD6A35C), Color(hex: 0x57534E), Color(hex: 0x6B2D2D),
                                    Color(hex: 0x4A6B3F), Color(hex: 0xC9A227), Color(hex: 0x3E4C6E), Color(hex: 0x8C6A4F), Color(hex: 0xA8A29E)])
        case .forest:
            StatsShareTheme(text: Color(hex: 0x052E16), secondary: Color(hex: 0x4D7C68), accent: Color(hex: 0x059669),
                            negative: Color(hex: 0xDC2626), panel: .white.opacity(0.72), panelBorder: Color(hex: 0x059669).opacity(0.14),
                            surface: .white, track: Color(hex: 0x059669).opacity(0.09), heat: Color(hex: 0x059669), onHeat: .white,
                            series: [Color(hex: 0x0EA5E9), Color(hex: 0x14B8A6), Color(hex: 0x22C55E), Color(hex: 0xDC2626)],
                            chart: [Color(hex: 0x059669), Color(hex: 0x84CC16), Color(hex: 0x0EA5E9), Color(hex: 0xF59E0B), Color(hex: 0x0D9488), Color(hex: 0x6366F1),
                                    Color(hex: 0xEA580C), Color(hex: 0x16A34A), Color(hex: 0xCA8A04), Color(hex: 0x7C3AED), Color(hex: 0x65A30D)])
        case .sunset:
            StatsShareTheme(text: Color(hex: 0x431407), secondary: Color(hex: 0x9A5B3F), accent: Color(hex: 0xEA580C),
                            negative: Color(hex: 0xBE123C), panel: .white.opacity(0.6), panelBorder: Color(hex: 0xEA580C).opacity(0.16),
                            surface: Color(hex: 0xFFF7ED), track: Color(hex: 0xEA580C).opacity(0.10), heat: Color(hex: 0xEA580C), onHeat: .white,
                            series: [Color(hex: 0xDB2777), Color(hex: 0xF59E0B), Color(hex: 0xEA580C), Color(hex: 0xBE123C)],
                            chart: [Color(hex: 0xEA580C), Color(hex: 0xDB2777), Color(hex: 0xF59E0B), Color(hex: 0x7C3AED), Color(hex: 0xE11D48), Color(hex: 0x0D9488),
                                    Color(hex: 0xC026D3), Color(hex: 0xD97706), Color(hex: 0x9F1239), Color(hex: 0x2563EB), Color(hex: 0xFBBF24)])
        case .ink:
            StatsShareTheme(text: .white, secondary: .white.opacity(0.55), accent: Color(hex: 0xFACC15),
                            negative: Color(hex: 0xF87171), panel: .white.opacity(0.06), panelBorder: .white.opacity(0.16),
                            surface: Color(hex: 0x171717), track: .white.opacity(0.08), heat: Color(hex: 0xFACC15), onHeat: .black,
                            series: [.white, .white.opacity(0.7), Color(hex: 0xFACC15), Color(hex: 0xF87171)],
                            chart: [Color(hex: 0xFACC15), Color(hex: 0xFFFFFF), Color(hex: 0xF87171), Color(hex: 0x60A5FA), Color(hex: 0x4ADE80), Color(hex: 0xC084FC),
                                    Color(hex: 0xFB923C), Color(hex: 0x2DD4BF), Color(hex: 0xF472B6), Color(hex: 0xA3E635), Color(hex: 0x818CF8)])
        }
    }
}

/// 一种配色的颜色。
struct StatsShareTheme {
    let text: Color
    let secondary: Color
    /// 大数字、完成率、柱状图。
    let accent: Color
    /// 逾期等需要提醒的数字。
    let negative: Color
    let panel: Color
    let panelBorder: Color
    /// 票据风格的纸条底色。
    let surface: Color
    /// 圆环、格子没有数据时的底色。
    let track: Color
    /// 完成活动格子的颜色（按多少调深浅）与格子上的文字颜色。
    let heat: Color
    let onHeat: Color
    /// 完成时机四段：超前、提前、按时、逾期。
    let series: [Color]
    /// 专注分类环形图的颜色（按时长从多到少，11 种；「其他」用次要文字色）。
    let chart: [Color]
}

/// 配色的背景（卡片与选择器共用）。
struct StatsShareBackground: View {
    let palette: StatsSharePalette

    var body: some View {
        switch palette {
        case .fresh:
            ZStack {
                LinearGradient(colors: [Color(hex: 0xE6EEFF), Color(hex: 0xF8FAFF), .white], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(hex: 0x93C5FD).opacity(0.55), .clear], center: .topTrailing, startRadius: 0, endRadius: 260)
                RadialGradient(colors: [Color(hex: 0x6EE7B7).opacity(0.22), .clear], center: .bottomLeading, startRadius: 0, endRadius: 240)
            }
        case .night:
            ZStack {
                LinearGradient(colors: [Color(hex: 0x0B1220), Color(hex: 0x0F172A), Color(hex: 0x111827)], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(hex: 0x4F46E5).opacity(0.45), .clear], center: .topLeading, startRadius: 0, endRadius: 280)
                RadialGradient(colors: [Color(hex: 0x0D9488).opacity(0.30), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 260)
            }
        case .vivid:
            ZStack {
                LinearGradient(colors: [Color(hex: 0x4F46E5), Color(hex: 0x9333EA), Color(hex: 0xDB2777)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color(hex: 0xFDBA74).opacity(0.45), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 260)
            }
        case .paper:
            Color(hex: 0xF4EFE6)
        case .forest:
            ZStack {
                LinearGradient(colors: [Color(hex: 0xE7F8EF), Color(hex: 0xF4FBF7), Color(hex: 0xFFFFFF)], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(hex: 0x6EE7B7).opacity(0.45), .clear], center: .topLeading, startRadius: 0, endRadius: 260)
                RadialGradient(colors: [Color(hex: 0xBEF264).opacity(0.25), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 240)
            }
        case .sunset:
            ZStack {
                LinearGradient(colors: [Color(hex: 0xFFEDD5), Color(hex: 0xFFE4E6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color(hex: 0xFDBA74).opacity(0.55), .clear], center: .topTrailing, startRadius: 0, endRadius: 260)
                RadialGradient(colors: [Color(hex: 0xF9A8D4).opacity(0.35), .clear], center: .bottomLeading, startRadius: 0, endRadius: 240)
            }
        case .ink:
            Color(hex: 0x0A0A0A)
        }
    }
}

// MARK: - 内容

/// 可以放进卡片的数字。显示顺序就是这里的顺序。
enum StatsShareItem: String, CaseIterable, Identifiable {
    case total, completionRate, overdue, pending, abandoned
    case activeDays, longestStreak, bestDay, dailyAverage, averageTime, busiestPeriod, bestMonth, monthlyAverage
    case ahead, early, late
    case focusTime, focusSessions
    var id: String { rawValue }

    enum Group: CaseIterable, Identifiable {
        case tasks, rhythm, timing, focus
        var id: Self { self }
        var title: String {
            switch self {
            case .tasks: String(localized: "任务")
            case .rhythm: String(localized: "节奏")
            case .timing: String(localized: "完成时机")
            case .focus: String(localized: "专注")
            }
        }
        var items: [StatsShareItem] { StatsShareItem.allCases.filter { $0.group == self } }
    }

    var group: Group {
        switch self {
        case .total, .completionRate, .overdue, .pending, .abandoned: .tasks
        case .activeDays, .longestStreak, .bestDay, .dailyAverage, .averageTime, .busiestPeriod, .bestMonth, .monthlyAverage: .rhythm
        case .ahead, .early, .late: .timing
        case .focusTime, .focusSessions: .focus
        }
    }

    var title: String {
        switch self {
        case .total: String(localized: "任务总数")
        case .completionRate: String(localized: "完成率")
        case .overdue: String(localized: "逾期")
        case .pending: String(localized: "进行中")
        case .abandoned: String(localized: "已放弃")
        case .activeDays: String(localized: "活跃天数")
        case .longestStreak: String(localized: "最长连续")
        case .bestDay: String(localized: "单日最多")
        case .dailyAverage: String(localized: "日均完成")
        case .averageTime: String(localized: "平均完成用时")
        case .busiestPeriod: String(localized: "最活跃时段")
        case .bestMonth: String(localized: "最多的一月")
        case .monthlyAverage: String(localized: "月均完成")
        case .ahead: String(localized: "超前完成")
        case .early: String(localized: "提前完成")
        case .late: String(localized: "逾期完成")
        case .focusTime: String(localized: "专注时长")
        case .focusSessions: String(localized: "专注次数")
        }
    }

    /// 全部时间没有按天的数据和专注；有日期范围时没有近 12 个月。
    func isAvailable(allTime: Bool) -> Bool {
        switch self {
        case .activeDays, .longestStreak, .bestDay, .dailyAverage, .averageTime, .focusTime, .focusSessions: !allTime
        case .bestMonth, .monthlyAverage: allTime
        default: true
        }
    }

    static func available(allTime: Bool) -> [StatsShareItem] { allCases.filter { $0.isAvailable(allTime: allTime) } }

    /// 第一次打开时每种排版的默认数字。
    static func defaults(for layout: StatsShareLayout, allTime: Bool) -> [StatsShareItem] {
        switch (layout, allTime) {
        case (.summary, false): [.overdue, .activeDays, .longestStreak]
        case (.summary, true): [.overdue, .pending, .abandoned]
        case (.activity, false): [.activeDays, .longestStreak, .bestDay]
        case (.activity, true): [.overdue, .bestMonth, .monthlyAverage]
        case (.report, false): [.total, .completionRate, .overdue, .activeDays, .averageTime, .busiestPeriod, .focusTime]
        case (.report, true): [.total, .completionRate, .overdue, .pending, .abandoned, .busiestPeriod]
        }
    }
}

/// 长图里可以加的图表。显示顺序就是这里的顺序。
enum StatsShareSection: String, CaseIterable, Identifiable {
    case activity, focusCategories, timing, periods
    var id: String { rawValue }

    var title: String {
        switch self {
        case .activity: String(localized: "完成活动")
        case .focusCategories: String(localized: "专注分类")
        case .timing: String(localized: "完成时机")
        case .periods: String(localized: "完成时间分布")
        }
    }

    /// 全部时间没有专注数据。
    func isAvailable(allTime: Bool) -> Bool { self != .focusCategories || !allTime }
}

/// 卡片上放什么：数字、图表与几项开关。
struct StatsShareOptions: Equatable {
    var items: [StatsShareItem]
    var sections: [StatsShareSection] = StatsShareSection.allCases
    /// 完成率、逾期下面写与前一时段的比较。
    var comparison = true
    var span = true
    var generated = true
    var brand = true

    static func defaults(for layout: StatsShareLayout, allTime: Bool) -> StatsShareOptions {
        StatsShareOptions(items: StatsShareItem.defaults(for: layout, allTime: allTime))
    }
}

/// 分享窗口记住的选择。数字按排版与「是否全部时间」分别保存（逗号分隔的原始值）。
enum StatsShareSettings {
    static let layoutKey = "overview.share.layout"
    static let styleKey = "overview.share.style"
    static let paletteKey = "overview.share.palette"
    static let sectionsKey = "overview.share.sections"
    static let comparisonKey = "overview.share.comparison"
    static let spanKey = "overview.share.span"
    static let generatedKey = "overview.share.generated"
    static let brandKey = "overview.share.brand"

    static func itemsKey(_ layout: StatsShareLayout, allTime: Bool) -> String {
        "overview.share.items.\(layout.rawValue).\(allTime ? "all" : "range")"
    }

    static func decode<Value: RawRepresentable & CaseIterable>(_ raw: String?) -> [Value]? where Value.RawValue == String {
        guard let raw else { return nil }
        let picked = Set(raw.split(separator: ",").map(String.init))
        return Value.allCases.filter { picked.contains($0.rawValue) }
    }

    static func encode<Value: RawRepresentable>(_ values: [Value]) -> String where Value.RawValue == String {
        values.map(\.rawValue).joined(separator: ",")
    }
}
