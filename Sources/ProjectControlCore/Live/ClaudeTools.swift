import Foundation

/// What Claude Code's tools do, in the terms of the timeline.
enum ClaudeTools {
    /// Calls that only keep the to-do list up to date.
    static let planKeeping: Set<String> = ["TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet"]

    static func step(_ name: String, _ input: RuntimeJSON, startedAt: Date? = nil) -> TimelineStep {
        let subject = subject(name, input)
        var step = TimelineStep(kind: kind(name), tool: title(name), subject: subject, startedAt: startedAt)
        let note = input["description"].stringValue
        if note != subject { step.note = note }
        if name == "Agent" || name == "Task" { step.note = input["subagent_type"].stringValue }
        step.changes = changes(name, input)
        return step
    }

    static func kind(_ name: String) -> TimelineStep.Kind {
        switch name {
        case "Bash", "PowerShell", "Monitor": .command
        case "Read", "NotebookRead": .read
        case "Edit", "MultiEdit", "Write", "NotebookEdit": .edit
        case "Glob", "Grep", "LS": .search
        case "WebFetch", "WebSearch": .web
        case "Agent", "Task": .agent
        case "AskUserQuestion": .question
        default: .other
        }
    }

    /// "mcp__github__create_issue" reads as "github: create_issue".
    static func title(_ name: String) -> String {
        guard name.hasPrefix("mcp__") else { return name }
        let parts = name.dropFirst(5).components(separatedBy: "__")
        return parts.count > 1 ? parts[0] + ": " + parts.dropFirst().joined(separator: "__") : String(name.dropFirst(5))
    }

    static func subject(_ name: String, _ input: RuntimeJSON) -> String {
        func text(_ keys: String...) -> String? { keys.lazy.compactMap { input[$0].stringValue }.first { !$0.isEmpty } }
        switch name {
        case "Bash", "PowerShell": return text("command") ?? ""
        case "Monitor": return text("command", "description") ?? ""
        case "Read", "Edit", "MultiEdit", "Write", "NotebookRead", "NotebookEdit": return text("file_path", "notebook_path") ?? ""
        case "Glob", "Grep":
            let pattern = text("pattern") ?? ""
            return text("path").map { pattern + " in " + $0 } ?? pattern
        case "LS": return text("path") ?? ""
        case "WebFetch": return text("url") ?? ""
        case "WebSearch", "ToolSearch": return text("query") ?? ""
        case "Agent", "Task": return text("description", "prompt") ?? ""
        case "AskUserQuestion": return questions(input).map(\.text).joined(separator: "\n")
        case "Skill": return [text("skill", "command"), text("args")].compactMap { $0 }.joined(separator: " ")
        case "TaskOutput", "TaskStop", "KillShell", "BashOutput": return text("description", "task_id", "bash_id", "shell_id") ?? ""
        default:
            guard let values = input.objectValue, !values.isEmpty else { return "" }
            return input.compactText
        }
    }

    /// The change a call would make, before Claude Code reports the real patch.
    static func changes(_ name: String, _ input: RuntimeJSON) -> [FileChange] {
        guard let path = input["file_path"].stringValue ?? input["notebook_path"].stringValue else { return [] }
        switch name {
        case "Edit":
            return [FileChange(path: path, kind: .edited,
                diff: DiffText.replacing(input["old_string"].stringValue ?? "", with: input["new_string"].stringValue ?? ""))]
        case "MultiEdit":
            let edits = input["edits"].arrayValue ?? []
            return [FileChange(path: path, kind: .edited, diff: edits.map {
                DiffText.replacing($0["old_string"].stringValue ?? "", with: $0["new_string"].stringValue ?? "")
            }.joined())]
        case "Write":
            // Until the result says otherwise, all of it is new.
            return [FileChange(path: path, kind: .added, diff: DiffText.whole(input["content"].stringValue ?? "", isAdded: true))]
        case "NotebookEdit":
            return [FileChange(path: path, kind: .edited, diff: DiffText.whole(input["new_source"].stringValue ?? "", isAdded: true))]
        default: return []
        }
    }

    /// The real change, from the result of an edit.
    static func changes(result: RuntimeJSON) -> [FileChange]? {
        guard let path = result["filePath"].stringValue, let hunks = result["structuredPatch"].arrayValue else { return nil }
        if hunks.isEmpty, result["type"].stringValue == "create" {
            return [FileChange(path: path, kind: .added, diff: DiffText.whole(result["content"].stringValue ?? "", isAdded: true))]
        }
        let diff = hunks.map { hunk in
            let lines = (hunk["lines"].arrayValue ?? []).compactMap(\.stringValue)
            return "@@ -\(hunk["oldStart"].intValue ?? 0),\(hunk["oldLines"].intValue ?? 0) +\(hunk["newStart"].intValue ?? 0),\(hunk["newLines"].intValue ?? 0) @@\n"
                + lines.map { $0 + "\n" }.joined()
        }.joined()
        return [FileChange(path: path, kind: result["type"].stringValue == "create" ? .added : .edited, diff: diff)]
    }

    static func questions(_ input: RuntimeJSON) -> [SessionQuestion] {
        (input["questions"].arrayValue ?? []).compactMap { row in
            guard let text = row["question"].stringValue, !text.isEmpty else { return nil }
            let options = (row["options"].arrayValue ?? []).compactMap { option -> SessionQuestion.Option? in
                guard let label = option["label"].stringValue, !label.isEmpty else { return nil }
                return SessionQuestion.Option(label: label, detail: option["description"].stringValue ?? "", preview: option["preview"].stringValue)
            }
            // Answers go back under the question's own text.
            return SessionQuestion(id: text, heading: row["header"].stringValue ?? "", text: text, options: options,
                allowsSeveral: row["multiSelect"].boolValue ?? false)
        }
    }

    /// The first complete value of one of `names` in JSON that is still being
    /// written, so that a step can say early which file or command it is about.
    static func early(_ names: [String], in partial: String) -> String? {
        for name in names {
            guard let key = partial.range(of: "\"\(name)\"") else { continue }
            let rest = partial[key.upperBound...].drop { $0 == ":" || $0 == " " || $0 == "\n" }
            guard rest.first == "\"" else { continue }
            var isEscaped = false
            for index in rest.indices.dropFirst() {
                if isEscaped { isEscaped = false; continue }
                if rest[index] == "\\" { isEscaped = true; continue }
                guard rest[index] == "\"" else { continue }
                let literal = String(rest[...index])
                return (try? RuntimeJSON.parse(Data(literal.utf8)))?.stringValue
            }
        }
        return nil
    }

    static func earlyNames(_ tool: String) -> [String] {
        switch tool {
        case "Bash", "PowerShell": ["command"]
        case "Read", "Edit", "MultiEdit", "Write", "NotebookEdit": ["file_path", "notebook_path"]
        case "Glob", "Grep": ["pattern"]
        case "WebFetch": ["url"]
        case "WebSearch", "ToolSearch": ["query"]
        case "Agent", "Task": ["description"]
        default: []
        }
    }
}

/// The to-do list, kept from the calls that change it.
struct ClaudePlanBoard: Equatable, Sendable {
    private(set) var items: [SessionPlanItem] = []
    /// Tasks announced by a call whose result, with the task's number, is
    /// still to come.
    private var announced: [String: String] = [:]

    private static func status(_ raw: String?) -> SessionPlanItem.Status {
        switch raw {
        case "in_progress": .active
        case "completed": .done
        default: .open
        }
    }

    /// Returns whether the list changed.
    mutating func call(_ name: String, id: String, input: RuntimeJSON) -> Bool {
        let before = items
        switch name {
        case "TodoWrite":
            items = (input["todos"].arrayValue ?? []).enumerated().compactMap { index, row in
                guard let text = row["content"].stringValue else { return nil }
                let status = Self.status(row["status"].stringValue)
                return SessionPlanItem(id: String(index), text: status == .active ? row["activeForm"].stringValue ?? text : text, status: status)
            }
        case "TaskCreate": announced[id] = input["subject"].stringValue
        case "TaskUpdate":
            guard let task = input["taskId"].stringValue else { return false }
            if input["status"].stringValue == "deleted" { items.removeAll { $0.id == task } }
            else if let index = items.firstIndex(where: { $0.id == task }) {
                if let status = input["status"].stringValue { items[index].status = Self.status(status) }
                if let subject = input["subject"].stringValue { items[index].text = subject }
            }
        default: break
        }
        return items != before
    }

    mutating func result(_ id: String, _ result: RuntimeJSON) -> Bool {
        guard let subject = announced.removeValue(forKey: id) else { return false }
        guard let task = result["task"]["id"].stringValue, !items.contains(where: { $0.id == task }) else { return false }
        items.append(SessionPlanItem(id: task, text: result["task"]["subject"].stringValue ?? subject, status: .open))
        return true
    }

    mutating func clear() { items = []; announced = [:] }
}
