import SwiftUI

/// The repository's work trees as git lists them: where each one is, what it holds, and what may be done to it — the
/// manner of IntelliJ's Git ▸ Worktrees, in the shape of this app's other popups.
struct WorktreesView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var model = store.worktrees
        let offers = store.worktreeOffers
        VStack(spacing: 0) {
            titleRow(model)
            Rectangle().fill(Color.difHairline).frame(height: 1)
            if model.entries.isEmpty {
                emptyRow(model)
            } else {
                rows(model, selection: $model.selection)
            }
            Rectangle().fill(Color.difHairline).frame(height: 1)
            footer(offers)
        }
        .frame(width: UI.s(560))
    }

    /// What the list is of, and the way out.
    private func titleRow(_ model: WorktreesModel) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "square.on.square")
                .font(.ui(size: 14, weight: .medium))
                .foregroundStyle(Color.difText2)
            Text(L("Worktrees", "worktree"))
                .font(.ui(size: 15, weight: .semibold))
                .foregroundStyle(Color.difText)
            if let main = model.main {
                // Which repository they are of, when the window is of one this person may not have in mind.
                Text(main.url.displayPath)
                    .font(.ui(size: 11.5))
                    .foregroundStyle(Color.difText3)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(main.url.displayPath)
            }
            Spacer(minLength: 8)
            if model.loading { ProgressView().controlSize(.small).scaleEffect(0.7) }
            EscButton { store.dismissPopup() }
        }
        .padding(.horizontal, 16)
        .frame(height: UI.s(48))
    }

    /// Nothing to list: git is still being asked, or it knows of no work tree to show.
    private func emptyRow(_ model: WorktreesModel) -> some View {
        Text(model.loading ? L("Asking git…", "正在向 git 查询…")
                           : L("No work trees: git lists none for this repository", "没有 worktree：git 没有列出这个仓库的"))
            .font(.ui(size: 12.5))
            .foregroundStyle(Color.difText3)
            .frame(maxWidth: .infinity)
            .frame(height: UI.s(64))
    }

    private func rows(_ model: WorktreesModel, selection: Binding<String?>) -> some View {
        KeyboardList(rows: model.entries,
                     selection: selection,
                     focusToken: model.focusToken,
                     rowHeight: 24,
                     onKey: { event, entry in
                         // The keys the arrows do not take: Return (and the keypad's) opens the work tree picked,
                         // ⌫ removes it.
                         switch event.keyCode {
                         case 36, 76:
                             guard entry != nil else { return false }
                             store.openSelectedWorktree()
                             return true
                         case 51, 117:
                             guard entry != nil else { return false }
                             store.removeSelectedWorktree()
                             return true
                         default:
                             return false
                         }
                     }) { entry, _, _ in
                         WorktreeRow(entry: entry)
                     }
        // As tall as its work trees, up to what a card of this window is: a repository with one has a short window,
        // and one with fifteen has a list that scrolls.
        .frame(height: UI.s(CGFloat(min(model.entries.count, Self.mostRows)) * 24 + 8))
    }

    /// The work trees a window of this height shows before the list scrolls.
    private static let mostRows = 12

    private func footer(_ offers: WorktreeOffers) -> some View {
        HStack(spacing: 14) {
            WorktreeHint(keys: "↑↓", text: L("Navigate", "选择"))
            WorktreeHint(keys: "↩", text: L("Open", "打开"))
            WorktreeHint(keys: "⌫", text: L("Remove", "删除"))
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                IconButton(symbol: "plus", help: L("New Worktree…", "新建 worktree…"), size: 12,
                           isEnabled: offers.canNew) { store.newWorktreeFromWindow() }
                IconButton(symbol: "arrow.up.forward.app", help: L("Open as a Project", "作为项目打开"), size: 12,
                           isEnabled: offers.canOpen) { store.openSelectedWorktree() }
                IconButton(symbol: "doc.on.doc", help: L("Copy Path", "复制路径"), size: 12,
                           isEnabled: offers.canCopyPath) { store.copySelectedWorktreePath() }
                IconButton(symbol: "trash", help: L("Remove Worktree", "删除 worktree"), size: 12,
                           isEnabled: offers.canRemove) { store.removeSelectedWorktree() }
                // Only when git has one whose folder is gone: nothing else is a work tree to prune.
                IconButton(symbol: "scissors", help: L("Prune Worktrees Whose Folders Are Gone", "清理文件夹已不存在的 worktree"),
                           size: 12, isEnabled: offers.canPrune) { store.pruneWorktrees() }
                IconButton(symbol: "arrow.clockwise", help: L("Reload", "刷新"), size: 12) { store.reloadWorktrees() }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: UI.s(32))
    }
}

/// A row: where the work tree is, the branch it holds or the commit it is detached at, that commit, and its state.
private struct WorktreeRow: View {
    var entry: WorktreeEntry

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.isMain ? "folder" : "square.on.square")
                .font(.ui(size: 11, weight: .medium))
                .foregroundStyle(entry.isMain ? Color.difText2 : Color.difText3)
                .frame(width: UI.s(14))
            Text(entry.folder)
                .font(.ui(size: 12))
                .foregroundStyle(entry.isOpenable || entry.isMain ? Color.difText : Color.difText2)
                .lineLimit(1)
                // A path keeps its end, which is the folder's name, and its start, which is where it is.
                .truncationMode(.middle)
                // The column that moves: the three after it are of one width, so that they line up down the list.
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(entry.branch)
                .font(.ui(size: 11.5, weight: .medium))
                .foregroundStyle(Color.difText2)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: UI.s(104), alignment: .leading)
            Text(entry.head)
                .font(.ui(size: 10.5, design: .monospaced))
                .foregroundStyle(Color.difText3)
                .frame(width: UI.s(56), alignment: .leading)
            Text(entry.state)
                .font(.ui(size: 10.5))
                .foregroundStyle(entry.isLocked || entry.isPrunable ? Color.difWarning : Color.difText3)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: UI.s(124), alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .help(entry.tip)
    }
}

/// A key and what it does, under the list (`Hint` in Popups.swift is that list's own).
private struct WorktreeHint: View {
    var keys: String
    var text: String

    var body: some View {
        HStack(spacing: 4) {
            KeyCaps(shortcut: keys, size: 10)
            Text(text).font(.ui(size: 11)).foregroundStyle(Color.difText3)
        }
    }
}
