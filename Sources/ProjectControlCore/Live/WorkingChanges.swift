import Foundation

/// What is changed in a folder since its last commit, or since an earlier one,
/// whoever changed it.
public struct WorkingChanges: Equatable, Sendable {
    public struct File: Equatable, Sendable, Identifiable {
        /// From the top of the repository.
        public var path: String
        public var kind: FileChange.Kind
        /// Not known to Git yet.
        public var isUntracked: Bool
        /// Nil for a file that is not text, or was not counted.
        public var added: Int?
        public var removed: Int?
        public var movedFrom: String?
        public var id: String { path }
        public init(path: String, kind: FileChange.Kind, isUntracked: Bool = false, added: Int? = nil, removed: Int? = nil, movedFrom: String? = nil) {
            self.path = path; self.kind = kind; self.isUntracked = isUntracked
            self.added = added; self.removed = removed; self.movedFrom = movedFrom
        }
    }
    /// The top of the repository.
    public var root: String
    public var branch: String?
    public var files: [File]
    /// Whether there are more than were read.
    public var isCut: Bool
    /// The commit it is compared with. Nil: the last one.
    public var since: String?
    public init(root: String, branch: String? = nil, files: [File] = [], isCut: Bool = false, since: String? = nil) {
        self.root = root; self.branch = branch; self.files = files; self.isCut = isCut; self.since = since
    }
    public var added: Int { files.compactMap(\.added).reduce(0, +) }
    public var removed: Int { files.compactMap(\.removed).reduce(0, +) }
}

extension GitClient {
    /// For reading changes and names, which can be long in a large project.
    public static let working = GitClient(timeout: .seconds(20), outputLimitBytes: 16 << 20)

    private static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    private static let maximumCountedBytes = 1 << 20

    /// The owner's own list of names that Git leaves out in every project.
    public static func ignoreList(in folder: String, environment: [String: String]) async -> String? { await OwnGit(folder: folder, environment: environment).ignoreList() }

    /// Nil when the folder is not in a Git repository. With `commit` it is all
    /// that came since that one, committed or not. `list`: the owner's own names
    /// that are left out.
    public func workingChanges(in folder: URL, since commit: String? = nil, ignoring list: String? = nil) async throws -> WorkingChanges? {
        guard let root = try? await optionalText(command: ["rev-parse", "--show-toplevel"], in: folder, acceptedFailureStatuses: [128], configurationOverrides: []),
              root.hasPrefix("/") else { return nil }
        let top = URL(fileURLWithPath: root, isDirectory: true)
        let overrides = try await neutralizingFilterConfiguration(in: top) + Self.leavingOut(list)
        let status = try await run(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"], in: top, configurationOverrides: overrides)
        var changes = Self.workingChanges(fromStatus: status.stdout, root: root)
        changes.isCut = status.stdoutWasTruncated
        if let commit, CloudGit.isCommit(commit[...]) {
            let names = try await run(["diff", "--name-status", "-z", "-M", "--no-ext-diff", "--no-textconv", commit, "--"], in: top, configurationOverrides: overrides)
            changes.files = Self.files(fromNames: names.stdout) + changes.files.filter(\.isUntracked)
            changes.files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            changes.isCut = changes.isCut || names.stdoutWasTruncated; changes.since = commit
        }
        let base = await base(in: top, overrides, changes.since)
        if let numbers = try? await run(["diff", "--numstat", "-z", "-M", "--no-ext-diff", "--no-textconv", base], in: top, configurationOverrides: overrides) {
            let counts = Self.counts(fromNumbers: numbers.stdout)
            for index in changes.files.indices {
                guard let count = counts[changes.files[index].path] else { continue }
                changes.files[index].added = count.added; changes.files[index].removed = count.removed
            }
        }
        let files = changes.files
        let lines = await Task.detached(priority: .utility) {
            files.prefix(400).map { file in file.isUntracked ? Self.untrackedText(top.appendingPathComponent(file.path)).map { $0.split(separator: "\n", omittingEmptySubsequences: false).count - ($0.hasSuffix("\n") ? 1 : 0) } : nil }
        }.value
        for (index, count) in lines.enumerated() where count != nil { changes.files[index].added = count; changes.files[index].removed = 0 }
        return changes
    }

    static func leavingOut(_ list: String?) -> [String] { list.map { ["core.excludesFile=" + $0] } ?? [] }

    /// The change of one file since what the others are compared with.
    public func workingDiff(of file: WorkingChanges.File, in changes: WorkingChanges) async throws -> FileChange {
        let top = URL(fileURLWithPath: changes.root, isDirectory: true)
        if file.isUntracked {
            let text = await Task.detached(priority: .userInitiated) { Self.untrackedText(top.appendingPathComponent(file.path)) }.value
            return FileChange(path: file.path, kind: .added, diff: text.map { DiffText.whole($0, isAdded: true) } ?? "")
        }
        let overrides = try await neutralizingFilterConfiguration(in: top)
        let names = [file.movedFrom, file.path].compactMap { $0 }.map { ":(top,literal)" + $0 }
        let output = try await run(["diff", "-M", "--no-color", "--no-ext-diff", "--no-textconv", await base(in: top, overrides, changes.since), "--"] + names, in: top, configurationOverrides: overrides)
        return FileChange(path: file.path, kind: file.kind, diff: String(decoding: output.stdout, as: UTF8.self), movedTo: nil)
    }

    /// What to compare with: the last commit, or nothing before the first one.
    private func base(in top: URL, _ overrides: [String], _ commit: String?) async -> String {
        if let commit { return commit }
        let head = try? await optionalText(command: ["rev-parse", "--verify", "--quiet", "HEAD"], in: top, acceptedFailureStatuses: [1, 128], configurationOverrides: overrides)
        return head == nil ? Self.emptyTree : "HEAD"
    }

    /// Text of a new file, unless it is large, not text, or not a plain file.
    static func untrackedText(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size <= maximumCountedBytes,
              let data = try? Data(contentsOf: url), !data.prefix(8_192).contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func workingChanges(fromStatus output: Data, root: String) -> WorkingChanges {
        var changes = WorkingChanges(root: root)
        var records = output.split(separator: 0, omittingEmptySubsequences: true).makeIterator()
        func text(_ data: Data.SubSequence) -> String { String(decoding: data, as: UTF8.self) }
        while let record = records.next() {
            let line = text(record)
            switch record.first {
            case UInt8(ascii: "#"):
                if line.hasPrefix("# branch.head ") {
                    let name = String(line.dropFirst(14))
                    changes.branch = name == "(detached)" ? nil : name
                }
            case UInt8(ascii: "1"), UInt8(ascii: "u"):
                // 1 XY sub mH mI mW hH hI path; u has two more fields.
                let fields = line.split(separator: " ", maxSplits: record.first == UInt8(ascii: "1") ? 8 : 10)
                guard fields.count > 2, let path = fields.last else { continue }
                changes.files.append(.init(path: String(path), kind: kind(fields[1])))
            case UInt8(ascii: "2"):
                let fields = line.split(separator: " ", maxSplits: 9)
                guard fields.count == 10 else { continue }
                changes.files.append(.init(path: String(fields[9]), kind: .moved, movedFrom: records.next().map(text)))
            case UInt8(ascii: "?"):
                changes.files.append(.init(path: String(line.dropFirst(2)), kind: .added, isUntracked: true))
            default: continue
            }
        }
        changes.files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return changes
    }

    /// `A`, `M`, `D` with one name each, and `R100` with the old and the new one.
    static func files(fromNames output: Data) -> [WorkingChanges.File] {
        var files: [WorkingChanges.File] = [], records = output.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }.makeIterator()
        while let state = records.next(), let path = records.next() {
            if state.hasPrefix("R") || state.hasPrefix("C") { if let now = records.next() { files.append(.init(path: now, kind: state.hasPrefix("R") ? .moved : .added, movedFrom: path)) } }
            else { files.append(.init(path: path, kind: kind(state[...]))) }
        }
        return files
    }

    private static func kind(_ state: Substring) -> FileChange.Kind {
        if state.contains("D") { return state.hasPrefix("A") ? .added : .deleted }
        return state.contains("A") ? .added : .edited
    }

    static func counts(fromNumbers output: Data) -> [String: (added: Int?, removed: Int?)] {
        var counts: [String: (added: Int?, removed: Int?)] = [:]
        var records = output.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }.makeIterator()
        while let record = records.next() {
            let fields = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { continue }
            // A moved file names both paths after an empty one.
            var path = String(fields[2])
            if path.isEmpty { _ = records.next(); path = records.next() ?? "" }
            counts[path] = (Int(fields[0]), Int(fields[1]))
        }
        return counts
    }
}

/// The names of a project's files, for naming one in a prompt.
public enum ProjectFiles {
    static let maximumFiles = 60_000
    private static let skipped: Set<String> = ["node_modules", ".git", ".build", "DerivedData", "build", "dist", "target", "Pods", ".venv", "venv", "__pycache__"]

    /// Paths from `folder` on. In a repository, what Git ignores is left out.
    public static func list(in folder: URL) async -> [String] {
        if let output = try? await GitClient.working.run(["ls-files", "-z", "--cached", "--others", "--exclude-standard"], in: folder, configurationOverrides: []) {
            // A file in a merge conflict is listed more than once.
            var seen = Set<Substring>()
            return String(decoding: output.stdout, as: UTF8.self).split(separator: "\0").filter { seen.insert($0).inserted }.prefix(maximumFiles).map(String.init)
        }
        return await Task.detached(priority: .userInitiated) { walk(folder) }.value
    }

    private static func walk(_ folder: URL) -> [String] {
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        guard let files = FileManager.default.enumerator(at: URL(fileURLWithPath: base, isDirectory: true), includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var result: [String] = [], looked = 0
        while let url = files.nextObject() as? URL {
            looked += 1
            if result.count >= maximumFiles || looked > maximumFiles * 2 { break }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if skipped.contains(url.lastPathComponent) || files.level > 12 { files.skipDescendants() }
                continue
            }
            let path = url.standardizedFileURL.path
            if path.hasPrefix(base + "/") { result.append(String(path.dropFirst(base.count + 1))) }
        }
        return result
    }

    /// The best matches: the file's name counts more than its folders, and
    /// letters in a row more than letters apart.
    public static func matching(_ query: String, in files: [String], limit: Int = 12) -> [String] {
        let wanted = query.lowercased()
        guard !wanted.isEmpty else { return Array(files.sorted { depth($0) == depth($1) ? $0 < $1 : depth($0) < depth($1) }.prefix(limit)) }
        var scored: [(score: Int, path: String)] = []
        for path in files {
            if let score = score(wanted, path.lowercased()) { scored.append((score, path)) }
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : ($0.path.count != $1.path.count ? $0.path.count < $1.path.count : $0.path < $1.path) }
            .prefix(limit).map(\.path)
    }

    private static func depth(_ path: String) -> Int { path.utf8.reduce(0) { $0 + ($1 == UInt8(ascii: "/") ? 1 : 0) } }

    private static func score(_ wanted: String, _ path: String) -> Int? {
        let name = path.split(separator: "/").last ?? ""
        if name == wanted { return 1_000 }
        if name.hasPrefix(wanted) { return 800 }
        if name.contains(wanted) { return 600 }
        if path.contains(wanted) { return 400 }
        var rest = path[...]
        for letter in wanted {
            guard let index = rest.firstIndex(of: letter) else { return nil }
            rest = rest[rest.index(after: index)...]
        }
        return 100
    }
}
