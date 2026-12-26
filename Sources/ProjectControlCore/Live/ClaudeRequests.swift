import Foundation

/// What Claude Code asks the owner, and the answer in its own terms.
enum ClaudeRequests {
    // MARK: Questions from Claude Code

    static func request(_ id: String, _ raw: RuntimeJSON, folder: String, at now: Date = Date()) -> SessionRequest? {
        switch raw["subtype"].stringValue {
        case "can_use_tool": return tool(id, raw, folder: folder, at: now)
        case "elicitation":
            let server = raw["display_name"].stringValue ?? raw["mcp_server_name"].stringValue
            let message = raw["message"].stringValue ?? ""
            let content: SessionRequest.Content = if raw["mode"].stringValue == "url", let address = raw["url"].stringValue {
                .link(message: message, address: address)
            } else { .form(message: message, fields: SessionFormField.fields(of: raw["requested_schema"])) }
            return SessionRequest(id: id, asker: server, content: content, askedAt: now)
        default: return nil
        }
    }

    private static func tool(_ id: String, _ raw: RuntimeJSON, folder: String, at now: Date) -> SessionRequest {
        let name = raw["tool_name"].stringValue ?? "Unknown tool", input = raw["input"]
        let asker = raw["agent_id"].stringValue == nil ? nil : "An agent of this session"
        func request(_ content: SessionRequest.Content) -> SessionRequest {
            SessionRequest(id: id, asker: asker, content: content, askedAt: now, stepID: raw["tool_use_id"].stringValue)
        }
        if name == "AskUserQuestion" {
            let questions = ClaudeTools.questions(input)
            if !questions.isEmpty { return request(.questions(questions)) }
        }
        if name == "ExitPlanMode", let plan = input["plan"].stringValue, !plan.isEmpty { return request(.plan(plan)) }

        var warnings: [String] = []
        for path in Set([raw["blocked_path"], input["file_path"], input["notebook_path"], input["path"]].compactMap(\.stringValue)).sorted()
        where ApprovalDisplay.isOutside(path, workspacePath: folder) {
            warnings.append("Outside this session's folder: " + path)
        }
        if input["dangerouslyDisableSandbox"].boolValue == true { warnings.append("Asks to run outside its sandbox.") }
        if raw["auto_mode_unchecked"].boolValue == true { warnings.append("The second model could not check this one, so it is up to you.") }

        let subject = ClaudeTools.subject(name, input)
        let note = input["description"].stringValue ?? raw["description"].stringValue
        var reason = raw["decision_reason"].stringValue.map(TerminalText.plain)
        if let rule = raw["matched_ask_rule"].objectValue {
            let text = (rule["tool_name"]?.stringValue ?? "") + (rule["rule_content"]?.stringValue.map { "(\($0))" } ?? "")
            reason = [reason, "Your settings ask before this: " + text].compactMap { $0 }.joined(separator: "\n")
        }
        let updates = raw["permission_suggestions"].arrayValue ?? []
        var standing: [StandingPermission] = []
        // One choice stands for all that Claude Code suggests together.
        if raw["suppress_always_allow_rule"].boolValue != true, raw["auto_mode_unchecked"].boolValue != true, let label = label(updates) {
            standing = [StandingPermission(id: "all", label: label, payload: .array(updates))]
        }
        return request(.permission(PermissionAsk(
            kind: ClaudeTools.kind(name), tool: ClaudeTools.title(name), subject: subject,
            note: note == subject ? nil : note, reason: reason?.isEmpty == true ? nil : reason, warnings: warnings,
            changes: ClaudeTools.changes(name, input), standing: standing, input: input,
            needsCare: raw["default_to_no"].boolValue == true || raw["requires_user_interaction"].boolValue == true)))
    }

    /// What accepting the suggestions covers. Nil when one of them is unknown,
    /// because then nobody could say what the owner agrees to.
    static func label(_ updates: [RuntimeJSON]) -> String? {
        guard !updates.isEmpty else { return nil }
        var parts: [String] = [], places: [String] = []
        for update in updates {
            guard let place = place(update["destination"].stringValue) else { return nil }
            switch update["type"].stringValue {
            case "addRules":
                guard update["behavior"].stringValue == "allow", let rules = update["rules"].arrayValue, !rules.isEmpty else { return nil }
                parts += rules.map(rule)
            case "setMode":
                guard let level = update["mode"].stringValue.flatMap(PermissionLevel.init(claudeMode:)) else { return nil }
                guard level == .edit else { return nil }
                parts.append("changes to files")
            case "addDirectories":
                guard let folders = update["directories"].arrayValue?.compactMap(\.stringValue), !folders.isEmpty else { return nil }
                parts += folders.map { "the folder " + $0 }
            default: return nil
            }
            if !places.contains(place) { places.append(place) }
        }
        return parts.joined(separator: " and ") + ", " + places.joined(separator: " and ")
    }

    private static func place(_ destination: String?) -> String? {
        switch destination {
        case "session", "cliArg": "in this session"
        case "localSettings": "in this project"
        case "projectSettings": "in this project, for everyone who works on it"
        case "userSettings": "in all your projects"
        default: nil
        }
    }

    static func rule(_ rule: RuntimeJSON) -> String {
        let tool = rule["toolName"].stringValue ?? "?"
        guard let content = rule["ruleContent"].stringValue, !content.isEmpty else {
            return tool.hasPrefix("mcp__") ? ClaudeTools.title(tool) : "everything \(ClaudeTools.title(tool)) does"
        }
        switch tool {
        case "Bash", "PowerShell":
            if content.hasSuffix(":*") { return "commands that start with “\(content.dropLast(2))”" }
            if content.hasSuffix(" *") { return "commands that start with “\(content.dropLast(2))”" }
            return content.contains("*") ? "commands like “\(content)”" : "the command “\(content)”"
        case "WebFetch" where content.hasPrefix("domain:"): return "pages on " + content.dropFirst(7)
        case "Read": return "reading " + content
        case "Edit", "Write": return "changes to " + content
        default: return "\(ClaudeTools.title(tool)) for “\(content)”"
        }
    }

    // MARK: The owner's answers

    static let refusal = "The user doesn't want to proceed with this tool use. The tool use was rejected."

    static func response(to raw: RuntimeJSON, with answer: SessionAnswer) throws -> RuntimeJSON {
        if raw["subtype"].stringValue == "elicitation" {
            switch answer {
            case .opened, .allow: return .object(["action": .string("accept")])
            case let .submit(values): return .object(["action": .string("accept"), "content": .object(values)])
            case .deny: return .object(["action": .string("decline")])
            case .dismiss: return .object(["action": .string("cancel")])
            case .allowAlways, .answers, .startPlan, .keepPlanning: throw AgentRuntimeError.invalidApproval
            }
        }
        let input = raw["input"]
        func allow(_ input: RuntimeJSON, updates: [RuntimeJSON] = []) -> RuntimeJSON {
            var values: [String: RuntimeJSON] = ["behavior": .string("allow"), "updatedInput": input,
                "decisionClassification": .string(updates.isEmpty ? "user_temporary" : "user_permanent")]
            if !updates.isEmpty { values["updatedPermissions"] = .array(updates) }
            return .object(values)
        }
        func deny(_ message: String, stops: Bool) -> RuntimeJSON {
            .object(["behavior": .string("deny"), "message": .string(message), "interrupt": .bool(stops),
                     "decisionClassification": .string("user_reject")])
        }
        switch answer {
        case .allow: return allow(input)
        case let .allowAlways(standing): return allow(input, updates: standing.payload.arrayValue ?? [standing.payload])
        case let .deny(message):
            // As in Claude Code: a refusal alone stops the turn and waits for
            // the owner; words tell it how to go on.
            let words = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return deny(words.isEmpty ? refusal : refusal + " They said: " + words, stops: words.isEmpty)
        case let .answers(answers):
            var values = input.objectValue ?? [:]
            values["answers"] = .object(answers.mapValues { .string($0.joined(separator: ", ")) })
            return allow(.object(values))
        case let .startPlan(level):
            return allow(input, updates: [.object(["type": .string("setMode"), "mode": .string(level.claudeMode), "destination": .string("session")])])
        case let .keepPlanning(message):
            let words = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return deny(words.isEmpty ? "The user wants to keep planning. Ask them what to change." : "The user wants to keep planning. They said: " + words, stops: words.isEmpty)
        case .dismiss: return deny(refusal, stops: true)
        case .submit, .opened: throw AgentRuntimeError.invalidApproval
        }
    }
}
