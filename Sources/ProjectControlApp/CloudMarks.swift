import ProjectControlCore
import SwiftUI

extension PortfolioModel {
    /// The session of a cloud whose page is open, if one is.
    var openCloudSession: CloudSession? { cloud[openSessionID] }
    /// The session on screen, by the ID the lists use.
    var openRecordID: String? { openSession?.recordID ?? openCloudSession?.recordID }

    func place(of session: CloudSession) -> SidebarItem {
        sessions.project(in: session.folder, id: session.recordID).map { .project($0.id) } ?? .folder(session.folder)
    }

    /// One that is open has a tab, also when nothing goes on in it.
    func openCloudTab(in place: SidebarItem, beside tabs: [SessionTab]) -> SessionTab? {
        guard let session = openCloudSession, self.place(of: session) == place, !tabs.contains(where: { $0.id == session.recordID }) else { return nil }
        return SessionTab(id: session.recordID, title: session.title, provider: session.provider, startedAt: session.startedAt, record: session.record())
    }
}

/// The sign of a session that runs elsewhere than on this Mac.
struct CloudMark: View {
    var body: some View {
        Image(systemName: "cloud").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).help("It runs in the cloud, and goes on without this Mac.")
            .accessibilityLabel("In the cloud")
    }
}

extension SessionText {
    /// How the state of a session in the cloud reads.
    static func cloud(_ session: AgentSessionRecord) -> String {
        switch session.activity {
        case .working: "Works in the cloud"
        case .past: "Over"
        case .needsAnswer: session.waitingFor ?? "Waits for you"
        case .finished: "Finished in the cloud"
        case .failed: "Did not work in the cloud"
        }
    }
}

/// What the menu of a listed session offers for one in the cloud.
struct CloudMenu: View {
    let id: String
    let model: PortfolioModel

    var body: some View {
        if let session = model.cloud[id] {
            CloudPlaces(session: session, cloud: model.cloud)
            Button("Look at GitHub now") { Task { await model.cloud.look([session.id]) } }
        }
    }
}

/// The ways out of this app to a session in the cloud.
struct CloudPlaces: View {
    let session: CloudSession
    let cloud: CloudCenter

    var body: some View {
        Button(session.provider == .claude ? "Open its page" : "Open Codex on the web") { cloud.openPage(of: session) }
        if session.nativeID != nil {
            Button(session.provider == .claude ? "Bring the conversation to Terminal" : "Open it in Terminal") { if let problem = cloud.openInTerminal(session) { cloud.talk(session.id) { $0.problem = problem } } }
        }
        if let request = session.request { Button("Show its pull request #\(String(request.number))") { cloud.center.openPage(request.page) } }
        else if session.hasWork { Button("Make a pull request on GitHub…") { cloud.openPullRequest(for: session) } }
    }
}
