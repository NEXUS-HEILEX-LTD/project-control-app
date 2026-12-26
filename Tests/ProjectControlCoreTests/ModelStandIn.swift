import Foundation
@testable import ProjectControlCore

/// Plays the model behind the real tools: `model-stand-in.py`, on a port of
/// this Mac. What it is asked to do stands in the prompts.
final class ModelStandIn: Sendable {
    private let process = Process()
    private let log: URL
    private let port: String

    init() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        log = folder.appendingPathComponent("pc-model-\(UUID().uuidString).jsonl")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("RuntimeFixtures/model-stand-in.py")
        process.arguments = [log.path]; process.standardOutput = pipe
        process.environment = ["PATH": "/usr/bin:/bin"]
        try process.run()
        var line = Data()
        while let byte = try pipe.fileHandleForReading.read(upToCount: 1), !byte.isEmpty, byte != Data("\n".utf8) { line += byte }
        port = String(decoding: line, as: UTF8.self)
    }

    func stop() { process.terminate(); try? FileManager.default.removeItem(at: log) }
    deinit { stop() }  // Also when a test ends early.

    /// One request of a tool, as far as a test looks at it.
    struct Request: Decodable {
        var tool: String?, verb: String?, value: String?, results: [String]?, pictures: Int?, known: [[String]]?, model: String?, path: String?
        /// The fields of the form that the answer has to have.
        var form: [String]?
        /// The tools it may use, and the hidden words that it got to see.
        var offers: [String]?, marks: [String]?
    }
    var requests: [Request] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? JSONDecoder().decode(Request.self, from: Data($0.utf8)) }
    }
    /// What the model was asked to do, in order, without the small jobs that
    /// Claude Code has of its own.
    var orders: [String] { requests.filter { $0.tool != nil && $0.value != #"{"title": "A stand-in session"}"# }.map { ($0.verb ?? "") + ":" + ($0.value ?? "") } }

    /// Sets a tool up with a home of its own and a made-up account, so that it
    /// can reach neither the owner's sign-in nor anything beyond this Mac.
    func home(for provider: AgentProvider, at home: URL, executable: inout String) throws -> [String: String] {
        let files = FileManager.default, address = "http://127.0.0.1:" + port
        var environment = ["HOME": home.path]
        switch provider {
        case .claude:
            let folder = home.appendingPathComponent(".claude", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"claudeAiOauth":{"accessToken":"made-up","refreshToken":"made-up","expiresAt":4102444800000,"scopes":["user:inference","user:profile"],"subscriptionType":"pro"}}"#.utf8)
                .write(to: folder.appendingPathComponent(".credentials.json"))
            let rules = home.appendingPathComponent("only-this-mac.sb"), start = home.appendingPathComponent("claude")
            try Data("""
                (version 1)
                (allow default)
                (deny network-outbound (remote ip "*:*"))
                (allow network-outbound (remote ip "localhost:*"))
                (deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc"))
                (deny process-exec (literal "/usr/bin/security") (literal "/usr/bin/open"))

                """.utf8).write(to: rules)
            try Data("#!/bin/sh\nexec /usr/bin/sandbox-exec -f '\(rules.path)' '\(executable)' \"$@\"\n".utf8).write(to: start)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: start.path)
            executable = start.path
            environment["CLAUDE_CONFIG_DIR"] = folder.path
            environment["ANTHROPIC_BASE_URL"] = address
            environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
            environment["DISABLE_AUTOUPDATER"] = "1"
        case .codex:
            // Codex needs a sandbox of its own for its commands, and one
            // cannot stand in another. A closed port takes the place of the
            // internet instead.
            let folder = home.appendingPathComponent(".codex", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            func part(_ json: String) -> String { Data(json.utf8).base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
            let token = [part(#"{"alg":"none","typ":"JWT"}"#), part(#"{"email":"owner@example.invalid","exp":4102444800,"https://api.openai.com/auth":{"chatgpt_plan_type":"plus","chatgpt_user_id":"made-up","chatgpt_account_id":"made-up"}}"#), part("made-up")].joined(separator: ".")
            try Data("""
                {"auth_mode":"chatgpt","last_refresh":"\(Date().ISO8601Format())","tokens":{"id_token":"\(token)","access_token":"\(token)","refresh_token":"made-up","account_id":"made-up"}}
                """.utf8).write(to: folder.appendingPathComponent("auth.json"))
            try Data("""
                model = "stand-in"
                model_provider = "stand_in"
                cli_auth_credentials_store = "file"
                check_for_update_on_startup = false
                chatgpt_base_url = "\(address)/backend-api/"
                [model_providers.stand_in]
                name = "Stand-in"
                base_url = "\(address)/v1"
                wire_api = "responses"
                requires_openai_auth = true
                stream_max_retries = 1
                [analytics]
                enabled = false
                [otel]
                exporter = "none"
                metrics_exporter = "none"
                trace_exporter = "none"

                """.utf8).write(to: folder.appendingPathComponent("config.toml"))
            environment["CODEX_HOME"] = folder.path
            environment["CODEX_REFRESH_TOKEN_URL_OVERRIDE"] = address + "/oauth/token"
            for name in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"] { environment[name] = "http://127.0.0.1:9" }
            environment["NO_PROXY"] = "127.0.0.1,localhost"
        }
        return environment
    }
}
