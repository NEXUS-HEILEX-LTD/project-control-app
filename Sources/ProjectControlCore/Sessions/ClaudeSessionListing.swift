import Darwin
import Foundation

/// Reads the output of `claude agents --json --all`, the documented listing of
/// live sessions and completed background sessions.
public enum ClaudeSessionListing {
    static let arguments = ["agents", "--json", "--all"]
    static let maximumSessions = 2_000

    public static func records(from output: Data) throws -> [AgentSessionRecord] {
        guard let rows = try? JSONDecoder().decode([RuntimeJSON].self, from: output) else {
            throw AgentRuntimeError.protocolFailure("Claude Code returned a session list this version of Project Control cannot read.")
        }
        // A session that ran in the background and was opened again is listed
        // once for each: the open one says what it is doing now.
        var order: [String] = [], best: [String: AgentSessionRecord] = [:]
        for record in rows.prefix(maximumSessions).compactMap(record) {
            guard let known = best[record.nativeID] else {
                order.append(record.nativeID); best[record.nativeID] = record
                continue
            }
            if record.isOpen, !known.isOpen { best[record.nativeID] = record }
        }
        return order.compactMap { best[$0] }
    }

    static func record(_ row: RuntimeJSON) -> AgentSessionRecord? {
        guard let id = row["sessionId"].stringValue, UUID(uuidString: id) != nil,
              let folder = row["cwd"].stringValue, folder.hasPrefix("/") else { return nil }
        let isBackground = row["kind"].stringValue == "background"
        let state = activity(status: row["status"].stringValue, state: row["state"].stringValue)
        let processID = row["pid"].intValue.flatMap(Int32.init(exactly:))
        return AgentSessionRecord(
            provider: .claude,
            nativeID: id.lowercased(),
            title: AgentSessionRecord.displayTitle(row["name"].stringValue, fallback: AgentSessionRecord.untitled),
            folder: URL(fileURLWithPath: folder).standardizedFileURL.path,
            activity: state.activity,
            waitingFor: state.activity == .needsAnswer ? waitingText(row["waitingFor"].stringValue) : nil,
            startedAt: date(row["startedAt"]),
            processID: processID,
            isOpen: processID != nil && !state.ended,
            isBackground: isBackground,
            backgroundID: isBackground ? row["id"].stringValue.flatMap { isBackgroundID($0) ? $0 : nil } : nil
        )
    }

    /// The ID goes into a Terminal command, so only letters and digits pass.
    public static func isBackgroundID(_ value: String) -> Bool {
        (4...64).contains(value.utf8.count)
            && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }

    /// `status` describes a session's process (`busy`, `waiting`, `idle`);
    /// `state` is set only for background sessions (`working`, `blocked`,
    /// `done`, `failed`, `stopped`) and is the more exact of the two.
    static func activity(status: String?, state: String?) -> (activity: AgentSessionActivity, ended: Bool) {
        switch state {
        case "working": return (.working, false)
        case "blocked": return (.needsAnswer, false)
        case "done", "completed": return (.finished, status == nil)
        case "failed": return (.failed, status == nil)
        case "stopped": return (.past, true)
        default: break
        }
        switch status {
        case "busy": return (.working, false)
        case "waiting": return (.needsAnswer, false)
        case "idle": return (.finished, false)
        default: return (.past, true)
        }
    }

    static func waitingText(_ raw: String?) -> String {
        switch raw {
        case "permission prompt": "Asks for permission"
        case "input needed": "Asks you a question"
        case "sandbox request": "Asks to leave its sandbox"
        case "dialog open": "Has a dialog open"
        default: "Waits for you"
        }
    }

    /// Accepts seconds or milliseconds since 1970.
    static func date(_ value: RuntimeJSON) -> Date? {
        guard let number = value.intValue, number > 0 else { return nil }
        return Date(timeIntervalSince1970: number > 100_000_000_000 ? Double(number) / 1_000 : Double(number))
    }
}

/// Finds sessions that are no longer open. Claude Code has no listing command
/// for those, so this reads the metadata lines of its transcript files: title,
/// folder, branch, and last activity. Anthropic documents that file format as
/// internal and free to change, so a file that cannot be read is counted and
/// skipped, and live sessions never depend on it.
///
/// Conversation text is never returned. Reads are bounded to a window at each
/// end of a file, never follow a symbolic link, and are reused until the file
/// changes.
public final class ClaudeTranscriptIndex: @unchecked Sendable {
    public struct Entry: Equatable, Sendable {
        public var sessionID: String
        public var title: String?
        public var folder: String?
        public var branch: String?
        public var lastActivityAt: Date
    }

    public struct Result: Equatable, Sendable {
        public var entries: [Entry] = []
        public var unreadable = 0
        public init() {}
    }

    private struct Signature: Equatable { let size: Int; let modifiedAt: Date }
    private struct File { let url: URL; let sessionID: String; let signature: Signature }

    private let projects: URL
    private let maximumFiles: Int
    private let maximumFolders: Int
    private let headBytes: Int
    private let tailBytes: Int
    private let lock = NSLock()
    private var cache: [String: (signature: Signature, entry: Entry?)] = [:]

    /// `home` is Claude Code's folder (`~/.claude`, or `CLAUDE_CONFIG_DIR`).
    public init(home: URL, maximumFiles: Int = 400, maximumFolders: Int = 2_000,
                headBytes: Int = 65_536, tailBytes: Int = 262_144) {
        projects = home.appendingPathComponent("projects", isDirectory: true)
        self.maximumFiles = maximumFiles; self.maximumFolders = maximumFolders
        self.headBytes = headBytes; self.tailBytes = tailBytes
    }

    /// The newest sessions, up to `maximumFiles`, changed after `since`.
    public func entries(since: Date) -> Result {
        var result = Result()
        let files = Array(candidates(since: since, unreadable: &result.unreadable)
            .sorted { $0.signature.modifiedAt > $1.signature.modifiedAt }
            .prefix(maximumFiles))
        lock.lock(); defer { lock.unlock() }
        var next: [String: (signature: Signature, entry: Entry?)] = [:]
        for file in files {
            let key = file.url.path
            let entry: Entry?
            if let cached = cache[key], cached.signature == file.signature { entry = cached.entry }
            else { entry = read(file) }
            next[key] = (file.signature, entry)
            if let entry { result.entries.append(entry) } else { result.unreadable += 1 }
        }
        cache = next
        return result
    }

    /// Root transcripts sit exactly one level below `projects`, named by their
    /// session ID; deeper files belong to subagents.
    private func candidates(since: Date, unreadable: inout Int) -> [File] {
        let manager = FileManager.default
        let folderKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let fileKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        guard let values = try? projects.resourceValues(forKeys: folderKeys),
              values.isDirectory == true, values.isSymbolicLink != true,
              let folders = try? manager.contentsOfDirectory(at: projects, includingPropertiesForKeys: Array(folderKeys))
        else { return [] }
        var files: [File] = []
        for folder in folders.prefix(maximumFolders) {
            guard let values = try? folder.resourceValues(forKeys: folderKeys),
                  values.isDirectory == true, values.isSymbolicLink != true else { continue }
            guard let contents = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(fileKeys)) else {
                unreadable += 1
                continue
            }
            for url in contents where url.pathExtension == "jsonl" {
                let stem = url.deletingPathExtension().lastPathComponent
                guard UUID(uuidString: stem) != nil,
                      let values = try? url.resourceValues(forKeys: fileKeys),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let modifiedAt = values.contentModificationDate, modifiedAt >= since else { continue }
                files.append(File(url: url, sessionID: stem.lowercased(),
                    signature: Signature(size: values.fileSize ?? 0, modifiedAt: modifiedAt)))
            }
        }
        return files
    }

    private func read(_ file: File) -> Entry? {
        guard let windows = ProviderSessionMetadataExporter.readWindows(file.url, headBytes: headBytes, tailBytes: tailBytes) else {
            return nil
        }
        var entry = Entry(sessionID: file.sessionID, lastActivityAt: file.signature.modifiedAt)
        // A session belongs to the folder it started in, which is also the one
        // it resumes from. A later `cd` shows up only near the end of the file.
        let head = ProviderSessionMetadataExporter.completeLines(
            windows.head, droppingLeadingPartial: false, droppingTrailingPartial: !windows.headReachedEnd)
        for line in head {
            guard let folder = ProviderSessionMetadataExporter.jsonObject(line)?["cwd"] as? String else { continue }
            entry.folder = folder
            break
        }
        var customTitle: String?, generatedTitle: String?, timestamp: Date?
        let tail = ProviderSessionMetadataExporter.completeLines(
            windows.tail, droppingLeadingPartial: !windows.tailStartsAtBeginning, droppingTrailingPartial: true)
        for line in tail.reversed() {
            guard let row = ProviderSessionMetadataExporter.jsonObject(line) else { continue }
            switch row["type"] as? String {
            case "custom-title": customTitle = customTitle ?? row["customTitle"] as? String
            case "ai-title": generatedTitle = generatedTitle ?? row["aiTitle"] as? String
            default: break
            }
            if timestamp == nil, let raw = row["timestamp"] as? String {
                timestamp = ProviderSessionMetadataExporter.parseDate(raw)
            }
            if entry.folder == nil { entry.folder = row["cwd"] as? String }
            if entry.branch == nil { entry.branch = row["gitBranch"] as? String }
            if customTitle != nil, timestamp != nil, entry.folder != nil, entry.branch != nil { break }
        }
        // A name the owner gave wins over a generated one.
        entry.title = customTitle ?? generatedTitle
        entry.lastActivityAt = timestamp ?? file.signature.modifiedAt
        guard let folder = entry.folder, folder.hasPrefix("/"), folder.utf8.count <= 4_096 else { return nil }
        entry.folder = URL(fileURLWithPath: folder).standardizedFileURL.path
        if entry.branch == "HEAD" || entry.branch?.isEmpty == true { entry.branch = nil }
        return entry
    }
}

extension ClaudeSessionListing {
    /// Adds last activity, branch, and titles from the transcript index to the
    /// live sessions, and appends the sessions that are no longer open.
    static func merged(live: [AgentSessionRecord], index: [ClaudeTranscriptIndex.Entry]) -> [AgentSessionRecord] {
        let byID = Dictionary(index.map { ($0.sessionID, $0) }, uniquingKeysWith: { first, _ in first })
        var records = live.map { record -> AgentSessionRecord in
            guard let entry = byID[record.nativeID] else { return record }
            var record = record
            record.lastActivityAt = entry.lastActivityAt
            record.branch = entry.branch
            // Claude Code names a session after its folder until it has a title.
            if record.title == AgentSessionRecord.untitled || record.title == AgentSessionRecord.folderName(record.folder) {
                record.title = AgentSessionRecord.displayTitle(entry.title, fallback: record.title)
            }
            return record
        }
        let open = Set(live.map(\.nativeID))
        records += index.filter { !open.contains($0.sessionID) }.compactMap { entry in
            guard let folder = entry.folder else { return nil }
            return AgentSessionRecord(provider: .claude, nativeID: entry.sessionID,
                title: AgentSessionRecord.displayTitle(entry.title, fallback: AgentSessionRecord.untitled),
                folder: folder, activity: .past, lastActivityAt: entry.lastActivityAt, branch: entry.branch)
        }
        return records
    }
}
