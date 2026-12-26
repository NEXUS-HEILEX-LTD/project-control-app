import Foundation

/// Rejects duplicate JSON object keys, including keys that become equivalent
/// after JSON escape decoding. Foundation's JSON decoders otherwise accept
/// duplicate keys with implementation-defined winner semantics.
enum JSONKeyUniquenessValidator {
    static func validate(
        _ data: Data,
        maximumDepth: Int = 32
    ) -> Bool {
        var parser = Parser(
            bytes: Array(data),
            maximumDepth: max(1, maximumDepth)
        )
        guard parser.parseValue(depth: 0) else { return false }
        parser.skipWhitespace()
        return parser.isAtEnd
    }

    private struct Parser {
        let bytes: [UInt8]
        /// One decoder per document, used only for strings with escapes.
        let escapedStringDecoder = JSONDecoder()
        let maximumDepth: Int
        var index = 0

        var isAtEnd: Bool { index == bytes.count }

        mutating func skipWhitespace() {
            while index < bytes.count {
                switch bytes[index] {
                case 0x20, 0x09, 0x0a, 0x0d:
                    index += 1
                default:
                    return
                }
            }
        }

        mutating func parseValue(depth: Int) -> Bool {
            guard depth <= maximumDepth else { return false }
            skipWhitespace()
            guard index < bytes.count else { return false }
            switch bytes[index] {
            case 0x7b: // {
                return parseObject(depth: depth + 1)
            case 0x5b: // [
                return parseArray(depth: depth + 1)
            case 0x22: // "
                return parseString() != nil
            default:
                return parsePrimitive()
            }
        }

        mutating func parseObject(depth: Int) -> Bool {
            guard depth <= maximumDepth, consume(0x7b) else { return false }
            skipWhitespace()
            if consume(0x7d) { return true }

            var keys: Set<String> = []
            while true {
                skipWhitespace()
                guard let key = parseString(), keys.insert(key).inserted else {
                    return false
                }
                skipWhitespace()
                guard consume(0x3a), parseValue(depth: depth) else { // :
                    return false
                }
                skipWhitespace()
                if consume(0x7d) { return true }
                guard consume(0x2c) else { return false } // ,
            }
        }

        mutating func parseArray(depth: Int) -> Bool {
            guard depth <= maximumDepth, consume(0x5b) else { return false }
            skipWhitespace()
            if consume(0x5d) { return true }

            while true {
                guard parseValue(depth: depth) else { return false }
                skipWhitespace()
                if consume(0x5d) { return true }
                guard consume(0x2c) else { return false }
            }
        }

        mutating func parseString() -> String? {
            guard index < bytes.count, bytes[index] == 0x22 else { return nil }
            let start = index
            var hasEscape = false
            index += 1
            while index < bytes.count {
                switch bytes[index] {
                case 0x22:
                    index += 1
                    // Most strings have no escapes: read their UTF-8 directly
                    // (rejecting control characters, as JSON does) instead of
                    // running a decoder for every string.
                    if !hasEscape {
                        let content = bytes[(start + 1)..<(index - 1)]
                        guard !content.contains(where: { $0 < 0x20 }),
                              let text = String(bytes: content, encoding: .utf8) else { return nil }
                        return text
                    }
                    let encoded = Data(bytes[start..<index])
                    return try? escapedStringDecoder.decode(String.self, from: encoded)
                case 0x5c:
                    hasEscape = true
                    index += 1
                    guard index < bytes.count else { return nil }
                    if bytes[index] == 0x75 { // u
                        guard index + 4 < bytes.count else { return nil }
                        index += 5
                    } else {
                        index += 1
                    }
                default:
                    index += 1
                }
            }
            return nil
        }

        mutating func parsePrimitive() -> Bool {
            let start = index
            while index < bytes.count {
                switch bytes[index] {
                case 0x2c, 0x5d, 0x7d, 0x20, 0x09, 0x0a, 0x0d:
                    return index > start
                default:
                    index += 1
                }
            }
            return index > start
        }

        mutating func consume(_ byte: UInt8) -> Bool {
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1
            return true
        }
    }
}
