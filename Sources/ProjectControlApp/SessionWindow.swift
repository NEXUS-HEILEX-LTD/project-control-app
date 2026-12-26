import AppKit
import Darwin

/// Where the window of a session is, as far as its processes tell. An app that
/// is only brought to the front shows whatever was last in front there, which
/// may be another project.
struct SessionHost: Equatable {
    /// An app that has windows.
    struct App: Equatable {
        var processID: Int32
        var name: String
        var bundleID: String?
        /// Visual Studio Code, or an editor built from it.
        var isEditor = false
    }
    /// What keeps a process apart from every window.
    enum Between: String { case tmux, screen, ssh = "SSH" }
    struct Process: Equatable {
        var parent: Int32
        /// Its terminal device, such as `ttys004`.
        var tty: String?
        var name: String
    }

    static let claudeApp = "com.anthropic.claudefordesktop"

    var app: App?
    /// The device of the terminal that the app itself opened, which is the one
    /// its tab goes by. Behind tmux, screen, or SSH: that of the session itself.
    var tty: String?
    var between: Between?

    /// Walks up from a process to the app it runs in. Nil when it has ended.
    static func of(_ processID: Int32) -> SessionHost? {
        of(processID, process: process, app: app) {
            NSRunningApplication.runningApplications(withBundleIdentifier: TerminalTabs.iTerm.bundleID).first.flatMap { app($0.processIdentifier) }
        }
    }

    static func of(_ processID: Int32, process: (Int32) -> Process?, app: (Int32) -> App?, iTerm: () -> App?) -> SessionHost? {
        guard processID > 1, let first = process(processID) else { return nil }
        var current = processID, step = first
        var tty: String?, between: Between?
        for _ in 0..<32 {
            if let found = app(current) { return SessionHost(app: found, tty: between == nil ? tty : first.tty, between: between) }
            tty = step.tty ?? tty
            let name = step.name.lowercased()
            if current != processID {
                if name.hasPrefix("tmux") { between = between ?? .tmux }
                else if name == "screen" { between = between ?? .screen }
                else if name.hasPrefix("sshd") { between = between ?? .ssh }
            }
            // iTerm2 can keep its sessions in a server of its own, which is no
            // child of the app.
            if name.hasPrefix("itermserver"), between == nil, let found = iTerm() { return SessionHost(app: found, tty: tty) }
            guard step.parent > 1, let parent = process(step.parent) else { break }
            current = step.parent; step = parent
        }
        return SessionHost(tty: first.tty, between: between)
    }

    /// The call `ps` uses. It also describes another user's process: Terminal
    /// starts each shell through `login`, which runs as root.
    static func info(of processID: Int32) -> kinfo_proc? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, processID]
        guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    static func process(_ processID: Int32) -> Process? {
        guard let info = info(of: processID) else { return nil }
        var device = [CChar](repeating: 0, count: 64)
        let hasDevice = info.kp_eproc.e_tdev != -1 && devname_r(info.kp_eproc.e_tdev, S_IFCHR, &device, Int32(device.count)) != nil
        return Process(parent: info.kp_eproc.e_ppid,
            tty: hasDevice ? String(decoding: device.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) : nil,
            name: withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
    }

    static func app(_ processID: Int32) -> App? {
        guard let running = NSRunningApplication(processIdentifier: processID),
              running.activationPolicy == .regular || running.bundleIdentifier == claudeApp else { return nil }
        let product = running.bundleURL?.appendingPathComponent("Contents/Resources/app/product.json").path
        return App(processID: processID, name: running.localizedName ?? "The app", bundleID: running.bundleIdentifier,
            isEditor: product.map { FileManager.default.fileExists(atPath: $0) } ?? false)
    }
}

/// A terminal whose scripting dictionary names the device of every tab, so that
/// one tab can be chosen. The terminal opens the script itself, like any
/// `.command` file: macOS lets an app script itself, while Project Control,
/// which has no entitlement, may send it no Apple event.
enum TerminalTabs: CaseIterable {
    case terminal, iTerm

    var bundleID: String { self == .terminal ? "com.apple.Terminal" : "com.googlecode.iterm2" }
    var name: String { self == .terminal ? "Terminal" : "iTerm2" }

    init?(bundleID: String?) {
        guard let found = Self.allCases.first(where: { $0.bundleID == bundleID }) else { return nil }
        self = found
    }

    static let commandName = "show-session-tab.command"
    static let scriptName = "show-session-tab.applescript"
    static let answerName = "answer"

    /// Nothing but the name of a terminal device reaches a script.
    static func isDevice(_ tty: String) -> Bool {
        tty.hasPrefix("ttys") && (1...4).contains(tty.utf8.count - 4) && tty.utf8.dropFirst(4).allSatisfy { (48...57).contains($0) }
    }

    /// What the terminal opens, and the script that it runs.
    func files(choosing tty: String) -> [(name: String, text: String)]? {
        guard Self.isDevice(tty) else { return nil }
        // Terminal would keep the window that ran this. Something that no longer
        // belongs to the window closes it once nothing runs in it.
        let close = self == .terminal ? """
        /usr/bin/perl -MPOSIX -e 'exit if fork; POSIX::setsid(); exec @ARGV' /usr/bin/osascript "$here/\(Self.scriptName)" close "${said##* }" >/dev/null 2>&1 </dev/null

        """ : ""
        return [(Self.commandName, """
        #!/bin/sh
        # Project Control opened this to bring the tab on \(tty) to the front.
        here=$(/usr/bin/dirname "$0")
        said=$(/usr/bin/osascript "$here/\(Self.scriptName)" choose \(tty) "$(/usr/bin/tty)" 2>/dev/null)
        printf '%s\\n' "$said" > "$here/\(Self.answerName)"
        \(close)
        """), (Self.scriptName, script)]
    }

    /// `choose <device> <own device>` selects the tab and says `shown`,
    /// `missing`, or `error <number>`, followed by the window this runs in.
    /// `close <window>` closes that window.
    var script: String {
        switch self {
        case .terminal: """
            on run argv
                if item 1 of argv is "close" then
                    try
                        set helper to (item 2 of argv) as integer
                        tell application id "com.apple.Terminal"
                            repeat 20 times
                                delay 0.25
                                if helper is 0 or (count of tabs of window id helper) is not 1 then return
                                if not (busy of tab 1 of window id helper) then
                                    close window id helper
                                    return
                                end if
                            end repeat
                        end tell
                    end try
                    return
                end if
                set wanted to "/dev/" & item 2 of argv
                set own to item 3 of argv
                set theWindow to 0
                set theTab to 0
                set helper to 0
                try
                    tell application id "com.apple.Terminal"
                        -- A tab whose program has ended keeps the name of its device, and
                        -- the next tab gets that name again: a busy one comes first.
                        repeat with w in windows
                            try
                                set total to count of tabs of w
                                repeat with i from 1 to total
                                    set device to tty of tab i of w
                                    if device is own and total is 1 and busy of tab i of w then
                                        set helper to id of w
                                    else if device is wanted and (theWindow is 0 or busy of tab i of w) then
                                        set theWindow to id of w
                                        set theTab to i
                                    end if
                                end repeat
                            end try
                        end repeat
                        if theWindow is 0 then return "missing " & helper
                        set selected of tab theTab of window id theWindow to true
                        set miniaturized of window id theWindow to false
                        set index of window id theWindow to 1
                        set frontmost of window id theWindow to true
                        activate
                    end tell
                on error number problem
                    return "error " & problem & " " & helper
                end try
                return "shown " & helper
            end run

            """
        case .iTerm: """
            on run argv
                if item 1 of argv is "close" then return
                set wanted to "/dev/" & item 2 of argv
                try
                    tell application id "com.googlecode.iterm2"
                        repeat with w in windows
                            repeat with t in tabs of w
                                repeat with s in sessions of t
                                    if tty of s is wanted then
                                        select s
                                        select t
                                        try
                                            set miniaturized of w to false
                                        end try
                                        select w
                                        activate
                                        return "shown 0"
                                    end if
                                end repeat
                            end repeat
                        end repeat
                    end tell
                on error number problem
                    return "error " & problem & " 0"
                end try
                return "missing 0"
            end run

            """
        }
    }

    /// What the script said, once it has said all of it.
    enum Answer: Equatable {
        case shown, missing, failed(Int?)

        init?(_ text: String) {
            guard text.hasSuffix("\n") else { return nil }
            let words = text.split(whereSeparator: \.isWhitespace)
            switch words.first {
            case "shown": self = .shown
            case "missing": self = .missing
            default: self = .failed(words.first == "error" ? words.dropFirst().first.flatMap { Int($0) } : nil)
            }
        }
    }

    /// Waits for the answer the script leaves in its folder. Nil when none came.
    static func answer(in folder: URL, within limit: Duration) async -> Answer? {
        let file = folder.appendingPathComponent(answerName), end = ContinuousClock.now + limit
        repeat {
            if let text = try? String(contentsOf: file, encoding: .utf8), let answer = Answer(text) { return answer }
            try? await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < end
        return nil
    }
}

/// What opening a session does on the screen. Tests take its place.
struct SessionScreen {
    var host: (Int32) -> SessionHost? = SessionHost.of
    /// Opens a link with the app that registered it.
    var open: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    /// Has the running app with this process ID open a file or a folder.
    var openIn: @MainActor (URL, Int32, _ activates: Bool) async -> Bool = { item, processID, activates in
        guard let app = NSRunningApplication(processIdentifier: processID)?.bundleURL else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        return await withCheckedContinuation { done in
            NSWorkspace.shared.open([item], withApplicationAt: app, configuration: configuration) { opened, _ in done.resume(returning: opened != nil) }
        }
    }
    var bringForward: @MainActor (Int32) async -> Bool = { processID in
        guard let app = NSRunningApplication(processIdentifier: processID)?.bundleURL else { return false }
        return await withCheckedContinuation { done in
            // The same request as a click in the Dock. `activate` is refused
            // while a third app is in front, as it is from the menu bar.
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { opened, _ in done.resume(returning: opened != nil) }
        }
    }
    /// How long a terminal may take to answer: a new window reads the owner's
    /// start files first.
    var patience: Duration = .seconds(15)
}
