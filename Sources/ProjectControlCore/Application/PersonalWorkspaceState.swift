import Foundation

public struct WorkspacePreferences: Codable, Equatable, Sendable {
    public var codexExecutable: String
    public var claudeExecutable: String
    public var preferredProvider: AgentProvider
    /// Working in Codex and Claude Code from here is opt-in. Until the owner
    /// turns it on, Project Control starts no session in either tool.
    /// Checkpoints written before this switch existed decode as off.
    public var engineAccessEnabled: Bool
    public init(codexExecutable: String = "", claudeExecutable: String = "", preferredProvider: AgentProvider = .codex,
                engineAccessEnabled: Bool = false) {
        self.codexExecutable = codexExecutable
        self.claudeExecutable = claudeExecutable
        self.preferredProvider = preferredProvider
        self.engineAccessEnabled = engineAccessEnabled
    }

    /// The tool for new work where nothing else says so: the one the owner
    /// likes best, or the other where only that was found on this Mac.
    public var firstProvider: AgentProvider {
        func wasFound(_ provider: AgentProvider) -> Bool { !(provider == .codex ? codexExecutable : claudeExecutable).isEmpty }
        return !wasFound(preferredProvider) && wasFound(preferredProvider.other) ? preferredProvider.other : preferredProvider
    }

    private enum CodingKeys: String, CodingKey {
        case codexExecutable, claudeExecutable, preferredProvider, engineAccessEnabled
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        codexExecutable = try container.decode(String.self, forKey: .codexExecutable)
        claudeExecutable = try container.decode(String.self, forKey: .claudeExecutable)
        preferredProvider = try container.decode(AgentProvider.self, forKey: .preferredProvider)
        engineAccessEnabled = try container.decodeIfPresent(Bool.self, forKey: .engineAccessEnabled) ?? false
    }
}

/// Encrypted with the application checkpoint, included in all backups and recovery kits.
public struct PersonalWorkspaceState: Codable, Equatable, Sendable {
    public var runtime: RuntimeState
    public var tokens: TokenTrackingState
    public var preferences: WorkspacePreferences
    public var tokenMappings: [TokenWorkspaceBinding]
    /// The owner's Yellow-zone decisions (DESIGN.md §2), newest last. Nil in
    /// checkpoints written before the log existed.
    public var auditLog: [WorkspaceAuditEntry]?
    /// Folders the owner added as projects although they hold no Git
    /// repository. Nil in checkpoints written before they could be added.
    public var trackedFolders: [String]?
    /// Choices about the Codex and Claude Code session list. Nil in
    /// checkpoints written before the list existed, which reads as off.
    public var sessionListing: SessionListingState?
    /// The session list choices, with defaults for an older checkpoint.
    public var sessions: SessionListingState {
        get { sessionListing ?? SessionListingState() }
        set { sessionListing = newValue }
    }
    /// Choices for working with both tools from here. Nil in checkpoints
    /// written before that was possible.
    public var commandCenter: CommandState?
    public var command: CommandState {
        get { commandCenter ?? CommandState() }
        set { commandCenter = newValue }
    }
    public init(runtime: RuntimeState = RuntimeState(), tokens: TokenTrackingState = TokenTrackingState(),
                preferences: WorkspacePreferences = WorkspacePreferences(), tokenMappings: [TokenWorkspaceBinding] = [],
                auditLog: [WorkspaceAuditEntry]? = nil,
                sessionListing: SessionListingState? = nil, trackedFolders: [String]? = nil, commandCenter: CommandState? = nil) {
        self.runtime = runtime; self.tokens = tokens; self.preferences = preferences; self.tokenMappings = tokenMappings
        self.auditLog = auditLog
        self.sessionListing = sessionListing; self.trackedFolders = trackedFolders; self.commandCenter = commandCenter
    }

    public static let maximumAuditEntries = 1_000

    /// Records one owner decision; the oldest entries go beyond the cap.
    public mutating func recordAudit(_ action: String, target: String = "", at date: Date = Date()) {
        var log = auditLog ?? []
        log.append(WorkspaceAuditEntry(action: action, target: String(target.prefix(1_024)), recordedAt: date))
        if log.count > Self.maximumAuditEntries { log.removeFirst(log.count - Self.maximumAuditEntries) }
        auditLog = log
    }
}

/// One recorded owner decision: what was done, to what, and when. Stored in
/// the encrypted checkpoint; never sent through MCP or to a provider.
public struct WorkspaceAuditEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var action: String
    public var target: String
    public var recordedAt: Date
    public init(id: String = UUID().uuidString, action: String, target: String, recordedAt: Date) {
        self.id = id; self.action = action; self.target = target; self.recordedAt = recordedAt
    }
}
