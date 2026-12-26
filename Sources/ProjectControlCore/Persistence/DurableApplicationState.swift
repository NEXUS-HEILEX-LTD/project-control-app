import Foundation

/// User-controlled retention limits that are persisted with the encrypted
/// application state. Enforcement is deliberately separate from storage so a
/// future policy change cannot silently delete append-only evidence.
public struct RetentionSettings: Codable, Equatable, Sendable {
    public var evidenceDays: Int
    public var providerEventDays: Int

    public init(evidenceDays: Int = 365, providerEventDays: Int = 90) {
        self.evidenceDays = evidenceDays
        self.providerEventDays = providerEventDays
    }
}

public struct FreshnessSettings: Codable, Equatable, Sendable {
    public var localGitSeconds: TimeInterval
    public var providerSeconds: TimeInterval

    public init(
        localGitSeconds: TimeInterval = 86_400,
        providerSeconds: TimeInterval = 3_600
    ) {
        self.localGitSeconds = max(60, localGitSeconds)
        self.providerSeconds = max(60, providerSeconds)
    }
}

public struct PersistedIdentityAlias: Codable, Equatable, Hashable, Sendable {
    public let workspacePath: String
    public let repositoryFingerprint: String

    public init(workspacePath: String, repositoryFingerprint: String) {
        self.workspacePath = URL(fileURLWithPath: workspacePath)
            .standardizedFileURL.path
        self.repositoryFingerprint = repositoryFingerprint
    }
}

/// Durable identity evidence used to apply the same deterministic matching
/// policy after an application relaunch.
public struct PersistedProjectIdentity: Codable, Equatable, Sendable {
    public let projectID: ProjectID
    public var userConfirmedWorkspacePaths: Set<String>
    public var workspacePaths: Set<String>
    public var gitCommonDirectories: Set<String>
    public var aliases: Set<PersistedIdentityAlias>
    public var repositoryFingerprints: Set<String>

    public init(
        projectID: ProjectID,
        userConfirmedWorkspacePaths: Set<String> = [],
        workspacePaths: Set<String> = [],
        gitCommonDirectories: Set<String> = [],
        aliases: Set<PersistedIdentityAlias> = [],
        repositoryFingerprints: Set<String> = []
    ) {
        self.projectID = projectID
        self.userConfirmedWorkspacePaths = Self.normalized(
            userConfirmedWorkspacePaths
        )
        self.workspacePaths = Self.normalized(workspacePaths)
        self.gitCommonDirectories = Self.normalized(gitCommonDirectories)
        self.aliases = aliases
        self.repositoryFingerprints = repositoryFingerprints
    }

    public var resolverIdentity: KnownProjectIdentity {
        KnownProjectIdentity(
            projectID: projectID.rawValue,
            userConfirmedWorkspacePaths: userConfirmedWorkspacePaths,
            workspacePaths: workspacePaths,
            gitCommonDirectories: gitCommonDirectories,
            aliases: Set(
                aliases.map {
                    ProjectIdentityAlias(
                        workspacePath: $0.workspacePath,
                        repositoryFingerprint: $0.repositoryFingerprint
                    )
                }
            ),
            repositoryFingerprints: repositoryFingerprints
        )
    }

    private static func normalized(_ paths: Set<String>) -> Set<String> {
        Set(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
    }
}

/// A single encrypted, atomically replaced application checkpoint. This is a
/// projection cache, not a replacement for immutable observations/evidence.
public struct DurableApplicationState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public private(set) var schemaVersion: Int
    public var approvedRootPaths: [String]
    public var projects: [ProjectSnapshot]
    public var sources: [SourceStatus]
    public var lastScanAt: Date?
    public var identities: [PersistedProjectIdentity]
    public var workspaceIdentities: [PersistedWorkspaceIdentity]
    public var identityIssues: [IdentityIssue]
    public var identityAliases: [ProjectCanonicalAlias]
    public var passiveSourceConnections: [PassiveSourceConnection]
    public var agentLoopTrustRegistry: AgentLoopTrustRegistry
    public var agentLoopReceiptLedger: AgentLoopReceiptLedger
    public var sourceCursors: [String: String]
    public var retentionSettings: RetentionSettings
    public var freshnessSettings: FreshnessSettings
    public var workspaceState: PersonalWorkspaceState
    public var planningState: PlanningState

    public init(
        approvedRootPaths: [String] = [],
        projects: [ProjectSnapshot] = [],
        sources: [SourceStatus] = [],
        lastScanAt: Date? = nil,
        identities: [PersistedProjectIdentity] = [],
        workspaceIdentities: [PersistedWorkspaceIdentity] = [],
        identityIssues: [IdentityIssue] = [],
        identityAliases: [ProjectCanonicalAlias] = [],
        passiveSourceConnections: [PassiveSourceConnection] = [],
        agentLoopTrustRegistry: AgentLoopTrustRegistry = AgentLoopTrustRegistry(),
        agentLoopReceiptLedger: AgentLoopReceiptLedger = AgentLoopReceiptLedger(),
        sourceCursors: [String: String] = [:],
        retentionSettings: RetentionSettings = RetentionSettings(),
        freshnessSettings: FreshnessSettings = FreshnessSettings(),
        planningState: PlanningState = PlanningState(),
        workspaceState: PersonalWorkspaceState = PersonalWorkspaceState()
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.approvedRootPaths = Array(
            Set(
                approvedRootPaths.map {
                    URL(fileURLWithPath: $0).standardizedFileURL.path
                }
            )
        ).sorted()
        self.projects = projects
        self.sources = sources
        self.lastScanAt = lastScanAt
        self.identities = identities
        self.workspaceIdentities = workspaceIdentities
        self.identityIssues = identityIssues
        self.identityAliases = identityAliases
        self.passiveSourceConnections = passiveSourceConnections
        self.agentLoopTrustRegistry = agentLoopTrustRegistry
        self.agentLoopReceiptLedger = agentLoopReceiptLedger
        self.sourceCursors = sourceCursors
        self.retentionSettings = retentionSettings
        self.freshnessSettings = freshnessSettings
        self.planningState = planningState
        self.workspaceState = workspaceState
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case approvedRootPaths
        case projects
        case sources
        case lastScanAt
        case identities
        case workspaceIdentities
        case identityIssues
        case identityAliases
        case passiveSourceConnections
        case agentLoopTrustRegistry
        case agentLoopReceiptLedger
        case sourceCursors
        case retentionSettings
        case freshnessSettings
        case planningState
        case workspaceState
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(
            Int.self,
            forKey: .schemaVersion
        ) ?? 1
        approvedRootPaths = try container.decodeIfPresent(
            [String].self,
            forKey: .approvedRootPaths
        ) ?? []
        projects = try container.decodeIfPresent(
            [ProjectSnapshot].self,
            forKey: .projects
        ) ?? []
        sources = try container.decodeIfPresent(
            [SourceStatus].self,
            forKey: .sources
        ) ?? []
        lastScanAt = try container.decodeIfPresent(Date.self, forKey: .lastScanAt)
        identities = try container.decodeIfPresent(
            [PersistedProjectIdentity].self,
            forKey: .identities
        ) ?? []
        workspaceIdentities = try container.decodeIfPresent(
            [PersistedWorkspaceIdentity].self,
            forKey: .workspaceIdentities
        ) ?? []
        identityIssues = try container.decodeIfPresent(
            [IdentityIssue].self,
            forKey: .identityIssues
        ) ?? []
        identityAliases = try container.decodeIfPresent(
            [ProjectCanonicalAlias].self,
            forKey: .identityAliases
        ) ?? []
        passiveSourceConnections = try container.decodeIfPresent(
            [PassiveSourceConnection].self,
            forKey: .passiveSourceConnections
        ) ?? []
        agentLoopTrustRegistry = try container.decodeIfPresent(
            AgentLoopTrustRegistry.self,
            forKey: .agentLoopTrustRegistry
        ) ?? AgentLoopTrustRegistry()
        agentLoopReceiptLedger = try container.decodeIfPresent(
            AgentLoopReceiptLedger.self,
            forKey: .agentLoopReceiptLedger
        ) ?? AgentLoopReceiptLedger()
        sourceCursors = try container.decodeIfPresent(
            [String: String].self,
            forKey: .sourceCursors
        ) ?? [:]
        retentionSettings = try container.decodeIfPresent(
            RetentionSettings.self,
            forKey: .retentionSettings
        ) ?? RetentionSettings()
        freshnessSettings = try container.decodeIfPresent(
            FreshnessSettings.self,
            forKey: .freshnessSettings
        ) ?? FreshnessSettings()
        workspaceState = try container.decodeIfPresent(PersonalWorkspaceState.self, forKey: .workspaceState) ?? PersonalWorkspaceState()
        planningState = try container.decodeIfPresent(
            PlanningState.self,
            forKey: .planningState
        ) ?? PlanningState()

        approvedRootPaths = Array(
            Set(
                approvedRootPaths.map {
                    URL(fileURLWithPath: $0).standardizedFileURL.path
                }
            )
        ).sorted()
    }

    /// Called only after authenticating the checkpoint against its stored
    /// schema metadata. Its next atomic save writes the current schema while
    /// preserving all fields, including future additive workspace state.
    public func upgradedForCurrentSchema() -> DurableApplicationState {
        var state = self
        state.schemaVersion = Self.currentSchemaVersion
        return state
    }
}

extension DurableApplicationState {
    /// Prepares a checkpoint restored from a backup or recovery kit before the
    /// app adopts it. A restored checkpoint is an earlier state, possibly one
    /// someone else prepared, not the owner's current consent:
    /// - every agent loop key revoked in `current` stays revoked, even when
    ///   the restored checkpoint predates the revocation (revocation is
    ///   sticky, Docs/AGENT_LOOP_KEYS.md §2.4-2.5);
    /// - work in Codex and Claude Code, the session list, token monitoring,
    ///   and full access start off, and folders are trusted only where they
    ///   are now, so restoring never starts a tool or a monitor, or runs an
    ///   executable path the artifact recorded, until the owner turns them on
    ///   again in Settings.
    public func preparedForRestore(replacing current: DurableApplicationState?) -> DurableApplicationState {
        var prepared = self
        if let current {
            prepared.agentLoopTrustRegistry = agentLoopTrustRegistry
                .mergingRevocations(from: current.agentLoopTrustRegistry)
        }
        prepared.workspaceState.preferences.engineAccessEnabled = false
        prepared.workspaceState.tokens.isEnabled = false
        prepared.workspaceState.sessionListing?.isEnabled = false
        prepared.workspaceState.commandCenter?.allowsFullAccess = false
        // What leaves this Mac for a cloud is asked about again, and a plan for
        // many projects is shown again before it starts.
        prepared.workspaceState.commandCenter?.cloud.forgetConsent()
        prepared.workspaceState.commandCenter?.fleet.settings.startsAtOnce = false
        // A folder the owner no longer trusts stays that way. Where nothing is
        // known about now, each folder is asked about again.
        let trusted = current?.workspaceState.command.trustedFolders ?? []
        prepared.workspaceState.commandCenter?.trustedFolders.formIntersection(trusted)
        return prepared
    }
}
