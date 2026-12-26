import Darwin
import Foundation
import Synchronization

/// A command the owner ran in their own shell, in a session or beside one.
public struct ShellRun: Equatable, Sendable, Identifiable {
    public enum Status: String, Sendable {
        /// It begins when the one before it is done, as in one terminal.
        case waiting
        case running, ended, stopped
        /// Taken back before it began. It never ran.
        case withdrawn
    }
    /// Whether the tool of the session hears of it.
    public enum Sharing: String, Sendable {
        /// It goes along with the next prompt.
        case next
        /// The owner left it out.
        case never
        /// The tool has it.
        case told
    }

    public let id: String
    public var command: String
    /// The folder of the session or project.
    public var root: String
    /// Where it ran: `cd` may have led somewhere else by then. Empty as long as
    /// it waits.
    public var folder: String
    public var output: String
    public var status: Status
    /// It goes on while others run beside it.
    public var isInBackground = false
    public var exitCode: Int?
    public var startedAt: Date?
    public var endedAt: Date?
    public var sharing: Sharing
    /// How often a tool heard of it before: while it still ran, so that its end
    /// is news and goes along once more, or because the owner wanted it so.
    public var tellings = 0
    /// One name for each time.
    public var tellingID: String { tellings == 0 ? id : "\(id)/\(tellings)" }

    public init(id: String = UUID().uuidString.lowercased(), command: String, root: String = "", folder: String = "", output: String = "",
                status: Status = .running, exitCode: Int? = nil, startedAt: Date? = nil, endedAt: Date? = nil, sharing: Sharing = .next) {
        self.id = id; self.command = command; self.root = root; self.folder = folder; self.output = output; self.status = status
        self.exitCode = exitCode; self.startedAt = startedAt; self.endedAt = endedAt; self.sharing = sharing
    }

    /// Nothing more comes of it.
    public var isOver: Bool { ![.waiting, .running].contains(status) }
    /// There is something a tool could hear of.
    public var hasRun: Bool { ![.waiting, .withdrawn].contains(status) }
    public var hasFailed: Bool { status == .ended && (exitCode ?? 0) != 0 }
    /// Nobody knows yet how it ends, and what is written after it waits for that,
    /// as in a terminal. One that goes on behind keeps nobody waiting.
    public var isAwaited: Bool { sharing != .never && (status == .waiting || status == .running && !isInBackground) }
    public var seconds: Double? { startedAt.flatMap { start in endedAt.map { max(0, $0.timeIntervalSince(start)) } } }

    /// What goes along with one prompt: every command, and of what they printed
    /// the newest until this much is used up.
    public static func fitting(_ runs: [ShellRun], characters: Int = 90_000) -> [ShellRun] {
        var left = characters
        return runs.reversed().map { run in
            var run = run
            run.command = cut(run.command, first: 7_000, last: 3_000)
            left -= run.command.count + min(run.output.count, toldFirst + toldLast)
            if left < 0 {
                run.command = cut(run.command, first: 300, last: 100)
                run.output = "(The output is left out: later commands printed too much.)"
            }
            return run
        }.reversed()
    }

    private static func cut(_ text: String, first: Int, last: Int) -> String {
        let count = text.count
        guard count > first + last else { return text }
        return text.prefix(first) + "\n… \(count - first - last) characters left out …\n" + text.suffix(last)
    }

    // MARK: As the tools write it

    /// A tool gets the beginning and the end of a long output. Both of them
    /// cut their own commands at about this length.
    static let toldFirst = 10_000, toldLast = 20_000

    private var toldOutput: String { Self.cut(output, first: Self.toldFirst, last: Self.toldLast) }
    /// The tool stays in the session's folder, wherever `cd` led.
    private var toldCommand: String { folder == root || folder.isEmpty ? command : "cd \(ShellCompletion.quoted(folder)) && \(command)" }
    private var toldEnd: String {
        let end = switch status {
        case .running: "It is still running."
        case .stopped: "The user stopped it."
        case .waiting, .withdrawn: "It did not run."
        case .ended: tellings == 0 ? "" : "It has ended."
        }
        return (tellings == 0 ? "" : "This command was reported before. ") + end
    }

    /// Claude Code's own form of a command typed after "!". What a command
    /// printed cannot pass for anything else in it.
    var claudeText: String {
        "<bash-input>\(Self.escaped(toldCommand))</bash-input><bash-stdout>\(Self.escaped(toldOutput))</bash-stdout><bash-stderr>\(toldEnd)</bash-stderr>"
            + (exitCode.map { "<bash-exit-code>\($0)</bash-exit-code>" } ?? "")
    }

    /// Codex's own form, which it does not take for words of the owner.
    var codexText: String {
        let output = [toldOutput, toldEnd].filter { !$0.isEmpty }.joined(separator: "\n")
            .replacingOccurrences(of: "</result>", with: "<\\/result>").replacingOccurrences(of: "</user_shell_command>", with: "<\\/user_shell_command>")
        let time = String(format: "%.4f", seconds ?? startedAt.map { Date().timeIntervalSince($0) } ?? 0)
        return "<user_shell_command>\n<command>\n\(toldCommand)\n</command>\n<result>\nExit code: \(exitCode ?? -1)\nDuration: \(time) seconds\nOutput:\n\(output)\n</result>\n</user_shell_command>"
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    private static func unescaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Reads Claude Code's form, in one text or in two that follow one another.
    static func parts(of text: String) -> (command: String?, output: String?, exitCode: Int?)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("<bash-input>") || text.hasPrefix("<bash-stdout>") else { return nil }
        let command = ClaudeUserText.inside("bash-input", of: text), output = ClaudeUserText.inside("bash-stdout", of: text)
        guard command != nil || output != nil else { return nil }
        let texts = [output, ClaudeUserText.inside("bash-stderr", of: text)].compactMap { $0 }
            .map { TerminalText.plain(unescaped($0)).trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
        return (command.map(unescaped), output == nil ? nil : texts.joined(separator: "\n"),
                ClaudeUserText.inside("bash-exit-code", of: text).flatMap { Int($0) })
    }

    /// Reads Codex's form, where an older Codex got it as a part of the prompt.
    static func codex(_ text: String, id: String, at date: Date?) -> ShellRun? {
        let begin = "<user_shell_command>\n<command>\n", middle = "\n</command>\n<result>\nExit code: ", output = "\nOutput:\n", end = "\n</result>\n</user_shell_command>"
        guard text.hasPrefix(begin), text.hasSuffix(end), let cut = text.range(of: middle) else { return nil }
        let result = text[cut.upperBound...].dropLast(end.count)
        guard let said = result.range(of: output) else { return nil }
        let code = Int(result.prefix { $0.isNumber || $0 == "-" }) ?? -1
        return ShellRun(id: id, command: String(text[..<cut.lowerBound].dropFirst(begin.count)), output: TerminalText.plain(String(result[said.upperBound...])),
            status: code < 0 ? .stopped : .ended, exitCode: code < 0 ? nil : code, startedAt: date, sharing: .told)
    }
}

/// Runs one command in the owner's own shell, the way a new Terminal window
/// would: their start files are read first, so their search path and their
/// shortcuts are there. It has no terminal and no input, so nothing in it can
/// wait for a key.
public final class ShellCommand: @unchecked Sendable {
    /// How it stands. A report says everything, so that one may be left out
    /// when they come faster than they are read.
    public struct Report: Equatable, Sendable {
        /// All that was printed so far, not only what is new.
        public var output = ""
        /// The shell is done, and another command may begin. What this one
        /// left running, as after "&", may go on.
        public var isBack = false
        /// Where the shell stood then, if it came that far.
        public var folder: String?
        /// Set once nothing of it runs any more.
        public var end: End?
    }
    public struct End: Equatable, Sendable {
        public var exitCode: Int
        public var wasStopped: Bool
    }

    public let reports: AsyncStream<Report>
    private let continuation: AsyncStream<Report>.Continuation
    private let command: String, folder: String, shell: String, environment: [String: String]
    private let startLimit: Double
    private let mark: String
    /// An empty file that is there as soon as the command begins, whatever the
    /// start files did to what it prints. So it never runs a second time.
    let trace: URL
    /// Everything below is touched only on this queue, where nothing takes long.
    private let queue = DispatchQueue(label: "app.projectcontrol.shell")
    private var attempt = 0
    private var reader: Reader
    private var reading: OutputReader?
    /// How long what it prints lies there unread, as on a busy Mac. For tests.
    private let readsLate: Double
    private var group: pid_t = 0
    private var exitCode: Int?
    /// How often it was looked at since the shell ended.
    private var looks = 0
    private var wasGone = false
    private var isLooking = false
    private var isTelling = false
    private var isLong = false
    private var isBack = false
    private var isFinished = false
    private var wasStopped = false

    /// `startLimit` is how many seconds the start files may take.
    public init(_ command: String, folder: String, shell: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment, startLimit: Double = 10, readsLate: Double = 0) {
        let pair = AsyncStream<Report>.makeStream(bufferingPolicy: .bufferingNewest(1))
        reports = pair.stream; continuation = pair.continuation
        self.command = command; self.folder = folder; self.startLimit = startLimit; self.readsLate = readsLate
        self.shell = Self.known(shell ?? LoginShell.ownShell); self.environment = Self.environment(environment)
        mark = "project-control-" + UUID().uuidString
        trace = FileManager.default.temporaryDirectory.appendingPathComponent(mark)
        reader = Reader(mark)
    }

    /// Shells whose language is known here. Any other one gets macOS's own.
    private static func known(_ shell: String?) -> String {
        guard let shell, ["zsh", "bash", "sh", "ksh", "dash", "fish"].contains((shell as NSString).lastPathComponent),
              FileManager.default.isExecutableFile(atPath: shell) else { return "/bin/zsh" }
        return shell
    }

    /// Without what the program that started this app left behind, and with the
    /// word that there is no terminal: programs then neither draw nor ask.
    static func environment(_ base: [String: String]) -> [String: String] {
        var environment = base.filter { !["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT", "CLAUDE_CODE_SESSION_ID",
            "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID", "COLORTERM"].contains($0.key) }
        environment["TERM"] = "dumb"
        // Terminal says this too; an app opened from the Finder is not told.
        if !["LANG", "LC_ALL", "LC_CTYPE"].contains(where: { environment[$0]?.isEmpty == false }) { environment["LC_CTYPE"] = "UTF-8" }
        return environment
    }

    /// Some start files hand a window over to another program, or wait for a
    /// key, and never come to the command. Then it is tried without those for a
    /// window, and at last without those for signing in.
    private static let starts = [["-l", "-i", "-c"], ["-l", "-c"], ["-c"]]

    /// The command is an argument and never a part of the script, so it cannot
    /// break out of it, and it finds no arguments of its own. The marks tell
    /// what the start files print from what the command prints, and where the
    /// shell stands at the end.
    private var arguments: [String] {
        let name = (shell as NSString).lastPathComponent, start = Self.starts[attempt]
        if name == "fish" {
            return start + ["status job-control none; true > $argv[2]; or exit 126; printf '\\n%s\\n' \(mark); eval $argv[1]; set -l code $status; printf '\\n%s%s\\n' \(mark) \"$PWD\"; exit $code", command, trace.path]
        }
        // zsh would hang up what a command leaves running in the background,
        // and bash says goodbye to a plain `exit`. Everything has to stay in
        // the shell's own process group, which is what stopping reaches. bash
        // and fish give each program one of its own unless they are told.
        let keeps = name == "zsh" ? "unsetopt monitor hup check_jobs eval_lineno; " : "set +m; "
        return start + [keeps + "true > \"$2\" || exit 126; printf '\\n%s\\n' \(mark); eval \"set --; $1\"; set -- $?; printf '\\n%s%s\\n' \(mark) \"$PWD\"; (exit $1)", name, command, trace.path]
    }

    private var hasBegun: Bool { reader.look().output.hasBegun || FileManager.default.fileExists(atPath: trace.path) }

    public func start() { queue.async { self.launch() } }

    private func launch() {
        guard !isFinished else { return }
        let process = Process(), pipe = Pipe(), attempt = attempt, reader = Reader(mark)
        self.reader = reader
        group = 0; exitCode = nil
        process.executableURL = URL(fileURLWithPath: shell)
        // With `PWD` it names the folder as the owner does, also through a link.
        process.arguments = arguments; process.environment = environment.merging(["PWD": folder]) { $1 }
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe; process.standardError = pipe
        let reading = OutputReader(pipe.fileHandleForReading, delay: readsLate) { [weak self] data in
            // Taken in right here: a command that prints faster than this has
            // to wait, as it has to for a terminal, and nothing piles up.
            guard reader.take(data), let self else { return }
            queue.async { data.isEmpty ? self.settle() : self.tellSoon() }
        }
        process.terminationHandler = { [weak self] process in
            let code = Int(process.terminationStatus) + (process.terminationReason == .uncaughtSignal ? 128 : 0)
            guard let self else { return }
            queue.async { if attempt == self.attempt { self.exitCode = code; self.settle() } }
        }
        self.reading = reading
        do { try process.run() } catch { return finish(126, "It could not be started. " + error.localizedDescription) }
        group = process.processIdentifier
        queue.asyncAfter(deadline: .now() + startLimit) { [weak self] in
            guard let self, attempt == self.attempt, !self.isFinished, !self.hasBegun else { return }
            self.send(SIGKILL)
        }
    }

    /// A command can print faster than anybody reads.
    private func tellSoon() {
        guard !isTelling, !isFinished else { return }
        isTelling = true
        queue.asyncAfter(deadline: .now() + (isLong ? 0.25 : 0.06)) { [weak self] in
            guard let self else { return }
            self.isTelling = false
            let output = self.reader.look().output
            if !self.isFinished, output.hasBegun { self.tell(output.text, output.folder) }
        }
    }

    private func tell(_ text: String, _ folder: String?, _ end: End? = nil) {
        isLong = text.utf8.count > 65_536
        continuation.yield(Report(output: text, isBack: isBack, folder: isBack ? folder : nil, end: end))
    }

    /// The command ran, and nothing of what it printed came here.
    private static let unheard = "What it printed is not known: your shell's start files send it somewhere else."

    /// The shell has ended. What it left running still counts, and can be
    /// stopped. A service that made itself independent does not.
    private func settle() {
        guard !isFinished, let exitCode else { return }
        let isGone = Darwin.kill(-group, 0) != 0 && errno == ESRCH
        // All that the shell printed is there by now, even if nobody has read it.
        reading?.readRest()
        let seen = reader.look()
        if isGone, seen.isDrained || wasGone { return finish(exitCode) }
        wasGone = isGone
        // What it started may need a moment to end. Only what stays longer goes
        // on behind.
        if !isBack, looks >= 2, seen.output.folder != nil || seen.isDrained || looks >= 5 {
            // Only the start files came to an end, and left something running.
            guard hasBegun else { return finish(exitCode) }
            isBack = true
            tell(seen.output.hasBegun ? seen.output.text : Self.unheard, seen.output.folder)
        }
        guard !isLooking else { return }
        isLooking = true
        queue.asyncAfter(deadline: .now() + (looks < 5 || wasStopped ? 0.1 : 1)) { [weak self] in
            guard let self else { return }
            self.isLooking = false; self.looks += 1
            self.settle()
        }
    }

    private func finish(_ code: Int, _ failure: String? = nil) {
        reading?.stop(); reading = nil
        let output = reader.look().output, hasBegun = hasBegun
        // It did not run, so it can.
        if failure == nil, !hasBegun, !wasStopped, attempt + 1 < Self.starts.count {
            attempt += 1; looks = 0; wasGone = false
            return launch()
        }
        isFinished = true; isBack = true
        try? FileManager.default.removeItem(at: trace)
        let text = failure ?? (output.hasBegun ? output.text : hasBegun ? Self.unheard : wasStopped ? ""
            : "It did not run: your shell's start files end, or wait, before they come to it." + (output.text.isEmpty ? "" : "\n" + output.text))
        tell(text, output.folder, End(exitCode: hasBegun || wasStopped ? code : 126, wasStopped: wasStopped))
        continuation.finish()
    }

    /// Asks everything the command started to end, as Control-C does, and
    /// insists when it does not. One that has not begun never does.
    public func stop() {
        queue.async { [self] in
            guard !isFinished, !wasStopped else { return }
            wasStopped = true
            guard group != 0 else { return finish(130) }
            if hasBegun {
                send(SIGINT)
                queue.asyncAfter(deadline: .now() + 1.5) { self.send(SIGTERM); self.send(SIGHUP) }
                queue.asyncAfter(deadline: .now() + 3) { self.send(SIGKILL) }
            } else { send(SIGKILL) }
            queue.asyncAfter(deadline: .now() + 3.4) { if !self.isFinished { self.finish(self.exitCode ?? 137) } }
        }
    }

    /// Ends it at once, when the app quits.
    public func kill() {
        queue.sync {
            guard !isFinished else { return }
            wasStopped = true
            send(SIGKILL)
            try? FileManager.default.removeItem(at: trace)
        }
    }

    /// Foundation starts a process in a group of its own, which its children
    /// belong to as well.
    private func send(_ number: Int32) {
        guard !isFinished, group > 1 else { return }
        if Darwin.kill(-group, number) != 0, exitCode == nil { _ = Darwin.kill(group, number) }
    }

    /// What one start of the shell printed, taken in where it is read.
    private final class Reader: Sendable {
        struct State: Sendable { var output: ShellOutput; var isDrained = false; var isNew = false }
        private let state: Mutex<State>
        init(_ mark: String) { state = Mutex(State(output: ShellOutput(mark: mark))) }

        /// Returns whether somebody should look: this is the end, or the first
        /// that came since the last look.
        func take(_ data: Data) -> Bool {
            state.withLock { state in
                if data.isEmpty { state.isDrained = true; return true }
                state.output.add(data)
                defer { state.isNew = true }
                return !state.isNew
            }
        }

        func look() -> State { state.withLock { state in state.isNew = false; return state } }
    }
}

/// What a command printed, as it would stand in a terminal. Of a very long
/// output the beginning and the end are kept.
struct ShellOutput: Sendable {
    static let firstBytes = 16_384, lastBytes = 262_144, lineBytes = 65_536

    /// The start files are done, and the command runs.
    private(set) var hasBegun = false
    private(set) var folder: String?
    private var early = "", first = "", last = "", isCut = false
    /// What came after the last line end.
    private var line = Data()
    private let mark: Data

    init(mark: String) { self.mark = Data(mark.utf8) }

    mutating func add(_ data: Data) {
        line.append(data)
        // Whole lines are taken together, which is many times faster than one
        // by one.
        if let end = line.lastIndex(of: 10) {
            var lines = line[...end]
            line = Data(line[(end + 1)...])
            while folder == nil, let place = placeOfMark(in: lines) {
                append(lines[..<place.lowerBound])
                if hasBegun { folder = String(decoding: lines[place].dropFirst(mark.count).dropLast(), as: UTF8.self) } else { hasBegun = true }
                lines = lines[place.upperBound...]
            }
            append(lines)
        }
        if line.count > Self.lineBytes { append(line); line = Data() }
    }

    /// The next line that begins with the mark, with its end.
    private func placeOfMark(in lines: Data) -> Range<Data.Index>? {
        var start = lines.startIndex
        while let found = lines.range(of: mark, in: start..<lines.endIndex) {
            if found.lowerBound == lines.startIndex || lines[found.lowerBound - 1] == 10, let end = lines[found.upperBound...].firstIndex(of: 10) { return found.lowerBound..<(end + 1) }
            start = found.upperBound
        }
        return nil
    }

    private mutating func append(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        let text = TerminalText.plain(String(decoding: bytes, as: UTF8.self))
        if !hasBegun { if early.utf8.count < Self.lineBytes { early += text } }
        else if !isCut, last.isEmpty, first.utf8.count < Self.firstBytes { first += text }
        else {
            last += text
            // Cutting costs a copy, so it happens only once well past the limit.
            guard last.utf8.count > Self.lastBytes * 2 else { return }
            let end = String(decoding: last.utf8.suffix(Self.lastBytes), as: UTF8.self)
            last = String(end[(end.firstIndex(of: "\n").map(end.index(after:)) ?? end.startIndex)...]); isCut = true
        }
    }

    /// If the command never began, whatever the shell said instead.
    var text: String {
        let written = line.starts(with: mark) || mark.starts(with: line) ? "" : TerminalText.plain(String(decoding: line, as: UTF8.self))
        var text = (hasBegun ? first + (isCut ? "…\n" : "") + last : early) + written
        while text.last?.isNewline == true { text.removeLast() }
        return text
    }
}

/// Completes the name of a file, as a shell does with Tab.
public enum ShellCompletion {
    public struct Match: Equatable, Sendable {
        /// The word it stands for, in the text view's own counting.
        public var range: NSRange
        /// What to write there, without a doubt. Nil when several names begin
        /// like this and nothing can be added.
        public var text: String?
        /// The names to choose from, as they are written in a command.
        public var choices: [String]
    }

    public static let maximumNames = 5_000

    public static func find(in line: String, caret: Int, folder: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> Match? {
        let whole = line as NSString
        guard caret >= 0, caret <= whole.length else { return nil }
        let word = lastWord(of: whole.substring(to: caret))
        let split = word.value.lastIndex(of: "/").map { word.value.index(after: $0) } ?? word.value.startIndex
        let place = String(word.value[..<split]), name = String(word.value[split...])
        let path = place.hasPrefix("~/") ? home + place.dropFirst() : (place.hasPrefix("/") ? place : folder + "/" + place)
        guard let all = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        let offered = all.prefix(maximumNames).filter { name.hasPrefix(".") || !$0.hasPrefix(".") }
        var names = offered.filter { $0.hasPrefix(name) }
        if names.isEmpty { names = offered.filter { $0.lowercased().hasPrefix(name.lowercased()) } }
        guard !names.isEmpty else { return nil }
        names.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        let range = NSRange(location: word.start, length: caret - word.start)
        func written(_ name: String, isWhole: Bool) -> String {
            var isFolder: ObjCBool = false
            _ = isWhole && FileManager.default.fileExists(atPath: path + "/" + name, isDirectory: &isFolder)
            return (place.hasPrefix("~/") ? "~/" + quoted(place.dropFirst(2) + name) : quoted(place + name))
                + (isWhole ? (isFolder.boolValue ? "/" : " ") : "")
        }
        let choices = names.map { written($0, isWhole: true) }
        if names.count == 1 { return Match(range: range, text: choices[0], choices: choices) }
        let common = names.dropFirst().reduce(names[0]) { $0.commonPrefix(with: $1) }
        return Match(range: range, text: common.count > name.count ? written(common, isWhole: false) : nil, choices: choices)
    }

    /// The word being written, without its quotes and backslashes, and where it
    /// begins.
    static func lastWord(of line: String) -> (value: String, start: Int) {
        var value = "", start = 0, position = 0, quote: Character?, isEscaped = false
        for character in line {
            let length = String(character).utf16.count
            defer { position += length }
            if isEscaped { value.append(character); isEscaped = false; continue }
            switch (quote, character) {
            case (nil, "\\"), ("\"", "\\"): isEscaped = true
            case (nil, "'"), (nil, "\""): quote = character
            case let (open?, _) where character == open: quote = nil
            case (nil, _) where character.isWhitespace || ";|&<>()=".contains(character): value = ""; start = position + length
            default: value.append(character)
            }
        }
        return (value, start)
    }

    /// How a command names a file: from the folder it runs in where the file
    /// lies in there, and never as an option.
    public static func name(_ path: String, in folder: String?) -> String {
        let short = folder.map { SessionHandoff.relative(path, to: $0) } ?? path
        return quoted(short.hasPrefix("-") ? "./" + short : short)
    }

    /// A name as a shell reads it back. Characters that do not show are written
    /// so that they do, as zsh and bash understand them.
    static func quoted(_ name: String) -> String {
        if name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }) {
            return "$'" + name.utf8.map { byte in
                (0x20..<0x7F).contains(byte) && byte != 0x27 && byte != 0x5C ? String(UnicodeScalar(byte)) : String(format: "\\x%02x", byte)
            }.joined() + "'"
        }
        return name.reduce(into: "") { text, character in
            if character.isASCII, !character.isLetter, !character.isNumber, !"/._-+:,@%".contains(character) { text.append("\\") }
            text.append(character)
        }
    }
}
