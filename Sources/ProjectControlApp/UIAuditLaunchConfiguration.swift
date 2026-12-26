import Darwin
import Foundation
import Security

/// A fail-closed bridge between the packaged app and the Accessibility audit.
///
/// This mode is intentionally unavailable unless the existing UI-smoke
/// database, Keychain service, and receipt arguments all point at one private
/// temporary directory. It lets the audit exercise real import/recovery code
/// without opening or mutating user-selected files.
enum UIAuditLaunchConfiguration {
    static let fixturesFlag = "--ui-audit-fixtures-directory"

    enum Artifact: String {
        case repository = "repository"
        case codexExport = "codex-valid.json"
        case claudeExport = "claude-invalid.json"
        case agentLoopKey = "agent-loop-public-key.txt"
        case agentLoopReceipt = "agent-loop-invalid-receipt.json"
        case backup = "project-control-backup.sqlite"
        case recoveryKit = "project-control-recovery.pcrk"
    }

    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains(fixturesFlag)
    }

    static var isValid: Bool {
        validatedFixturesDirectory != nil
    }

    static func existingArtifact(_ artifact: Artifact) -> URL? {
        guard let url = artifactURL(artifact) else { return nil }
        let values = try? url.resourceValues(forKeys: [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard values?.isSymbolicLink != true else { return nil }
        switch artifact {
        case .repository:
            guard values?.isDirectory == true else { return nil }
        default:
            guard values?.isRegularFile == true else { return nil }
        }
        return url
    }

    static func destinationArtifact(_ artifact: Artifact) -> URL? {
        switch artifact {
        case .backup, .recoveryKit:
            guard let url = artifactURL(artifact) else { return nil }
            var information = stat()
            guard Darwin.lstat(url.path, &information) != 0, errno == ENOENT else {
                return nil
            }
            return url
        default:
            return nil
        }
    }

    private static var validatedFixturesDirectory: URL? {
        let arguments = ProcessInfo.processInfo.arguments
        guard
            let fixturesPath = argumentValue(after: fixturesFlag, in: arguments),
            let receiptPath = argumentValue(after: "--ui-smoke-output", in: arguments),
            let databasePath = argumentValue(after: "--ui-smoke-database", in: arguments),
            let keychainService = argumentValue(
                after: "--ui-smoke-keychain-service",
                in: arguments
            ),
            keychainService.hasPrefix("app.projectcontrol.local.ui-smoke.")
        else {
            return nil
        }

        let temporaryRoot = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let requestedFixturesURL = URL(
            fileURLWithPath: fixturesPath,
            isDirectory: true
        ).standardizedFileURL
        let requestedValues = try? requestedFixturesURL.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        )
        guard
            requestedValues?.isDirectory == true,
            requestedValues?.isSymbolicLink != true
        else {
            return nil
        }
        let fixturesURL = requestedFixturesURL.resolvingSymlinksInPath()
        let receiptURL = URL(fileURLWithPath: receiptPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let databaseURL = URL(fileURLWithPath: databasePath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let auditRoot = databaseURL.deletingLastPathComponent()

        guard
            isStrictDescendant(auditRoot, of: temporaryRoot),
            fixturesURL.deletingLastPathComponent() == auditRoot,
            fixturesURL.lastPathComponent == "fixtures",
            receiptURL.deletingLastPathComponent() == auditRoot,
            databaseURL.lastPathComponent == "project-control.sqlite",
            isStrictDescendant(fixturesURL, of: temporaryRoot),
            keychainService
                == "app.projectcontrol.local.ui-smoke.\(auditRoot.lastPathComponent)"
        else {
            return nil
        }

        return fixturesURL
    }

    private static func artifactURL(_ artifact: Artifact) -> URL? {
        guard let fixturesURL = validatedFixturesDirectory else { return nil }
        let url = fixturesURL.appendingPathComponent(
            artifact.rawValue,
            isDirectory: artifact == .repository
        ).standardizedFileURL
        guard url.deletingLastPathComponent() == fixturesURL else { return nil }
        return url
    }

    private static func isStrictDescendant(_ candidate: URL, of root: URL) -> Bool {
        candidate.path.hasPrefix(root.path + "/")
    }

    private static func argumentValue(
        after flag: String,
        in arguments: [String]
    ) -> String? {
        guard
            let index = arguments.firstIndex(of: flag),
            arguments.indices.contains(index + 1)
        else {
            return nil
        }
        return arguments[index + 1]
    }
}

/// Whether this copy of the app is a team-signed (Developer ID) distribution.
/// Test hooks that put stand-ins in place of Codex and Claude Code run
/// only in local, ad-hoc-signed builds: in a distributed app they would let a
/// local process have Project Control launch its file as a child, inheriting
/// the privacy grants (Documents, Desktop, Full Disk Access) given to the app.
/// When the signature cannot be read, the app is treated as a distribution.
enum AppDistribution {
    static let isTeamSigned: Bool = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return true }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return true }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(
            staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information
        ) == errSecSuccess, let dictionary = information as? [String: Any] else { return true }
        return dictionary[kSecCodeInfoTeamIdentifier as String] != nil
    }()

    /// Stand-ins for both tools, for the smoke test of the packaged app.
    static var allowsFixtureEngines: Bool {
        !isTeamSigned && UIAuditLaunchConfiguration.isValid
            && ProcessInfo.processInfo.arguments.contains("--workspace-flow")
    }
}
