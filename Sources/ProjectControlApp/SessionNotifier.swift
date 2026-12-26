import Foundation
import ProjectControlCore
import UserNotifications

/// Tells the owner when a session starts waiting for them while Project
/// Control is in the background. Off until the owner turns it on.
@MainActor
final class SessionNotifier {
    /// Sessions that already waited the last time, so each wait is told once.
    private var known: Set<String>?

    /// The sessions that started waiting since the last call. The first call
    /// only remembers what already waits.
    func newlyWaiting(in today: PortfolioToday) -> [AgentSessionRecord] {
        let waiting = today.needsAnswer + today.news
        // A session that finishes again later is news again.
        func key(_ session: AgentSessionRecord) -> String {
            "\(session.id)|\(session.activity.rawValue)|\(session.waitingFor ?? "")|"
                + "\(session.activity == .needsAnswer ? 0 : session.lastActivityAt?.timeIntervalSince1970 ?? 0)"
        }
        let keys = Set(waiting.map(key))
        defer { known = keys }
        guard let known else { return [] }
        return waiting.filter { !known.contains(key($0)) }
    }

    func reset() { known = nil }

    /// Notifications need a real app bundle; a test process has none.
    static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    /// Asks macOS for permission. Returns whether notifications may be shown.
    static func requestPermission() async -> Bool {
        guard isAvailable else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Where a notification keeps the session a click on it opens.
    nonisolated static let sessionKey = "session"

    static func content(for sessions: [AgentSessionRecord], projectName: (AgentSessionRecord) -> String?)
        -> (title: String, body: String, sessionID: String?)? {
        guard let first = sessions.first else { return nil }
        if sessions.count > 1 {
            let names = Set(sessions.map { projectName($0) ?? $0.provider.displayName }).sorted()
            return ("\(sessions.count) sessions wait for you", names.prefix(4).joined(separator: ", ") + (names.count > 4 ? " and more" : ""), nil)
        }
        return ("\(projectName(first) ?? first.provider.displayName): \(SessionText.status(first))", first.title, first.id)
    }

    func post(_ sessions: [AgentSessionRecord], projectName: (AgentSessionRecord) -> String?) {
        guard let text = Self.content(for: sessions, projectName: projectName) else { return }
        post(text.title, text.body, session: text.sessionID)
    }

    func post(_ title: String, _ body: String, session: String? = nil) {
        guard Self.isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        if let session { content.userInfo = [Self.sessionKey: session] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
