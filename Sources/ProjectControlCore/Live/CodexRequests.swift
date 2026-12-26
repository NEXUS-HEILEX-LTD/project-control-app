import Foundation

/// What Codex asks the owner, and the answer in its own terms.
enum CodexRequests {
    static let methods: Set<String> = [
        "item/commandExecution/requestApproval", "item/fileChange/requestApproval", "item/permissions/requestApproval",
        "item/tool/requestUserInput", "mcpServer/elicitation/request"
    ]

    /// `step` is the step it asks about, as the timeline shows it.
    static func request(_ id: String, _ method: String, _ values: RuntimeJSON, step: TimelineStep?, folder: String,
                        asker: String?, at now: Date = Date()) -> SessionRequest? {
        func request(_ content: SessionRequest.Content, asker: String? = asker) -> SessionRequest {
            SessionRequest(id: id, asker: asker, content: content, askedAt: now, stepID: values["itemId"].stringValue)
        }
        let reason = values["reason"].stringValue
        switch method {
        case "item/commandExecution/requestApproval":
            var warnings: [String] = []
            let cwd = values["cwd"].stringValue
            if let cwd, ApprovalDisplay.isOutside(cwd, workspacePath: folder) { warnings.append("Runs in a folder outside this session's: " + cwd) }
            let raw = values["command"].stringValue ?? ""
            var subject = ShellText.inner(raw) ?? raw
            var kind = TimelineStep.Kind.command, tool = "Shell"
            if let host = values["networkApprovalContext"]["host"].stringValue {
                let network = values["networkApprovalContext"]["protocol"].stringValue ?? "network"
                warnings.append("Wants to reach \(host) (\(network)).")
                if subject.isEmpty { subject = host; kind = .web; tool = "Network" }
            } else if values["kind"].stringValue == "writeStdin" {
                tool = "Input for a running command"
            } else { warnings.append("Runs outside the sandbox, with access to your files and the network.") }
            // Codex may leave the command out; the step it belongs to has it.
            if subject.isEmpty, let step, step.kind == .command { subject = step.subject }
            var standing = [StandingPermission(id: "session", label: "exactly this, in this session", payload: .string("acceptForSession"))]
            if let words = values["proposedExecpolicyAmendment"].arrayValue?.compactMap(\.stringValue), !words.isEmpty {
                standing.insert(StandingPermission(id: "rule", label: "commands that start with “\(words.joined(separator: " "))”, in all your projects",
                    payload: .object(["acceptWithExecpolicyAmendment": .object(["execpolicy_amendment": values["proposedExecpolicyAmendment"]])])), at: 0)
            }
            for (index, amendment) in (values["proposedNetworkPolicyAmendments"].arrayValue ?? []).enumerated() where amendment["action"].stringValue == "allow" {
                standing.append(StandingPermission(id: "host-\(index)", label: "connections to \(amendment["host"].stringValue ?? "?"), in all your projects",
                    payload: .object(["applyNetworkPolicyAmendment": .object(["network_policy_amendment": amendment])])))
            }
            return request(.permission(PermissionAsk(kind: kind, tool: tool, subject: subject, folder: cwd, reason: reason,
                warnings: warnings, standing: standing, input: values)))
        case "item/fileChange/requestApproval":
            let changes = step?.changes ?? []
            var warnings = changes.filter { ApprovalDisplay.isOutside($0.path, workspacePath: folder) }.map { "Outside this session's folder: " + $0.path }
            if let root = values["grantRoot"].stringValue { warnings.append("Asks to write anywhere under " + root + " from now on.") }
            return request(.permission(PermissionAsk(kind: .edit, tool: "Edit", subject: CodexTimelineReader.paths(changes), reason: reason,
                warnings: warnings, changes: changes,
                standing: [StandingPermission(id: "session", label: "changes to these files, in this session", payload: .string("acceptForSession"))], input: values)))
        case "item/permissions/requestApproval":
            let wishes = wishes(values["permissions"])
            return request(.permission(PermissionAsk(kind: .other, tool: "More access", subject: wishes.joined(separator: "\n"), folder: values["cwd"].stringValue,
                reason: reason, warnings: ["This widens what the session may do without asking."],
                standing: [StandingPermission(id: "session", label: "this access, for the whole session", payload: .string("session"))],
                input: values, needsCare: true)))
        case "item/tool/requestUserInput":
            let questions = (values["questions"].arrayValue ?? []).compactMap { row -> SessionQuestion? in
                guard let id = row["id"].stringValue, let text = row["question"].stringValue else { return nil }
                let options = (row["options"].arrayValue ?? []).compactMap { option in
                    option["label"].stringValue.map { SessionQuestion.Option(label: $0, detail: option["description"].stringValue ?? "") }
                }
                return SessionQuestion(id: id, heading: row["header"].stringValue ?? "", text: text, options: options,
                    allowsOwnText: options.isEmpty || row["isOther"].boolValue == true, isSecret: row["isSecret"].boolValue == true)
            }
            return questions.isEmpty ? nil : request(.questions(questions))
        case "mcpServer/elicitation/request":
            let server = values["serverName"].stringValue
            let message = values["message"].stringValue ?? ""
            if values["mode"].stringValue == "url", let address = values["url"].stringValue {
                return request(.link(message: message, address: address), asker: server)
            }
            let fields = SessionFormField.fields(of: values["requestedSchema"])
            // A form without fields only asks yes or no: a server's tool wants
            // to run.
            guard fields.isEmpty else { return request(.form(message: message, fields: fields), asker: server) }
            return request(.permission(PermissionAsk(kind: .other, tool: server ?? "Server", subject: message, reason: reason, input: values)), asker: server)
        default: return nil
        }
    }

    /// Extra access in words.
    static func wishes(_ permissions: RuntimeJSON) -> [String] {
        var wishes: [String] = []
        if permissions["network"]["enabled"].boolValue == true { wishes.append("Use the network") }
        let files = permissions["fileSystem"]
        for entry in files["entries"].arrayValue ?? [] {
            let path = entry["path"]["path"].stringValue ?? entry["path"]["pattern"].stringValue ?? entry["path"]["value"].compactText
            wishes.append((entry["access"].stringValue == "write" ? "Change " : "Read ") + path)
        }
        if files["entries"].arrayValue?.isEmpty != false {
            wishes += (files["read"].arrayValue ?? []).compactMap(\.stringValue).map { "Read " + $0 }
            wishes += (files["write"].arrayValue ?? []).compactMap(\.stringValue).map { "Change " + $0 }
        }
        return wishes.isEmpty ? [permissions.compactText] : wishes
    }

    static func response(to method: String, _ values: RuntimeJSON, with answer: SessionAnswer) throws -> RuntimeJSON {
        func hasWords(_ message: String) -> Bool { !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            switch answer {
            case .allow: return .object(["decision": .string("accept")])
            case let .allowAlways(standing): return .object(["decision": standing.payload])
            // As in Codex: a refusal alone stops the turn; words follow as the
            // owner's next prompt.
            case let .deny(message): return .object(["decision": .string(hasWords(message) ? "decline" : "cancel")])
            case .dismiss: return .object(["decision": .string("cancel")])
            default: throw AgentRuntimeError.invalidApproval
            }
        case "item/permissions/requestApproval":
            switch answer {
            case .allow: return .object(["permissions": values["permissions"], "scope": .string("turn")])
            case .allowAlways: return .object(["permissions": values["permissions"], "scope": .string("session")])
            case .deny, .dismiss: return .object(["permissions": .object([:]), "scope": .string("turn")])
            default: throw AgentRuntimeError.invalidApproval
            }
        case "item/tool/requestUserInput":
            switch answer {
            case let .answers(answers):
                return .object(["answers": .object(answers.mapValues { .object(["answers": .array($0.map(RuntimeJSON.string))]) })])
            case .deny, .dismiss: return .object(["answers": .object([:])])
            default: throw AgentRuntimeError.invalidApproval
            }
        case "mcpServer/elicitation/request":
            switch answer {
            case .allow, .opened: return .object(["action": .string("accept"), "content": .object([:])])
            case let .submit(content): return .object(["action": .string("accept"), "content": .object(content)])
            case .deny: return .object(["action": .string("decline")])
            case .dismiss: return .object(["action": .string("cancel")])
            default: throw AgentRuntimeError.invalidApproval
            }
        default: throw AgentRuntimeError.invalidApproval
        }
    }
}
