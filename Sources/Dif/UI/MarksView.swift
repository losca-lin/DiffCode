import SwiftUI

/// Every marked file and line of the project, or of a group's (#221): typing narrows the list, Return goes to the one picked,
/// and × takes a mark off. It opens on the mark at the caret.
struct MarksView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var selected = 0

    var body: some View {
        let rows = store.markRows(query)
        let several = Set(rows.map(\.projectID)).count > 1
        let digits = rows.compactMap { $0.mark.map { String($0.line + 1).count } }.max() ?? 1
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "flag").font(.ui(size: 14, weight: .medium)).foregroundStyle(Color.difText2)
                SearchField(text: $query, placeholder: L("Go to a flagged file or line", "跳到标记的文件或代码行"), font: .systemFont(ofSize: 15 * UI.scale),
                            focusToken: 1,
                            onMove: { move($0, in: rows.count) },
                            onSubmit: { if rows.indices.contains(selected) { go(rows[selected]) } },
                            onCancel: { store.dismissPopup() })
                    .frame(height: UI.s(22))
            }
            .padding(.horizontal, 16)
            .frame(height: UI.s(48))

            Rectangle().fill(Color.difHairline).frame(height: 1)

            if rows.isEmpty {
                Text(store.hasMarks ? L("No flag matches", "没有匹配的标记")
                     : L("Nothing flagged. Right-click a line or a file to flag it.", "还没有标记。右键一行代码或一个文件，就可以标记它。"))
                    .font(.ui(size: 12.5))
                    .foregroundStyle(Color.difText3)
                    .frame(maxWidth: .infinity)
                    .frame(height: UI.s(64))
            } else {
                ScrollViewReader { proxy in
                    AsTallAsItsRows(most: 440) {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                    MarkRowView(row: row, digits: digits, project: several ? store.project(row.projectID)?.name : nil,
                                                isSelected: index == selected) { remove(row) }
                                        .contentShape(Rectangle())
                                        .onTapGesture { go(row) }
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    }
                    .onChange(of: selected) { _, index in
                        if rows.indices.contains(index) { proxy.scrollTo(rows[index].id) }
                    }
                    .onAppear {
                        selected = store.markRowAtCaret(rows)
                        if rows.indices.contains(selected) { proxy.scrollTo(rows[selected].id, anchor: .center) }
                    }
                }
            }

            Rectangle().fill(Color.difHairline).frame(height: 1)
            HStack(spacing: 14) {
                Hint(keys: "↑↓", text: L("Navigate", "选择"))
                Hint(keys: "↩", text: L("Go to", "跳转"))
                Spacer()
                if store.hasMarks {
                    Button(L("Unflag All", "全部取消")) {
                        store.dismissPopup()
                        store.clearAllMarks()
                    }
                    .buttonStyle(.plain)
                    .font(.ui(size: 11))
                    .foregroundStyle(Color.difText2)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: UI.s(30))
        }
        .onChange(of: query) { _, query in selected = store.markRowFound(store.markRows(query), query) }
    }

    private func move(_ delta: Int, in count: Int) {
        guard count > 0 else { return }
        selected = max(0, min(count - 1, selected + delta))
    }

    private func go(_ row: MarkRow) {
        store.dismissPopup(restoreFocus: false)
        store.goTo(row)
        store.viewer.focusCanvas()
    }

    private func remove(_ row: MarkRow) {
        store.removeMark(row)
        selected = max(0, min(selected, store.markRows(query).count - 1))
    }
}

private struct MarkRowView: View {
    var row: MarkRow
    var digits: Int
    var project: String?
    var isSelected: Bool
    var onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if let mark = row.mark {
                Text(String(mark.line + 1))
                    .font(.code(11.5))
                    .foregroundStyle(Color.difText)
                    .padding(.horizontal, 4)
                    .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.difWarning.opacity(0.36)))
                    .frame(width: UI.s(CGFloat(digits) * 7.5 + 10), alignment: .trailing)
                    .padding(.leading, UI.s(20))
                Text(mark.text.isEmpty ? L("(empty line)", "（空行）") : mark.text)
                    .font(.code(12))
                    .foregroundStyle(mark.text.isEmpty ? Color.difText3 : Color.difText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                let name = (row.path as NSString).lastPathComponent, directory = (row.path as NSString).deletingLastPathComponent
                FileIcon(path: row.path, size: 13)
                Text(name).font(.ui(size: 13)).foregroundStyle(Color.difText).lineLimit(1).layoutPriority(1)
                if row.isFlagged { MarkFlag() }
                Text(directory).font(.ui(size: 11.5)).foregroundStyle(Color.difText3).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 6)
            if row.mark != nil || row.isFlagged, hovering || isSelected {
                IconButton(symbol: "xmark", help: L("Unflag", "取消标记"), size: 9.5, action: onRemove)
            } else if row.mark == nil, let project {
                Text(project).font(.ui(size: 10.5)).foregroundStyle(Color.difText3).lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: UI.s(26))
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.difSelection : hovering ? Color.difSelection.opacity(0.4) : Color.clear)
                .padding(.horizontal, 6)
        )
        .onHover { hovering = $0 }
        .help(row.path)
    }
}
