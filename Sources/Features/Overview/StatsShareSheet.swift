import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 「任务统计」的分享窗口：左边预览卡片，右边选排版、风格、配色与要放的内容，下面拷贝、存储或分享图片。
struct StatsShareSheet: View {
    let data: StatsShareData
    @AppStorage(StatsShareSettings.layoutKey) private var layout = StatsShareLayout.summary
    @AppStorage(StatsShareSettings.styleKey) private var style = StatsShareStyle.cards
    @AppStorage(StatsShareSettings.paletteKey) private var palette = StatsSharePalette.fresh
    @AppStorage(StatsShareSettings.sectionsKey) private var sectionsRaw: String?
    @AppStorage(StatsShareSettings.comparisonKey) private var comparison = true
    @AppStorage(StatsShareSettings.spanKey) private var showSpan = true
    @AppStorage(StatsShareSettings.generatedKey) private var generated = true
    @AppStorage(StatsShareSettings.brandKey) private var brand = true
    /// 当前排版勾选的数字（按排版与「是否全部时间」分别保存）。
    @State private var items: [StatsShareItem] = []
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
            .padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ScrollView {
                        card
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
                            .padding(28)
                            .frame(maxWidth: .infinity)
                            .animation(.easeInOut(duration: 0.2), value: layout)
                    }
                    .background(t.onSurface.opacity(0.04))
                    Divider()
                    actions
                }
                Divider()
                ScrollView { controls.padding(20) }
                    .frame(width: 308)
            }
        }
        .frame(width: 940, height: 760)
        .onAppear(perform: loadItems)
        .onChange(of: layout) { loadItems() }
    }

    private var card: StatsShareCard {
        StatsShareCard(data: data, layout: layout, style: style, palette: palette, options: options)
    }

    private var options: StatsShareOptions {
        StatsShareOptions(items: items, sections: sections, comparison: comparison, span: showSpan, generated: generated, brand: brand)
    }

    private var sections: [StatsShareSection] {
        StatsShareSettings.decode(sectionsRaw) ?? StatsShareSection.allCases
    }

    // MARK: 拷贝、存储、分享

    private var actions: some View {
        HStack(spacing: 10) {
            Text(message ?? String(localized: "图片宽 1080 像素，不包含任务标题。"))
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button(action: copy) { Label("拷贝图片", systemImage: "doc.on.doc") }
            Button(action: save) { Label("存储为 PNG…", systemImage: "square.and.arrow.down") }
            Button(action: share) { Label("分享…", systemImage: "square.and.arrow.up") }
                .buttonStyle(.borderedProminent)
                .background(SharingAnchor { anchor = $0 })
        }
        .controlSize(.large)
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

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

    // MARK: 选项

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("排版").font(.headline)
            HStack(spacing: 8) {
                ForEach(StatsShareLayout.allCases) { option in
                    LayoutOption(layout: option, selected: option == layout) { layout = option }
                }
            }

            Text("风格").font(.headline).padding(.top, 8)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(StatsShareStyle.allCases) { option in
                    StyleOption(data: data, style: option, palette: palette, selected: option == style) { style = option }
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text("配色").font(.headline)
                Spacer()
                Text(verbatim: palette.title).font(.callout).foregroundStyle(.secondary)
            }
            .padding(.top, 8)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(StatsSharePalette.allCases) { option in
                    PaletteOption(palette: option, selected: option == palette) { palette = option }
                }
            }

            content.padding(.top, 8)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("内容").font(.headline)
                Spacer()
                Button("恢复默认", action: resetContent).buttonStyle(.link).font(.callout)
            }
            if let capacity = layout.capacity {
                Text("这个排版最多放 \(capacity) 个数字，已选 \(selectedCount) 个。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(StatsShareItem.Group.allCases) { group in
                let available = group.items.filter { $0.isAvailable(allTime: data.isAllTime) }
                if !available.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: group.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        checkboxGrid(available.map { item in
                            (item.title, binding(item), !items.contains(item) && isFull)
                        })
                    }
                }
            }
            if layout == .report {
                VStack(alignment: .leading, spacing: 6) {
                    Text("图表").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    checkboxGrid(StatsShareSection.allCases.filter { $0.isAvailable(allTime: data.isAllTime) }.map { section in
                        (section.title, binding(section), false)
                    })
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("其他").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                checkboxGrid([
                    (String(localized: "与前一时段比较"), $comparison, data.comparisonLabel == nil),
                    (String(localized: "日期范围"), $showSpan, false),
                    (String(localized: "生成日期"), $generated, false),
                    (String(localized: "应用名称"), $brand, false),
                ])
            }
        }
    }

    /// 两栏勾选框；英文标题较长，用一栏。
    private func checkboxGrid(_ rows: [(title: String, isOn: Binding<Bool>, disabled: Bool)]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .leading), count: AppLanguage.isEnglish ? 1 : 2),
                  alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Toggle(isOn: row.isOn) { Text(verbatim: row.title).lineLimit(1).truncationMode(.tail) }
                    .toggleStyle(.checkbox)
                    .disabled(row.disabled)
                    .help(row.title)
            }
        }
    }

    // MARK: 勾选的数字

    private var itemsKey: String { StatsShareSettings.itemsKey(layout, allTime: data.isAllTime) }
    private var selectedCount: Int { items.filter { $0.isAvailable(allTime: data.isAllTime) }.count }
    private var isFull: Bool { layout.capacity.map { selectedCount >= $0 } ?? false }

    private func loadItems() {
        items = StatsShareSettings.decode(UserDefaults.standard.string(forKey: itemsKey))
            ?? StatsShareItem.defaults(for: layout, allTime: data.isAllTime)
    }

    private func binding(_ item: StatsShareItem) -> Binding<Bool> {
        Binding(
            get: { items.contains(item) },
            set: { on in
                let next = items.filter { $0 != item } + (on ? [item] : [])
                items = StatsShareItem.allCases.filter(next.contains)
                UserDefaults.standard.set(StatsShareSettings.encode(items), forKey: itemsKey)
            }
        )
    }

    private func binding(_ section: StatsShareSection) -> Binding<Bool> {
        Binding(
            get: { sections.contains(section) },
            set: { on in
                let next = sections.filter { $0 != section } + (on ? [section] : [])
                sectionsRaw = StatsShareSettings.encode(StatsShareSection.allCases.filter(next.contains))
            }
        )
    }

    private func resetContent() {
        UserDefaults.standard.removeObject(forKey: itemsKey)
        loadItems()
        sectionsRaw = nil
        comparison = true
        showSpan = true
        generated = true
        brand = true
    }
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
                Text(verbatim: layout.ratio).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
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

/// 风格选项：用当前配色画一张缩小的概要卡片。
private struct StyleOption: View {
    let data: StatsShareData
    let style: StatsShareStyle
    let palette: StatsSharePalette
    let selected: Bool
    let action: () -> Void
    @Environment(\.palette) private var t

    private static let width: CGFloat = 129

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                StatsShareCard(data: data, layout: .summary, style: style, palette: palette,
                               options: .defaults(for: .summary, allTime: data.isAllTime))
                    .scaleEffect(Self.width / StatsShareCard.width, anchor: .topLeading)
                    .frame(width: Self.width, height: Self.width, alignment: .topLeading)
                    .clipped()
                    .allowsHitTesting(false)
                Text(verbatim: style.title).font(.callout.weight(selected ? .semibold : .regular))
                    .padding(.horizontal, 9).padding(.vertical, 6)
            }
            .frame(width: Self.width)
            .background(t.onSurface.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? t.primary : t.onSurface.opacity(0.12), lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: style.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 配色选项：背景色块、强调色与名称。
private struct PaletteOption: View {
    let palette: StatsSharePalette
    let selected: Bool
    let action: () -> Void
    @Environment(\.palette) private var t

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack(alignment: .bottomTrailing) {
                    StatsShareBackground(palette: palette)
                    HStack(spacing: 3) {
                        ForEach(0..<3, id: \.self) { index in
                            Circle().fill(palette.theme.chart[index]).frame(width: 8, height: 8)
                                .overlay(Circle().strokeBorder(palette.theme.text.opacity(0.15), lineWidth: 0.5))
                        }
                    }
                    .padding(6)
                }
                .frame(height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? t.primary : t.onSurface.opacity(0.15), lineWidth: selected ? 2 : 1))
                Text(verbatim: palette.title).font(.caption.weight(selected ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: palette.title))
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
