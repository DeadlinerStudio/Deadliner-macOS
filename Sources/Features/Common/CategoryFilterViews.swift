import SwiftUI

/// 工具栏「筛选」菜单里的分类部分：逐个勾选，可以同时选多个（任务页与习惯页共用）。
struct CategoryFilterMenu: View {
    @Binding var filter: CategoryFilter
    let categories: [String: CategoryItem]

    var body: some View {
        Section("分类") {
            Toggle("全部分类", isOn: Binding(get: { !filter.isActive }, set: { _ in filter = CategoryFilter() }))
            ForEach(categories.values.sorted { $0.sortOrder < $1.sortOrder }) { category in
                Toggle(category.name, isOn: selected(category.id))
            }
            Toggle("未分类", isOn: selected(CategoryFilter.uncategorized))
        }
    }

    private func selected(_ id: String) -> Binding<Bool> {
        Binding(get: { filter.selected.contains(id) }, set: { filter.set(id, $0) })
    }
}

/// 正在按分类筛选时显示在列表上方：点一个分类去掉它。筛选会一直记住，写在页面上才不会以为内容丢了。
struct CategoryFilterBar: View {
    @Binding var filter: CategoryFilter
    let categories: [String: CategoryItem]
    @Environment(\.palette) private var t

    var body: some View {
        if filter.isActive {
            FlowLayout(spacing: 6) {
                Text("只看分类")
                    .font(.system(size: 12))
                    .foregroundStyle(t.onSurfaceVariant)
                    .frame(height: 24)
                ForEach(categories.values.filter { filter.selected.contains($0.id) }.sorted { $0.sortOrder < $1.sortOrder }) { category in
                    chip(category.name, icon: CategoryIcons.symbol(for: category.iconKey),
                         color: Color(hexString: category.colorHex) ?? t.primary, id: category.id)
                }
                if filter.selected.contains(CategoryFilter.uncategorized) {
                    chip(String(localized: "未分类"), icon: "tray", color: t.onSurfaceVariant, id: CategoryFilter.uncategorized)
                }
                Button("全部显示") { filter = CategoryFilter() }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .frame(height: 24)
            }
        }
    }

    private func chip(_ name: String, icon: String, color: Color, id: String) -> some View {
        Button { filter.set(id, false) } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                Text(verbatim: name).lineLimit(1).modifier(MaxWidth(160))
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).opacity(0.7)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(color.opacity(t.isDark ? 0.22 : 0.14), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("不再筛选「\(name)」")
        .accessibilityLabel("不再筛选「\(name)」")
    }
}

/// 页面内容上方的分段切换（习惯页的视图、归档时间、搜索范围）。
struct PagePicker<Value: Hashable & Identifiable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options) { Text(verbatim: label($0)).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}
