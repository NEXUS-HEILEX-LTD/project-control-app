import Darwin
import Foundation

/// A stored conversation, ready to show.
public struct SessionHistory: Equatable, Sendable {
    public var timeline = SessionTimeline()
    public var plan: [SessionPlanItem] = []
    public var context: SessionContextUse?
    public var model: String?
    public var effort: String?
    public var level: PermissionLevel?
    public init() {}

    mutating func apply(_ updates: [SessionUpdate]) {
        for update in updates where !timeline.apply(update) {
            switch update {
            case let .plan(items): plan = items
            case let .context(use): context = use
            case let .model(name): model = name
            case let .effort(name): effort = name
            case let .level(value): level = value
            default: break
            }
        }
    }
}

/// Reads the conversation of a session from Claude Code's transcript file, so
/// that a session started in a terminal can be read and continued here.
///
/// Anthropic documents the file as internal and free to change. So this only
/// ever reads, skips every row it does not know, and a failure costs nothing
/// but the history on screen: Claude Code itself still has it.
///
/// Files grow to hundreds of megabytes. Reading starts at the end and stops
/// after enough rows.
public enum ClaudeTranscript {
    struct Limits {
        var rows = 1_200
        var bytes = 48 << 20
        var chunk = 2 << 20
    }

    /// What tells that a file changed since it was read.
    public struct Signature: Equatable, Sendable {
        public var size: Int64
        public var modifiedAt: Date
    }

    /// The transcript of a session, or nil when there is none. The ID is
    /// checked, so nothing else can end up in the path.
    public static func file(sessionID: String, home: URL) -> URL? {
        guard UUID(uuidString: sessionID) != nil else { return nil }
        let projects = home.appendingPathComponent("projects", isDirectory: true)
        guard let folders = try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) else { return nil }
        let name = sessionID.lowercased() + ".jsonl"
        return folders.lazy.map { $0.appendingPathComponent(name) }.first { url in
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true
        }
    }

    public static func signature(of file: URL) -> Signature? {
        guard let values = try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modifiedAt = values.contentModificationDate else { return nil }
        return Signature(size: Int64(size), modifiedAt: modifiedAt)
    }

    /// The newest part of the conversation. `depth` of two or more reads that
    /// many times as far back.
    public static func history(of file: URL, depth: Int = 1) throws -> SessionHistory {
        var limits = Limits()
        limits.rows *= max(1, depth); limits.bytes *= max(1, depth)
        return try history(of: file, limits: limits)
    }

    static func history(of file: URL, limits: Limits) throws -> SessionHistory {
        let read = try rows(of: file, limits: limits)
        return history(read.rows, hasEarlier: read.hasEarlier)
    }

    /// The last message before a prompt. `depth` is how far back the
    /// conversation on screen was read.
    public static func cut(before promptID: String, in file: URL, depth: Int = 1) throws -> SessionCut {
        var limits = Limits()
        limits.rows *= depth + 1; limits.bytes *= depth + 1
        return try cut(before: promptID, in: file, limits: limits)
    }

    static func cut(before promptID: String, in file: URL, limits: Limits) throws -> SessionCut {
        let read = try rows(of: file, limits: limits), line = conversation(read.rows)
        guard let position = line.lastIndex(where: { $0.id.caseInsensitiveCompare(promptID) == .orderedSame }) else { throw SessionCut.missing(.claude) }
        if let before = line[..<position].last(where: \.isKept) {
            // It becomes an argument of a command.
            guard UUID(uuidString: before.id) != nil else { throw SessionCut.missing(.claude) }
            return .after(before.id)
        }
        guard !read.hasEarlier else { throw SessionCut.missing(.claude) }
        return .start
    }

    struct Row {
        var id: String
        var parent: String?
        /// Where the conversation goes on before a summary.
        var before: String?
        var json: RuntimeJSON
        var isBoundary: Bool { json["subtype"].stringValue == "compact_boundary" }
        /// Whether Claude Code surely still has it when the session goes on. It
        /// drops errors, thinking without an answer, and calls that got no
        /// result; a call that got one is followed by it.
        var isKept: Bool {
            switch json["type"].stringValue {
            case "user": return true
            case "assistant":
                guard json["isApiErrorMessage"].boolValue != true, json["message"]["model"].stringValue != "<synthetic>" else { return false }
                return (json["message"]["content"].arrayValue ?? []).contains { $0["type"].stringValue == "text" && $0["text"].stringValue?.isEmpty == false }
            default: return false
            }
        }
    }

    // MARK: Reading backwards

    private static func rows(of file: URL, limits: Limits) throws -> (rows: [Row], hasEarlier: Bool) {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw AgentRuntimeError.unavailable("Claude Code's record of this session could not be opened.") }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            throw AgentRuntimeError.unavailable("Claude Code's record of this session is not a file.")
        }
        var end = Int(status.st_size), carried = Data(), found: [Row] = [], used = 0
        while end > 0, found.count < limits.rows, used < limits.bytes {
            let start = max(0, end - limits.chunk)
            var chunk = try bytes(descriptor, from: start, count: end - start)
            used += chunk.count
            chunk.append(carried)
            end = start
            // Before the first line feed stands the end of a line that began
            // earlier in the file.
            var lines = chunk[...]
            if start > 0 {
                guard let first = chunk.firstIndex(of: 10) else { carried = chunk; continue }
                carried = Data(chunk[..<first])
                lines = chunk[chunk.index(after: first)...]
            } else { carried = Data() }
            for line in lines.split(separator: 10).reversed() {
                if let row = row(line) { found.append(row) }
            }
        }
        return (found.reversed(), end > 0)
    }

    private static func bytes(_ descriptor: Int32, from offset: Int, count: Int) throws -> Data {
        var data = Data(count: count), done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress! + done, count - done, off_t(offset + done)) }
            if got < 0, errno == EINTR { continue }
            guard got >= 0 else { throw AgentRuntimeError.unavailable("Claude Code's record of this session could not be read.") }
            if got == 0 { break } // the file became shorter meanwhile
            done += got
        }
        return data.prefix(done)
    }

    private static let parentKey = Data("\"parentUuid\"".utf8)

    /// Rows of the conversation name their parent. Everything else, which can
    /// be most of the file, is skipped without being decoded.
    private static func row(_ line: Data) -> Row? {
        guard line.prefix(512).range(of: parentKey) != nil, let json = try? RuntimeJSON.parse(Data(line)),
              let id = json["uuid"].stringValue, json["isSidechain"].boolValue != true else { return nil }
        return Row(id: id, parent: json["parentUuid"].stringValue, before: json["logicalParentUuid"].stringValue, json: json)
    }

    // MARK: The conversation among the rows

    static func history(_ rows: [Row], hasEarlier: Bool) -> SessionHistory {
        var history = SessionHistory()
        var reader = ClaudeTimelineReader()
        for row in conversation(rows) { history.apply(reader.readStored(row.json)) }
        history.timeline.hasEarlier = hasEarlier
        return history
    }

    /// Going back in a session and asking again leaves the old branch in the
    /// file. This follows the parents from the newest row, and adds the
    /// results of steps that ran side by side, which hang beside that line.
    static func conversation(_ rows: [Row]) -> [Row] {
        var positions: [String: Int] = [:]
        for (position, row) in rows.enumerated() { positions[row.id] = position }
        var kept = Set<Int>()
        var current = rows.indices.last
        while let position = current, kept.insert(position).inserted {
            let row = rows[position]
            if let parent = row.parent ?? row.before, let next = positions[parent] { current = next }
            // A summary can name a row that was never written, or one before
            // the part of the file that was read.
            else if row.isBoundary || row.parent != nil { current = position > 0 ? position - 1 : nil }
            else { current = nil }
        }
        var messages = Set<String>(), calls = Set<String>()
        for position in kept {
            if let id = rows[position].json["message"]["id"].stringValue { messages.insert(id) }
        }
        for (position, row) in rows.enumerated() where row.json["type"].stringValue == "assistant" {
            guard let id = row.json["message"]["id"].stringValue, messages.contains(id) else { continue }
            kept.insert(position)
            for block in row.json["message"]["content"].arrayValue ?? [] {
                if let call = block["id"].stringValue { calls.insert(call) }
            }
        }
        for (position, row) in rows.enumerated() where row.json["type"].stringValue == "user" && !kept.contains(position) {
            let results = (row.json["message"]["content"].arrayValue ?? []).compactMap { $0["tool_use_id"].stringValue }
            if results.contains(where: calls.contains) { kept.insert(position) }
        }
        return kept.sorted().map { rows[$0] }
    }
}

extension ClaudeTimelineReader {
    /// One row of a transcript.
    mutating func readStored(_ row: RuntimeJSON) -> [SessionUpdate] {
        let date = row["timestamp"].stringValue.flatMap { try? Date($0, strategy: Self.timestamp) }
        let id = row["uuid"].stringValue ?? UUID().uuidString
        switch row["type"].stringValue {
        case "assistant": return storedAssistant(row, id: id, at: date)
        case "user": return storedUser(row, id: id, at: date)
        case "attachment":
            let attachment = row["attachment"]
            guard attachment["type"].stringValue == "queued_command", attachment["isMeta"].boolValue != true else { return [] }
            let origin = attachment["origin"]["kind"].stringValue ?? (attachment["commandMode"].stringValue == "task-notification" ? "task-notification" : nil)
            return written(Self.texts(in: attachment["prompt"]), attachments: Self.images(in: attachment["prompt"]), origin: origin, id: id, at: date)
        case "system": return storedSystem(row, id: id, at: date)
        default: return []
        }
    }

    private static let timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static func texts(in content: RuntimeJSON) -> [String] {
        content.stringValue.map { [$0] } ?? (content.arrayValue ?? []).compactMap { $0["text"].stringValue }
    }

    private static func images(in content: RuntimeJSON) -> Int {
        (content.arrayValue ?? []).count { ["image", "document"].contains($0["type"].stringValue) }
    }

    private mutating func storedAssistant(_ row: RuntimeJSON, id: String, at date: Date?) -> [SessionUpdate] {
        let message = row["message"], blocks = message["content"].arrayValue ?? []
        if row["isApiErrorMessage"].boolValue == true || message["model"].stringValue == "<synthetic>" {
            let text = Self.text(of: message["content"])
            guard !text.isEmpty, text != "No response requested." else { return [] }
            return [.entry(TimelineEntry(id: id, date: date, content: row["isApiErrorMessage"].boolValue == true
                ? .notice(TimelineNotice(text, level: .failure)) : .answer(text)))]
        }
        var updates: [SessionUpdate] = []
        for (position, block) in blocks.enumerated() {
            let entry = position == 0 ? id : "\(id)/\(position)"
            switch block["type"].stringValue {
            case "text":
                if let text = block["text"].stringValue, !text.isEmpty { updates.append(.entry(TimelineEntry(id: entry, date: date, content: .answer(text)))) }
            case "thinking":
                if let text = block["thinking"].stringValue, !text.isEmpty { updates.append(.entry(TimelineEntry(id: entry, date: date, content: .thinking(text)))) }
            case "tool_use": updates += call(block, at: date ?? .distantPast)
            default: continue
            }
        }
        if let model = message["model"].stringValue { updates.append(.model(model)) }
        if let effort = row["effort"].stringValue { updates.append(.effort(effort)) }
        if let use = contextUse(message["usage"]) { updates.append(.context(use)) }
        return updates
    }

    private mutating func storedUser(_ row: RuntimeJSON, id: String, at date: Date?) -> [SessionUpdate] {
        let content = row["message"]["content"]
        var updates: [SessionUpdate] = []
        for block in content.arrayValue ?? [] where block["type"].stringValue == "tool_result" {
            updates += finish(block, structured: row["toolUseResult"], denial: row["toolDenialKind"].stringValue, at: date)
        }
        if row["isCompactSummary"].boolValue == true {
            // The text Claude goes on with after a summary.
            return updates + [.entry(TimelineEntry(id: id, date: date,
                content: .notice(TimelineNotice("What Claude kept from before", detail: Self.text(of: content)))))]
        }
        guard updates.isEmpty, row["isMeta"].boolValue != true, row["isVisibleInTranscriptOnly"].boolValue != true else { return updates }
        if let level = row["permissionMode"].stringValue.flatMap(PermissionLevel.init(claudeMode:)) { updates.append(.level(level)) }
        return updates + written(Self.texts(in: content), attachments: Self.images(in: content), origin: row["origin"]["kind"].stringValue, id: id, at: date)
    }

    private func storedSystem(_ row: RuntimeJSON, id: String, at date: Date?) -> [SessionUpdate] {
        func entry(_ content: TimelineEntry.Content) -> [SessionUpdate] { [.entry(TimelineEntry(id: id, date: date, content: content))] }
        let text = row["content"].stringValue ?? ""
        switch row["subtype"].stringValue {
        case "compact_boundary": return entry(.notice(TimelineNotice("The conversation so far was summarised to make room.")))
        case "turn_duration": return entry(.turnEnd(TimelineTurnEnd(.finished, seconds: row["durationMs"].doubleValue.map { $0 / 1_000 })))
        case "local_command": return ClaudeUserText.entries(text, origin: nil, id: id, at: date).map(SessionUpdate.entry)
        case "informational":
            guard !text.isEmpty, row["level"].stringValue != "info" else { return [] }
            return entry(.notice(TimelineNotice(TerminalText.plain(text), level: row["level"].stringValue == "warning" ? .warning : .information)))
        default: return []
        }
    }
}
