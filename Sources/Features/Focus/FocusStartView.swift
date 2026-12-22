import AppKit
import SwiftUI

/// 计时窗里的目标选择：任务或习惯（可搜索），再选倒计时或正计时，然后开始。
struct FocusStartView: View {
    let timer: FocusTimerStore
    let store: FocusStore
    let choice: FocusTimerStore.StartChoice
    @AppStorage(FocusTimerWindow.countdownKey) private var countdown = true
    @AppStorage(FocusTimerWindow.minutesKey) private var minutes = 25
    @State private var showsHabits: Bool
    @State private var query = ""
    /// 可以开始专注的任务和习惯；还没有读完时为 nil。
    @State private var targets: [FocusStore.StartTarget]?
    @State private var selection: FocusStore.Target?
    @State private var selectionLost = false
    @FocusState private var searching: Bool
    @Environment(\.palette) private var t

    init(timer: FocusTimerStore, store: FocusStore, choice: FocusTimerStore.StartChoice) {
        self.timer = timer
        self.store = store
        self.choice = choice
        _showsHabits = State(initialValue: choice.target?.isHabit ?? false)
        _selection = State(initialValue: choice.target)
    }

    /// 当前这一栏里符合搜索的目标，顺序与 Core 相同。
    static func visible(_ targets: [FocusStore.StartTarget], habits: Bool, query: String) -> [FocusStore.StartTarget] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return targets.filter { $0.id.isHabit == habits && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
    }

    private var visible: [FocusStore.StartTarget] {
        Self.visible(targets ?? [], habits: showsHabits, query: query)
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("专注的目标", selection: $showsHabits) {
                Text("任务").tag(false)
                Text("习惯").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(showsHabits ? "搜索习惯" : "搜索任务", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .help("清除搜索")
                        .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(t.fieldBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            list
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(t.fieldBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Picker("计时方式", selection: $countdown) {
                Text("倒计时").tag(true)
                Text("正计时").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if countdown { FocusDurationChooser(minutes: $minutes) }

            if let message = timer.errorMessage ?? (selectionLost ? String(localized: "刚才选的目标已不能开始专注，请重新选择") : nil) {
                Text(message).font(.caption).foregroundStyle(t.error).multilineTextAlignment(.center)
            }
            HStack {
                Button("取消") { timer.cancelChoice() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("开始专注", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil || timer.isBusy || !timer.isLoaded)
            }
            .controlSize(.large)
        }
        .onAppear { searching = true }
        .task(id: store.version) {
            if let latest = await store.startTargets(), !_Concurrency.Task.isCancelled { targets = latest }
        }
        .onChange(of: choice) {
            showsHabits = choice.target?.isHabit ?? showsHabits
            selection = choice.target
            query = ""
            selectionLost = false
        }
        .onChange(of: showsHabits) { if selection?.isHabit != showsHabits { selection = nil } }
        .onChange(of: query) { selectFirstMatch() }
        .onChange(of: selection) { if selection != nil { selectionLost = false } }
        .onChange(of: targets) { old, targets in
            // 选好之后任务在别处被完成、删除。
            if let selection, let targets, !targets.contains(where: { $0.id == selection }) {
                self.selection = nil
                selectionLost = true
            } else if old == nil {
                selectFirstMatch()
            }
        }
    }

    /// 搜索时自动选中第一个结果，回车就能开始。列表还没读完时输入的，读完再选。
    private func selectFirstMatch() {
        guard targets != nil, !query.isEmpty, !visible.contains(where: { $0.id == selection }) else { return }
        selection = visible.first?.id
    }

    @ViewBuilder
    private var list: some View {
        if let error = store.loadError {
            VStack(spacing: 8) {
                Text("读取失败：\(error)").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重试", action: store.retry)
            }
            .padding(12)
        } else if targets == nil {
            ProgressView().controlSize(.small)
        } else if visible.isEmpty {
            Text(emptyText).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(12)
        } else {
            ScrollViewReader { proxy in
                List(visible, selection: $selection) { target in
                    Label {
                        Text(target.title.isEmpty ? String(localized: "（未命名）") : target.title).lineLimit(1).truncationMode(.tail)
                    } icon: {
                        Image(systemName: target.id.isHabit ? "leaf" : "checklist")
                    }
                    .help(target.title)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // 双击直接开始。
                .contextMenu(forSelectionType: FocusStore.Target.self) { _ in } primaryAction: { targets in
                    selection = targets.first ?? selection
                    start()
                }
                .onAppear { scroll(proxy) }
                .onChange(of: selection) { scroll(proxy) }
            }
        }
    }

    private var emptyText: LocalizedStringKey {
        if !query.isEmpty { return showsHabits ? "没有找到匹配的习惯" : "没有找到匹配的任务" }
        return showsHabits ? "没有进行中的习惯" : "没有进行中的任务"
    }

    private func scroll(_ proxy: ScrollViewProxy) { if let selection { proxy.scrollTo(selection) } }

    /// 在搜索框里用上下键换选中的目标；输入法正在选词时不拦截。
    private func move(_ offset: Int) -> KeyPress.Result {
        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
        let items = visible
        guard !items.isEmpty else { return .ignored }
        let current = items.firstIndex { $0.id == selection }
        selection = items[current.map { min(items.count - 1, max(0, $0 + offset)) } ?? 0].id
        return .handled
    }

    private func start() {
        guard let selection, !timer.isBusy else { return }
        timer.start(selection, minutes: countdown ? minutes : nil)
    }
}

/// 专注页的「开始专注」：打开计时窗选择目标；已有计时在进行时打开计时窗。
struct FocusStartButton: View {
    let timer: FocusTimerStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(timer.hasRunning ? "打开计时窗" : "开始专注", systemImage: "timer") {
            timer.chooseStart()
            openWindow(id: FocusTimerWindow.id)
        }
        .labelStyle(.titleAndIcon)
        .help(timer.hasRunning ? "打开计时窗" : "选择任务或习惯，开始专注")
    }
}

/// 任务和习惯卡片菜单里的「开始专注」：选时长直接开始，或到计时窗里设其他时长；已有计时在进行时改为打开计时窗。
struct FocusStartMenu: View {
    let target: FocusStore.Target
    @Environment(\.focusTimer) private var timer
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let timer {
            if timer.hasRunning {
                Button("打开计时窗", systemImage: "timer") { openWindow(id: FocusTimerWindow.id) }
            } else {
                Menu("开始专注", systemImage: "timer") {
                    ForEach(FocusDurationChooser.presets, id: \.self) { value in
                        Button("\(value) 分钟") { start(timer, minutes: value) }
                    }
                    Button("正计时") { start(timer, minutes: nil) }
                    Divider()
                    Button("其他时长…") {
                        timer.chooseStart(target)
                        openWindow(id: FocusTimerWindow.id)
                    }
                }
            }
        }
    }

    private func start(_ timer: FocusTimerStore, minutes: Int?) {
        timer.start(target, minutes: minutes)
        openWindow(id: FocusTimerWindow.id)
    }
}
