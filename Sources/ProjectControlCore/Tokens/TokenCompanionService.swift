import Foundation
import Darwin
import Security

/// The loopback metrics endpoint and the per-launch bearer token every request
/// must carry. The token is generated for each companion launch, handed to the
/// child on standard input (never argv), and never written to disk.
public struct TokenCompanionEndpoint: Sendable {
    public let url: URL
    public let accessToken: String
}

/// Owns exactly one child, launched only after persisted user opt-in.
/// It never installs a login item, opens a browser, or stops another monitor.
public actor TokenCompanionService {
    public struct Configuration: Sendable {
        public let pythonExecutable: URL
        public let metricsScript: URL
        public let stateDirectory: URL
        public let startupTimeout: TimeInterval
        public let environmentOverrides: [String: String]
        public init(pythonExecutable: URL, metricsScript: URL, stateDirectory: URL, startupTimeout: TimeInterval = 30, environmentOverrides: [String: String] = [:]) {
            self.environmentOverrides = environmentOverrides
            self.pythonExecutable = pythonExecutable; self.metricsScript = metricsScript
            self.stateDirectory = stateDirectory; self.startupTimeout = startupTimeout
        }
        private static func folder(in bundle: Bundle) -> URL? { bundle.resourceURL?.appendingPathComponent("TokenCompanion", isDirectory: true) }
        /// Whether the app was built with the companion. It is a program of its
        /// own, and not every build has it.
        public static func isBundled(in bundle: Bundle = .main) -> Bool {
            folder(in: bundle).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
        public static func bundled(bundle: Bundle = .main, stateDirectory: URL? = nil) throws -> Configuration {
            guard let companion = folder(in: bundle) else { throw TokenUsageError.companionUnavailable }
            let state = try stateDirectory ?? FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("ProjectControl/TokenUsage", isDirectory: true)
            let result = Configuration(pythonExecutable: companion.appendingPathComponent("Runtime/bin/python3"),
                metricsScript: companion.appendingPathComponent("project_control_metrics.py"), stateDirectory: state)
            guard FileManager.default.isExecutableFile(atPath: result.pythonExecutable.path),
                  FileManager.default.fileExists(atPath: result.metricsScript.path) else {
                throw TokenUsageError.companionUnavailable
            }
            return result
        }
    }

    private let configuration: Configuration
    private var process: Process?
    private var endpoint: TokenCompanionEndpoint?
    public init(configuration: Configuration) { self.configuration = configuration }
    public var isRunning: Bool { process?.isRunning ?? false }

    public func start(enabled: Bool) async throws -> TokenCompanionEndpoint {
        guard enabled else { throw TokenUsageError.trackingDisabled }
        if let process, process.isRunning, let endpoint { return endpoint }
        guard process == nil || process?.isRunning == false else { throw TokenUsageError.companionUnavailable }
        try prepareStateDirectory()
        // A runtime file left by a companion that was killed before cleaning
        // up must never be read as this launch's, even if its PID is reused.
        // unlink removes a link itself and never follows it.
        let staleRuntime = configuration.stateDirectory.appendingPathComponent("project-control-runtime.json").path
        guard unlink(staleRuntime) == 0 || errno == ENOENT else { throw TokenUsageError.companionUnavailable }
        let accessToken = try Self.makeAccessToken()
        let tokenPipe = Pipe()
        let child = Process()
        child.executableURL = configuration.pythonExecutable
        child.arguments = ["-I", "-B", "-S", configuration.metricsScript.path, "serve", "--host", "127.0.0.1",
                           "--port", "0", "--no-open", "--state-dir", configuration.stateDirectory.path]
        child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice
        child.standardInput = tokenPipe
        // Keep provider-store override and user-home conventions, but never Python injection variables.
        // SQLite's and Python's temporary files (for example a VACUUM's copy of
        // the cache) stay in the private state directory, not a shared /tmp.
        var environment: [String: String] = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "SQLITE_TMPDIR": configuration.stateDirectory.path, "TMPDIR": configuration.stateDirectory.path]
        for key in ["HOME", "CODEX_HOME", "CLAUDE_CONFIG_DIR"] {
            if let value = configuration.environmentOverrides[key] ?? ProcessInfo.processInfo.environment[key] { environment[key] = value }
        }
        child.environment = environment
        do { try child.run() } catch { throw TokenUsageError.companionUnavailable }
        process = child; endpoint = nil
        do {
            try tokenPipe.fileHandleForWriting.write(contentsOf: Data((accessToken + "\n").utf8))
            try tokenPipe.fileHandleForWriting.close()
        } catch {
            await stop(); throw TokenUsageError.companionUnavailable
        }
        let deadline = Date().addingTimeInterval(min(120, max(1, configuration.startupTimeout)))
        do {
            while Date() < deadline {
                try Task.checkCancellation()
                guard process === child, child.isRunning else { throw TokenUsageError.companionUnavailable }
                if let ready = try readOwnedRuntime(pid: child.processIdentifier) {
                    let owned = TokenCompanionEndpoint(url: ready, accessToken: accessToken)
                    endpoint = owned; return owned
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw TokenUsageError.companionUnavailable
        } catch {
            await stop(); throw error
        }
    }

    public func stop() async {
        guard let child = process else { return }
        endpoint = nil
        if child.isRunning {
            // The restricted wrapper catches SIGTERM and stops the collection thread gracefully.
            child.terminate()
            for _ in 0..<50 {
                if !child.isRunning { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
        }
        // Do not clear a newer process if start() ran while awaiting shutdown.
        if process === child { process = nil }
    }

    static func makeAccessToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw TokenUsageError.companionUnavailable
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func prepareStateDirectory() throws {
        let path = configuration.stateDirectory.path
        guard path.hasPrefix("/"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw TokenUsageError.companionUnavailable
        }
        var metadata = stat()
        if lstat(path, &metadata) == 0 {
            guard metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), metadata.st_uid == getuid(),
                  metadata.st_mode & 0o077 == 0 else { throw TokenUsageError.companionUnavailable }
        } else {
            guard errno == ENOENT else { throw TokenUsageError.companionUnavailable }
            try FileManager.default.createDirectory(at: configuration.stateDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard lstat(path, &metadata) == 0, metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                  metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0 else { throw TokenUsageError.companionUnavailable }
        }
    }

    private func readOwnedRuntime(pid: Int32) throws -> URL? {
        let runtimeURL = configuration.stateDirectory.appendingPathComponent("project-control-runtime.json")
        let descriptor = open(runtimeURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }; throw TokenUsageError.companionUnavailable
        }
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0,
              metadata.st_size > 0, metadata.st_size <= 4_096 else { throw TokenUsageError.companionUnavailable }
        var bytes = [UInt8](repeating: 0, count: Int(metadata.st_size))
        let count = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
        guard count == bytes.count else { return nil }
        guard let runtime = try? JSONDecoder().decode(OwnedRuntime.self, from: Data(bytes)), runtime.pid == pid else { return nil }
        guard runtime.apiVersion == TokenCompanionPin.apiVersion,
              runtime.productVersion == TokenCompanionPin.productVersion, runtime.host == "127.0.0.1",
              let url = URL(string: runtime.url) else { throw TokenUsageError.companionUnavailable }
        _ = try TokenUsageProvider(endpoint: url)
        return url
    }
}

private struct OwnedRuntime: Decodable {
    let pid: Int32; let url: String; let host: String; let apiVersion: String; let productVersion: String
    enum CodingKeys: String, CodingKey { case pid, url, host, apiVersion = "api_version", productVersion = "product_version" }
}
