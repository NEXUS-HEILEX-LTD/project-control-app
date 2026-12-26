import Foundation
import Observation
import ProjectControlCore

/// The owner's own shell beside a session, or beside the command line of a
/// project. In one folder a command begins when the one before it is done, as
/// in a terminal. What it prints stays in memory and goes nowhere by itself: a
/// tool hears of it with the next prompt, unless the owner leaves it out.
@MainActor @Observable
final class OwnerShell {
    /// A command goes on when it moves from a command line to its session.
    private final class Running {
        let process: ShellCommand
        weak var shell: OwnerShell?
        init(_ process: ShellCommand, _ shell: OwnerShell) { self.process = process; self.shell = shell }
    }

    /// Oldest first.
    private(set) var runs: [ShellRun] = []
    /// Where `cd` led, for each folder it began in.
    private var places: [String: String] = [:]
    /// The command in front, for each folder: the next one waits for it.
    @ObservationIgnored private var front: [String: String] = [:]
    @ObservationIgnored private var running: [String: Running] = [:]
    @ObservationIgnored private unowned let center: CommandCenter
    /// Told of every change of a run.
    @ObservationIgnored var onChange: (ShellRun) -> Void = { _ in }

    /// What is over is kept up to here, and what no tool has heard of longer.
    static let keptRuns = 40, keptUntold = 100

    /// The one command that is meant for the window and not for the Mac.
    static func clears(_ command: String) -> Bool { command.trimmingCharacters(in: .whitespacesAndNewlines) == "clear" }

    init(center: CommandCenter) { self.center = center }

    subscript(id: String) -> ShellRun? { runs.first { $0.id == id } }
    /// Something runs, or waits to.
    var isRunning: Bool { runs.contains { !$0.isOver } }
    /// There is something for Control-C.
    var isInFront: Bool { runs.contains { !$0.isOver && !$0.isInBackground } }
    var waiting: [ShellRun] { runs.filter { $0.status == .waiting } }
    /// Whether it is the first of those that wait in its folder.
    func isNext(_ run: ShellRun) -> Bool { waiting.first { $0.root == run.root }?.id == run.id }
    /// What no tool has heard of.
    var untold: [ShellRun] { runs.filter { $0.hasRun && $0.sharing != .told } }
    /// What the tool hears of with the next prompt.
    var next: [ShellRun] { untold.filter { $0.sharing == .next } }
    /// Where the next command runs.
    func folder(from root: String) -> String { places[root] ?? root }

    // MARK: Running

    /// Runs a command after those before it: in the folder that is given, or
    /// where the shell stands by then.
    func run(_ command: String, in root: String, from folder: String? = nil) {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        show(ShellRun(command: command, root: root, folder: folder ?? "", status: .waiting))
        goOn(in: root)
    }

    /// Runs it once more, where it ran.
    func again(_ run: ShellRun, in root: String) {
        self.run(run.command, in: root, from: run.hasRun ? (run.folder.isEmpty ? root : run.folder) : nil)
    }

    private func goOn(in root: String) {
        while front[root] == nil, let run = waiting.first(where: { $0.root == root }) { begin(run) }
    }

    private func begin(_ waiting: ShellRun) {
        var run = waiting, isFolder: ObjCBool = false
        if run.folder.isEmpty { run.folder = folder(from: run.root) }
        run.status = .running; run.startedAt = Date()
        // Nowhere else instead: what it does there would not be what was meant.
        guard FileManager.default.fileExists(atPath: run.folder, isDirectory: &isFolder), isFolder.boolValue else {
            let goesBack = places[run.root] == run.folder
            if goesBack { places[run.root] = nil }
            run.status = .ended; run.exitCode = 126; run.endedAt = run.startedAt
            run.output = "It did not run: \(run.folder) is not there any more." + (goesBack ? " The next command runs in \(run.root)." : "")
            return show(run)
        }
        let id = run.id, command = Running(center.shellCommand(run.command, run.folder), self)
        running[id] = command; front[run.root] = id
        show(run)
        command.process.start()
        Task { for await report in command.process.reports { command.shell?.receive(report, of: id) } }
    }

    private func receive(_ report: ShellCommand.Report, of id: String) {
        guard var run = self[id] else { return }
        let wasInFront = front[run.root] == id
        run.output = report.output
        run.isInBackground = report.end == nil && (report.isBack || run.isInBackground)
        if let end = report.end {
            run.status = end.wasStopped ? .stopped : .ended; run.exitCode = end.wasStopped ? nil : end.exitCode; run.endedAt = Date()
            running[id] = nil
            // The tool heard of it while it ran, and not how it ended.
            if run.sharing == .told { run.sharing = .next; run.tellings += 1 }
        }
        if report.isBack, wasInFront {
            front[run.root] = nil
            // The shell stands where the command led, and stays where it was
            // if it led nowhere.
            if let folder = report.folder, FolderTrust.canonical(folder) != FolderTrust.canonical(run.folder) {
                places[run.root] = FolderTrust.canonical(folder) == FolderTrust.canonical(run.root) ? nil : folder
            }
        }
        show(run)
        if report.isBack, wasInFront { goOn(in: run.root) }
    }

    private func show(_ run: ShellRun) {
        if let index = runs.firstIndex(where: { $0.id == run.id }) { runs[index] = run } else { runs.append(run) }
        onChange(run)
        while runs.count > Self.keptRuns, let index = runs.firstIndex(where: { $0.isOver && ($0.sharing != .next || !$0.hasRun || runs.count > Self.keptUntold) }) {
            var old = runs.remove(at: index)
            if old.sharing == .next, old.hasRun { old.sharing = .never; onChange(old) }
        }
    }

    /// Lets what is in front go on behind, so that the next command can begin.
    /// Returns whether there was anything.
    @discardableResult
    func background(in root: String? = nil) -> Bool {
        let ids = front.filter { root == nil || $0.key == root }
        for (root, id) in ids {
            front[root] = nil
            if var run = self[id] { run.isInBackground = true; show(run) }
            goOn(in: root)
        }
        return !ids.isEmpty
    }

    // MARK: Stopping

    /// Ends a command, or takes one back that has not begun.
    func stop(_ id: String) {
        if let run = self[id], run.status == .waiting { withdraw(run) } else { running[id]?.process.stop() }
    }

    private func withdraw(_ waiting: ShellRun) {
        var run = waiting
        run.status = .withdrawn; run.endedAt = Date()
        show(run)
    }

    /// As Control-C in a terminal: ends what is in front, and what waits for it
    /// does not run. What goes on in the background stays. Returns whether
    /// there was anything.
    @discardableResult
    func interrupt() -> Bool {
        let ids = front.values
        guard !ids.isEmpty else { return false }
        for run in waiting { withdraw(run) }
        for id in ids { running[id]?.process.stop() }
        return true
    }

    /// Ends everything and returns once it is over.
    func end() async {
        for run in waiting { withdraw(run) }
        for command in running.values { command.process.stop() }
        for _ in 0..<40 where isRunning { try? await Task.sleep(for: .milliseconds(50)) }
        for command in running.values { command.process.kill() }
    }

    // MARK: What a tool hears of it

    /// Whether the tool shall hear of it. One that it knows can go along once
    /// more, with what was printed since.
    func share(_ id: String, _ isShared: Bool) {
        guard var run = self[id], (run.sharing == .next) != isShared else { return }
        if run.sharing == .told { run.tellings += 1 }
        run.sharing = isShared ? .next : .never
        show(run)
    }

    /// They go along with a prompt.
    func told(_ given: [ShellRun]) {
        for id in given.map(\.id) { if var run = self[id], run.sharing != .told { run.sharing = .told; show(run) } }
    }

    /// The prompt came back, and they go along with the next one as if the tool
    /// had not heard of them. What a later prompt says of one stays said.
    func takeBack(_ given: [ShellRun]) {
        for old in given.reversed() {
            guard var run = self[old.id], run.sharing != .told || run.tellings == old.tellings else { continue }
            run.sharing = .next; run.tellings = old.tellings
            show(run)
        }
    }

    // MARK: Putting away and moving

    /// Puts away what is over, except what shall stay. Returns what went.
    @discardableResult
    func clear(except stays: (ShellRun) -> Bool = { _ in false }) -> [String] {
        let gone = runs.filter { $0.isOver && !stays($0) }.map(\.id)
        runs.removeAll { gone.contains($0.id) }
        return gone
    }

    /// What was run in a folder goes on in a session that starts there. A
    /// second session gets a copy of what is over. The session may know the
    /// folder by its real name only.
    func move(_ root: String, to other: OwnerShell, as newRoot: String, isCopy: Bool = false) {
        for var run in runs where run.root == root {
            if isCopy {
                guard run.isOver, run.hasRun else { continue }
                let sharing = run.sharing
                run = Self.copy(run, root: root); run.sharing = sharing
            } else if let command = running.removeValue(forKey: run.id) { command.shell = other; other.running[run.id] = command }
            if run.folder == root { run.folder = newRoot }
            run.root = newRoot
            other.show(run)
        }
        other.places[newRoot] = places[root]
        guard !isCopy else { return }
        other.front[newRoot] = front.removeValue(forKey: root)
        runs.removeAll { $0.root == root }; places[root] = nil
    }

    /// Runs of another session, to go along with a prompt here. Returns the IDs
    /// they have here.
    @discardableResult
    func add(_ old: [ShellRun], root: String) -> [String] {
        let copies = old.filter { $0.isOver && $0.hasRun }.map { Self.copy($0, root: root) }
        for run in copies { show(run) }
        return copies.map(\.id)
    }

    private static func copy(_ run: ShellRun, root: String) -> ShellRun {
        ShellRun(command: run.command, root: root, folder: run.folder.isEmpty ? root : run.folder, output: run.output, status: run.status, exitCode: run.exitCode,
            startedAt: run.startedAt, endedAt: run.endedAt)
    }

    /// What stands in a copy of the conversation is there as in the first one:
    /// also whether the tool has heard of it.
    func take(_ old: [ShellRun]) { for run in old where run.isOver { show(run) } }

    /// What was run in a session before it was put away.
    func restore(_ old: [ShellRun]) { runs = old + runs }
}
