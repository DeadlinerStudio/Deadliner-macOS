import AppKit
import SwiftUI

/// 任务 / 习惯编辑器中的「专注」：选择倒计时或正计时并开始，显示今天与累计的专注，以及最近几条记录。
/// 开始后打开计时窗；同一时间只能有一个专注（与手机相同）。
struct FocusStartSection: View {
    let targetId: String
    let isHabit: Bool
    /// 所在窗口用 `focusSheets` 弹出记录详情时传入；为 nil 时不列最近记录。
    var route: Binding<FocusRoute?>? = nil
    /// 点「开始专注」后执行，由它调用 `start` 开始计时，前后可以保存修改、关闭窗口。
    /// 为 nil 时直接开始，再按设置「开始专注后关闭编辑窗口」决定是否关闭所在窗口。
    var onStart: ((_ start: () -> Void) -> Void)? = nil
    @Environment(\.focusTimer) private var timer
    @Environment(\.openWindow) private var openWindow
    @AppStorage(FocusTimerWindow.countdownKey) private var countdown = true
    @AppStorage(FocusTimerWindow.minutesKey) private var minutes = 25
    @AppStorage(FocusTimerWindow.closeEditorKey) private var closeEditor = false
    @Environment(\.dismiss) private var dismiss
    private var target: FocusStore.Target { .init(id: targetId, isHabit: isHabit) }

    var body: some View {
        if let timer {
            Section {
                if let running = timer.running {
                    if running.targetId == targetId {
                        HStack {
                            Label(running.isRunning ? "专注中" : "已暂停", systemImage: running.isRunning ? "timer" : "pause.circle")
                            Spacer()
                            Text(FocusTimerStore.clock(running.displaySeconds)).monospacedDigit()
                            Button("打开计时窗") { openWindow(id: FocusTimerWindow.id) }
                        }
                    } else {
                        HStack {
                            Text("正在专注「\(running.title)」，结束后才能开始新的专注")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("查看") { openWindow(id: FocusTimerWindow.id) }
                        }
                    }
                } else {
                    Picker("计时方式", selection: $countdown) {
                        Text("倒计时").tag(true)
                        Text("正计时").tag(false)
                    }
                    .pickerStyle(.segmented)
                    if countdown {
                        FocusDurationChooser(minutes: $minutes)
                    }
                    Button("开始专注") {
                        let start = {
                            timer.start(target, minutes: countdown ? minutes : nil)
                            openWindow(id: FocusTimerWindow.id)
                        }
                        if let onStart { onStart(start) } else {
                            start()
                            if closeEditor { dismiss() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(timer.isBusy)
                }
                if let message = timer.errorMessage, timer.errorTarget == target, timer.running == nil {
                    Text(message).foregroundStyle(.red)
                }
                FocusTargetRows(target: target, route: route)
            } header: {
                Text("专注")
            } footer: {
                Text("专注记录会同步到手机；正在进行的计时只在这台 Mac 上。")
            }
        }
    }
}

/// 倒计时时长：常用时长 + 自定义分钟数。
struct FocusDurationChooser: View {
    static let presets = [15, 25, 45, 60]
    @Binding var minutes: Int
    @Environment(\.palette) private var t

    var body: some View {
        // 计时窗较窄，放不下一行时时长和加减分成两行。
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                chips
                Spacer()
                stepper
            }
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 6) { chips }.frame(maxWidth: .infinity)
                stepper
            }
        }
    }

    private var chips: some View {
        ForEach(Self.presets, id: \.self) { value in
            Button("\(value) 分钟") { minutes = value }
                .buttonStyle(.plain)
                .font(.callout.weight(minutes == value ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(minutes == value ? t.primary.opacity(0.18) : t.fieldBg, in: Capsule())
                .foregroundStyle(minutes == value ? t.primary : t.onSurface)
                .fixedSize()
        }
    }

    private var stepper: some View {
        // 标签单独写：在表单里 Stepper 会把标签和按钮撑到两端，一行就放不下了。
        HStack(spacing: 8) {
            Text("\(minutes) 分钟").monospacedDigit().fixedSize().accessibilityHidden(true)
            Stepper("\(minutes) 分钟", value: $minutes, in: 1...180).labelsHidden()  // Core 允许 1～180 分钟
        }
    }
}

/// 计时窗：可以置顶的小窗口，切到其他应用也看得到。关闭窗口不会结束计时。
enum FocusTimerWindow {
    static let id = "focus-timer"
    static let countdownKey = "focus.countdown"
    static let minutesKey = "focus.minutes"
    static let pinnedKey = "focus.pinned"
    /// 开始专注后关闭任务 / 习惯编辑窗口（未保存的修改不会保存）。
    static let closeEditorKey = "focus.closeEditorOnStart"
}

struct FocusTimerWindowView: View {
    let timer: FocusTimerStore
    let store: FocusStore
    @AppStorage(FocusTimerWindow.pinnedKey) private var pinned = true
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.palette) private var t

    var body: some View {
        VStack(spacing: 0) {
            if let running = timer.running {
                FocusRunningView(timer: timer, running: running)
            } else if let choice = timer.choice {
                FocusStartView(timer: timer, store: store, choice: choice)
            } else if let result = timer.result {
                FocusResultView(timer: timer, result: result) {
                    timer.dismissResult()
                    dismissWindow(id: FocusTimerWindow.id)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "timer").font(.system(size: 34)).foregroundStyle(t.primary)
                    Text("没有进行中的专注").font(.headline)
                    Text("今天已专注 \(FocusTexts.duration(store.today.totalSeconds))").font(.caption).foregroundStyle(.secondary)
                    if let message = timer.errorMessage {
                        Text(message).font(.caption).foregroundStyle(t.error).multilineTextAlignment(.center)
                    }
                    Button("开始专注") { timer.chooseStart() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!timer.isLoaded)
                        .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
        .frame(width: 320, height: timer.choice != nil && !timer.hasRunning ? 500 : 380)
        .background(WindowLevelSetter(floating: pinned))
        // 关闭窗口等于取消选择；下次打开不停在选到一半的界面。
        .onDisappear { timer.cancelChoice() }
        .toolbar {
            ToolbarItem {
                Toggle(isOn: $pinned) { Label("置顶", systemImage: pinned ? "pin.fill" : "pin") }
                    .help(pinned ? "取消置顶" : "置顶计时窗")
            }
        }
        .navigationTitle("专注")
    }
}

/// 进度环里的时间。10 小时以内是原字号，再长就缩小字号，始终保持一行。
struct FocusRingClock: View {
    let seconds: Int

    var body: some View {
        Text(FocusTimerStore.clock(seconds))
            .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: 152)
    }
}

/// 计时中：时间、进度环与操作。
struct FocusRunningView: View {
    let timer: FocusTimerStore
    let running: FocusTimerStore.Running
    @State private var confirmDiscard = false
    @Environment(\.palette) private var t

    var body: some View {
        VStack(spacing: 14) {
            Label(running.title, systemImage: running.isHabit ? "leaf" : "checklist")
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            ZStack {
                Circle().stroke(t.primary.opacity(0.12), lineWidth: 10)
                if let progress = running.progress {
                    Circle()
                        .trim(from: 0, to: 1 - progress)
                        .stroke(t.primary, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 1), value: progress)
                }
                VStack(spacing: 2) {
                    FocusRingClock(seconds: running.displaySeconds)
                    Text(running.isRunning ? (running.isCountdown ? "剩余" : "已专注") : "已暂停")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 170, height: 170)

            if let warning = timer.warning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if let message = timer.errorMessage {
                Text(message).font(.caption).foregroundStyle(t.error)
            }

            HStack(spacing: 10) {
                if running.canResume {
                    Button("继续") { timer.resume() }.keyboardShortcut(.space, modifiers: [])
                } else {
                    Button("暂停") { timer.pause() }.disabled(!running.canPause).keyboardShortcut(.space, modifiers: [])
                }
                FocusEndButton(timer: timer, running: running) { ProminentCapsuleLabel(title: "结束") }
                    .buttonStyle(.plain)
                    .fixedSize()
                Menu {
                    Button("放弃这次专注", role: .destructive) { confirmDiscard = true }
                } label: { Image(systemName: "ellipsis") }
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .controlSize(.large)
            .disabled(timer.isBusy)

            if let habit = running.habit, running.isHabit {
                HStack(spacing: 8) {
                    if habit.isQuantity {
                        HabitAmountField(timer: timer, unit: habit.unit)
                            // 数量里用不到空格：焦点在输入框时，空格仍然是暂停和继续。
                            .onKeyPress(.space) {
                                if running.canResume { timer.resume() } else if running.canPause { timer.pause() }
                                return .handled
                            }
                    }
                    Button("结束并打卡") { timer.finishAndRecordHabit(amount: habit.isQuantity ? timer.amount : nil) }
                        .fixedSize()
                        .disabled(!running.canFinishAndRecord || timer.isBusy || habit.isQuantity && timer.amount == nil)
                }
                .font(.callout)
                HabitRecordCaption(timer: timer, habit: habit)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog("放弃这次专注？", isPresented: $confirmDiscard) {
            Button("放弃", role: .destructive) { timer.discard() }
        } message: {
            Text("这次计时不会保存为专注记录。")
        }
    }
}

/// 「结束」：习惯直接结束；任务弹出选择——仅结束计时，或结束并完成任务。
/// 计时窗、菜单栏面板与「今天」页的计时条共用。
struct FocusEndButton<Label: View>: View {
    let timer: FocusTimerStore
    let running: FocusTimerStore.Running
    @ViewBuilder var label: () -> Label

    var body: some View {
        if running.isHabit {
            Button { timer.finish() } label: { label() }
                .disabled(!running.canFinish)
        } else {
            Menu {
                Button("结束并完成任务", systemImage: "checkmark.circle") { timer.finishAndCompleteTask() }
                    .disabled(!running.canFinishAndComplete)
                Button("仅结束计时", systemImage: "stop.circle") { timer.finish() }
                    .disabled(!running.canFinish)
            } label: { label() }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .disabled(!running.canFinish && !running.canFinishAndComplete)
        }
    }
}

/// 与大号 `.borderedProminent` 按钮相同外观的标签（菜单按钮用不了 `.borderedProminent`）。
private struct ProminentCapsuleLabel: View {
    let title: LocalizedStringKey
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.palette) private var t

    var body: some View {
        Text(title)
            .font(.body.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(t.primary.opacity(isEnabled ? 1 : 0.4), in: Capsule())
            .contentShape(Capsule())
    }
}

/// 菜单栏：计时进行中时显示计时（替代平时的图标与数量）。
struct FocusStatusLabel: View {
    let running: FocusTimerStore.Running

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: running.isRunning ? "timer" : "pause.circle")
                .font(.system(size: 13, weight: .medium))
            Text(FocusTimerStore.clock(running.displaySeconds))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
        }
        .padding(.horizontal, StatusLabelLayout.sidePadding)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在专注 \(running.title)，\(FocusTimerStore.clock(running.displaySeconds))")
    }
}

/// 菜单栏面板顶部：正在进行的专注，可以暂停 / 继续 / 结束，点击打开计时窗。
struct FocusPanelTimerRow: View {
    let timer: FocusTimerStore
    let running: FocusTimerStore.Running
    var open: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 8) {
                    Image(systemName: running.isRunning ? "timer" : "pause.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(t.primary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(running.title).font(.callout.weight(.semibold)).lineLimit(1)
                        Text(running.isRunning ? (running.isCountdown ? "剩余" : "已专注") : "已暂停")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Text(FocusTimerStore.clock(running.displaySeconds))
                        .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开计时窗")
            Button { running.canResume ? timer.resume() : timer.pause() } label: {
                Image(systemName: running.canResume ? "play.fill" : "pause.fill")
            }
            .help(running.canResume ? "继续" : "暂停")
            .disabled(timer.isBusy || !(running.canResume || running.canPause))
            FocusEndButton(timer: timer, running: running) { Image(systemName: "stop.fill").foregroundStyle(.tint) }
                .fixedSize()
                .help("结束")
                .disabled(timer.isBusy)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(t.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// 把所在窗口设为浮动（置顶）或普通层级。
struct WindowLevelSetter: NSViewRepresentable {
    let floating: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            view.window?.level = floating ? .floating : .normal
            view.window?.collectionBehavior.insert(.fullScreenAuxiliary)
        }
    }
}
