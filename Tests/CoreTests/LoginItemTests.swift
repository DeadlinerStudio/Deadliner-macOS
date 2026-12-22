import AppKit
import ServiceManagement
import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 登录项替身：不接触系统的登录项。
@MainActor
final class FakeLoginItem: LoginItemService {
    struct Failure: LocalizedError { var errorDescription: String? { "Operation not permitted" } }
    var status: SMAppService.Status
    /// 登记后系统给出的状态；为 nil 时登记失败。
    var afterRegister: SMAppService.Status?
    var fails = false
    private(set) var openedSettings = 0

    init(_ status: SMAppService.Status = .notRegistered, afterRegister: SMAppService.Status? = .enabled) {
        self.status = status
        self.afterRegister = afterRegister
    }

    func register() throws {
        if let afterRegister { status = afterRegister }
        if fails || afterRegister == nil { throw Failure() }
    }

    func unregister() throws {
        if fails { throw Failure() }
        status = .notRegistered
    }

    func openSystemSettings() { openedSettings += 1 }
}

@MainActor
final class LoginItemTests: XCTestCase {
    /// 设置卡片最窄 280 pt 时，说明也要在两行内放完，不能被截断。
    func testCategoryDescriptionsFitOnTheNarrowestCard() {
        // 卡片宽 − 左右边距 − 图标 38 − 两处间距 14 − 箭头 10。
        let width = 280 - MiuixCard.padX * 2 - 38 - 14 * 2 - 10
        func height(_ text: String) -> CGFloat {
            NSHostingView(rootView: Text(text).font(.system(size: 12)).frame(width: width)).fittingSize.height
        }
        for item in SettingsCategory.allCases {
            XCTAssertLessThanOrEqual(height(item.subtitle), height("1\n2"), item.subtitle)
        }
    }

    /// 「顶部浮光」的「关闭」是状态，不是关闭窗口的按钮。
    func testGlowOffIsNotTranslatedAsClose() {
        XCTAssertEqual(GlowStyle.off.displayName, localizedExpectation("关闭", "Off"))
        XCTAssertEqual(String(localized: "关闭"), localizedExpectation("关闭", "Close"))
    }

    func testToggleFollowsTheSystem() {
        let service = FakeLoginItem()
        let store = LoginItemStore(service: service)
        XCTAssertFalse(store.isOn)
        store.set(true)
        XCTAssertTrue(store.isOn)
        store.set(false)
        XCTAssertFalse(store.isOn)
        XCTAssertNil(store.errorMessage)
        // 在系统设置里改过，回到应用时跟着变。
        service.status = .enabled
        store.refresh()
        XCTAssertTrue(store.isOn)
        // 从没登记过时，系统可能报告找不到。
        XCTAssertFalse(LoginItemStore(service: FakeLoginItem(.notFound)).isOn)
    }

    func testFailureShowsTheReasonAndTurnsBack() {
        let store = LoginItemStore(service: FakeLoginItem(afterRegister: nil))
        store.set(true)
        XCTAssertFalse(store.isOn)
        XCTAssertEqual(store.errorMessage, "Operation not permitted")

        let enabled = FakeLoginItem(.enabled)
        enabled.fails = true
        let other = LoginItemStore(service: enabled)
        other.set(false)
        XCTAssertTrue(other.isOn, "关闭失败时仍显示为开启")
        XCTAssertNotNil(other.errorMessage)
        // 之后状态变了，旧的错误不再显示。
        enabled.status = .notRegistered
        other.refresh()
        XCTAssertNil(other.errorMessage)

        // 没有报错但也没生效。
        let ignored = LoginItemStore(service: FakeLoginItem(afterRegister: .notRegistered))
        ignored.set(true)
        XCTAssertEqual(ignored.errorMessage, localizedExpectation("系统没有接受这个设置，请稍后再试。", "macOS didn't accept this setting. Try again later."))
    }

    func testApprovalIsExplainedInsteadOfShownAsAnError() {
        for fails in [false, true] {
            let service = FakeLoginItem(afterRegister: .requiresApproval)
            service.fails = fails
            let store = LoginItemStore(service: service)
            store.set(true)
            XCTAssertFalse(store.isOn)
            XCTAssertTrue(store.needsApproval)
            XCTAssertNil(store.errorMessage)
            store.openSystemSettings()
            XCTAssertEqual(service.openedSettings, 1)
            service.status = .enabled
            store.refresh()
            XCTAssertTrue(store.isOn)
            XCTAssertFalse(store.needsApproval)
        }
    }

    func testLoginLaunchIsReadFromTheLaunchEvent() {
        func event(_ id: AEEventID, property: OSType?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: id, targetDescriptor: nil,
                                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let property {
                event.setParam(NSAppleEventDescriptor(enumCode: property), forKeyword: keyAEPropData)
            }
            return event
        }
        XCTAssertTrue(SystemLoginItem.isLoginLaunch(event(kAEOpenApplication, property: keyAELaunchedAsLogInItem)))
        XCTAssertFalse(SystemLoginItem.isLoginLaunch(event(kAEOpenApplication, property: nil)))
        XCTAssertFalse(SystemLoginItem.isLoginLaunch(event(kAEOpenApplication, property: keyAELaunchedAsServiceItem)))
        XCTAssertFalse(SystemLoginItem.isLoginLaunch(event(kAEOpenDocuments, property: keyAELaunchedAsLogInItem)))
        XCTAssertFalse(SystemLoginItem.isLoginLaunch(nil))
    }

    func testRenderGeneralSettings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-login-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = MacCoreContainer(databaseURL: root.appendingPathComponent("db.sqlite"), deviceId: "login")
        defer { container.close() }
        let suite = "deadliner-login-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sync = SyncController(database: container.database,
                                  keychain: KeychainPasswordStore(service: "com.deadliner.macos.snapshot.\(UUID().uuidString)"),
                                  defaults: defaults) {}
        let notifications = NotificationController(database: container.database, center: FakeNotificationCenter()) { _ in }
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            for (name, service) in [("on", FakeLoginItem(.enabled)), ("approval", FakeLoginItem(.requiresApproval))] {
                try Snapshot.capture(SettingsView(sync: sync, notifications: notifications, loginItem: service, pinnedCategory: .general),
                                     size: NSSize(width: 820, height: 460), scheme: scheme, name: "settings-general-\(name)-\(suffix)")
            }
            let failed = LoginItemStore(service: FakeLoginItem(afterRegister: nil))
            failed.set(true)
            try Snapshot.capture(Form { LoginItemSection(store: failed) }.formStyle(.grouped).deadlinerTheme(),
                                 size: NSSize(width: 640, height: 220), scheme: scheme, name: "settings-general-failed-\(suffix)")
            try Snapshot.capture(SettingsCardGrid(categories: SettingsCategory.allCases, status: { _ in nil }) { _ in },
                                 size: NSSize(width: 960, height: 620), scheme: scheme, name: "settings-cards-general-\(suffix)")
            try Snapshot.capture(SettingsView(sync: sync, notifications: notifications, loginItem: FakeLoginItem(), pinnedCategory: .notifications),
                                 size: NSSize(width: 820, height: 760), scheme: scheme, name: "settings-notifications-brief-\(suffix)")
        }
    }
}
