import ProjectControlCore
import SwiftUI

/// "?" in an empty field: the signs and keys that work where one writes.
struct KeysPanel: View {
    let provider: AgentProvider
    var isManager = false
    let close: () -> Void

    typealias Line = (key: String, what: String)

    static func signs(_ provider: AgentProvider) -> [Line] {
        [("/", "Commands"), ("@", "Name a file")] + (provider == .codex ? [("$", "Use a skill")] : [])
            + [("!", "Run a command in your shell"), ("#", "Send it to another project"), ("?", "Show these keys")]
    }
    static let keys: [Line] = [
        ("↩", "Send, also while it works"), ("⌥↩", "Send after the turn"), ("⇧↩", "New line, also \\ and ↩"), ("tab", "Complete a name"), ("⇧tab", "How freely it works"),
        ("↑", "What waits, or the last prompt"), ("⌃R", "Find an earlier prompt"), ("esc", "Stop the tool"), ("esc esc", "Clear, or go back to a prompt"), ("⌃C", "Stop what runs, or clear"),
        ("⌃B", "Let your command go on behind"), ("⌃W", "Delete a word, ⌃U the line")
    ]
    /// The Manager runs nothing of the owner's and asks for nothing, so these do
    /// nothing there.
    static func hasUse(_ line: Line, isManager: Bool) -> Bool { !isManager || !["@", "$", "!", "#", "⇧tab", "⌃B", "esc esc"].contains(line.key) }
    static let window: [Line] = [
        ("⌘K", "Go to anything"), ("⌘J", "Next that needs you"), ("⌘N", "New session"), ("⌃tab", "Next tab of the project"),
        ("⌥⌘↓", "Next project"), ("⌘F", "Find in the conversation"), ("⌃O", "Show every step"), ("⌥⌘I", "Changes and details")
    ]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(alignment: .top, spacing: 26) {
            column("Signs", Self.signs(provider).filter { Self.hasUse($0, isManager: isManager) })
            column("While you write", Self.keys.filter { Self.hasUse($0, isManager: isManager) })
            column("Anywhere", Self.window)
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .background(Palette.panel, in: shape).overlay { shape.strokeBorder(Color.primary.opacity(0.14)) }
        .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
        .contentShape(shape).onTapGesture(perform: close)
        .accessibilityElement(children: .contain).accessibilityLabel("Keys and signs").accessibilityIdentifier("project-control.composer.keys")
    }

    private func column(_ title: String, _ lines: [Line]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.caption).foregroundStyle(.secondary).padding(.bottom, 1)
            ForEach(lines, id: \.key) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(line.key).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                    Text(line.what).font(.system(size: 12.5)).fixedSize()
                }.accessibilityElement(children: .combine)
            }
        }
    }
}
