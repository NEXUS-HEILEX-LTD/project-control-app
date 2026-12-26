import Foundation

/// Which folders the owner already trusts in Claude Code. Its record is only
/// read, never changed.
public enum FolderTrust {
    static let maximumBytes = 64 << 20

    /// `home` is the owner's home folder. With `CLAUDE_CONFIG_DIR` set, the
    /// record lies there.
    public static func claudeFolders(home: URL, environment: [String: String]) -> Set<String> {
        let folder = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) } ?? home
        let file = folder.appendingPathComponent(".claude.json")
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximumBytes,
              let data = try? Data(contentsOf: file), let json = try? RuntimeJSON.parse(data) else { return [] }
        return Set((json["projects"].objectValue ?? [:]).filter { $0.value["hasTrustDialogAccepted"].boolValue == true }.map(\.key))
    }

    /// Trust covers the folder it was given for and everything in it. The home
    /// folder and the disk itself are too wide to count for what they contain.
    public static func covers(_ trusted: some Sequence<String>, folder: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> Bool {
        let folder = canonical(folder)
        return trusted.contains { entry in
            let entry = canonical(entry)
            if entry == folder { return true }
            return entry != "/" && entry != canonical(home) && entry != "/Users" && folder.hasPrefix(entry + "/")
        }
    }

    /// Those of many folders that are covered. Every entry is read once.
    public static func covered(_ folders: some Sequence<String>, by trusted: some Sequence<String>, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> Set<String> {
        // Some are too wide to count for what they contain.
        let all = Set(trusted.map(canonical)), around = all.subtracting(["/", "/Users", canonical(home)])
        return Set(folders.filter { folder in
            var path = canonical(folder)
            if all.contains(path) { return true }
            while let end = path.lastIndex(of: "/"), end > path.startIndex {
                path = String(path[..<end])
                if around.contains(path) { return true }
            }
            return false
        })
    }

    public static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Where a folder really lies, as the system itself says it. Sandboxes go by
    /// this name. Nil: it is not there.
    public static func real(_ path: String) -> String? {
        guard path.hasPrefix("/"), let found = realpath(path, nil) else { return nil }
        defer { free(found) }
        return String(cString: found)
    }
}

/// Reads the search path of the owner's own login shell. An app opened from
/// the Finder gets only the system's folders, so a server that needs `node`
/// or a tool from Homebrew would not start in a session here.
public enum LoginShell {
    private static let mark = "project-control-path"

    /// Nil when the shell did not answer in time.
    public static func searchPath(shell: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment, timeout: Double = 6) async -> String? {
        guard let shell = shell ?? ownShell, FileManager.default.isExecutableFile(atPath: shell) else { return nil }
        // The shell reads the owner's own start files, as a Terminal window
        // does. Only the path is taken from its answer.
        let script = "printf '\\n%s=%s\\n' \(mark) \"$PATH\""
        guard let answer = try? await RuntimeProcessProbe.run(executable: shell, arguments: ["-l", "-i", "-c", script], environment: environment, timeout: timeout) else { return nil }
        return path(from: answer.1)
    }

    static func path(from output: String) -> String? {
        guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix(mark + "=") }) else { return nil }
        let folders = line.dropFirst(mark.count + 1).split(separator: ":").filter { $0.hasPrefix("/") }
        return folders.isEmpty ? nil : folders.joined(separator: ":")
    }

    static var ownShell: String? {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return nil }
        return String(cString: shell)
    }

    /// The shell's folders first, then those that are missing.
    public static func joined(_ first: String?, _ second: String?) -> String {
        var seen = Set<Substring>()
        return [first, second, "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"].compactMap { $0 }
            .flatMap { $0.split(separator: ":") }.filter { seen.insert($0).inserted }.joined(separator: ":")
    }
}
