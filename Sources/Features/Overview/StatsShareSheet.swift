import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 「任务统计」的分享窗口：左边预览卡片，右边选排版、风格，拷贝、存储或分享图片。
struct StatsShareSheet: View {
    let data: StatsShareData
    @AppStorage(StatsShareSettings.styleKey) private var style = StatsShareStyle.fresh
    @AppStorage(StatsShareSettings.layoutKey) private var layout = StatsShareLayout.summary
    @State private var message: String?
    @State private var anchor: NSView?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var t

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("分享任务统计").font(.title2.bold())
                    Text(verbatim: "\(data.title) · \(data.span)").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24).padding(.vertical, 18)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    StatsShareCard(data: data, style: style, layout: layout)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
                        .padding(28)
                        .frame(maxWidth: .infinity)
                        .animation(.easeInOut(duration: 0.2), value: layout)
                }
                .background(t.onSurface.opacity(0.04))
                Divider()
                controls.frame(width: 268)
            }
        }
        .frame(width: 860, height: 720)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("排版").font(.headline)
            HStack(spacing: 8) {
                ForEach(StatsShareLayout.allCases) { option in
                    LayoutOption(layout: option, selected: option == layout) { layout = option }
                }
            }
            Text("风格").font(.headline).padding(.top, 6)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(StatsShareStyle.allCases) { option in
                    StyleOption(style: option, selected: option == style) { style = option }
                }
            }
            Spacer()
            VStack(spacing: 8) {
                Button(action: copy) { Label("拷贝图片", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                Button(action: save) { Label("存储为 PNG…", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
                Button(action: share) { Label("分享…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .background(SharingAnchor { anchor = $0 })
            }
            .controlSize(.large)
            Text(message ?? String(localized: "图片宽 1080 像素，只包含统计数字，不包含任务标题。"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }

    private var card: some View { StatsShareCard(data: data, style: style, layout: layout) }

    private var fileName: String {
        let title = data.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return String(localized: "Deadliner 任务统计 \(title)") + ".png"
    }

    private func copy() {
        guard let png = StatsShareExport.png(card) else { message = String(localized: "无法生成图片"); return }
        StatsShareExport.copy(png)
        message = String(localized: "已拷贝图片，可以直接粘贴到聊天或文档里。")
    }

    private func save() {
        guard let png = StatsShareExport.png(card) else { message = String(localized: "无法生成图片"); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = fileName
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url, options: .atomic)
                message = String(localized: "已存储到「\(url.lastPathComponent)」。")
            } catch {
                message = String(localized: "存储失败：\(error.localizedDescription)")
            }
        }
    }

    private func share() {
        guard let png = StatsShareExport.png(card), let url = StatsShareExport.temporaryFile(png, name: fileName),
              let anchor else { message = String(localized: "无法生成图片"); return }
        NSSharingServicePicker(items: [url]).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }
}

/// 分享窗口记住上次选的风格与排版。
enum StatsShareSettings {
    static let styleKey = "overview.share.style"
    static let layoutKey = "overview.share.layout"
}

/// 把卡片画成 PNG（3 倍，宽 1080 像素），以及拷贝、临时文件。
@MainActor
enum StatsShareExport {
    static func png<V: View>(_ view: V, scale: CGFloat = StatsShareCard.exportScale) -> Data? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    static func copy(_ png: Data) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        if let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation { pasteboard.setData(tiff, forType: .tiff) }
    }

    /// 分享用的临时文件（文件名就是分享出去的名字）。
    static func temporaryFile(_ png: Data, name: String) -> URL? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("StatsShare", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        do { try png.write(to: url, options: .atomic) } catch { return nil }
        return url
    }
}

/// 排版选项：比例示意、名称与比例。
private struct LayoutOption: View {
    let layout: StatsShareLayout
    let selected: Bool
    let action: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                let size: CGSize = switch layout {
                case .summary: CGSize(width: 26, height: 26)
                case .activity: CGSize(width: 24, height: 32)
                case .report: CGSize(width: 20, height: 38)
                }
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(selected ? t.primary : t.onSurfaceVariant.opacity(0.6), lineWidth: 1.5)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(selected ? t.primary.opacity(0.15) : .clear))
                    .frame(width: size.width, height: size.height)
                    .frame(height: 40)
                Text(verbatim: layout.title).font(.callout.weight(selected ? .semibold : .regular))
                Text(verbatim: layout.ratio).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(selected ? t.primary.opacity(0.10) : t.onSurface.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? t.primary : .clear, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 风格选项：风格的背景色块与名称。
private struct StyleOption: View {
    let style: StatsShareStyle
    let selected: Bool
    let action: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    StatsShareBackground(style: style, inset: 4)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(verbatim: "42").font(style.theme.font(20, .bold)).foregroundStyle(style.theme.accent)
                        Text(verbatim: "82%").font(style.theme.font(10, .semibold)).foregroundStyle(style.theme.text)
                    }
                    .padding(9)
                }
                .frame(height: 54)
                .clipped()
                Text(verbatim: style.title).font(.callout.weight(selected ? .semibold : .regular))
                    .padding(.horizontal, 9).padding(.vertical, 6)
            }
            .background(t.onSurface.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? t.primary : t.onSurface.opacity(0.12), lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 分享菜单从按钮下面弹出：拿到按钮所在的 NSView。
private struct SharingAnchor: NSViewRepresentable {
    let found: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { found(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
