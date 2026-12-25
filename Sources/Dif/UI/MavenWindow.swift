import AppKit
import SwiftUI

/// The Maven tool window: a project's modules with their lifecycle, plugins and dependencies on the left, and what
/// Maven printed on the right. It stands beside the main window, as IntelliJ's Maven window stands beside the editor,
/// and reads one project's poms — nothing here writes to the repository.
struct MavenPanel: View {
    var root: URL
    /// Kept by `MavenWindows`, so a goal can be started from outside the window as well (the debug hooks do).
    var runner: MavenRunner
    @State private var tree: MavenProject?
    @State private var shownGroups: Set<String> = ["lifecycle", "plugins", "dependencies"]
    @State private var outputShown = true
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(Color.difHairline)
            if let tree {
                HSplitView {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            MavenNodeView(node: tree, runner: runner, shown: $shownGroups)
                                .padding(.vertical, 4)
                        }
                        .padding(.horizontal, 6)
                    }
                    .frame(minWidth: 240, idealWidth: 300)
                    if outputShown {
                        output
                            .frame(minWidth: 280)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Text(L("No pom.xml in this project", "这个项目里没有 pom.xml"))
                        .font(.ui(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.difText2)
                    Text(L("A Maven project has a pom.xml at its root, or in a folder up to four deep.",
                           "Maven 项目的根目录有 pom.xml，或者在其下四层内的文件夹里。"))
                        .font(.ui(size: 11.5))
                        .foregroundStyle(Color.difText3)
                        .multilineTextAlignment(.center)
                    Button(L("Look again", "重新查找")) { load() }
                        .buttonStyle(.plain)
                        .font(.ui(size: 12, weight: .semibold))
                        .foregroundStyle(Color.difAccent)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.difWindow)
        .onAppear { if !loaded { load() } }
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "arrow.clockwise", help: L("Reload poms", "重新读取 pom"), size: 12) { load() }
            IconButton(symbol: "play.fill", help: L("Run the selected goal", "运行所选目标"), size: 12,
                       isEnabled: !runner.running && tree != nil) {
                guard let tree else { return }
                runner.run(pom: tree.pom.url, goals: [runner.skipTests ? "clean" : "clean"], projectRoot: root)
            }
            if runner.running {
                IconButton(symbol: "stop.fill", help: L("Stop", "停止"), size: 12) { runner.stop() }
            }
            Divider().frame(height: 14).overlay(Color.difHairline)
            // The one switch IntelliJ puts in this window's toolbar: tests run or are left out.
            IconButton(symbol: runner.skipTests ? "checkmark.square" : "square",
                       help: L("Skip tests", "跳过测试"), isActive: runner.skipTests, size: 12) {
                runner.skipTests.toggle()
            }
            Text(L("Skip tests", "跳过测试"))
                .font(.ui(size: 11))
                .foregroundStyle(Color.difText3)
            Spacer(minLength: 6)
            if runner.running {
                ProgressView().controlSize(.small)
            }
            IconButton(symbol: outputShown ? "rectangle.bottomthird.inset.filled" : "rectangle",
                       help: L("Show output", "显示输出"), isActive: outputShown, size: 12) {
                outputShown.toggle()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
    }

    private var output: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(L("Output", "输出"))
                    .font(.ui(size: 11, weight: .semibold))
                    .foregroundStyle(Color.difText2)
                Spacer()
                if !runner.output.isEmpty {
                    Button(L("Clear", "清空")) { runner.output = "" }
                        .buttonStyle(.plain)
                        .font(.ui(size: 11))
                        .foregroundStyle(Color.difText3)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            ScrollViewReader { proxy in
                ScrollView {
                    Text(runner.output.isEmpty ? L("Run a goal to see what Maven says.", "运行一个目标，看 Maven 输出。") : runner.output)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(runner.output.isEmpty ? Color.difText3 : Color.difText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .id("bottom")
                }
                .onChange(of: runner.output) { _, _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
        .background(Color.difElevated)
    }

    private func load() {
        loaded = true
        tree = MavenReader.readAll(projectRoot: root)
    }
}

/// One module of the tree, with the three groups IntelliJ shows above its modules.
private struct MavenNodeView: View {
    var node: MavenProject
    var runner: MavenRunner
    @Binding var shown: Set<String>
    @State private var open = true

    private var pom: MavenPom { node.pom }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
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
                        HStack(spacing: 6) {
                            Text(plugin)
                                .font(.ui(size: 11.5))
                                .foregroundStyle(Color.difText2)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 10)
                    }
                }
            }
            if !pom.dependencies.isEmpty {
                group("dependencies", L("Dependencies", "依赖项"), symbol: "shippingbox") {
                    ForEach(pom.dependencies) { dependency in
                        HStack(spacing: 6) {
                            Text(dependency.label)
                                .font(.ui(size: 11.5))
                                .foregroundStyle(Color.difText2)
                            Text(dependency.detail)
                                .font(.ui(size: 10.5))
                                .foregroundStyle(Color.difText3)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 10)
                    }
                }
            }
            ForEach(Array(node.children.enumerated()), id: \.offset) { _, child in
                MavenNodeView(node: child, runner: runner, shown: $shown)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "m.square")
                    .font(.ui(size: 11, weight: .semibold))
                    .foregroundStyle(Color.difAccent)
                Text(pom.label)
                    .font(.ui(size: 12, weight: .medium))
                    .foregroundStyle(Color.difText)
                Text(pom.coordinate)
                    .font(.ui(size: 10.5))
                    .foregroundStyle(Color.difText3)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .padding(.leading, 2)
    }

    /// A named group whose contents fold away, the way the three groups above the modules fold.
    private func group<Content: View>(_ id: String, _ title: String, symbol: String,
                                      @ViewBuilder content: @escaping () -> Content) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { shown.contains(id) }, set: { open in
            if open { shown.insert(id) } else { shown.remove(id) }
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
        .padding(.leading, 14)
    }

    /// A goal that runs for this module's pom when it is clicked.
    private func goal(_ name: String) -> some View {
        Button {
            runner.run(pom: pom.url, goals: name.split(separator: " ").map(String.init), projectRoot: pom.url.deletingLastPathComponent())
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "play.circle")
                    .font(.ui(size: 10))
                    .foregroundStyle(Color.difText3)
                Text(name)
                    .font(.ui(size: 11.5))
                    .foregroundStyle(Color.difText2)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(runner.running)
        .padding(.leading, 10)
    }
}

/// The windows themselves: one per project, brought back to the front rather than opened twice.
@MainActor
final class MavenWindows {
    static let shared = MavenWindows()
    private var windows: [String: NSWindow] = [:]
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

    func show(project: URL) {
        let key = project.standardizedFileURL.path
        if let window = windows[key] {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = L("Maven", "Maven")
        window.minSize = NSSize(width: 520, height: 320)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.backgroundColor = Palette.window
        let host = NSHostingView(rootView: MavenPanel(root: project, runner: runner(for: project)))
        host.sizingOptions = []
        window.contentView = host
        window.center()
        windows[key] = window
        window.makeKeyAndOrderFront(nil)
    }
}
