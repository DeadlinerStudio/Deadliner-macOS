import SwiftUI

/// 结束后：专注了多久；任务可以直接完成，习惯可以为这次专注补打卡。
struct FocusResultView: View {
    let timer: FocusTimerStore
    let result: FocusTimerStore.Result
    var close: () -> Void
    @State private var today = HabitDates.string(Date())
    @Environment(\.palette) private var t

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 40)).foregroundStyle(t.completedCheck)
            Text("专注完成").font(.title3.weight(.semibold))
            Text(result.title).font(.headline).lineLimit(2).multilineTextAlignment(.center).help(result.title)
            Text("本次专注 \(FocusTexts.duration(result.seconds))").foregroundStyle(.secondary)
            if let record = result.habitRecord {
                habit(record)
            } else if result.taskCompleted {
                Label("任务已完成", systemImage: "checkmark").foregroundStyle(t.completedCheck)
            } else if result.canCompleteTask {
                Button("完成任务") { timer.completeSavedTask() }.buttonStyle(.borderedProminent).disabled(timer.isBusy)
            }
            if let message = timer.errorMessage {
                Text(message).font(.caption).foregroundStyle(t.error).multilineTextAlignment(.center)
            }
            Button("关闭", action: close).keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 结果页开着过了零点：打卡记到哪一天要写出来。
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            today = HabitDates.string(Date())
            timer.refreshPending()
        }
    }

    @ViewBuilder
    private func habit(_ record: FocusTimerStore.HabitRecord) -> some View {
        switch record {
        case .available(let habit):
            if habit.isQuantity { HabitAmountField(timer: timer, unit: habit.unit).font(.callout) }
            Button("为本轮打卡") { timer.recordSavedHabit(amount: habit.isQuantity ? timer.amount : nil) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(timer.isBusy || habit.isQuantity && timer.amount == nil)
            HabitRecordCaption(timer: timer, habit: habit)
        case .recorded(let amount, let unit):
            Label {
                if let unit, amount > 0 { Text("已打卡 \("\(amount) \(unit)")") } else { Text("已打卡") }
            } icon: { Image(systemName: "checkmark") }
                .foregroundStyle(t.completedCheck)
            if let day = result.habitDay, day != today {
                Text("打卡记在 \(HabitDates.monthDay(day))").font(.caption).foregroundStyle(.secondary)
            }
        case .unavailable(let reason):
            Text(reason).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

/// 打卡数量：直接键入，或用右边的加减。计时中和结果页共用同一个数。
struct HabitAmountField: View {
    @Bindable var timer: FocusTimerStore
    let unit: String?

    var body: some View {
        HStack(spacing: 6) {
            TextField("打卡数量", text: $timer.amountText)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 76)
                .onKeyPress(.upArrow) { timer.stepAmount(up: true); return .handled }
                .onKeyPress(.downArrow) { timer.stepAmount(up: false); return .handled }
            Stepper("打卡数量", onIncrement: { timer.stepAmount(up: true) }, onDecrement: { timer.stepAmount(up: false) })
                .labelsHidden()
            if let unit, !unit.isEmpty { Text(verbatim: unit).lineLimit(1).truncationMode(.tail).help(unit) }
        }
    }
}

/// 打卡按钮下方：数量填错时的提示；否则是目标进度，不是今天开始的专注另外写明记到哪一天。
struct HabitRecordCaption: View {
    let timer: FocusTimerStore
    let habit: FocusTimerStore.HabitContext
    @Environment(\.palette) private var t

    var body: some View {
        Group {
            if habit.isQuantity, let hint = timer.amountHint {
                Text(hint).foregroundStyle(t.error)
            } else {
                let progress = "\(habit.completed)/\(habit.target)" + (habit.isQuantity ? habit.unit.map { " " + $0 } ?? "" : "")
                VStack(spacing: 2) {
                    if !HabitDates.isToday(habit.occurredOn) {
                        Text("打卡会记到开始专注的那天：\(HabitDates.monthDay(habit.occurredOn))")
                    }
                    Text("当前进度 \(progress)").lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .multilineTextAlignment(.center)
    }
}
