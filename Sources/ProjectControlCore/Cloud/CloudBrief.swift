import Foundation

/// What a session in the cloud is told besides the owner's own words: which
/// branch it uses, and how it says how far it is. This Mac reads along through
/// GitHub alone, so its commits have to tell.
public enum CloudBrief {
    /// A new branch for a session: the tool, what it is about, and a few random
    /// letters, because two sessions may have the same words.
    public static func branch(for title: String, _ provider: AgentProvider, mark: String = mark()) -> String {
        var words = "", count = 0
        for scalar in title.lowercased().folding(options: .diacriticInsensitive, locale: nil).unicodeScalars where count < 40 {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) { words.unicodeScalars.append(scalar) }
            else if !words.isEmpty, words.last != "-" { words += "-" }
            count += 1
        }
        words = words.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "\(provider.rawValue)/\(words.isEmpty ? "work" : words)-\(mark)"
    }

    public static func mark() -> String { String((0..<6).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement() ?? "x" }) }

    /// The whole first prompt. It begins with the owner's words. `context`: what
    /// they want every session of the project to know.
    public static func prompt(_ text: String, branch: String, from start: String? = nil, context: String? = nil) -> String {
        """
        \(opening(text))
        \(context.map { "\n" + $0 + "\n" } ?? "")
        How this session works together with my Mac:
        - Do all of it on the branch `\(branch)`.\(start.map { " Make that branch from `\($0)`, unless it is there already." } ?? " Make it from where you begin, unless it is there already.") Leave every other branch as it is.
        - I follow you through GitHub only. Commit and push that branch after every step that is worth seeing, and always before you stop or ask me something. If there is nothing to change, use an empty commit (`git commit --allow-empty`).
        \(ending)
        - Decide small questions yourself and say what you decided. Do not merge, publish, or deploy anything, and open no pull request, unless I ask for it above.
        """
    }

    private static let ending = """
    - The message of the last commit before you stop tells me what you did, what you found, or what you need from me, in a few plain sentences. Nothing secret belongs in it: everyone who can read the repository reads it. It ends with one line that says how far you are. It is one of these three:
    STATUS: DONE - all of it is done and checked, or nothing was left to do
    STATUS: GO ON - there is more that you can do without me
    STATUS: NEEDS ME - you cannot go on without me
      Commits on the way get no such line.
    """

    private static let reminder = "Commit and push when you are done with it, on the same branch, and end that commit's message with the STATUS line again: DONE, GO ON, or NEEDS ME, and a few words."

    /// What goes to a session that is there already.
    public static func answer(_ text: String) -> String { opening(text) + "\n\n" + reminder }
    public static let goOn = "Go on."
    public static let howFar = "How far are you? Commit and push what you have now."
    public static let stop = "Stop now. Do not begin anything new. Commit and push what you have."

    /// Words of others in one line, with nothing hidden in them.
    public static func line(_ text: String, _ length: Int) -> String { FleetBrief.line(text, length) }

    /// The tools take some first letters for something else: an option, a
    /// command of their own, a session's ID, or its address.
    static func opening(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), word = text.prefix { !$0.isWhitespace }.lowercased()
        let isPlain = text.first.map { $0.isLetter || $0.isNumber } ?? false
        return isPlain && !word.hasPrefix("session_") && !word.hasPrefix("cse_") && !word.contains("://") && !word.contains("claude.ai/") ? text : "Do this: " + text
    }
}

/// The pages and names of sessions in Anthropic's cloud.
public enum CloudAddress {
    /// The part of an address or of a tool's output that is a session's ID.
    static func sessions(in text: String) -> [String] {
        var found: [String] = []
        let scalars = Array(text.utf8)
        for mark in ["session_", "cse_"] {
            let mark = Array(mark.utf8)
            var index = 0
            while index + mark.count <= scalars.count {
                guard scalars[index..<index + mark.count].elementsEqual(mark), index == 0 || !isNamePart(scalars[index - 1]) else { index += 1; continue }
                var end = index + mark.count
                while end < scalars.count, isLetter(scalars[end]) { end += 1 }
                let id = String(decoding: scalars[index..<end], as: UTF8.self)
                if isSession(id), !found.contains(id) { found.append(id) }
                index = end
            }
        }
        return found
    }

    private static func isLetter(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) }
    private static func isNamePart(_ byte: UInt8) -> Bool { isLetter(byte) || byte == 95 }

    /// `session_…` or `cse_…`, and nothing that could be more than a name.
    public static func isSession(_ id: String) -> Bool {
        guard let mark = ["session_", "cse_"].first(where: id.hasPrefix) else { return false }
        let rest = id.utf8.dropFirst(mark.utf8.count)
        return (12...80).contains(rest.count) && rest.allSatisfy(isLetter)
    }

    /// What the owner pasted: the address of the page, or the ID alone.
    public static func session(from text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSession(text) { return text }
        guard let parts = URLComponents(string: text.contains("://") ? text : "https://" + text), parts.host?.lowercased() == "claude.ai", parts.path.hasPrefix("/code/") else { return nil }
        let id = String(parts.path.dropFirst(6).prefix { $0 != "/" })
        return isSession(id) ? id : nil
    }

    /// The page of a session. It is made from the checked ID, and never taken
    /// from what a program printed. OpenAI names no address for a single one.
    public static func page(_ provider: AgentProvider, _ native: String? = nil) -> URL {
        switch provider {
        case .claude: URL(string: "https://claude.ai/code" + (native.flatMap { isSession($0) ? "/" + $0 : nil } ?? ""))!
        case .codex: URL(string: "https://chatgpt.com/codex")!
        }
    }
    /// Where the maker connects GitHub to its cloud.
    public static func setUp(_ provider: AgentProvider) -> URL {
        URL(string: provider == .claude ? "https://claude.ai/connect-github" : "https://chatgpt.com/codex/settings/environments")!
    }
}
