import Foundation

/// 随通知一起保存的信息（userInfo）：点开、点按钮，以及判断已弹出的提醒是否过期时使用。
struct ReminderInfo: Equatable, Sendable {
    /// 合并的提醒没有单一的任务，为空。
    var ownerUid = ""
    var kind = ""
    /// 习惯提醒对应的打卡日期（`yyyy-MM-dd`）。
    var day: String?
    /// 提醒涉及的任务或习惯，以及排提醒时它们的版本（Core 的修改时间）。版本为空时只看它是否还在进行中。
    var versions: [String: String] = [:]

    init(ownerUid: String = "", kind: String = "", day: String? = nil, versions: [String: String] = [:]) {
        self.ownerUid = ownerUid
        self.kind = kind
        self.day = day
        self.versions = versions
    }

    init(_ userInfo: [AnyHashable: Any]) {
        self.init(ownerUid: userInfo["ownerUid"] as? String ?? "", kind: userInfo["kind"] as? String ?? "",
                  day: userInfo["day"] as? String, versions: userInfo["versions"] as? [String: String] ?? [:])
        // 更新前弹出的提醒没有版本。
        if versions.isEmpty, !ownerUid.isEmpty { versions = [ownerUid: ""] }
    }

    var userInfo: [String: Any] {
        var values: [String: Any] = ["ownerUid": ownerUid, "kind": kind]
        if let day { values["day"] = day }
        if !versions.isEmpty { values["versions"] = versions }
        return values
    }
}

/// 判断已弹出的任务、习惯提醒是否过期。依据是 Core 每次重算提醒时给出的版本和提醒类型（与安卓相同）。
struct DeliveredPolicy: Equatable, Sendable {
    /// 进行中的任务和开着提醒的习惯，以及它们现在的版本。
    var versions: [String: String]
    /// 已开启的提醒类型。
    var kinds: Set<String>

    /// `habitIsOpen` 回答某个习惯在某一天是否还需要打卡（打卡不会改变习惯的版本，要单独看）。
    func isStale(_ info: ReminderInfo, habitIsOpen: (_ uid: String, _ day: String) -> Bool) -> Bool {
        guard info.kind.hasPrefix("TASK_") || info.kind.hasPrefix("HABIT_") else { return false }
        guard kinds.contains(info.kind) else { return true }
        // 合并的提醒里只要还有一条有效就留着。
        let current = info.versions.filter { uid, version in
            versions[uid].map { version.isEmpty || $0 == version } ?? false
        }
        guard !current.isEmpty else { return !info.versions.isEmpty }
        guard let day = info.day else { return false }
        return !current.keys.contains { habitIsOpen($0, day) }
    }
}
