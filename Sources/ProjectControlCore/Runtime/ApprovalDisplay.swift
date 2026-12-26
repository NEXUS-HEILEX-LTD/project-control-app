import Foundation

/// The owner's yes is the control for everything a tool does not already
/// allow, so what they read must be exactly what was asked for: characters
/// that do not show, or that change the order of text, are written out, and a
/// path that leaves the session's folder is told apart.
public enum ApprovalDisplay {
    /// Replaces control, format (bidirectional and zero-width), separator, and
    /// private-use characters with visible `\u{…}` escapes. Line feeds and
    /// tabs stay as they are, so a multi-line command still reads as one.
    public static func visible(_ text: String) -> (text: String, hadHidden: Bool) {
        var result = String.UnicodeScalarView()
        var hadHidden = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\t" || !isHidden(scalar) {
                result.append(scalar)
                continue
            }
            hadHidden = true
            let escape = "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            result.append(contentsOf: escape.unicodeScalars)
        }
        return (String(result), hadHidden)
    }

    static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator,
             .privateUse, .surrogate, .unassigned:
            return true
        default:
            // Variation selectors and the Hangul fillers render as nothing.
            return (0xFE00...0xFE0F).contains(scalar.value)
                || (0xE0100...0xE01EF).contains(scalar.value)
                || [0x115F, 0x1160, 0x3164, 0xFFA0].contains(scalar.value)
        }
    }

    /// Whether `path` lies outside the session's folder. A relative
    /// path is resolved against that folder, the way the tool resolves it.
    static func isOutside(_ path: String, workspacePath: String?) -> Bool {
        guard let workspacePath, !workspacePath.isEmpty else { return false }
        let workspace = URL(fileURLWithPath: workspacePath, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        let expanded = path.hasPrefix("~/")
            ? FileManager.default.homeDirectoryForCurrentUser.path + String(path.dropFirst(1))
            : path
        let candidate = (expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded)
            : URL(fileURLWithPath: workspacePath, isDirectory: true).appendingPathComponent(expanded))
            .standardizedFileURL.resolvingSymlinksInPath().path
        return !(candidate == workspace || candidate.hasPrefix(workspace == "/" ? "/" : workspace + "/"))
    }
}
