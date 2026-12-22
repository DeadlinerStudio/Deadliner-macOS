import SwiftUI

/// 灵感页：先把想法记下来，之后再整理成任务或习惯（与 Android / iOS 的「灵感」相同）。
/// 可以直接整理，也可以先让 AI 提取名称、时间和重复；两种都在保存成功后才把灵感移出列表。
struct CaptureView: View {
    @Bindable var store: CaptureStore
    let taskCommands: TaskCommands
    let categoryCommands: CategoryCommands
    let habitCommands: HabitCommands
    let categories: [String: CategoryItem]
    /// 没有 Lifi 的构建为 nil，不显示 AI 整理。
    var lifi: LifiAssistantStore?
    var openAISettings: () -> Void = {}

    @State private var showingOrganized = false
    @State private var selection: Set<String>?
    @State private var request = IdeaSheets.Request()
    @AppStorage(CardLayout.storageKey) private var layoutRaw = CardLayout.single.rawValue
    @FocusState private var composerFocused: Bool
    @Environment(\.palette) private var t

    var body: some View {
        CaptureContent(
            items: store.visibleItems,
            searchText: store.searchText,
            draft: $store.draft,
            composerFocused: $composerFocused,
            selection: selection,
            layout: CardLayout(rawValue: layoutRaw) ?? .single,
            showsAI: lifi != nil,
            onSave: { store.saveDraft() },
            onOpen: { request.editing = $0 },
            onOrganize: { idea, target, usesAI in organize([idea.id], target, usesAI: usesAI) },
            onDelete: { request.deleting = [$0] },
            onToggle: toggle
        )
        .topAtmosphere(t.tertiary)
        .navigationTitle("灵感")
        .navigationSubtitle(selection.map { "已选 \($0.count) 条" } ?? "\(store.items.count) 条未整理")
        .searchable(text: $store.searchText, placement: .toolbar, prompt: "搜索灵感")
        .searchFocusOnRequest()
        .toolbar {
            ToolbarItem {
                Button("已整理", systemImage: "clock.arrow.circlepath") { showingOrganized = true }
                    .help("找回已整理的灵感")
                    .disabled(selection != nil)
            }
            ToolbarItem {
                Button(selection == nil ? "选择" : "完成选择", systemImage: selection == nil ? "checkmark.circle" : "checkmark.circle.fill") {
                    selection = selection == nil ? [] : nil
                }
                .help("多选后可以合并整理或批量删除")
            }
        }
        .overlay(alignment: .bottom) {
            if let selection { batchBar(selection) }
        }
        .onExitCommand { if selection != nil { selection = nil } }
        .onAppear { store.refresh() }
        .onChange(of: store.visibleItems.map(\.id)) { _, visible in
            if let selection { self.selection = selection.intersection(visible) }
        }
        .sheet(isPresented: $showingOrganized) {
            OrganizedIdeasSheet(store: store).deadlinerTheme()
        }
        .modifier(IdeaSheets(request: $request, store: store, taskCommands: taskCommands, categoryCommands: categoryCommands,
                             habitCommands: habitCommands, categories: categories, lifi: lifi, openAISettings: openAISettings,
                             onChanged: { selection = nil }))
    }

    private func toggle(_ idea: CaptureStore.Idea) {
        var current = selection ?? []
        if current.contains(idea.id) { current.remove(idea.id) } else { current.insert(idea.id) }
        selection = current
    }

    private func organize(_ ids: Set<String>, _ target: IdeaOrganizer.Target, usesAI: Bool) {
        request.organizing = IdeaSheets.organizer(ids, target, usesAI: usesAI, store: store, lifi: lifi)
    }

    /// 底部的多选操作：合并整理（一起整理成一个任务或习惯，保存前原来的几条不变）、只合并与删除。
    private func batchBar(_ selection: Set<String>) -> some View {
        HStack(spacing: 10) {
            Button(selection.count == store.visibleItems.count && !selection.isEmpty ? "全不选" : "全选") {
                self.selection = selection.count == store.visibleItems.count ? [] : Set(store.visibleItems.map(\.id))
            }
            Divider().frame(height: 18)
            Menu {
                OrganizeButtons(showsAI: lifi != nil) { organize(selection, $0, usesAI: $1) }
                Divider()
                Button("只合并", systemImage: "square.stack") { _ = store.merge(selection); self.selection = nil }
                    .disabled(selection.count < 2)
            } label: {
                Label(selection.count > 1 ? "合并整理 \(selection.count)" : "整理", systemImage: "wand.and.stars")
            }
            .fixedSize()
            .disabled(selection.isEmpty)
            Button("删除", systemImage: "trash", role: .destructive) { request.deleting = store.visibleItems.filter { selection.contains($0.id) } }
                .disabled(selection.isEmpty)
            Divider().frame(height: 18)
            Button("取消") { self.selection = nil }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .frame(height: 44)
        .deadlinerGlass(in: Capsule())
        .padding(.bottom, 24)
    }
}

/// 整理的几个选项：与手机相同，AI 整理在前，直接整理在后。悬停按钮、右键菜单和多选栏共用。
private struct OrganizeButtons: View {
    let showsAI: Bool
    var action: (_ target: IdeaOrganizer.Target, _ usesAI: Bool) -> Void

    var body: some View {
        if showsAI {
            Button("AI 整理成任务", systemImage: "sparkles") { action(.task, true) }
            Button("AI 整理成习惯", systemImage: "sparkles") { action(.habit, true) }
            Divider()
        }
        Button("整理成任务", systemImage: "checklist") { action(.task, false) }
        Button("整理成习惯", systemImage: "target") { action(.habit, false) }
    }
}

/// 不依赖 Core 的页面主体，便于截图测试。
struct CaptureContent: View {
    let items: [CaptureStore.Idea]
    var searchText = ""
    @Binding var draft: String
    var composerFocused: FocusState<Bool>.Binding
    var selection: Set<String>?
    var layout: CardLayout = .single
    var showsAI = false
    var onSave: () -> Void = {}
    var onOpen: (CaptureStore.Idea) -> Void = { _ in }
    /// 最后一个参数表示是否用 AI。
    var onOrganize: (CaptureStore.Idea, IdeaOrganizer.Target, Bool) -> Void = { _, _, _ in }
    var onDelete: (CaptureStore.Idea) -> Void = { _ in }
    var onToggle: (CaptureStore.Idea) -> Void = { _ in }
    @Environment(\.palette) private var t

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                composer
                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "lightbulb").font(.system(size: 30))
                        Text(searchText.isEmpty ? "还没有新的灵感。先写下来，之后再整理成任务或习惯。" : "没有找到匹配的灵感")
                            .font(.callout)
                    }
                    .foregroundStyle(t.onSurfaceVariant)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else {
                    Text("最近的灵感")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(t.onSurfaceVariant)
                        .padding(.leading, 4)
                    LazyVGrid(columns: layout.columns.map { var item = $0; item.alignment = .top; return item }, spacing: MiuixCard.gap) {
                        ForEach(items) { idea in
                            CaptureCard(idea: idea, selected: selection.map { $0.contains(idea.id) }, showsAI: showsAI,
                                        onOpen: { onOpen(idea) }, onOrganize: { onOrganize(idea, $0, $1) },
                                        onDelete: { onDelete(idea) }, onToggle: { onToggle(idea) })
                        }
                    }
                }
            }
            .readableWidth(layout.maxContentWidth)
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 100)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("先记下一个想法").font(.headline)
            TextField("例如：也许可以开始每周复盘……", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(2...6)
                .focused(composerFocused)
                .onSubmit(onSave)
            HStack {
                Text("之后再整理成任务或习惯").font(.caption).foregroundStyle(t.onSurfaceVariant)
                Spacer()
                Button("保存灵感", action: onSave)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .background(t.groupBg, in: RoundedRectangle(cornerRadius: MiuixRadius.card, style: .continuous))
    }
}

/// 一条灵感：正文最多 5 行，下方显示时间；悬停时显示整理与删除。
struct CaptureCard: View {
    let idea: CaptureStore.Idea
    var selected: Bool?
    var showsAI = false
    var onOpen: () -> Void
    var onOrganize: (IdeaOrganizer.Target, Bool) -> Void
    var onDelete: () -> Void
    /// 没有多选的页面（搜索）为 nil，不显示「选择」。
    var onToggle: (() -> Void)?
    @State private var hovering = false
    @Environment(\.palette) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: idea.text)
                .font(.body)
                .lineLimit(5)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text(idea.createdAt.map { $0.formatted(.relative(presentation: .named)) } ?? "")
                    .font(.caption)
                    .foregroundStyle(t.onSurfaceVariant)
                Spacer()
                if hovering && selected == nil {
                    Menu {
                        OrganizeButtons(showsAI: showsAI, action: onOrganize)
                    } label: {
                        Label("整理", systemImage: "wand.and.stars").font(.caption.weight(.semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("删除")
                        .help("删除")
                }
            }
            .frame(height: 20)
        }
        .padding(16)
        .background(t.tertiary.opacity(0.12), in: RoundedRectangle(cornerRadius: MiuixRadius.card, style: .continuous))
        .overlay {
            if let selected {
                RoundedRectangle(cornerRadius: MiuixRadius.card, style: .continuous)
                    .strokeBorder(selected ? t.primary : t.onSurface.opacity(0.15), lineWidth: selected ? 2.5 : 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: MiuixRadius.card, style: .continuous))
        .onHover { hovering = $0 }
        .modifier(CardActivation(title: String(idea.text.prefix(120)), selected: selected, open: onOpen, select: onToggle))
        .accessibilityActions {
            if selected == nil {
                if showsAI {
                    Button("AI 整理成任务") { onOrganize(.task, true) }
                    Button("AI 整理成习惯") { onOrganize(.habit, true) }
                }
                Button("整理成任务") { onOrganize(.task, false) }
                Button("整理成习惯") { onOrganize(.habit, false) }
                if let onToggle { Button("选择", action: onToggle) }
            }
        }
        .contextMenu {
            Button("编辑", systemImage: "pencil", action: onOpen)
            Divider()
            OrganizeButtons(showsAI: showsAI, action: onOrganize)
            Divider()
            if let onToggle { Button("选择", systemImage: "checkmark.circle", action: onToggle) }
            Button("删除", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }
}

/// 查看与编辑一条灵感。
struct CaptureEditSheet: View {
    let idea: CaptureStore.Idea
    var onSave: (String) -> Bool
    var onSaveCopy: (String) -> Void
    var onDelete: () -> Void
    var onCancel: () -> Void
    @State private var text: String

    @State private var conflict = false

    init(idea: CaptureStore.Idea, onSave: @escaping (String) -> Bool, onSaveCopy: @escaping (String) -> Void,
         onDelete: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.idea = idea
        self.onSaveCopy = onSaveCopy
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
        _text = State(initialValue: idea.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("灵感详情").font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(minWidth: 420, minHeight: 200)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("删除", role: .destructive, action: onDelete)
                Spacer()
                Button("取消", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("保存") { if !onSave(text) { conflict = true } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .alert("灵感已更新", isPresented: $conflict) {
            Button("另存为新灵感") { onSaveCopy(text) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("原灵感已被修改、整理或删除。可以将你的编辑另存一份。")
        }
    }
}
