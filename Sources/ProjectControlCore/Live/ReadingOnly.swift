import Foundation

/// How a session is kept to reading. It looks into its own folder and into
/// those that it is given, and into no other. It changes no file, reaches no
/// network, and has no server. The Manager works like this.
///
/// What stands in these folders is only something to read: neither tool loads
/// their settings, instructions, hooks, skills, or servers.
enum ReadingOnly {
    /// Files that hold keys as a rule. They stay closed in every folder: nobody
    /// needs them to say what a project is about.
    static let closed = [".env", ".env.*", ".netrc", ".npmrc", ".pypirc", ".git-credentials", "credentials.json",
                         "*.pem", "*.key", "*.p12", "*.pfx", "*.jks", "*.keystore", "id_rsa*", "id_dsa*", "id_ecdsa*", "id_ed25519*"]

    // MARK: Claude Code

    /// Its reading tools and nothing else. `--restricted` keeps them in the
    /// folders that the settings name, and leaves out everything that a folder
    /// or the owner's own settings would add. Nobody is asked: what is not
    /// allowed is refused.
    static func claude(_ folders: [String]) -> [String] {
        let settings = RuntimeJSON.object([
            "disableAllHooks": .bool(true),
            "permissions": .object([
                "additionalDirectories": .array(folders.map(RuntimeJSON.string)),
                "deny": .array(closed.map { .string("Read(//**/\($0))") })
            ])
        ])
        return ["--permission-mode", "default", "--permission-prompts", "none", "--restricted", "--tools", "Read,Grep,Glob", "--disallowedTools", "mcp__*",
                "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", "--settings", settings.compactText]
    }

    /// The model that the owner has chosen in Claude Code's own settings.
    /// `--restricted` leaves these out, so the app names it. Nothing else in them
    /// is looked at. `home` is Claude Code's folder.
    static func claudeModel(home: URL) -> String? {
        let file = home.appendingPathComponent("settings.json").resolvingSymlinksInPath()
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true, values.fileSize ?? .max <= 1 << 20,
              let data = try? Data(contentsOf: file), let name = (try? RuntimeJSON.parse(data))?["model"].stringValue,
              name != "default", name.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9._:\/\[\]\-]{0,99}/#) != nil else { return nil }
        return name
    }

    // MARK: Codex

    /// The name of the rules below. Codex says it again when they are in force.
    static let codexRules = "project_control_reading"

    /// Codex runs commands in a sandbox to read. This one opens the folders of
    /// the turn and the system's own programs, for reading. Its usual read-only
    /// sandbox would show it the whole disk, and the folders for temporary files
    /// are open in every other one.
    static func codex(servers: [String]) -> RuntimeJSON {
        var values: [String: RuntimeJSON] = [
            "permissions": .object([codexRules: .object([
                "filesystem": .object([
                    ":minimal": .string("read"), ":slash_tmp": .string("deny"), ":tmpdir": .string("deny"),
                    ":workspace_roots": .object([".": .string("read")]),
                    "/": .object(Dictionary(uniqueKeysWithValues: closed.map { ("**/" + $0, .string("deny")) }))
                ]),
                "network": .object(["enabled": .bool(false)])
            ])]),
            "web_search": .string("disabled"), "project_doc_max_bytes": .number(0), "skills.include_instructions": .bool(false)
        ]
        for feature in ["apps", "plugins", "multi_agent", "hooks"] { values["features." + feature] = .bool(false) }
        // A sandbox for files does not hold back a server.
        for server in servers { values["mcp_servers.\(server).enabled"] = .bool(false) }
        return .object(values)
    }

    /// Whether Codex keeps to these rules, by its own words.
    static func holds(_ answer: RuntimeJSON) -> Bool {
        answer["activePermissionProfile"]["id"].stringValue == codexRules && answer["sandbox"]["type"].stringValue == "readOnly"
    }
}

/// What the app tells a tool along with the owner's words, and not as words of
/// theirs. A page shows only what the owner wrote.
public enum SessionFacts {
    static let tag = "project-control-facts"

    /// Nothing in the text can end it early: the names in it are not the app's.
    static func wrapped(_ text: String) -> String {
        "<\(tag)>\n" + text.replacingOccurrences(of: "</\(tag)", with: "<\\/\(tag)") + "\n</\(tag)>"
    }
    static func removed(from text: String) -> String { text.contains("<\(tag)>") ? ClaudeUserText.removing(tag, from: text) : text }
}
