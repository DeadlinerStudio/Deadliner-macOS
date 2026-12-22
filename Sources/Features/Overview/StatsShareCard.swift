import AppKit
import SwiftUI

/// 任务统计分享卡片：宽 360（导出为 3 倍，1080 像素）。排版决定比例与放哪些部分，风格决定版式与字体，配色决定颜色，
/// 选项决定放哪些数字与图表。同一份内容供预览、导出与截图测试使用。
struct StatsShareCard: View {
    let data: StatsShareData
    let layout: StatsShareLayout
    let style: StatsShareStyle
    let palette: StatsSharePalette
    let options: StatsShareOptions
    /// 测试用：不固定高度，量出内容本来需要多高。
    var natural = false

    static let width: CGFloat = 360
    static let exportScale: CGFloat = 3
    /// 票据：纸条离卡片边缘的距离与纸条里的边距。
    static let slipInset: CGFloat = 14
    static let slipPadding: CGFloat = 18

    private var th: StatsShareTheme { palette.theme }
    private var padding: CGFloat { 24 }
    private var contentWidth: CGFloat {
        style == .receipt ? Self.width - 2 * (Self.slipInset + Self.slipPadding) : Self.width - 2 * padding
    }
    private var fixedHeight: CGFloat? { natural ? nil : layout.height }
    /// 英文标题较长，格子里给标题留两行。
    private var titleLines: Int { AppLanguage.isEnglish ? 2 : 1 }

    var body: some View {
        Group {
            if style == .receipt {
                stack
                    .padding(.horizontal, Self.slipPadding)
                    .padding(.vertical, Self.slipPadding + ReceiptSlip.tooth)
                    .frame(maxWidth: .infinity, maxHeight: fixedHeight == nil ? nil : .infinity, alignment: .topLeading)
                    .background {
                        ReceiptSlip().fill(th.surface)
                            .shadow(color: .black.opacity(palette == .vivid ? 0 : palette.isDark ? 0.4 : 0.12), radius: 10, y: 4)
                    }
                    .padding(Self.slipInset)
            } else {
                stack.padding(padding)
            }
        }
        .frame(width: Self.width, height: fixedHeight, alignment: .topLeading)
        .foregroundStyle(th.text)
        .background { StatsShareBackground(palette: palette) }
        .environment(\.colorScheme, palette.isDark ? .dark : .light)
    }

    private var stack: some View {
        // 各部分都按本来的高度画，多出来的空间留在页脚上面（否则可以缩小的文字会被压小）。
        VStack(alignment: .leading, spacing: 0) {
            header.fixedSize(horizontal: false, vertical: true)
            main.fixedSize(horizontal: false, vertical: true).padding(.top, blockGap)
            if hasFooter {
                Spacer(minLength: blockGap)
                footer.fixedSize(horizontal: false, vertical: true)
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    private var blockGap: CGFloat {
        switch layout {
        case .summary: style == .receipt ? 12 : 16
        case .activity: 12
        case .report: style == .receipt ? 18 : 22
        }
    }

    @ViewBuilder private var main: some View {
        switch layout {
        case .summary:
            VStack(alignment: .leading, spacing: blockGap) {
                hero
                metricsBlock
            }
        case .activity:
            VStack(alignment: .leading, spacing: blockGap) {
                inlineHero
                StatsShareActivity(data: data, style: style, theme: th, width: contentWidth, roomy: true)
                metricsBlock
            }
        case .report:
            VStack(alignment: .leading, spacing: blockGap) {
                hero
                metricsBlock
                ForEach(sections) { section in
                    switch section {
                    case .activity:
                        sectionView(StatsShareSection.activity.title, detail: activityDetail) {
                            StatsShareActivity(data: data, style: style, theme: th, width: contentWidth, roomy: false)
                        }
                    case .focusCategories: focusSection
                    case .timing: timingSection
                    case .periods: periodsSection
                    }
                }
            }
        }
    }

    // MARK: 字体与线条

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: style.design)
    }

    private var hairlineColor: Color { th.text.opacity(palette.isDark ? 0.2 : 0.14) }
    private var hairline: some View { Rectangle().fill(hairlineColor).frame(height: 0.5) }
    private func rule(_ width: CGFloat) -> some View { Rectangle().fill(th.text.opacity(0.85)).frame(height: width) }
    private var dashed: some View {
        Leader().stroke(th.secondary.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [4, 3])).frame(height: 1)
    }

    private var appIcon: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 30, height: 30)
    }

    /// 「Deadliner · 任务统计」，不显示应用名称时只有「任务统计」。
    private var masthead: String {
        options.brand ? "Deadliner · " + String(localized: "任务统计") : String(localized: "任务统计")
    }

    // MARK: 标题与页脚

    @ViewBuilder private var header: some View {
        switch style {
        case .cards:
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: data.title).font(font(layout == .summary ? 28 : 26, .bold)).lineLimit(1).minimumScaleFactor(0.6)
                    if options.span { spanText(font(12)) }
                }
                Spacer(minLength: 0)
                if options.brand { appIcon }
            }
        case .minimal:
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: data.title).font(font(layout == .summary ? 30 : 28, .light)).lineLimit(1).minimumScaleFactor(0.6)
                if options.span { spanText(font(11)) }
            }
        case .editorial:
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: masthead).font(font(9.5, .semibold)).tracking(1.4).textCase(.uppercase).lineLimit(1)
                    Spacer(minLength: 8)
                    if options.span { spanText(font(10).italic()) }
                }
                rule(1.5).padding(.top, 5)
                Text(verbatim: data.title).font(font(layout == .summary ? 30 : 27, .bold)).lineLimit(1).minimumScaleFactor(0.6).padding(.top, 8)
            }
        case .receipt:
            VStack(spacing: 6) {
                Text(verbatim: masthead).font(font(11, .bold)).tracking(1.2).textCase(.uppercase).lineLimit(1).minimumScaleFactor(0.7)
                dashed
                Text(verbatim: data.title).font(font(18, .bold)).lineLimit(1).minimumScaleFactor(0.6)
                if options.span { spanText(font(10)) }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func spanText(_ font: Font) -> some View {
        Text(verbatim: data.span).font(font).foregroundStyle(th.secondary).lineLimit(1).minimumScaleFactor(0.7)
    }

    /// 卡片、极简的页脚总有「任务统计」；杂志、票据的标题里已经有了，页脚只放生成日期。
    private var hasFooter: Bool { style == .cards || style == .minimal || options.generated }

    @ViewBuilder private var footer: some View {
        switch style {
        case .cards, .minimal:
            VStack(spacing: 8) {
                if style == .minimal { hairline }
                HStack {
                    Text(verbatim: masthead)
                    Spacer(minLength: 8)
                    if options.generated { Text(verbatim: data.generated) }
                }
                .font(font(10))
                .foregroundStyle(th.secondary)
                .lineLimit(1)
            }
        case .editorial:
            VStack(alignment: .leading, spacing: 6) {
                rule(0.75)
                Text(verbatim: data.generated).font(font(10).italic()).foregroundStyle(th.secondary)
            }
        case .receipt:
            VStack(spacing: 8) {
                dashed
                Text(verbatim: data.generated).font(font(10)).foregroundStyle(th.secondary)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: 主数字

    private var rateText: String { OverviewMetricsCard.percent(data.completionRate) }
    private var rate: Double { min(1, max(0, data.completionRate / 100)) }

    /// 完成的任务与完成率（概要、长图）。
    @ViewBuilder private var hero: some View {
        let size: CGFloat = layout == .summary ? (AppLanguage.isEnglish ? 50 : 56) : 58
        switch style {
        case .cards:
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(data.completed)").font(font(size, .bold)).foregroundStyle(th.accent)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text("完成的任务").font(font(13, .medium)).foregroundStyle(th.secondary)
                }
                Spacer(minLength: 12)
                ring(diameter: size * 1.45)
            }
        case .minimal:
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    Text(verbatim: "\(data.completed)").font(font(size + 4, .thin)).foregroundStyle(th.accent)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text("完成的任务").font(font(12)).foregroundStyle(th.secondary)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(verbatim: rateText).font(font(size * 0.45, .light))
                        Text("完成率").font(font(10)).foregroundStyle(th.secondary)
                    }
                }
                rateBar(height: 3)
            }
        case .editorial:
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "\(data.completed)").font(font(size, .bold)).foregroundStyle(th.accent)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text("完成的任务").font(font(12).italic()).foregroundStyle(th.secondary)
                }
                Rectangle().fill(th.text.opacity(0.35)).frame(width: 0.75).padding(.vertical, 6)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: rateText).font(font(size * 0.5, .bold))
                    Text("完成率").font(font(12).italic()).foregroundStyle(th.secondary)
                }
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .receipt:
            VStack(spacing: 2) {
                Text(verbatim: "\(data.completed)").font(font(size * 0.75, .bold)).lineLimit(1).minimumScaleFactor(0.5)
                Text("完成的任务").font(font(10.5)).foregroundStyle(th.secondary)
                // 勾选了「完成率」时下面的清单里已经有，不重复。
                if !Self.metrics(data, layout: layout, options: options).contains(where: { $0.item == .completionRate }) {
                    leaderRow(String(localized: "完成率"), value: rateText, size: 12).padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// 一行的完成数与完成率（活动排版，留出空间给完成活动）。
    private var inlineHero: some View {
        let number: Font = switch style {
        case .cards, .editorial: font(30, .bold)
        case .minimal: font(32, .thin)
        case .receipt: font(24, .bold)
        }
        let label: Font = style == .editorial ? font(12).italic() : font(style == .cards ? 13 : 12, style == .cards ? .medium : .regular)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "\(data.completed)").font(number).foregroundStyle(style == .receipt ? th.text : th.accent).lineLimit(1).fixedSize()
            Text("完成的任务").font(label).foregroundStyle(th.secondary).lineLimit(1).minimumScaleFactor(0.55)
            Spacer(minLength: 8)
            Text(verbatim: rateText).font(font(20, style == .minimal ? .light : .bold))
            Text("完成率").font(label).foregroundStyle(th.secondary).lineLimit(1).minimumScaleFactor(0.55)
        }
    }

    private func ring(diameter: CGFloat) -> some View {
        ZStack {
            Circle().stroke(th.track, lineWidth: 9)
            Circle().trim(from: 0, to: rate)
                .stroke(th.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(verbatim: rateText).font(font(diameter * 0.22, .bold))
                Text("完成率").font(font(10)).foregroundStyle(th.secondary).lineLimit(1).minimumScaleFactor(0.5)
            }
            .frame(maxWidth: diameter - 20)
        }
        .frame(width: diameter, height: diameter)
    }

    private func rateBar(height: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(th.track)
            Rectangle().fill(th.accent).frame(width: contentWidth * rate)
        }
        .frame(width: contentWidth, height: height)
    }

    // MARK: 数字

    /// 卡片上的一个数字。
    struct Metric: Identifiable, Equatable {
        let item: StatsShareItem
        let value: String
        /// 日期等补充说明（单日最多是哪天）。
        var note: String?
        /// 与前一时段的差，例如「+9%」。
        var delta: String?
        /// 变化是好是坏：完成率升高是好事，逾期增加是坏事。
        var deltaGood = true
        var negative = false
        var id: StatsShareItem { item }
        var title: String { item.title }
    }

    /// 勾选的数字：按固定顺序，去掉这个范围没有的，再按排版的容量截断。
    static func metrics(_ data: StatsShareData, layout: StatsShareLayout, options: StatsShareOptions) -> [Metric] {
        let picked = StatsShareItem.allCases.filter { options.items.contains($0) && $0.isAvailable(allTime: data.isAllTime) }
        let shown = layout.capacity.map { Array(picked.prefix($0)) } ?? picked
        return shown.map { metric($0, data, comparison: options.comparison) }
    }

    private static func metric(_ item: StatsShareItem, _ data: StatsShareData, comparison: Bool) -> Metric {
        let days = { (n: Int) in String(localized: "\(n) 天") }
        let items = { (n: Int) in String(localized: "\(n) 项") }
        let average = { (value: Double) in String(format: "%.1f", value) }
        switch item {
        case .total: return Metric(item: item, value: "\(data.total)")
        case .completionRate:
            let delta = comparison ? data.completionRateDelta : nil
            return Metric(item: item, value: OverviewMetricsCard.percent(data.completionRate), delta: delta, deltaGood: delta?.hasPrefix("+") ?? true)
        case .overdue:
            let delta = comparison ? data.overdueDelta : nil
            return Metric(item: item, value: "\(data.overdue)", delta: delta, deltaGood: delta?.hasPrefix("-") ?? true, negative: data.overdue > 0)
        case .pending: return Metric(item: item, value: "\(data.pending)")
        case .abandoned: return Metric(item: item, value: "\(data.abandoned)")
        case .activeDays: return Metric(item: item, value: days(data.activeDays))
        case .longestStreak: return Metric(item: item, value: days(data.longestStreak))
        case .bestDay:
            return Metric(item: item, value: data.bestDay.map { items($0.completed) } ?? "—",
                          note: data.bestDay.map { OverviewDates.label($0.date, String(localized: "M月d日")) })
        case .dailyAverage: return Metric(item: item, value: average(data.dailyAverage))
        case .averageTime: return Metric(item: item, value: data.averageCompletionMinutes.map(OverviewMetricsCard.minutes) ?? "—")
        case .busiestPeriod: return Metric(item: item, value: data.mostActivePeriod?.title ?? "—")
        case .bestMonth:
            return Metric(item: item, value: data.bestMonth.map { items($0.completed) } ?? "—",
                          // 位置窄，英文月份用缩写（Sep 2026）。
                          note: data.bestMonth.map { OverviewDates.label($0.monthStart, AppLanguage.isEnglish ? "MMM yyyy" : "yyyy年M月") })
        case .monthlyAverage: return Metric(item: item, value: average(data.monthlyAverage))
        case .ahead: return Metric(item: item, value: "\(data.timing[.ahead] ?? 0)")
        case .early: return Metric(item: item, value: "\(data.timing[.early] ?? 0)")
        case .late: return Metric(item: item, value: "\(data.timing[.late] ?? 0)")
        case .focusTime: return Metric(item: item, value: FocusTexts.compact(data.focusSeconds))
        case .focusSessions: return Metric(item: item, value: String(localized: "\(data.focusSessions) 次"))
        }
    }

    @ViewBuilder private var metricsBlock: some View {
        let metrics = Self.metrics(data, layout: layout, options: options)
        if !metrics.isEmpty {
            VStack(alignment: .trailing, spacing: 4) {
                switch style {
                case .cards: tiles(metrics)
                case .minimal: hairlineGrid(metrics)
                case .editorial:
                    if layout == .report { leaderList(metrics) } else { statBox(metrics) }
                case .receipt: leaderList(metrics)
                }
                // 差值只写「+9%」，在下面说明是和哪段时间比。
                if metrics.contains(where: { $0.delta != nil }), let label = data.comparisonLabel {
                    Text(verbatim: "± \(label)").font(font(9.5)).foregroundStyle(th.secondary)
                }
            }
        }
    }

    /// 每行 `columns` 个，最后一行用空位补齐，让格子一样宽。
    private static func rows(_ metrics: [Metric], _ columns: Int) -> [[Metric?]] {
        stride(from: 0, to: metrics.count, by: columns).map { start in
            let row: [Metric?] = Array(metrics[start..<min(start + columns, metrics.count)])
            return row + Array(repeating: nil, count: columns - row.count)
        }
    }

    private func valueLine(_ metric: Metric, size: CGFloat, weight: Font.Weight) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(verbatim: metric.value).font(font(size, weight)).foregroundStyle(metric.negative ? th.negative : th.text)
                .lineLimit(1).minimumScaleFactor(0.5)
            if let delta = metric.delta {
                Text(verbatim: delta).font(font(max(9, size * 0.48), .semibold))
                    .foregroundStyle(metric.deltaGood ? th.accent : th.negative)
                    .lineLimit(1).fixedSize()
            }
        }
    }

    /// 格子里的标题与说明都预留固定行数，所以每个格子一样高。
    private func tileText(_ metric: Metric, size: CGFloat, hasNote: Bool, italic: Bool = false, centered: Bool = false) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 2) {
            Text(verbatim: metric.title).font(italic ? font(size).italic() : font(size)).foregroundStyle(th.secondary)
                .lineLimit(titleLines, reservesSpace: true).minimumScaleFactor(0.85)
                .multilineTextAlignment(centered ? .center : .leading)
            if hasNote {
                Text(verbatim: metric.note ?? "").font(font(9.5)).foregroundStyle(th.secondary.opacity(0.85))
                    .lineLimit(1, reservesSpace: true).minimumScaleFactor(0.8)
            }
        }
    }

    /// 卡片：等高的圆角格子。
    private func tiles(_ metrics: [Metric]) -> some View {
        let hasNote = metrics.contains { $0.note != nil }
        return VStack(spacing: 8) {
            ForEach(Array(Self.rows(metrics, 3).enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, metric in
                        if let metric {
                            VStack(alignment: .leading, spacing: 3) {
                                valueLine(metric, size: 19, weight: .bold)
                                tileText(metric, size: 11, hasNote: hasNote)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(th.panel, in: RoundedRectangle(cornerRadius: style.corner, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: style.corner, style: .continuous).strokeBorder(th.panelBorder, lineWidth: 1))
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 极简：没有底色，用细线分隔。
    private func hairlineGrid(_ metrics: [Metric]) -> some View {
        let hasNote = metrics.contains { $0.note != nil }
        return VStack(spacing: 0) {
            hairline
            ForEach(Array(Self.rows(metrics, 3).enumerated()), id: \.offset) { _, row in
                HStack(spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, metric in
                        if column > 0 { Rectangle().fill(metric == nil ? .clear : hairlineColor).frame(width: 0.5) }
                        Group {
                            if let metric {
                                VStack(alignment: .leading, spacing: 3) {
                                    valueLine(metric, size: 22, weight: .light)
                                    tileText(metric, size: 10.5, hasNote: hasNote)
                                }
                            } else {
                                Color.clear.frame(height: 1)
                            }
                        }
                        .padding(.leading, column > 0 ? 12 : 0).padding(.vertical, 11)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                hairline
            }
        }
    }

    /// 杂志（概要、活动）：上下粗线、竖线分栏的数据框。
    private func statBox(_ metrics: [Metric]) -> some View {
        let hasNote = metrics.contains { $0.note != nil }
        return VStack(spacing: 0) {
            rule(1)
            HStack(spacing: 0) {
                ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                    if index > 0 { Rectangle().fill(th.text.opacity(0.3)).frame(width: 0.75).padding(.vertical, 8) }
                    VStack(spacing: 2) {
                        valueLine(metric, size: 22, weight: .bold)
                        tileText(metric, size: 11, hasNote: hasNote, italic: true, centered: true)
                    }
                    .padding(.vertical, 7).padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            rule(1)
        }
    }

    /// 杂志长图、票据：「标题 …… 数字」一行一项。
    private func leaderList(_ metrics: [Metric]) -> some View {
        VStack(spacing: style == .receipt ? 6 : 0) {
            ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                if style == .editorial, index > 0 { hairline }
                leaderRow(metric.title, note: metric.note, value: metric.value, delta: metric.delta, deltaGood: metric.deltaGood,
                          negative: metric.negative, size: style == .receipt ? 11.5 : 13)
                    .padding(.vertical, style == .editorial ? 7 : 0)
            }
        }
    }

    private func leaderRow(_ title: String, note: String? = nil, value: String, delta: String? = nil, deltaGood: Bool = true,
                           negative: Bool = false, size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(verbatim: title).font(font(size)).lineLimit(1).layoutPriority(1)
            if let note {
                Text(verbatim: note).font(style == .editorial ? font(size - 2).italic() : font(size - 2))
                    .foregroundStyle(th.secondary).lineLimit(1)
            }
            Leader().stroke(th.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [0, 3.5]))
                .frame(minWidth: 10).frame(height: 1.2)
            Text(verbatim: value).font(font(size + (style == .editorial ? 2 : 0.5), .bold))
                .foregroundStyle(negative ? th.negative : th.text).lineLimit(1).layoutPriority(1)
            if let delta {
                Text(verbatim: delta).font(font(size - 2.5, .semibold)).foregroundStyle(deltaGood ? th.accent : th.negative).fixedSize()
            }
        }
    }

    // MARK: 长图的图表

    private var sections: [StatsShareSection] {
        StatsShareSection.allCases.filter { section in
            guard options.sections.contains(section), section.isAvailable(allTime: data.isAllTime) else { return false }
            switch section {
            case .activity: return true
            case .focusCategories: return !data.focusSlices.isEmpty
            case .timing: return data.timingTotal > 0
            case .periods: return data.periods.contains { $0.count > 0 }
            }
        }
    }

    private var activityDetail: String? {
        if style == .receipt {
            if data.activityShape == .monthBars { return String(localized: "近 12 个月") }
            return StatsShareActivity.weekly(data) ? String(localized: "每条一周") : String(localized: "每条一天")
        }
        switch data.activityShape {
        case .monthBars: return String(localized: "近 12 个月")
        case .yearRows: return String(localized: "每格一个月")
        case .calendar, .monthRows: return String(localized: "每格一天")
        }
    }

    private func sectionView<Content: View>(_ title: String, detail: String? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch style {
            case .cards: EmptyView()
            case .minimal: hairline
            case .editorial: rule(1)
            case .receipt: dashed
            }
            HStack(alignment: .firstTextBaseline) {
                switch style {
                case .cards: Text(verbatim: title).font(font(13, .semibold))
                case .minimal: Text(verbatim: title).font(font(11, .medium)).foregroundStyle(th.secondary).tracking(0.6)
                case .editorial: Text(verbatim: title).font(font(15, .bold).italic())
                case .receipt: Text(verbatim: title).font(font(11, .bold)).tracking(0.8).textCase(.uppercase)
                }
                Spacer(minLength: 8)
                if let detail {
                    Text(verbatim: detail).font(style == .editorial ? font(10).italic() : font(10)).foregroundStyle(th.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            content()
        }
    }

    private func swatch(_ color: Color) -> some View {
        Group {
            switch style {
            case .minimal, .cards: Circle().fill(color)
            case .editorial, .receipt: Rectangle().fill(color)
            }
        }
        .frame(width: 8, height: 8)
    }

    /// 专注分类的颜色：依次取配色里的 11 种，「其他」用次要文字色。
    private func sliceColors(_ slices: [StatsShareData.FocusSlice]) -> [Color] {
        slices.enumerated().map { index, slice in slice.isOther ? th.secondary.opacity(0.45) : th.chart[index % th.chart.count] }
    }

    /// 专注分类：环形图（杂志为饼图）与图例。6 类以内图例在右边；更多时环形图在上、图例分两栏；票据的等宽字体放不下两栏，用一栏。
    private var focusSection: some View {
        let slices = data.focusSlices
        let colors = sliceColors(slices)
        let total = max(1, slices.reduce(0) { $0 + $1.seconds })
        let detail = String(localized: "专注 \(FocusTexts.compact(data.focusSeconds)) · \(data.focusSessions) 次")
        let many = slices.count > 6
        return sectionView(StatsShareSection.focusCategories.title, detail: detail) {
            if many {
                VStack(spacing: 16) {
                    donut(slices, colors: colors, total: total, size: 150).frame(maxWidth: .infinity)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: style == .receipt ? 1 : 2), alignment: .leading, spacing: 7) {
                        ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                            legendRow(slice, color: colors[index], total: total, compact: style != .receipt)
                        }
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 18) {
                    donut(slices, colors: colors, total: total, size: 112)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                            legendRow(slice, color: colors[index], total: total, compact: false)
                        }
                    }
                }
            }
        }
    }

    private func donut(_ slices: [StatsShareData.FocusSlice], colors: [Color], total: Int, size: CGFloat) -> some View {
        StatsShareDonut(slices: slices, colors: colors, inner: donutInner, separator: th.surface, gap: style == .editorial ? 0 : 0.005)
            .overlay {
                if donutInner > 0.5 {
                    VStack(spacing: 0) {
                        Text(verbatim: FocusTexts.compact(total))
                            .font(font(size * (style == .minimal ? 0.15 : 0.14), style == .minimal ? .light : .bold))
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Text("专注").font(font(9.5)).foregroundStyle(th.secondary)
                    }
                    .frame(maxWidth: size * donutInner - 12)
                }
            }
            .frame(width: size, height: size)
    }

    private func legendRow(_ slice: StatsShareData.FocusSlice, color: Color, total: Int, compact: Bool) -> some View {
        let share = Double(slice.seconds) / Double(total) * 100
        let percent = share > 0 && share < 0.5 ? "<1%" : "\(Int(share.rounded()))%"
        return HStack(spacing: compact ? 5 : 6) {
            swatch(color)
            Text(verbatim: slice.title).lineLimit(1).minimumScaleFactor(compact ? 0.6 : 0.8)
            Spacer(minLength: 4)
            Text(verbatim: FocusTexts.compact(slice.seconds)).fontWeight(.semibold).fixedSize()
            Text(verbatim: percent).foregroundStyle(th.secondary).frame(width: compact ? 28 : 32, alignment: .trailing)
        }
        .font(font(compact ? 10.5 : 11))
    }

    private var donutInner: CGFloat {
        switch style {
        case .cards: 0.62
        case .minimal: 0.86
        case .editorial: 0
        case .receipt: 0.7
        }
    }

    private var timingSection: some View {
        let total = data.timingTotal
        let parts = CompletionTiming.allCases.enumerated().map { (color: th.series[$0.offset], count: data.timing[$0.element] ?? 0) }
        let percent = { (count: Int) in "\(Int((Double(count) / Double(max(1, total)) * 100).rounded()))%" }
        return sectionView(String(localized: "完成时机")) {
            stackedBar(parts, total: total)
            if style == .receipt {
                VStack(spacing: 5) {
                    ForEach(Array(CompletionTiming.allCases.enumerated()), id: \.offset) { _, timing in
                        let count = data.timing[timing] ?? 0
                        leaderRow(timing.title, value: "\(count)  \(percent(count))", size: 11)
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], alignment: .leading, spacing: 6) {
                    ForEach(Array(CompletionTiming.allCases.enumerated()), id: \.offset) { index, timing in
                        let count = data.timing[timing] ?? 0
                        HStack(spacing: 6) {
                            swatch(th.series[index])
                            Text(verbatim: timing.title).foregroundStyle(th.secondary).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            Text(verbatim: "\(count)").fontWeight(.semibold)
                            Text(verbatim: percent(count)).foregroundStyle(th.secondary)
                        }
                        .font(font(11))
                    }
                }
            }
        }
    }

    private func stackedBar(_ parts: [(color: Color, count: Int)], total: Int) -> some View {
        let height: CGFloat = style == .minimal ? 5 : 10
        let shown = parts.filter { $0.count > 0 }
        let gaps = CGFloat(max(0, shown.count - 1)) * 2
        return HStack(spacing: 2) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, part in
                part.color.frame(width: max(3, (contentWidth - gaps) * CGFloat(part.count) / CGFloat(max(1, total))))
            }
        }
        .frame(width: contentWidth, height: height, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: style == .cards ? height / 2 : min(style.corner, 1.5)))
    }

    private var periodsSection: some View {
        let peak = max(1, data.periods.map(\.count).max() ?? 1)
        return sectionView(String(localized: "完成时间分布")) {
            if style == .receipt {
                // 票据：横向的条。
                VStack(spacing: 5) {
                    ForEach(data.periods) { item in
                        HStack(spacing: 8) {
                            Text(verbatim: item.period.title).frame(width: 52, alignment: .leading).lineLimit(1).minimumScaleFactor(0.7)
                            Rectangle().fill(item.count == 0 ? th.track : th.text.opacity(0.85))
                                .frame(width: max(2, (contentWidth - 96) * CGFloat(item.count) / CGFloat(peak)), height: 8)
                            Spacer(minLength: 0)
                            Text(verbatim: "\(item.count)").fontWeight(.bold)
                        }
                        .font(font(11))
                    }
                }
            } else {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(data.periods) { item in
                        VStack(spacing: 5) {
                            Text(verbatim: "\(item.count)").font(font(10, .semibold)).foregroundStyle(th.secondary)
                            RoundedRectangle(cornerRadius: style == .cards ? 6 : min(style.corner, 1.5), style: .continuous)
                                .fill(item.count == 0 ? th.track : th.accent.opacity(0.35 + 0.65 * Double(item.count) / Double(peak)))
                                .frame(width: style == .minimal ? 22 : nil, height: max(4, 54 * CGFloat(item.count) / CGFloat(peak)))
                                .frame(maxWidth: .infinity)
                            Text(verbatim: item.period.title).font(font(11)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

// MARK: - 图形

/// 横线（虚线、点线引导线用）。
private struct Leader: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// 票据的纸条：上下是锯齿边。
struct ReceiptSlip: Shape {
    static let tooth: CGFloat = 5

    func path(in rect: CGRect) -> Path {
        let tooth = Self.tooth
        let count = max(1, Int((rect.width / (tooth * 2.4)).rounded()))
        let step = rect.width / CGFloat(count)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + tooth))
        for index in 0..<count {
            let x = rect.minX + CGFloat(index) * step
            path.addLine(to: CGPoint(x: x + step / 2, y: rect.minY))
            path.addLine(to: CGPoint(x: x + step, y: rect.minY + tooth))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - tooth))
        for index in 0..<count {
            let x = rect.maxX - CGFloat(index) * step
            path.addLine(to: CGPoint(x: x - step / 2, y: rect.maxY))
            path.addLine(to: CGPoint(x: x - step, y: rect.maxY - tooth))
        }
        path.closeSubpath()
        return path
    }
}

/// 环形或饼图的一块：`start`、`end` 为 0～1，从 12 点钟方向顺时针；`inner` 为内圈半径的比例（0 为饼图）。
struct StatsShareSliceShape: Shape {
    let start: Double
    let end: Double
    let inner: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        guard end > start else { return path }
        if end - start >= 0.9999 {
            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            if inner > 0 {
                let r = radius * inner
                path.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
            return path
        }
        let from = Angle.degrees(start * 360 - 90), to = Angle.degrees(end * 360 - 90)
        if inner > 0 {
            path.addArc(center: center, radius: radius, startAngle: from, endAngle: to, clockwise: false)
            path.addArc(center: center, radius: radius * inner, startAngle: to, endAngle: from, clockwise: true)
        } else {
            path.move(to: center)
            path.addArc(center: center, radius: radius, startAngle: from, endAngle: to, clockwise: false)
        }
        path.closeSubpath()
        return path
    }
}

/// 专注分类的环形图：按时长从多到少，每块一种颜色。
struct StatsShareDonut: View {
    let slices: [StatsShareData.FocusSlice]
    let colors: [Color]
    let inner: CGFloat
    /// 饼图块之间的分隔线颜色。
    let separator: Color
    /// 环形图块之间的空隙（占整圈的比例）。
    let gap: Double

    /// 每块的起止（0～1）。
    static func ranges(_ slices: [StatsShareData.FocusSlice]) -> [(start: Double, end: Double)] {
        let total = Double(slices.reduce(0) { $0 + $1.seconds })
        guard total > 0 else { return [] }
        var start = 0.0
        return slices.map { slice in
            let end = start + Double(slice.seconds) / total
            defer { start = end }
            return (start, end)
        }
    }

    var body: some View {
        let ranges = Self.ranges(slices)
        let gap = slices.count > 1 ? self.gap : 0
        ZStack {
            ForEach(Array(ranges.enumerated()), id: \.offset) { index, range in
                let shape = StatsShareSliceShape(start: range.start + gap / 2, end: max(range.start + gap / 2, range.end - gap / 2), inner: inner)
                shape.fill(colors[index % max(1, colors.count)], style: FillStyle(eoFill: true))
                    .overlay {
                        if inner == 0, slices.count > 1 { shape.stroke(separator, lineWidth: 1.5) }
                    }
            }
        }
    }
}

// MARK: - 完成活动

/// 完成活动：按范围长短换画法（日历格、每行一个月、每行一年，或近 12 个月的柱状图）；票据风格画成条码样的竖条。
struct StatsShareActivity: View {
    let data: StatsShareData
    let style: StatsShareStyle
    let theme: StatsShareTheme
    let width: CGFloat
    /// 活动排版里格子更大。
    var roomy = false

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: style.design) }

    /// 票据风格超过 200 天时按周合计。
    static func weekly(_ data: StatsShareData) -> Bool {
        guard case .days(let days) = data.activity else { return false }
        return days.count > 200
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if style == .receipt {
                switch data.activity {
                case .months(let months):
                    barcode(months.map { (count: $0.completed, future: false) },
                            labels: months.map { OverviewDates.label($0.monthStart, String(localized: "M月")) })
                case .days(let days): barcode(dayBars(days), labels: nil, first: days.first?.date, last: days.last?.date)
                }
            } else {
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
    }

    private var cell: AnyShape {
        switch style {
        case .minimal: AnyShape(Circle())
        case .editorial: AnyShape(Rectangle())
        default: AnyShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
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
            Text("少").font(font(9)).foregroundStyle(theme.secondary)
            ForEach([0, 1, 2, 3, 4], id: \.self) { step in
                cell.fill(color(step, peak: 4)).frame(width: 9, height: 9)
            }
            Text("多").font(font(9)).foregroundStyle(theme.secondary)
        }
    }

    /// 日历格：每行一周（周一开始），格子里是日期。
    private func calendar(_ days: [OverviewStore.DayCount]) -> some View {
        let weeks = OverviewHeatmapCard.weeks(days)
        let peak = days.filter { $0.date <= data.today }.map(\.completed).max() ?? 0
        let gap: CGFloat = 5
        let height: CGFloat = roomy ? (weeks.count > 5 ? 19 : 24) : 22
        let shape: AnyShape = switch style {
        case .minimal: AnyShape(Circle())
        case .editorial: AnyShape(Rectangle())
        default: AnyShape(RoundedRectangle(cornerRadius: roomy ? 7 : 5, style: .continuous))
        }
        return VStack(spacing: gap) {
            HStack(spacing: gap) {
                ForEach(Array(AppLanguage.weekdays().enumerated()), id: \.offset) { _, name in
                    Text(verbatim: name).font(font(9)).foregroundStyle(theme.secondary).frame(maxWidth: .infinity)
                }
            }
            ForEach(weeks.indices, id: \.self) { index in
                HStack(spacing: gap) {
                    ForEach(0..<7, id: \.self) { weekday in
                        if let day = weeks[index][weekday] {
                            let future = day.date > data.today
                            let level = StatsShareData.level(day.completed, peak: peak)
                            shape
                                .fill(color(future ? 0 : day.completed, peak: peak, future: future))
                                .overlay {
                                    Text(verbatim: OverviewDates.label(day.date, "d"))
                                        .font(font(roomy ? 10 : 8.5, .medium))
                                        .foregroundStyle(level >= 0.5 && !future ? theme.onHeat : theme.secondary.opacity(future ? 0.5 : 1))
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
        let size = min(roomy ? 12 : 9, (width - label - gap * 30) / 31)
        return VStack(alignment: .leading, spacing: gap + 1) {
            ForEach(rows, id: \.month) { row in
                HStack(spacing: gap) {
                    // 行高跟格子走，月份文字比格子略高也不撑开。
                    Text(verbatim: OverviewDates.label(row.month + "-01", String(localized: "M月")))
                        .font(font(8)).foregroundStyle(theme.secondary)
                        .frame(width: label - gap, height: size, alignment: .leading)
                    ForEach(0..<31, id: \.self) { index in
                        if let day = row.cells[index] {
                            let future = day.date > data.today
                            cell.fill(color(future ? 0 : day.completed, peak: peak, future: future)).frame(width: size, height: size)
                        } else {
                            Color.clear.frame(width: size, height: size)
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
        let size = min(roomy ? 20 : 16, (width - label - gap * 11) / 12)
        return VStack(alignment: .leading, spacing: gap) {
            ForEach(years, id: \.self) { year in
                HStack(spacing: gap) {
                    Text(verbatim: year).font(font(9)).foregroundStyle(theme.secondary).frame(width: label - gap, alignment: .leading)
                    ForEach(1...12, id: \.self) { month in
                        let key = "\(year)-\(month < 10 ? "0" : "")\(month)"
                        if months.contains(key) {
                            cell.fill(color(totals[key] ?? 0, peak: peak)).frame(width: size, height: size)
                        } else {
                            Color.clear.frame(width: size, height: size)
                        }
                    }
                }
            }
        }
    }

    /// 近 12 个月的柱状图（全部时间）。
    private func bars(_ months: [OverviewStore.MonthCount]) -> some View {
        let peak = max(1, months.map(\.completed).max() ?? 1)
        let height: CGFloat = roomy ? 136 : 96
        let radius: CGFloat = switch style {
        case .cards: 4
        case .minimal: 1
        default: 0
        }
        return HStack(alignment: .bottom, spacing: style == .minimal ? 10 : 6) {
            ForEach(months) { month in
                VStack(spacing: 4) {
                    if roomy, month.completed > 0 {
                        Text(verbatim: "\(month.completed)").font(font(8.5, .semibold)).foregroundStyle(theme.secondary)
                    }
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(month.completed == 0 ? theme.track : theme.accent.opacity(0.4 + 0.6 * Double(month.completed) / Double(peak)))
                        .frame(height: max(4, height * CGFloat(month.completed) / CGFloat(peak)))
                    Text(verbatim: OverviewDates.label(month.monthStart, String(localized: "M月")))
                        .font(font(8.5)).foregroundStyle(theme.secondary).lineLimit(1).minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: height + (roomy ? 34 : 20), alignment: .bottom)
    }

    /// 票据：每天（超过 200 天每周）一条竖线，高度按完成数。未来的日子画成短灰线。
    private func dayBars(_ days: [OverviewStore.DayCount]) -> [(count: Int, future: Bool)] {
        let items = days.map { (count: $0.completed, future: $0.date > data.today) }
        guard Self.weekly(data) else { return items }
        return stride(from: 0, to: items.count, by: 7).map { start in
            let week = items[start..<min(start + 7, items.count)]
            return (week.reduce(0) { $0 + ($1.future ? 0 : $1.count) }, week.allSatisfy(\.future))
        }
    }

    private func barcode(_ items: [(count: Int, future: Bool)], labels: [String]?, first: String? = nil, last: String? = nil) -> some View {
        let peak = max(1, items.filter { !$0.future }.map(\.count).max() ?? 1)
        let height: CGFloat = roomy ? 120 : 64
        let gap: CGFloat = items.count > 90 ? 1 : 2
        let bar = max(1, (width - gap * CGFloat(max(0, items.count - 1))) / CGFloat(max(1, items.count)))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Rectangle()
                        .fill(item.future || item.count == 0 ? theme.secondary.opacity(0.35) : theme.text)
                        .frame(width: bar, height: item.count == 0 ? 2 : max(3, height * CGFloat(item.count) / CGFloat(peak)))
                }
            }
            .frame(width: width, height: height, alignment: .bottomLeading)
            if let labels {
                HStack(spacing: gap) {
                    ForEach(Array(labels.enumerated()), id: \.offset) { _, label in
                        Text(verbatim: label).font(font(8)).foregroundStyle(theme.secondary)
                            .lineLimit(1).minimumScaleFactor(0.5).frame(width: bar)
                    }
                }
            } else if let first, let last {
                HStack {
                    Text(verbatim: OverviewDates.label(first, String(localized: "M月d日")))
                    Spacer()
                    Text(verbatim: OverviewDates.label(last, String(localized: "M月d日")))
                }
                .font(font(9)).foregroundStyle(theme.secondary)
            }
        }
    }
}
