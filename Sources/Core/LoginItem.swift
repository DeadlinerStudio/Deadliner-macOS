import AppKit
import ServiceManagement

/// 「登录时打开」：系统的登录项。测试中用替身，不会真的注册。
@MainActor
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    /// 打开「系统设置 → 通用 → 登录项」。
    func openSystemSettings()
}

@MainActor
struct SystemLoginItem: LoginItemService {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// 应用是否由系统在登录时打开。系统只在启动事件里说明，要在 `applicationDidFinishLaunching` 中读取。
    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == kAEOpenApplication &&
            event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// 开关的状态。是否开启始终以系统返回的为准，不另外保存。
@MainActor
@Observable
final class LoginItemStore {
    private(set) var status: SMAppService.Status
    private(set) var errorMessage: String?
    @ObservationIgnored private let service: LoginItemService

    init(service: LoginItemService) {
        self.service = service
        status = service.status
    }

    var isOn: Bool { status == .enabled }
    /// 已经登记，但系统要用户先允许（例如在系统设置里关掉过）。
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        let latest = service.status
        if latest != status { errorMessage = nil }
        status = latest
    }

    func set(_ on: Bool) {
        errorMessage = nil
        var failure: String?
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            failure = error.localizedDescription
        }
        status = service.status
        // 系统要求批准时也可能报错，这时显示怎么批准就够了；结果已经和要求的一致时也不算失败。
        if isOn != on, !(on && needsApproval) {
            errorMessage = failure ?? String(localized: "系统没有接受这个设置，请稍后再试。")
        }
    }

    func openSystemSettings() { service.openSystemSettings() }
}
