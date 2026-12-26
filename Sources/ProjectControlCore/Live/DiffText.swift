import Foundation

/// Reads and builds the unified form of file changes.
public enum DiffText {
    public struct Line: Equatable, Sendable, Identifiable {
        public enum Kind: Sendable { case context, added, removed, hunk }
        public var id: Int
        public var kind: Kind
        public var old: Int?
        public var new: Int?
        public var text: String
    }

    /// The lines of `diff` with their numbers, at most `limit` of them.
    /// File headers are left out.
    public static func lines(_ diff: String, limit: Int = .max) -> [Line] {
        var result: [Line] = [], old = 0, new = 0, isInHunk = false
        for raw in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            guard result.count < limit else { break }
            if raw.hasPrefix("@@"), let start = hunkStart(raw) {
                old = start.old; new = start.new; isInHunk = true
                result.append(Line(id: result.count, kind: .hunk, text: String(raw)))
                continue
            }
            guard isInHunk else { continue }
            switch raw.first {
            case "+":
                result.append(Line(id: result.count, kind: .added, new: new, text: String(raw.dropFirst())))
                new += 1
            case "-":
                result.append(Line(id: result.count, kind: .removed, old: old, text: String(raw.dropFirst())))
                old += 1
            case " ":
                result.append(Line(id: result.count, kind: .context, old: old, new: new, text: String(raw.dropFirst())))
                old += 1; new += 1
            case "\\": continue // "\ No newline at end of file"
            // The empty piece after the last line feed, or the next file.
            default: isInHunk = false
            }
        }
        return result
    }

    static func hunkStart(_ line: Substring) -> (old: Int, new: Int)? {
        // @@ -12,7 +12,9 @@ context
        let parts = line.split(separator: " ", maxSplits: 3)
        guard parts.count >= 3, parts[1].first == "-", parts[2].first == "+",
              let old = Int(parts[1].dropFirst().prefix { $0 != "," }), let new = Int(parts[2].dropFirst().prefix { $0 != "," })
        else { return nil }
        return (old, new)
    }

    public static func counts(_ diff: String) -> (added: Int, removed: Int) {
        var added = 0, removed = 0, isInHunk = false
        for line in diff.split(separator: "\n") {
            if line.hasPrefix("@@") { isInHunk = true; continue }
            guard isInHunk else { continue }
            if line.hasPrefix("+") { added += 1 } else if line.hasPrefix("-") { removed += 1 }
        }
        return (added, removed)
    }

    /// The change from one text to another as a single hunk, with up to three
    /// equal lines around it. Used until the tool reports the real patch.
    public static func replacing(_ old: String, with new: String, startingAt line: Int = 1) -> String {
        guard old != new else { return "" }
        let before = split(old), after = split(new)
        var head = 0
        while head < before.count, head < after.count, before[head] == after[head] { head += 1 }
        var tail = 0
        while tail < before.count - head, tail < after.count - head, before[before.count - 1 - tail] == after[after.count - 1 - tail] { tail += 1 }
        let lead = before[max(0, head - 3)..<head]
        let removed = before[head..<(before.count - tail)], added = after[head..<(after.count - tail)]
        let trail = before[(before.count - tail)..<min(before.count, before.count - tail + 3)]
        let start = line + head - lead.count
        let oldCount = lead.count + removed.count + trail.count, newCount = lead.count + added.count + trail.count
        var hunk = ["@@ -\(oldCount == 0 ? 0 : start),\(oldCount) +\(newCount == 0 ? 0 : start),\(newCount) @@"]
        hunk += lead.map { " " + $0 }
        hunk += removed.map { "-" + $0 }
        hunk += added.map { "+" + $0 }
        hunk += trail.map { " " + $0 }
        return hunk.joined(separator: "\n") + "\n"
    }

    /// A whole file as added or removed lines.
    public static func whole(_ content: String, isAdded: Bool) -> String {
        let lines = split(content)
        guard !lines.isEmpty else { return "" }
        let header = isAdded ? "@@ -0,0 +1,\(lines.count) @@" : "@@ -1,\(lines.count) +0,0 @@"
        return ([header] + lines.map { (isAdded ? "+" : "-") + $0 }).joined(separator: "\n") + "\n"
    }

    private static func split(_ text: String) -> [Substring] {
        guard !text.isEmpty else { return [] }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }
}

/// Command output as plain text: without the codes that colour a terminal, and
/// with progress lines as they last looked. Other invisible characters stay,
/// so that the page can show them.
public enum TerminalText {
    public static func plain(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 == 0x1B || $0 == 0x0D || $0 == 0x08 }) else { return text }
        var result: [UInt8] = [], line = 0
        let bytes = Array(text.utf8)
        result.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 0x1B:
                index = endOfEscape(bytes, from: index)
                continue
            case 0x0D:
                // "\r\n" is one line end; a lone "\r" starts the line again.
                if index + 1 < bytes.count, bytes[index + 1] != 0x0A { result.removeSubrange(line...) }
            case 0x08:
                if result.count > line { result.removeLast() }
            case 0x0A:
                result.append(byte); line = result.count
            default: result.append(byte)
            }
            index += 1
        }
        return String(decoding: result, as: UTF8.self)
    }

    /// The first byte after the escape sequence that starts at `start`.
    private static func endOfEscape(_ bytes: [UInt8], from start: Int) -> Int {
        var index = start + 1
        guard index < bytes.count else { return index }
        switch bytes[index] {
        case 0x5B: // ESC [ … letter
            index += 1
            while index < bytes.count, !(0x40...0x7E).contains(bytes[index]) { index += 1 }
            return min(index + 1, bytes.count)
        case 0x5D: // ESC ] … BEL or ESC \
            while index < bytes.count {
                if bytes[index] == 0x07 { return index + 1 }
                if bytes[index] == 0x1B, index + 1 < bytes.count, bytes[index + 1] == 0x5C { return index + 2 }
                index += 1
            }
            return index
        case 0x28, 0x29: return min(index + 2, bytes.count) // character set
        default: return index + 1
        }
    }
}

extension RuntimeJSON {
    /// Reads JSON much faster than `Codable` does, which matters for long
    /// session histories and streamed text.
    public static func parse(_ data: Data) throws -> RuntimeJSON {
        try RuntimeJSON(object: JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    private init(object: Any) throws {
        switch object {
        case let text as String: self = .string(text)
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let values as [Any]: self = .array(try values.map(RuntimeJSON.init(object:)))
        case let values as [String: Any]: self = .object(try values.mapValues(RuntimeJSON.init(object:)))
        case is NSNull: self = .null
        default: throw AgentRuntimeError.protocolFailure("The coding tool sent a value that is not JSON.")
        }
    }

    public var doubleValue: Double? { if case let .number(value) = self, value.isFinite { value } else { nil } }

    /// One line of JSON with sorted keys, for showing arguments.
    var compactText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
