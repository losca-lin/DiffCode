import Foundation

/// Who changed which files between the two ends of a comparison (#213). A commit's files are its author's, and those of
/// whom its message names as co-authors: of a squash, that is all git knows.
struct ChangeAuthors: Equatable, Sendable {
    private struct Person: Equatable {
        var author: LogAuthor
        var paths: Set<String> = []
    }

    private var people: [Person] = []
    /// One person may have several addresses, and an address several names: the same address or the same name is the same
    /// person. In lower case.
    private var byEmail: [String: Int] = [:]
    private var byName: [String: Int] = [:]

    private func index(of author: LogAuthor) -> Int? {
        (author.email.isEmpty ? nil : byEmail[author.email.lowercased()]) ?? (author.name.isEmpty ? nil : byName[author.name.lowercased()])
    }

    mutating func add(_ author: LogAuthor, _ paths: some Sequence<String>) {
        guard !(author.name.isEmpty && author.email.isEmpty) else { return }
        let index = index(of: author) ?? people.count
        if index == people.count { people.append(Person(author: LogAuthor(name: author.name, email: author.email))) }
        if !author.email.isEmpty, byEmail[author.email.lowercased()] == nil { byEmail[author.email.lowercased()] = index }
        if !author.name.isEmpty, byName[author.name.lowercased()] == nil { byName[author.name.lowercased()] = index }
        people[index].paths.formUnion(paths)
    }

    /// Those who changed any of `changes`, with how many of them (as `commits`), most files first.
    func authors(of changes: [FileChange]) -> [LogAuthor] {
        let found: [LogAuthor] = people.compactMap { person in
            var author = person.author
            author.commits = changes.count { Self.changed(person, $0) }
            return author.commits > 0 ? author : nil
        }
        // Those with as many files stay in the order of their commits, newest first.
        return found.enumerated().sorted { a, b in
            a.element.commits != b.element.commits ? a.element.commits > b.element.commits : a.offset < b.offset
        }.map(\.element)
    }

    /// The files of `changes` that `author` changed.
    func files(of author: LogAuthor, in changes: [FileChange]) -> [FileChange] {
        guard let index = index(of: author) else { return [] }
        return changes.filter { Self.changed(people[index], $0) }
    }

    /// Whether they are the same person here.
    func isSame(_ a: LogAuthor, _ b: LogAuthor) -> Bool {
        guard let first = index(of: a), let second = index(of: b) else { return a.isSame(as: b) }
        return first == second
    }

    private static func changed(_ person: Person, _ change: FileChange) -> Bool {
        person.paths.contains(change.path) || change.oldPath.map(person.paths.contains) == true
    }

    /// What `Git.changeAuthors` reads: for each commit, newest first, its author, address and message, and its files.
    static let logFormat = "%x01%aN%x02%aE%x02%b%x03"

    static func parse(_ log: Data) -> ChangeAuthors {
        var result = ChangeAuthors()
        // What a file is called at the newer end, by the name it had before: a file changed first and renamed later is the
        // one listed.
        var later: [String: String] = [:]
        for commit in log.split(separator: 1) {
            guard let end = commit.firstIndex(of: 3) else { continue }
            let head = commit[..<end].split(separator: 2, maxSplits: 2, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard head.count == 3 else { continue }
            var paths: Set<String> = [], renamed: [(from: String, to: String)] = []
            var fields = commit[commit.index(after: end)...].split(separator: 0).map { String(decoding: $0, as: UTF8.self) }[...]
            // git starts the list of files on a line of its own.
            while let kind = fields.popFirst()?.trimmingCharacters(in: .newlines) {
                guard !kind.isEmpty else { continue }
                guard let path = fields.popFirst() else { break }
                guard kind.hasPrefix("R") || kind.hasPrefix("C") else { paths.insert(later[path] ?? path); continue }
                guard let new = fields.popFirst() else { break }
                paths.insert(later[new] ?? new)
                if kind.hasPrefix("R") { renamed.append((path, later[new] ?? new)) }
            }
            for (from, to) in renamed { later[from] = to }
            result.add(LogAuthor(name: head[0], email: head[1]), paths)
            for author in coAuthors(in: head[2]) { result.add(author, paths) }
        }
        return result
    }

    /// Those a commit message names in lines of "Co-authored-by: Name <address>".
    static func coAuthors(in message: String) -> [LogAuthor] {
        message.split(whereSeparator: \.isNewline).compactMap { line in
            let line = line.trimmingCharacters(in: .whitespaces), key = "co-authored-by:"
            guard line.lowercased().hasPrefix(key) else { return nil }
            let who = line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
            guard who.hasSuffix(">"), let open = who.lastIndex(of: "<") else { return who.isEmpty ? nil : LogAuthor(name: who, email: "") }
            return LogAuthor(name: who[..<open].trimmingCharacters(in: .whitespaces),
                             email: who[who.index(after: open)..<who.index(before: who.endIndex)].trimmingCharacters(in: .whitespaces))
        }
    }
}

extension Git {
    /// Who changed what in the commits `revisions` name. Merges are left out: what they bring in is in other commits.
    static func changeAuthors(_ revisions: [String], in dir: URL) async -> ChangeAuthors? {
        guard let log = try? await run(["log", "--topo-order", "--no-merges", "-z", "-M", "--name-status", "--format=" + ChangeAuthors.logFormat]
                                       + revisions + ["--"], in: dir) else { return nil }
        return ChangeAuthors.parse(log)
    }
}
