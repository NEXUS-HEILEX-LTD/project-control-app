import ProjectControlCore
import SwiftUI

extension Int {
    /// "1 project", "3 projects".
    func of(_ one: String) -> String { "\(formatted()) \(one)\(self == 1 ? "" : "s")" }
}

extension ActivityState {
    var title: String {
        switch self {
        case .unknown: "Unknown"
        case .dormant: "Dormant"
        case .active: "Active"
        case .waiting: "Waiting"
        case .blocked: "Blocked"
        case .paused: "Paused"
        case .finished: "Finished"
        }
    }

    var color: Color {
        switch self {
        case .unknown, .dormant: .secondary
        case .active: .green
        case .waiting, .paused: .orange
        case .blocked: .red
        case .finished: .blue
        }
    }
}

extension DeliveryStage {
    var title: String {
        switch self {
        case .unknown: "Unknown stage"
        case .discovery: "Discovery"
        case .prototype: "Prototype"
        case .workingMVP: "Working MVP"
        case .hardening: "Hardening"
        case .verification: "Verification"
        case .releaseCandidate: "Release candidate"
        case .releaseReady: "Release ready"
        case .retired: "Retired"
        }
    }
}

extension PresenceState {
    var title: String {
        switch self {
        case .unknown: "Presence unknown"
        case .present: "Present"
        case .absent: "Absent"
        }
    }

    var color: Color {
        switch self {
        case .unknown: .secondary
        case .present: .green
        case .absent: .orange
        }
    }
}

extension GateStatus {
    var title: String {
        switch self {
        case .unknown: "Gate unknown"
        case .go: "Go"
        case .conditional: "Conditional"
        case .noGo: "No-go"
        }
    }

    var color: Color {
        switch self {
        case .unknown: .secondary
        case .go: .green
        case .conditional: .orange
        case .noGo: .red
        }
    }
}

extension BlockerKind {
    var title: String {
        switch self {
        case .unknown: "Unknown blocker"
        case .none: "No blocker"
        case .owner: "Owner"
        case .technical: "Technical"
        case .external: "External"
        case .security: "Security"
        case .release: "Release"
        }
    }

    var color: Color {
        switch self {
        case .unknown: .secondary
        case .none: .green
        case .owner, .external: .orange
        case .technical, .security, .release: .red
        }
    }
}

extension EvidenceTrust {
    var title: String {
        switch self {
        case .providerClaim: "Reported by a tool"
        case .structuredArtifact: "Signed results"
        case .localObservation: "Read on this Mac"
        case .manualAssertion: "Recorded by you"
        }
    }
}

extension ContinuityContextGap {
    var title: String {
        switch self {
        case .repositoryBindingMissing: "The repository has not been read."
        case .currentRevisionEvidenceMissing: "Nothing is recorded for the files as they are now."
        case .staleProjection: "The records are out of date."
        case .incompleteCoverage: "A source could not be read completely."
        }
    }
}

extension EvidenceFreshness {
    var title: String {
        switch self {
        case .current: "Current"
        case .staleRevision: "Revision changed"
        case .staleDirtyFingerprint: "Working tree changed"
        case .staleRevisionAndDirtyFingerprint: "Repository state changed"
        case .sourceUnavailable: "Source unavailable"
        case .expired: "Expired"
        }
    }

    var color: Color {
        switch self {
        case .current: .green
        case .staleRevision, .staleDirtyFingerprint,
             .staleRevisionAndDirtyFingerprint, .expired: .orange
        case .sourceUnavailable: .red
        }
    }
}

extension EvidenceKind {
    var title: String {
        switch self {
        case .gitState: "Git state"
        case .test: "Test"
        case .build: "Build"
        case .artifact: "Artifact"
        case .releaseGate: "Release gate"
        case .agentLoop: "Agent loop"
        case .manual: "Manual"
        }
    }
}

extension SessionLifecycle {
    var title: String {
        switch self {
        case .unknown: "Unknown"
        case .queued: "Queued"
        case .running: "Running"
        case .needsInput: "Needs input"
        case .succeeded: "Succeeded"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        case .stale: "Stale"
        }
    }

    var color: Color {
        switch self {
        case .unknown, .cancelled, .stale: .secondary
        case .queued: .blue
        case .running, .succeeded: .green
        case .needsInput: .orange
        case .failed: .red
        }
    }
}

extension AttentionKind {
    var title: String {
        switch self {
        case .ownerDecision: "Owner decisions"
        case .releaseNoGo: "Release no-go"
        case .sourceUnavailable: "Source availability"
        case .staleEvidence: "Stale evidence"
        }
    }
}

extension IdentityIssueKind {
    var title: String {
        switch self {
        case .fingerprintCandidate: "Possible existing project"
        case .exactEvidenceConflict: "Conflicting identity evidence"
        }
    }
}

extension ExplicitExportProvider {
    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        }
    }

    var systemImage: String {
        switch self {
        case .codex: "hexagon"
        case .claude: "asterisk"
        }
    }
}

extension ExplicitExportAuthorizationState {
    var title: String {
        switch self {
        case .active: "Active"
        case .loggedOut: "Logged out"
        case .revoked: "Revoked"
        case .partialPermissions: "Partial permissions"
        case .providerUnavailable: "Provider unavailable"
        case .unknown: "Unknown"
        }
    }
}

extension AttentionPriority {
    var systemImage: String {
        switch self {
        case .p1: "exclamationmark.octagon.fill"
        case .p2: "exclamationmark.triangle.fill"
        case .p3: "info.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .p1: .red
        case .p2: .orange
        case .p3: .blue
        }
    }
}

extension SourceHealth {
    var title: String {
        switch self {
        case .unknown: "Unknown"
        case .healthy: "Healthy"
        case .stale: "Stale"
        case .critical: "Critical"
        case .failed: "Failed"
        case .unsupported: "Unsupported"
        }
    }

    var systemImage: String {
        switch self {
        case .healthy: "checkmark.circle.fill"
        case .unknown: "questionmark.circle"
        case .stale: "clock.badge.exclamationmark"
        case .critical: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        case .unsupported: "nosign"
        }
    }

    var color: Color {
        switch self {
        case .healthy: .green
        case .unknown, .unsupported: .secondary
        case .stale: .orange
        case .critical, .failed: .red
        }
    }
}

extension CoverageStatus {
    var title: String {
        switch self {
        case .complete: "Complete"
        case .partial: "Partial"
        case .failed: "Failed"
        case .unsupported: "Unsupported"
        case .notScanned: "Not scanned"
        }
    }

    var color: Color {
        switch self {
        case .complete: .green
        case .partial: .orange
        case .failed: .red
        case .unsupported, .notScanned: .secondary
        }
    }
}

extension ProjectRelationshipKind {
    var title: String {
        switch self {
        case .dependsOn: "Depends on"
        case .supersedes: "Supersedes"
        case .relatedTo: "Related to"
        }
    }

    /// Phrase used in effect previews: "<project> <phrase> <target>".
    var phrase: String {
        switch self {
        case .dependsOn: "depends on"
        case .supersedes: "supersedes"
        case .relatedTo: "is related to"
        }
    }

    /// Phrase used after "will no longer".
    var infinitive: String {
        switch self {
        case .dependsOn: "depend on"
        case .supersedes: "supersede"
        case .relatedTo: "be related to"
        }
    }
}

extension OwnerGateDecision {
    var title: String {
        switch self {
        case .go: "Go — I approve"
        case .conditional: "Conditional"
        case .noGo: "No-go"
        case .holdForOwner: "Hold for my decision"
        }
    }

    var effect: String {
        switch self {
        case .go:
            "The release gate becomes Go. A later claim of a provider or an agent loop can still lower it."
        case .conditional:
            "The release gate becomes Conditional. Provider and agent loop claims cannot change it until you record a newer decision."
        case .noGo:
            "The release gate becomes No-go and a P1 release item appears. Provider and agent loop claims cannot change it until you record a newer decision."
        case .holdForOwner:
            "The gate is held for your decision: its status becomes Unknown and a P1 owner-decision item appears. Only a newer owner decision can clear it."
        }
    }
}

/// What a restore does, for the dialogs that ask before one.
enum RestoreText {
    private static let counts = TokenCompanionService.Configuration.isBundled()
    private static let result = "Approved folders, projects, plans, and trusted keys go back to what they were then. Keys you revoked stay revoked. Sessions that work here stop first; they stay in Codex and Claude Code. The session list\(counts ? "," : " and") work in both tools\(counts ? ", and token counting" : "") start turned off, and so does every scheduled prompt."
    /// What the owner reads after one.
    static let whatIsOff = "The session list\(counts ? "," : " and") work in Codex and Claude Code\(counts ? ", and token counting" : "") are off until you turn them on again in Settings. Scheduled prompts are off as well. Keys you revoked stay revoked."

    static func backup(_ url: URL?) -> String {
        "\(name(url, "The backup")) is checked first and then replaces what Project Control holds now. The current database is kept as an archive if it can be opened. \(result)"
    }
    static func kit(_ url: URL?) -> String {
        "\(name(url, "The kit")), its code, and the database in it are checked first. Then they replace the current database and its Keychain key. A current database is kept as an archive. \(result)"
    }
    private static func name(_ url: URL?, _ fallback: String) -> String {
        url.map { "“\(ApplicationVisibleText.shown($0.lastPathComponent))”" } ?? fallback
    }
}

/// Untrusted text (folder names, key IDs, provider labels and claims) as shown
/// in decisions: invisible and direction-changing characters appear as
/// `\u{…}` escapes, so a label cannot visually impersonate another.
enum ApplicationVisibleText {
    static func shown(_ text: String) -> String { ApprovalDisplay.visible(text).text }
}
