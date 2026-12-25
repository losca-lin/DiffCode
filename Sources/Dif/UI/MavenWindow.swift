import AppKit
import SwiftUI

/// One module of the tree, with the three groups IntelliJ shows above its modules.
private struct MavenNodeView: View {
    var node: MavenProject
    var runner: MavenRunner
    @Binding var shownGroups: Set<String>
    @Binding var closed: Set<String>
    @Binding var selected: String?
    var depth: Int

    private var pom: MavenPom { node.pom }
    private var key: String { pom.url.path }
    private var isOpen: Bool { !closed.contains(key) }
    private var indent: CGFloat { CGFloat(depth) * 12 }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            DisclosureGroup(isExpanded: Binding(get: { isOpen }, set: { open in
                if open { closed.remove(key) } else { closed.insert(key) }
            })) {
                group("lifecycle", L("Lifecycle", "生命周期"), symbol: "gearshape") {
                    ForEach(MavenLifecycle.phases, id: \.self) { phase in
                        goal(phase)
                    }
                    ForEach(MavenLifecycle.extras, id: \.self) { name in
                        goal(name)
                    }
                }
                if !pom.plugins.isEmpty {
                    group("plugins", L("Plugins", "插件"), symbol: "puzzlepiece.extension") {
                        ForEach(Array(pom.plugins.enumerated()), id: \.offset) { _, plugin in
                            row { Text(plugin).font(.ui(size: 11.5)).foregroundStyle(Color.difText2) }
                        }
                    }
                }
                if !pom.dependencies.isEmpty {
                    group("dependencies", L("Dependencies", "依赖项"), symbol: "shippingbox") {
                        ForEach(pom.dependencies) { dependency in
                            row {
                                Text(dependency.label).font(.ui(size: 11.5)).foregroundStyle(Color.difText2)
                                Text(dependency.detail).font(.ui(size: 10.5)).foregroundStyle(Color.difText3)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "m.square")
                        .font(.ui(size: 11, weight: .semibold))
                        .foregroundStyle(Color.difAccent)
                    Text(pom.label)
                        .font(.ui(size: 12, weight: .medium))
                        .foregroundStyle(Color.difText)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .padding(.leading, 2 + indent)
        }
    }

    private func group<Content: View>(_ id: String, _ title: String, symbol: String,
                                      @ViewBuilder content: @escaping () -> Content) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { shownGroups.contains(id) }, set: { open in
            if open { shownGroups.insert(id) } else { shownGroups.remove(id) }
        })) {
            VStack(alignment: .leading, spacing: 2) { content() }
                .padding(.vertical, 2)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.ui(size: 10.5))
                    .foregroundStyle(Color.difText3)
                Text(title)
                    .font(.ui(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.difText2)
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, 12 + indent)
    }

    /// A goal that runs for this module's pom when it is clicked. The one last run keeps a faint fill and a line under
    /// its name, as IDEA marks the goal it ran; a goal the skip-tests switch leaves nothing to do in says so.
    private func goal(_ name: String) -> some View {
        let skipped = runner.isSkipped(name)
        // A goal the switch leaves out runs nothing, so it is not marked as the one last run either.
        let last = !skipped && runner.isLastRun(goal: name, pom: pom.url)
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                Text(name)
                    .font(.ui(size: 11.5))
                    // A goal that runs is white, as IDEA writes it; one the skip-tests switch leaves nothing to do in
                    // is grey and struck through, through the middle of the word.
                    .foregroundStyle(skipped ? Color.difText3 : Color.difText)
                    .strikethrough(skipped, color: Color.difText3)
                    .underline(last, color: lastColor)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 1)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(selected == goalKey(name) ? Color.difSelection
                          : last ? Color.difAccent.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        // A double-click runs the goal, as IDEA's do.
        .onTapGesture(count: 2) {
            selected = goalKey(name)
            guard !runner.running else { return }
            runner.run(pom: pom.url, goals: name.split(separator: " ").map(String.init),
                       projectRoot: pom.url.deletingLastPathComponent())
        }
        .onTapGesture { selected = goalKey(name) }
        .help(runner.running ? L("A run is in flight", "有构建正在运行") : L("Double-click to run \(name)", "双击运行 \(name)"))
        .padding(.leading, 22 + indent)
    }

    /// A goal's own key: the module, the group and the goal — two goals of one module are two rows.
    private func goalKey(_ name: String) -> String { "\(key)|goal|\(name)" }

    private var lastColor: Color {
        switch runner.lastStatus {
        case .none: return .difAccent
        case 0: return .green
        default: return .red
        }
    }

    private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) { content(); Spacer(minLength: 0) }
            .padding(.leading, 10)
    }
}

/// The Maven panel, docked at the right of the window as IntelliJ's tool window is: the modules above, what Maven
/// printed below, and nothing written to the repository.
struct MavenSidePanel: View {
    var root: URL
    var runner: MavenRunner
    /// How wide the panel is, dragged by its left edge.
    @Binding var width: CGFloat
    @Binding var shown: Bool

    @State private var tree: MavenProject?
    @State private var shownGroups: Set<String> = ["lifecycle", "plugins", "dependencies"]
    @State private var closed: Set<String> = []
    /// The row a click picked: it stays lit, so it is plain which goal a double-click would run.
    @State private var selected: String?
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Color.difHairline)
            toolbar
            Divider().overlay(Color.difHairline)
            if let tree {
                VStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            moduleRows(tree)
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                    }
                    Divider().overlay(Color.difHairline)
                    output.frame(height: 200)
                }
            } else {
                VStack(spacing: 8) {
                    Text(L("No pom.xml in this project", "这个项目里没有 pom.xml"))
                        .font(.ui(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.difText2)
                    Button(L("Look again", "重新查找")) { load() }
                        .buttonStyle(.plain)
                        .font(.ui(size: 12, weight: .semibold))
                        .foregroundStyle(Color.difAccent)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.difWindow)
        .onAppear { if !loaded { load() } }
        // Switching projects means other poms: read them, not the ones from before.
        .onChange(of: root) { _, _ in
            closed = []
            shownGroups = ["lifecycle", "plugins", "dependencies"]
            load()
        }
    }

    /// The tree, flattened so a fold in one module does not rebuild the others.
    private func moduleRows(_ rootProject: MavenProject) -> some View {
        var rows: [(MavenProject, Int)] = []
        func walk(_ node: MavenProject, _ depth: Int) {
            rows.append((node, depth))
            guard !closed.contains(node.pom.url.path) else { return }
            for child in node.children { walk(child, depth + 1) }
        }
        walk(rootProject, 0)
        return ForEach(Array(rows.enumerated()), id: \.offset) { _, pair in
            MavenNodeView(node: pair.0, runner: runner, shownGroups: $shownGroups, closed: $closed,
                          selected: $selected, depth: pair.1)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            // The project's folder beside the title: two projects can hold modules of the same name.
            Text("\(L("Maven", "Maven")) — \(root.lastPathComponent)")
                .font(.ui(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.difText)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            IconButton(symbol: "xmark", help: L("Hide the Maven panel", "收起 Maven 面板"), size: 10) {
                shown = false
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "arrow.clockwise", help: L("Reload poms", "重新读取 pom"), size: 12) { load() }
            IconButton(symbol: anythingOpen ? "rectangle.compress.vertical" : "rectangle.expand.vertical",
                       help: anythingOpen ? L("Collapse all", "全部折叠") : L("Expand all", "全部展开"), size: 12) {
                if anythingOpen {
                    closed = Set(tree?.all.map(\.pom.url.path) ?? [])
                    shownGroups = []
                } else {
                    closed = []
                    shownGroups = ["lifecycle", "plugins", "dependencies"]
                }
            }
            Divider().frame(height: 14).overlay(Color.difHairline)
            IconButton(symbol: "play.fill", help: L("Run the last goal", "运行上一次的目标"), size: 12,
                       isEnabled: !runner.running && tree != nil) { runDefault() }
            IconButton(symbol: "stop.fill", help: L("Stop the run", "停止运行"), size: 12,
                       isEnabled: runner.running) { runner.stop() }
            Divider().frame(height: 14).overlay(Color.difHairline)
            IconButton(symbol: runner.skipTests ? "checkmark.square" : "square",
                       help: L("Skip tests", "跳过测试"), isActive: runner.skipTests, size: 12) {
                runner.skipTests.toggle()
            }
            Text(L("Skip tests", "跳过测试"))
                .font(.ui(size: 11))
                .foregroundStyle(Color.difText3)
            Spacer(minLength: 4)
            if runner.running { ProgressView().controlSize(.mini) }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
    }

    private var output: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(L("Output", "输出"))
                    .font(.ui(size: 11, weight: .semibold))
                    .foregroundStyle(Color.difText2)
                Spacer()
                if runner.running {
                    Text(L("Running…", "运行中…"))
                        .font(.ui(size: 10.5))
                        .foregroundStyle(Color.difText3)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            ScrollViewReader { proxy in
                ScrollView {
                    Text(runner.output.isEmpty ? L("Run a goal to see what Maven says.", "运行一个目标，看 Maven 输出。") : runner.output)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(runner.output.isEmpty ? Color.difText3 : Color.difText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .id("maven-bottom")
                }
                // No text selection here: a selectable Text brings the system's own right-click menu (Look Up, Services…)
                // which would hide this one. Copying all of the log and emptying it live here instead.
                .contextMenu {
                    Button(L("Copy All", "复制全部")) { copyOutput() }
                        .disabled(runner.output.isEmpty)
                    Button(L("Clear Output", "清空输出")) { runner.clearOutput() }
                        .disabled(runner.output.isEmpty)
                }
                .onChange(of: runner.output) { _, _ in
                    withAnimation(.linear(duration: 0.1)) { proxy.scrollTo("maven-bottom", anchor: .bottom) }
                }
            }
        }
        .background(Color.difElevated)
    }

    private var anythingOpen: Bool {
        guard let tree else { return false }
        return tree.all.contains { !closed.contains($0.pom.url.path) } || !shownGroups.isEmpty
    }

    private func runDefault() {
        guard let tree else { return }
        runner.run(pom: tree.pom.url, goals: (runner.lastGoal ?? "validate").split(separator: " ").map(String.init),
                   projectRoot: root)
    }

    private func load() {
        loaded = true
        tree = MavenReader.readAll(projectRoot: root)
    }

    private func copyOutput() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(runner.output, forType: .string)
    }
}

/// The panel's left edge, dragged to make it wider or narrower.
struct MavenResizeHandle: View {
    @Binding var width: CGFloat
    @State private var start: CGFloat?

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 7)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture()
                    .onChanged { value in
                        let from = start ?? width
                        if start == nil { start = from }
                        width = min(max(from - value.translation.width, 260), 900)
                    }
                    .onEnded { _ in start = nil }
            )
    }
}

/// The windows themselves: one per project, brought back to the front rather than opened twice.
@MainActor
final class MavenWindows {
    static let shared = MavenWindows()
    private var runners: [String: MavenRunner] = [:]

    /// The runner for a project, made the first time it is asked for.
    func runner(for project: URL) -> MavenRunner {
        let key = project.standardizedFileURL.path
        if let existing = runners[key] { return existing }
        let runner = MavenRunner()
        runners[key] = runner
        return runner
    }

    /// Opens a project's window if it is not open, and runs a goal on its root pom.
    func run(goal: String, for project: URL) {
        show(project: project)
        guard let tree = MavenReader.readAll(projectRoot: project) else { return }
        runner(for: project).run(pom: tree.pom.url, goals: goal.split(separator: " ").map(String.init), projectRoot: project)
    }

    /// The panel lives in the window now (#Maven as a side panel), so showing one is only having its runner ready.
    func show(project: URL) {
        _ = runner(for: project)
    }
}
