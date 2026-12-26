import Foundation

/// How much a session may do without asking. The names are the same for both
/// tools; `explanation` says what each tool makes of it.
public enum PermissionLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case plan, ask, edit, auto, full

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .plan: "Plan first"
        case .ask: "Ask first"
        case .edit: "Edit files"
        case .auto: "Auto"
        case .full: "Full access"
        }
    }

    public func explanation(_ provider: AgentProvider) -> String {
        switch (self, provider) {
        case (.plan, _): "Looks around and writes a plan. Changes nothing until you approve it."
        case (.ask, .claude): "Asks before it changes a file or runs a command."
        case (.ask, .codex): "Reads freely. Asks before it changes a file or uses the network."
        case (.edit, .claude): "Changes files in this folder by itself. Asks before it runs commands."
        case (.edit, .codex): "Changes files and runs commands in this folder by itself. Asks to reach further."
        case (.auto, .claude): "Works by itself. A second model checks each action and stops risky ones."
        case (.auto, .codex): "Works in this folder by itself. A second model decides when it wants to reach further."
        case (.full, _): "Does everything without asking, anywhere on this Mac."
        }
    }

    /// Modes the owner can step through with one key. Full access is never
    /// reached by accident.
    public static let everyday: [PermissionLevel] = [.ask, .edit, .auto, .plan]

    /// Claude Code's own name for it.
    var claudeMode: String {
        switch self {
        case .plan: "plan"
        case .ask: "default"
        case .edit: "acceptEdits"
        case .auto: "auto"
        case .full: "bypassPermissions"
        }
    }

    init?(claudeMode: String) {
        switch claudeMode {
        case "plan": self = .plan
        case "default", "manual", "dontAsk": self = .ask
        case "acceptEdits": self = .edit
        case "auto": self = .auto
        case "bypassPermissions": self = .full
        default: return nil
        }
    }

    /// What Codex calls sandbox, approval policy, and reviewer. "Ask first"
    /// keeps the sandbox read-only, so the operating system holds it back, not
    /// the model's good will.
    struct CodexAccess: Equatable {
        var sandbox: String
        var approval: String
        var reviewer: String
    }

    var codexAccess: CodexAccess {
        switch self {
        case .plan, .ask: CodexAccess(sandbox: "read-only", approval: "on-request", reviewer: "user")
        case .edit: CodexAccess(sandbox: "workspace-write", approval: "on-request", reviewer: "user")
        case .auto: CodexAccess(sandbox: "workspace-write", approval: "on-request", reviewer: "auto_review")
        case .full: CodexAccess(sandbox: "danger-full-access", approval: "never", reviewer: "user")
        }
    }

    func codexSandboxPolicy(folder: String, others: [String] = []) -> RuntimeJSON {
        switch codexAccess.sandbox {
        case "danger-full-access": .object(["type": .string("dangerFullAccess")])
        case "workspace-write":
            .object(["type": .string("workspaceWrite"), "writableRoots": .array(([folder] + others).map(RuntimeJSON.string)), "networkAccess": .bool(false)])
        default: .object(["type": .string("readOnly"), "networkAccess": .bool(false)])
        }
    }
}

/// What the owner chose for a session. Nil leaves it to the tool.
public struct SessionSettings: Codable, Equatable, Sendable {
    public var model: String?
    public var effort: String?
    public var level: PermissionLevel
    public init(model: String? = nil, effort: String? = nil, level: PermissionLevel = .ask) {
        self.model = model; self.effort = effort; self.level = level
    }
}

/// A model one of the tools offers, as the tool describes it.
public struct SessionModelChoice: Codable, Equatable, Identifiable, Sendable {
    /// What the tool takes as the model's name.
    public var id: String
    public var name: String
    public var detail: String
    public var efforts: [String]
    public var defaultEffort: String?
    public var isDefault: Bool
    public init(id: String, name: String, detail: String = "", efforts: [String] = [], defaultEffort: String? = nil, isDefault: Bool = false) {
        self.id = id; self.name = name; self.detail = detail; self.efforts = efforts
        self.defaultEffort = defaultEffort; self.isDefault = isDefault
    }

    static func claude(_ row: RuntimeJSON) -> SessionModelChoice? {
        guard let id = row["value"].stringValue, !id.isEmpty else { return nil }
        return SessionModelChoice(id: id, name: row["displayName"].stringValue ?? id, detail: row["description"].stringValue ?? "",
            efforts: (row["supportedEffortLevels"].arrayValue ?? []).compactMap(\.stringValue), isDefault: id == "default")
    }

    static func codex(_ row: RuntimeJSON) -> SessionModelChoice? {
        guard let id = row["model"].stringValue ?? row["id"].stringValue, row["hidden"].boolValue != true else { return nil }
        return SessionModelChoice(id: id, name: row["displayName"].stringValue ?? id, detail: row["description"].stringValue ?? "",
            efforts: (row["supportedReasoningEfforts"].arrayValue ?? []).compactMap { $0["reasoningEffort"].stringValue },
            defaultEffort: row["defaultReasoningEffort"].stringValue, isDefault: row["isDefault"].boolValue == true)
    }

    /// "xhigh" as a word.
    public static func effortTitle(_ effort: String) -> String {
        switch effort {
        case "none": "None"
        case "minimal": "Minimal"
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra high"
        case "max": "Maximum"
        default: effort.prefix(1).uppercased() + effort.dropFirst()
        }
    }
}
