import CryptoKit
import Foundation

/// Records on its project that a session worked from here, so that the
/// evidence pages and handoffs know of it too. Only how it stands and when are
/// recorded: no prompt, no answer, and no ID of the tool's.
public enum SessionRunObservation {
    /// The name is from the first version, whose records stay readable.
    public static let sourceID = SourceID("project-control-conversations")

    /// The same for one session every time, and of no use to find it.
    /// `recordID` is `AgentSessionRecord.id`.
    public static func sessionID(recordID: String) -> SessionID {
        let digest = SHA256.hash(data: Data("project-control:session:\(recordID.lowercased())".utf8))
        return SessionID("session:" + digest.prefix(16).map { String(format: "%02x", $0) }.joined())
    }

    public static func observation(
        sessionID: SessionID,
        projectID: ProjectID,
        workspaceID: WorkspaceID?,
        lifecycle: SessionLifecycle,
        at date: Date,
        id: ObservationID = ObservationID(UUID().uuidString)
    ) -> ProjectObservation {
        ProjectObservation(
            id: id,
            projectID: projectID,
            workspaceID: workspaceID,
            sessionID: sessionID,
            sourceID: sourceID,
            trust: .localObservation,
            payload: .sessionLifecycle(lifecycle),
            observedAt: date,
            effectiveAt: date
        )
    }
}
