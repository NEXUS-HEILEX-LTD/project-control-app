import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Sessions recorded on their project")
struct SessionRunObservationTests {
    private let projectID = ProjectID("project")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A session has one record under a name that does not tell the tool's own ID")
    func names() {
        let native = "8B0C1A52-6F55-4E3A-9C41-3F7E52A0D111"
        let claude = SessionRunObservation.sessionID(recordID: AgentSessionRecord.identifier(provider: .claude, nativeID: native))
        // The tools and the lists do not agree on how an ID is written.
        #expect(claude == SessionRunObservation.sessionID(recordID: AgentSessionRecord.identifier(provider: .claude, nativeID: native.lowercased())))
        #expect(claude != SessionRunObservation.sessionID(recordID: AgentSessionRecord.identifier(provider: .codex, nativeID: native)))
        #expect(claude.rawValue.hasPrefix("session:") && !claude.rawValue.lowercased().contains(native.prefix(8).lowercased()))
    }

    @Test("Its start and its end are one session on the project, in its latest state")
    func projection() throws {
        let workspaceID = WorkspaceID("workspace"), first = SessionRunObservation.sessionID(recordID: "claude:a"), second = SessionRunObservation.sessionID(recordID: "codex:b")
        func observation(_ id: String, _ session: SessionID, _ lifecycle: SessionLifecycle, after seconds: TimeInterval) -> ProjectObservation {
            SessionRunObservation.observation(sessionID: session, projectID: projectID, workspaceID: workspaceID, lifecycle: lifecycle,
                at: start.addingTimeInterval(seconds), id: ObservationID(id))
        }
        let started = observation("started", first, .running, after: 0), finished = observation("finished", first, .succeeded, after: 60)
        #expect(started.trust == .localObservation && started.workspaceID == workspaceID && started.sourceID == SessionRunObservation.sourceID)
        let snapshot = ProjectionEngine().project(ProjectionInput(projectID: projectID, displayName: "Project",
            observations: [finished, observation("other", second, .cancelled, after: 30), started], evidence: [], sourceStatuses: [],
            repositoryState: nil, asOf: start.addingTimeInterval(120)))
        #expect(snapshot.sessions.count == 2)
        #expect(snapshot.sessions.first { $0.id == first }?.lifecycle == .succeeded)
        #expect(snapshot.sessions.first { $0.id == second }?.lifecycle == .cancelled)
    }
}
