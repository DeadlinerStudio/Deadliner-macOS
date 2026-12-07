import AppKit
import SwiftUI

/// 分享卡片的风格。原始值保存在设置里（`overview.share.style`）。
enum StatsShareStyle: String, CaseIterable, Identifiable {
    case fresh, night, vivid, paper
    var id: String { rawValue }

    var title: String {
        switch self {
        case .fresh: String(localized: "清新")
        case .night: String(localized: "夜幕")
        case .vivid: String(localized: "炫彩")
        case .paper: String(localized: "纸本")
        }
    }

    var theme: StatsShareTheme {
        switch self {
        case .fresh:
            StatsShareTheme(text: Color(hex: 0x0F172A), secondary: Color(hex: 0x64748B), accent: Color(hex: 0x2563EB),
                            negative: Color(hex: 0xE5484D), panel: .white.opacity(0.78), panelBorder: Color(hex: 0x2563EB).opacity(0.10),
                            track: Color(hex: 0x2563EB).opacity(0.08), heat: Color(hex: 0x2563EB), onHeat: .white,
                            series: [Color(hex: 0x6366F1), Color(hex: 0x14B8A6), Color(hex: 0x10B981), Color(hex: 0xE5484D)],
                            design: .rounded)
        case .night:
            StatsShareTheme(text: .white, secondary: .white.opacity(0.62), accent: Color(hex: 0x5EEAD4),
                            negative: Color(hex: 0xFB7185), panel: .white.opacity(0.07), panelBorder: .white.opacity(0.10),
                            track: .white.opacity(0.07), heat: Color(hex: 0x34D399), onHeat: Color(hex: 0x052E2B),
                            series: [Color(hex: 0xA78BFA), Color(hex: 0x22D3EE), Color(hex: 0x34D399), Color(hex: 0xFB7185)],
                            design: .rounded)
        case .vivid:
            StatsShareTheme(text: .white, secondary: .white.opacity(0.78), accent: .white,
                            negative: Color(hex: 0xFFE4E6), panel: .white.opacity(0.16), panelBorder: .white.opacity(0.22),
                            track: .white.opacity(0.14), heat: .white, onHeat: Color(hex: 0x7C3AED),
                            series: [.white, .white.opacity(0.75), .white.opacity(0.5), Color(hex: 0xFDA4AF)],
                            design: .rounded)
        case .paper:
            StatsShareTheme(text: Color(hex: 0x1C1917), secondary: Color(hex: 0x78716C), accent: Color(hex: 0xB4441E),
                            negative: Color(hex: 0xB4441E), panel: .clear, panelBorder: Color(hex: 0x1C1917).opacity(0.16),
                            track: Color(hex: 0x1C1917).opacity(0.06), heat: Color(hex: 0x1C1917), onHeat: Color(hex: 0xF4EFE6),
                            series: [Color(hex: 0x1C1917), Color(hex: 0x57534E), Color(hex: 0xA8A29E), Color(hex: 0xB4441E)],
                            design: .serif)
        }
    }
}

/// 一种风格的配色与字体。
struct StatsShareTheme {
    let text: Color
    let secondary: Color
    /// 大数字、完成率圆环、柱状图。
    let accent: Color
    /// 逾期等需要提醒的数字。
    let negative: Color
    let panel: Color
    let panelBorder: Color
    /// 圆环、格子没有数据时的底色。
    let track: Color
    /// 完成活动格子的颜色（按多少调深浅）与格子上的文字颜色。
    let heat: Color
    let onHeat: Color
    /// 完成时机四段：超前、提前、按时、逾期。
    let series: [Color]
    let design: Font.Design

    func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: design) }
}

/// 分享卡片的排版。原始值保存在设置里（`overview.share.layout`）。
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
}

/// 风格的背景（卡片与选择器的色块共用）。
struct StatsShareBackground: View {
    let style: StatsShareStyle
    /// 纸本的边框离边缘多远（选择器里的小色块用得小一些）。
    var inset: CGFloat = 10

    var body: some View {
        switch style {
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
            ZStack {
                Color(hex: 0xF4EFE6)
                Rectangle().strokeBorder(Color(hex: 0x1C1917).opacity(0.75), lineWidth: 1).padding(inset)
            }
        }
    }
}

/// 任务统计分享卡片：宽 360（导出为 3 倍，1080 像素）。同一份内容供预览、导出与截图测试使用。
struct StatsShareCard: View {
    let data: StatsShareData
    let style: StatsShareStyle
    let layout: StatsShareLayout

    static let width: CGFloat = 360
    static let padding: CGFloat = 24
    static let exportScale: CGFloat = 3
    private var contentWidth: CGFloat { Self.width - Self.padding * 2 }
    private var th: StatsShareTheme { style.theme }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Group {
                switch layout {
                case .summary: summary
                case .activity: activityLayout
                case .report: report
                }
            }
            .padding(.top, 18)
            Spacer(minLength: 16)
            footer
        }
        .padding(Self.padding)
        .frame(width: Self.width, height: layout.height, alignment: .topLeading)
        .foregroundStyle(th.text)
        .background { StatsShareBackground(style: style) }
        .environment(\.colorScheme, style == .night || style == .vivid ? .dark : .light)
    }

    // MARK: 共用

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 20, height: 20)
                Text(verbatim: "Deadliner").font(th.font(13, .semibold))
                Spacer()
                Text("任务统计").font(th.font(11, .medium)).foregroundStyle(th.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: data.title).font(th.font(layout == .summary ? 28 : 24, .bold)).lineLimit(1).minimumScaleFactor(0.6)
                Text(verbatim: data.span).font(th.font(12)).foregroundStyle(th.secondary)
            }
        }
    }

    private var footer: some View {
        HStack {
            Text(verbatim: data.generated)
            Spacer()
            Text(verbatim: "Deadliner for macOS")
        }
        .font(th.font(10))
        .foregroundStyle(th.secondary)
    }

    /// 大数字（完成的任务）与完成率圆环。
    private func hero(size: CGFloat) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(data.completed)")
                    .font(th.font(size, .bold)).foregroundStyle(th.accent)
                    .lineLimit(1).minimumScaleFactor(0.5)
                Text("完成的任务").font(th.font(13, .medium)).foregroundStyle(th.secondary)
            }
            Spacer(minLength: 12)
            ring(diameter: size * 1.45)
        }
    }

    private func ring(diameter: CGFloat) -> some View {
        let rate = min(1, max(0, data.completionRate / 100))
        return ZStack {
            Circle().stroke(th.track, lineWidth: 9)
            Circle().trim(from: 0, to: rate)
                .stroke(th.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(verbatim: OverviewMetricsCard.percent(data.completionRate)).font(th.font(diameter * 0.22, .bold))
                Text("完成率").font(th.font(10)).foregroundStyle(th.secondary).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: diameter - 28)
        }
        .frame(width: diameter, height: diameter)
    }

    private struct Metric: Identifiable {
        let title: String
        let value: String
        var note: String?
        var negative = false
        var id: String { title }
    }

    private func panels(_ metrics: [Metric], columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(metrics) { metric in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: metric.value)
                        .font(th.font(19, .bold)).foregroundStyle(metric.negative ? th.negative : th.text)
                        .lineLimit(1).minimumScaleFactor(0.55)
                    // 英文标题较长：允许换行并略微缩小。
                    Text(verbatim: metric.title).font(th.font(11)).foregroundStyle(th.secondary)
                        .lineLimit(2).minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
                    if let note = metric.note {
                        Text(verbatim: note).font(th.font(9.5)).foregroundStyle(th.secondary)
                            .lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(th.panel, in: RoundedRectangle(cornerRadius: style == .paper ? 4 : 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: style == .paper ? 4 : 14, style: .continuous).strokeBorder(th.panelBorder, lineWidth: 1))
            }
        }
    }

    private func section<Content: View>(_ title: String, detail: String? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: title).font(th.font(13, .semibold))
                Spacer()
                if let detail { Text(verbatim: detail).font(th.font(10)).foregroundStyle(th.secondary) }
            }
            content()
        }
    }

    private static func days(_ n: Int) -> String { String(localized: "\(n) 天") }
    private static func items(_ n: Int) -> String { String(localized: "\(n) 项") }

    // MARK: 概要（1:1）

    private var summary: some View {
        VStack(alignment: .leading, spacing: 18) {
            hero(size: 64)
            panels(summaryMetrics, columns: 3)
        }
    }

    private var summaryMetrics: [Metric] {
        if data.isAllTime {
            return [Metric(title: String(localized: "进行中"), value: "\(data.pending)"),
                    Metric(title: String(localized: "逾期"), value: "\(data.overdue)", negative: data.overdue > 0),
                    Metric(title: String(localized: "已放弃"), value: "\(data.abandoned)")]
        }
        return [Metric(title: String(localized: "活跃天数"), value: Self.days(data.activeDays)),
                Metric(title: String(localized: "最长连续"), value: Self.days(data.longestStreak)),
                Metric(title: String(localized: "逾期"), value: "\(data.overdue)", negative: data.overdue > 0)]
    }

    // MARK: 活动（3:4）

    private var activityLayout: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "\(data.completed)").font(th.font(30, .bold)).foregroundStyle(th.accent)
                Text("完成的任务").font(th.font(13, .medium)).foregroundStyle(th.secondary).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                Text(verbatim: OverviewMetricsCard.percent(data.completionRate)).font(th.font(20, .bold))
                Text("完成率").font(th.font(11)).foregroundStyle(th.secondary).lineLimit(1).minimumScaleFactor(0.7)
            }
            StatsShareActivity(data: data, theme: th, width: contentWidth, roomy: true)
            panels(activityMetrics, columns: 3)
        }
    }

    private var activityMetrics: [Metric] {
        if data.isAllTime {
            return [Metric(title: String(localized: "最多的一月"), value: data.bestMonth.map { Self.items($0.completed) } ?? "—"),
                    Metric(title: String(localized: "月均完成"), value: String(format: "%.1f", data.monthlyAverage)),
                    Metric(title: String(localized: "逾期"), value: "\(data.overdue)", negative: data.overdue > 0)]
        }
        return [Metric(title: String(localized: "活跃天数"), value: Self.days(data.activeDays)),
                Metric(title: String(localized: "最长连续"), value: Self.days(data.longestStreak)),
                Metric(title: String(localized: "单日最多"), value: data.bestDay.map { Self.items($0.completed) } ?? "—")]
    }

    // MARK: 长图

    private var report: some View {
        VStack(alignment: .leading, spacing: 22) {
            hero(size: 58)
            panels(reportMetrics, columns: 3)
            section(String(localized: "完成活动"), detail: activityDetail) {
                StatsShareActivity(data: data, theme: th, width: contentWidth, roomy: false)
            }
            if data.timingTotal > 0 { timingSection }
            if data.periods.contains(where: { $0.count > 0 }) { periodsSection }
            if data.focusSeconds > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "timer").foregroundStyle(th.accent)
                    Text(verbatim: String(localized: "专注 \(FocusTexts.compact(data.focusSeconds)) · \(data.focusSessions) 次"))
                        .font(th.font(13, .medium))
                }
            }
        }
    }

    private var activityDetail: String? {
        switch data.activityShape {
        case .monthBars: String(localized: "近 12 个月")
        case .yearRows: String(localized: "每格一个月")
        case .calendar, .monthRows: String(localized: "每格一天")
        }
    }

    private var reportMetrics: [Metric] {
        let comparison = data.comparisonLabel
        var metrics = [Metric(title: String(localized: "任务总数"), value: "\(data.total)"),
                       Metric(title: String(localized: "完成率"), value: OverviewMetricsCard.percent(data.completionRate),
                              note: data.completionRateDelta.flatMap { delta in comparison.map { "\($0) \(delta)" } }),
                       Metric(title: String(localized: "逾期"), value: "\(data.overdue)",
                              note: data.overdueDelta.flatMap { delta in comparison.map { "\($0) \(delta)" } }, negative: data.overdue > 0)]
        if data.isAllTime {
            metrics += [Metric(title: String(localized: "进行中"), value: "\(data.pending)"),
                        Metric(title: String(localized: "已放弃"), value: "\(data.abandoned)"),
                        Metric(title: String(localized: "最活跃时段"), value: data.mostActivePeriod?.title ?? "—")]
        } else {
            metrics += [Metric(title: String(localized: "活跃天数"), value: Self.days(data.activeDays)),
                        Metric(title: String(localized: "平均完成用时"), value: data.averageCompletionMinutes.map(OverviewMetricsCard.minutes) ?? "—"),
                        Metric(title: String(localized: "最活跃时段"), value: data.mostActivePeriod?.title ?? "—")]
        }
        return metrics
    }

    private var timingSection: some View {
        let total = data.timingTotal
        return section(String(localized: "完成时机")) {
            HStack(spacing: 2) {
                ForEach(Array(CompletionTiming.allCases.enumerated()), id: \.offset) { index, timing in
                    let count = data.timing[timing] ?? 0
                    if count > 0 {
                        th.series[index].frame(width: max(4, (contentWidth - 6) * CGFloat(count) / CGFloat(total)))
                    }
                }
            }
            .frame(width: contentWidth, height: 10, alignment: .leading)
            .clipShape(Capsule())
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], alignment: .leading, spacing: 6) {
                ForEach(Array(CompletionTiming.allCases.enumerated()), id: \.offset) { index, timing in
                    HStack(spacing: 6) {
                        Circle().fill(th.series[index]).frame(width: 7, height: 7)
                        Text(verbatim: timing.title).foregroundStyle(th.secondary)
                        Spacer(minLength: 4)
                        Text(verbatim: "\(data.timing[timing] ?? 0)").fontWeight(.semibold)
                    }
                    .font(th.font(11))
                }
            }
        }
    }

    private var periodsSection: some View {
        let peak = max(1, data.periods.map(\.count).max() ?? 1)
        return section(String(localized: "完成时间分布")) {
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(data.periods) { item in
                    VStack(spacing: 5) {
                        Text(verbatim: "\(item.count)").font(th.font(10, .semibold)).foregroundStyle(th.secondary)
                        RoundedRectangle(cornerRadius: style == .paper ? 2 : 6, style: .continuous)
                            .fill(item.count == 0 ? th.track : th.accent.opacity(0.35 + 0.65 * Double(item.count) / Double(peak)))
                            .frame(height: max(4, 54 * CGFloat(item.count) / CGFloat(peak)))
                        Text(verbatim: item.period.title).font(th.font(11))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

/// 完成活动：按范围长短换画法（日历格、每行一个月、每行一年，或近 12 个月的柱状图）。
struct StatsShareActivity: View {
    let data: StatsShareData
    let theme: StatsShareTheme
    let width: CGFloat
    /// 活动排版里格子更大。
    var roomy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch data.activity {
            case .months(let months): bars(months)
            case .days(let days):
                switch data.activityShape {
                case .calendar: calendar(days)
                case .monthRows: monthRows(days)
                default: yearRows(days)
                }
            }
            // 日历格里有日期，活动排版里省掉图例，留出空间。
            if data.activityShape != .monthBars, !(roomy && data.activityShape == .calendar) { legend }
        }
    }

    private func color(_ count: Int, peak: Int, future: Bool = false) -> Color {
        let level = StatsShareData.level(count, peak: peak)
        if level == 0 { return theme.track.opacity(future ? 0.45 : 1) }
        return theme.heat.opacity(0.22 + 0.78 * level)
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Spacer()
            Text("少").font(theme.font(9)).foregroundStyle(theme.secondary)
            ForEach([0, 1, 2, 3, 4], id: \.self) { step in
                RoundedRectangle(cornerRadius: 2).fill(color(step, peak: 4)).frame(width: 9, height: 9)
            }
            Text("多").font(theme.font(9)).foregroundStyle(theme.secondary)
        }
    }

    /// 日历格：每行一周（周一开始），格子里是日期。
    private func calendar(_ days: [OverviewStore.DayCount]) -> some View {
        let weeks = OverviewHeatmapCard.weeks(days)
        let peak = days.filter { $0.date <= data.today }.map(\.completed).max() ?? 0
        let gap: CGFloat = 5
        let height: CGFloat = roomy ? (weeks.count > 5 ? 22 : 26) : 22
        return VStack(spacing: gap) {
            HStack(spacing: gap) {
                ForEach(Array(AppLanguage.weekdays().enumerated()), id: \.offset) { _, name in
                    Text(verbatim: name).font(theme.font(9)).foregroundStyle(theme.secondary).frame(maxWidth: .infinity)
                }
            }
            ForEach(weeks.indices, id: \.self) { index in
                HStack(spacing: gap) {
                    ForEach(0..<7, id: \.self) { weekday in
                        if let day = weeks[index][weekday] {
                            let future = day.date > data.today
                            let level = StatsShareData.level(day.completed, peak: peak)
                            RoundedRectangle(cornerRadius: roomy ? 7 : 5, style: .continuous)
                                .fill(color(future ? 0 : day.completed, peak: peak, future: future))
                                .overlay {
                                    Text(verbatim: OverviewDates.label(day.date, "d"))
                                        .font(theme.font(roomy ? 10 : 8.5, .medium))
                                        .foregroundStyle(level >= 0.5 ? theme.onHeat : theme.secondary.opacity(future ? 0.5 : 1))
                                }
                                .frame(maxWidth: .infinity).frame(height: height)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).frame(height: height)
                        }
                    }
                }
            }
        }
    }

    /// 每行一个月、每格一天（本年等较长的范围）。
    private func monthRows(_ days: [OverviewStore.DayCount]) -> some View {
        var rows: [(month: String, cells: [OverviewStore.DayCount?])] = []
        for day in days {
            let month = String(day.date.prefix(7))
            if rows.last?.month != month { rows.append((month, Array(repeating: nil, count: 31))) }
            if let number = Int(day.date.suffix(2)), (1...31).contains(number) { rows[rows.count - 1].cells[number - 1] = day }
        }
        let peak = days.filter { $0.date <= data.today }.map(\.completed).max() ?? 0
        let label: CGFloat = 30, gap: CGFloat = roomy ? 2 : 1.5
        let cell = min(roomy ? 12 : 9, (width - label - gap * 30) / 31)
        return VStack(alignment: .leading, spacing: gap + 1) {
            ForEach(rows, id: \.month) { row in
                HStack(spacing: gap) {
                    Text(verbatim: OverviewDates.label(row.month + "-01", String(localized: "M月")))
                        .font(theme.font(8.5)).foregroundStyle(theme.secondary)
                        .frame(width: label - gap, alignment: .leading)
                    ForEach(0..<31, id: \.self) { index in
                        if let day = row.cells[index] {
                            let future = day.date > data.today
                            RoundedRectangle(cornerRadius: 2).fill(color(future ? 0 : day.completed, peak: peak, future: future))
                                .frame(width: cell, height: cell)
                        } else {
                            Color.clear.frame(width: cell, height: cell)
                        }
                    }
                }
            }
        }
    }

    /// 每行一年、每格一个月（超过 400 天的自定义范围）。
    private func yearRows(_ days: [OverviewStore.DayCount]) -> some View {
        var totals: [String: Int] = [:]
        for day in days where day.date <= data.today { totals[String(day.date.prefix(7)), default: 0] += day.completed }
        let months = Set(days.map { String($0.date.prefix(7)) })
        let years = Array(Set(days.map { String($0.date.prefix(4)) })).sorted()
        let peak = totals.values.max() ?? 0
        let label: CGFloat = 38, gap: CGFloat = 4
        let cell = min(roomy ? 20 : 16, (width - label - gap * 11) / 12)
        return VStack(alignment: .leading, spacing: gap) {
            ForEach(years, id: \.self) { year in
                HStack(spacing: gap) {
                    Text(verbatim: year).font(theme.font(9)).foregroundStyle(theme.secondary).frame(width: label - gap, alignment: .leading)
                    ForEach(1...12, id: \.self) { month in
                        let key = "\(year)-\(month < 10 ? "0" : "")\(month)"
                        if months.contains(key) {
                            RoundedRectangle(cornerRadius: 3).fill(color(totals[key] ?? 0, peak: peak)).frame(width: cell, height: cell)
                        } else {
                            Color.clear.frame(width: cell, height: cell)
                        }
                    }
                }
            }
        }
    }

    /// 近 12 个月的柱状图（全部时间）。
    private func bars(_ months: [OverviewStore.MonthCount]) -> some View {
        let peak = max(1, months.map(\.completed).max() ?? 1)
        let height: CGFloat = roomy ? 150 : 96
        return HStack(alignment: .bottom, spacing: 6) {
            ForEach(months) { month in
                VStack(spacing: 4) {
                    if roomy, month.completed > 0 {
                        Text(verbatim: "\(month.completed)").font(theme.font(8.5, .semibold)).foregroundStyle(theme.secondary)
                    }
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(month.completed == 0 ? theme.track : theme.accent.opacity(0.4 + 0.6 * Double(month.completed) / Double(peak)))
                        .frame(height: max(4, height * CGFloat(month.completed) / CGFloat(peak)))
                    Text(verbatim: OverviewDates.label(month.monthStart, String(localized: "M月")))
                        .font(theme.font(8.5)).foregroundStyle(theme.secondary).lineLimit(1).minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: height + (roomy ? 34 : 20), alignment: .bottom)
    }
}
