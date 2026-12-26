import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Agent loop public-key artifact reader")
struct AgentLoopKeyArtifactReaderTests {
    @Test("raw and canonical Base64 Ed25519 keys are accepted")
    func acceptedRepresentations() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data((0..<32).map { UInt8($0) })
        let rawURL = directory.appendingPathComponent("loop.raw")
        let textURL = directory.appendingPathComponent("loop.txt")
        try key.write(to: rawURL)
        try Data(key.base64EncodedString().utf8).write(to: textURL)

        let reader = AgentLoopKeyArtifactReader()
        #expect(try reader.read(from: rawURL) == key)
        #expect(try reader.read(from: textURL) == key)
    }

    @Test("malformed, oversized, and symbolic-link keys fail closed")
    func rejectedArtifacts() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let malformedURL = directory.appendingPathComponent("bad.txt")
        let oversizedURL = directory.appendingPathComponent("large.txt")
        let realURL = directory.appendingPathComponent("real.raw")
        let linkURL = directory.appendingPathComponent("link.raw")
        try Data("not-a-public-key".utf8).write(to: malformedURL)
        try Data(repeating: 0x41, count: 4 * 1_024 + 1).write(
            to: oversizedURL
        )
        try Data(repeating: 0x42, count: 32).write(to: realURL)
        try FileManager.default.createSymbolicLink(
            at: linkURL,
            withDestinationURL: realURL
        )

        let reader = AgentLoopKeyArtifactReader()
        #expect(throws: AgentLoopKeyArtifactError.malformedPublicKey) {
            _ = try reader.read(from: malformedURL)
        }
        #expect(throws: AgentLoopKeyArtifactError.inputTooLarge) {
            _ = try reader.read(from: oversizedURL)
        }
        #expect(throws: AgentLoopKeyArtifactError.symbolicLinkRejected) {
            _ = try reader.read(from: linkURL)
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true
        )
        return url
    }
}
