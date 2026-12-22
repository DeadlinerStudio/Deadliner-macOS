import AppKit
import SwiftUI
import XCTest
@testable import DeadlinerTestHost

/// 离屏渲染成 PNG，供人工查看和 Windows 版对照。不需要屏幕录制权限，锁屏时也能用。
/// 新的截图测试用它；`TaskListSnapshotTests` 里的 `captureGlass` 只用于必须由系统合成的玻璃界面。
@MainActor
enum Snapshot {
    @discardableResult
    static func capture<V: View>(_ view: V, size: NSSize, scheme: ColorScheme, name: String,
                                 titled: Bool = false, settle: TimeInterval = 0.5) throws -> NSBitmapImageRep {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deadliner-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let hosting = NSHostingView(rootView: view
            .environment(\.palette, scheme == .dark ? .dark : .light).environment(\.colorScheme, scheme))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: titled ? [.titled, .closable, .resizable, .fullSizeContentView] : [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // 锁屏时窗口的出现动画走不完，每个窗口会一直占着一个线程；占满 64 个后，后面的测试等 Core 读取会超时。
        window.animationBehavior = .none
        // 弹窗的标题和工具栏按钮只有放进带标题栏的窗口才画得出来。
        if titled {
            hosting.sceneBridgingOptions = .all
            window.toolbarStyle = .unified
        }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        hosting.layoutSubtreeIfNeeded()
        let target: NSView = titled ? (window.contentView?.superview ?? hosting) : hosting
        let rep = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: target.bounds))
        target.cacheDisplay(in: target.bounds, to: rep)
        let url = directory.appendingPathComponent("\(name).png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        print("SNAPSHOT \(url.path)")
        return rep
    }
}
