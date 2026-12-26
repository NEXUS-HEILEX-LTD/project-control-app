import CryptoKit
import Foundation

/// Hard limits for the agent loop receipt wire contract.
///
/// The signed payload is intentionally much smaller than a provider export: a
/// receipt is a structured result, never a transcript transport.
public struct AgentLoopReceiptLimits: Equatable, Sendable {
    public static let `default` = AgentLoopReceiptLimits()

    public let maximumEnvelopeBytes: Int
    public let maximumPayloadBytes: Int
    public let maximumClaims: Int
    public let maximumIdentifierBytes: Int
    public let maximumSummaryBytes: Int

    public init(
        maximumEnvelopeBytes: Int = 256 * 1_024,
        maximumPayloadBytes: Int = 128 * 1_024,
        maximumClaims: Int = 128,
        maximumIdentifierBytes: Int = 1_024,
        maximumSummaryBytes: Int = 4 * 1_024
    ) {
        self.maximumEnvelopeBytes = max(1, maximumEnvelopeBytes)
        self.maximumPayloadBytes = max(1, maximumPayloadBytes)
        self.maximumClaims = max(1, maximumClaims)
        self.maximumIdentifierBytes = max(1, maximumIdentifierBytes)
        self.maximumSummaryBytes = max(1, maximumSummaryBytes)
    }
}

/// Gate domains are explicit because an unqualified `go` claim cannot safely
/// communicate which authority it is attempting to exercise.
public enum AgentLoopGateDomain: String, Codable, CaseIterable, Sendable {
    case technical
    case owner
    case security
    case external
    case release

    public var requiresIndependentAuthorization: Bool {
        switch self {
        case .technical:
            false
        case .owner, .security, .external, .release:
            true
        }
    }
}

/// Supported structured claims. Raw prompts, responses, commands, and
/// transcripts deliberately have no representation in this contract.
public enum AgentLoopReceiptClaim: Codable, Equatable, Sendable {
    case activity(ActivityState)
    case deliveryStage(DeliveryStage)
    case gate(status: GateStatus, domain: AgentLoopGateDomain)
    case sessionLifecycle(SessionLifecycle)
    case nextAction(String)
    case evidence(summary: String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case value
        case status
        case domain
        case summary
    }

    private enum Kind: String, Codable {
        case activity
        case deliveryStage = "delivery_stage"
        case gate
        case sessionLifecycle = "session_lifecycle"
        case nextAction = "next_action"
        case evidence
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .activity:
            self = .activity(
                try container.decode(ActivityState.self, forKey: .value)
            )
        case .deliveryStage:
            self = .deliveryStage(
                try container.decode(DeliveryStage.self, forKey: .value)
            )
        case .gate:
            self = .gate(
                status: try container.decode(GateStatus.self, forKey: .status),
                domain: try container.decode(
                    AgentLoopGateDomain.self,
                    forKey: .domain
                )
            )
        case .sessionLifecycle:
            self = .sessionLifecycle(
                try container.decode(SessionLifecycle.self, forKey: .value)
            )
        case .nextAction:
            self = .nextAction(
                try container.decode(String.self, forKey: .value)
            )
        case .evidence:
            self = .evidence(
                summary: try container.decode(String.self, forKey: .summary)
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .activity(value):
            try container.encode(Kind.activity, forKey: .kind)
            try container.encode(value, forKey: .value)
        case let .deliveryStage(value):
            try container.encode(Kind.deliveryStage, forKey: .kind)
            try container.encode(value, forKey: .value)
        case let .gate(status, domain):
            try container.encode(Kind.gate, forKey: .kind)
            try container.encode(status, forKey: .status)
            try container.encode(domain, forKey: .domain)
        case let .sessionLifecycle(value):
            try container.encode(Kind.sessionLifecycle, forKey: .kind)
            try container.encode(value, forKey: .value)
        case let .nextAction(value):
            try container.encode(Kind.nextAction, forKey: .kind)
            try container.encode(value, forKey: .value)
        case let .evidence(summary):
            try container.encode(Kind.evidence, forKey: .kind)
            try container.encode(summary, forKey: .summary)
        }
    }
}

public struct AgentLoopReceiptPayload: Codable, Equatable, Sendable {
    public static let supportedSchemaVersion =
        "project-control.agent-loop-receipt.v1"

    public let schemaVersion: String
    public let receiptID: String
    public let projectID: ProjectID
    public let sessionID: SessionID?
    public let revision: String
    public let dirtyFingerprint: String
    public let emittedAt: Date
    public let summary: String
    public let claims: [AgentLoopReceiptClaim]

    public init(
        schemaVersion: String = Self.supportedSchemaVersion,
        receiptID: String,
        projectID: ProjectID,
        sessionID: SessionID? = nil,
        revision: String,
        dirtyFingerprint: String,
        emittedAt: Date,
        summary: String,
        claims: [AgentLoopReceiptClaim]
    ) {
        self.schemaVersion = schemaVersion
        self.receiptID = receiptID
        self.projectID = projectID
        self.sessionID = sessionID
        self.revision = revision
        self.dirtyFingerprint = dirtyFingerprint
        self.emittedAt = emittedAt
        self.summary = summary
        self.claims = claims
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case receiptID = "receipt_id"
        case projectID = "project_id"
        case sessionID = "session_id"
        case revision
        case dirtyFingerprint = "dirty_fingerprint"
        case emittedAt = "emitted_at"
        case summary
        case claims
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(String.self, forKey: .schemaVersion)
        receiptID = try container.decode(String.self, forKey: .receiptID)
        projectID = try container.decode(ProjectID.self, forKey: .projectID)
        sessionID = try container.decodeIfPresent(SessionID.self, forKey: .sessionID)
        revision = try container.decode(String.self, forKey: .revision)
        dirtyFingerprint = try container.decode(
            String.self,
            forKey: .dirtyFingerprint
        )
        let timestamp = try container.decode(String.self, forKey: .emittedAt)
        guard let date = AgentLoopReceiptWire.parseTimestamp(timestamp) else {
            throw DecodingError.dataCorruptedError(
                forKey: .emittedAt,
                in: container,
                debugDescription: "Expected an RFC 3339 timestamp."
            )
        }
        emittedAt = date
        summary = try container.decode(String.self, forKey: .summary)
        claims = try container.decode([AgentLoopReceiptClaim].self, forKey: .claims)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(receiptID, forKey: .receiptID)
        try container.encode(projectID, forKey: .projectID)
        try container.encodeIfPresent(sessionID, forKey: .sessionID)
        try container.encode(revision, forKey: .revision)
        try container.encode(dirtyFingerprint, forKey: .dirtyFingerprint)
        try container.encode(
            AgentLoopReceiptWire.timestamp(emittedAt),
            forKey: .emittedAt
        )
        try container.encode(summary, forKey: .summary)
        try container.encode(claims, forKey: .claims)
    }
}

/// Parsed receipt envelope. `signedPayload` is the exact payload byte component
/// of the domain-separated signature input; it is never reconstructed from
/// `payload`.
public struct AgentLoopReceiptEnvelope: Equatable, Sendable {
    public static let supportedSchemaVersion =
        "project-control.agent-loop-envelope.v1"
    public static let supportedAlgorithm = "Ed25519"

    public let schemaVersion: String
    public let algorithm: String
    public let keyID: String
    public let signedPayload: Data
    public let signature: Data
    public let payload: AgentLoopReceiptPayload

    init(
        schemaVersion: String,
        algorithm: String,
        keyID: String,
        signedPayload: Data,
        signature: Data,
        payload: AgentLoopReceiptPayload
    ) {
        self.schemaVersion = schemaVersion
        self.algorithm = algorithm
        self.keyID = keyID
        self.signedPayload = signedPayload
        self.signature = signature
        self.payload = payload
    }
}

public enum AgentLoopReceiptParseError: Error, Equatable, Sendable {
    case inputTooLarge
    case malformedEnvelope
    case ambiguousJSON
    case unexpectedEnvelopeFields
    case unsupportedEnvelopeVersion
    case unsupportedAlgorithm
    case invalidKeyID
    case invalidBase64
    case invalidSignatureLength
    case payloadTooLarge
    case malformedPayload
    case unexpectedPayloadFields
    case unexpectedClaimFields(index: Int)
    case unsupportedPayloadVersion
    case invalidReceiptID
    case invalidProjectID
    case invalidSessionID
    case invalidRevision
    case invalidDirtyFingerprint
    case invalidSummary
    case tooManyClaims
    case invalidClaim(index: Int)
}

public struct AgentLoopReceiptParser: Sendable {
    public let limits: AgentLoopReceiptLimits

    public init(limits: AgentLoopReceiptLimits = .default) {
        self.limits = limits
    }

    public func parse(_ bytes: Data) throws -> AgentLoopReceiptEnvelope {
        guard bytes.count <= limits.maximumEnvelopeBytes else {
            throw AgentLoopReceiptParseError.inputTooLarge
        }
        guard JSONKeyUniquenessValidator.validate(bytes) else {
            throw AgentLoopReceiptParseError.ambiguousJSON
        }
        guard
            let object = try? JSONSerialization.jsonObject(with: bytes),
            let dictionary = object as? [String: Any]
        else {
            throw AgentLoopReceiptParseError.malformedEnvelope
        }

        let envelopeKeys: Set<String> = [
            "schema_version",
            "algorithm",
            "key_id",
            "payload",
            "signature",
        ]
        guard Set(dictionary.keys) == envelopeKeys else {
            throw AgentLoopReceiptParseError.unexpectedEnvelopeFields
        }
        guard let dto = try? JSONDecoder().decode(EnvelopeDTO.self, from: bytes) else {
            throw AgentLoopReceiptParseError.malformedEnvelope
        }
        guard dto.schemaVersion == AgentLoopReceiptEnvelope.supportedSchemaVersion else {
            throw AgentLoopReceiptParseError.unsupportedEnvelopeVersion
        }
        guard dto.algorithm == AgentLoopReceiptEnvelope.supportedAlgorithm else {
            throw AgentLoopReceiptParseError.unsupportedAlgorithm
        }
        guard Self.validString(
            dto.keyID,
            maximumBytes: limits.maximumIdentifierBytes
        ) else {
            throw AgentLoopReceiptParseError.invalidKeyID
        }
        guard
            let signedPayload = Data(base64Encoded: dto.payload),
            signedPayload.base64EncodedString() == dto.payload,
            let signature = Data(base64Encoded: dto.signature),
            signature.base64EncodedString() == dto.signature
        else {
            throw AgentLoopReceiptParseError.invalidBase64
        }
        guard signature.count == 64 else {
            throw AgentLoopReceiptParseError.invalidSignatureLength
        }
        guard signedPayload.count <= limits.maximumPayloadBytes else {
            throw AgentLoopReceiptParseError.payloadTooLarge
        }

        let payload = try parsePayload(signedPayload)
        return AgentLoopReceiptEnvelope(
            schemaVersion: dto.schemaVersion,
            algorithm: dto.algorithm,
            keyID: dto.keyID,
            signedPayload: signedPayload,
            signature: signature,
            payload: payload
        )
    }
}

private extension AgentLoopReceiptParser {
    func parsePayload(_ bytes: Data) throws -> AgentLoopReceiptPayload {
        guard JSONKeyUniquenessValidator.validate(bytes) else {
            throw AgentLoopReceiptParseError.ambiguousJSON
        }
        guard
            let object = try? JSONSerialization.jsonObject(with: bytes),
            let dictionary = object as? [String: Any]
        else {
            throw AgentLoopReceiptParseError.malformedPayload
        }

        let requiredKeys: Set<String> = [
            "schema_version",
            "receipt_id",
            "project_id",
            "revision",
            "dirty_fingerprint",
            "emitted_at",
            "summary",
            "claims",
        ]
        let allowedKeys = requiredKeys.union(["session_id"])
        let actualKeys = Set(dictionary.keys)
        guard requiredKeys.isSubset(of: actualKeys), actualKeys.isSubset(of: allowedKeys) else {
            throw AgentLoopReceiptParseError.unexpectedPayloadFields
        }
        guard let claimObjects = dictionary["claims"] as? [[String: Any]] else {
            throw AgentLoopReceiptParseError.malformedPayload
        }
        guard claimObjects.count <= limits.maximumClaims else {
            throw AgentLoopReceiptParseError.tooManyClaims
        }
        for (index, claim) in claimObjects.enumerated() {
            let kind = claim["kind"] as? String
            let expected: Set<String>
            switch kind {
            case "activity", "delivery_stage", "session_lifecycle", "next_action":
                expected = ["kind", "value"]
            case "gate":
                expected = ["kind", "status", "domain"]
            case "evidence":
                expected = ["kind", "summary"]
            default:
                throw AgentLoopReceiptParseError.invalidClaim(index: index)
            }
            guard Set(claim.keys) == expected else {
                throw AgentLoopReceiptParseError.unexpectedClaimFields(index: index)
            }
        }

        let payload: AgentLoopReceiptPayload
        do {
            payload = try JSONDecoder().decode(AgentLoopReceiptPayload.self, from: bytes)
        } catch {
            throw AgentLoopReceiptParseError.malformedPayload
        }
        guard payload.schemaVersion == AgentLoopReceiptPayload.supportedSchemaVersion else {
            throw AgentLoopReceiptParseError.unsupportedPayloadVersion
        }
        guard Self.validString(
            payload.receiptID,
            maximumBytes: limits.maximumIdentifierBytes
        ) else {
            throw AgentLoopReceiptParseError.invalidReceiptID
        }
        guard Self.validString(
            payload.projectID.rawValue,
            maximumBytes: limits.maximumIdentifierBytes
        ) else {
            throw AgentLoopReceiptParseError.invalidProjectID
        }
        if let sessionID = payload.sessionID,
           !Self.validString(
               sessionID.rawValue,
               maximumBytes: limits.maximumIdentifierBytes
           ) {
            throw AgentLoopReceiptParseError.invalidSessionID
        }
        guard Self.validString(
            payload.revision,
            maximumBytes: limits.maximumIdentifierBytes
        ) else {
            throw AgentLoopReceiptParseError.invalidRevision
        }
        guard Self.validString(
            payload.dirtyFingerprint,
            maximumBytes: limits.maximumIdentifierBytes
        ) else {
            throw AgentLoopReceiptParseError.invalidDirtyFingerprint
        }
        guard Self.validString(
            payload.summary,
            maximumBytes: limits.maximumSummaryBytes
        ) else {
            throw AgentLoopReceiptParseError.invalidSummary
        }
        for (index, claim) in payload.claims.enumerated() {
            switch claim {
            case let .nextAction(value), let .evidence(value):
                guard Self.validString(
                    value,
                    maximumBytes: limits.maximumSummaryBytes
                ) else {
                    throw AgentLoopReceiptParseError.invalidClaim(index: index)
                }
            case .activity, .deliveryStage, .gate, .sessionLifecycle:
                break
            }
        }
        return payload
    }

    static func validString(_ value: String, maximumBytes: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.lengthOfBytes(using: .utf8) <= maximumBytes
            && !value.unicodeScalars.contains {
                $0.value == 0 || ($0.properties.isWhitespace == false && $0.value < 0x20)
            }
    }
}

/// Deterministic payload and envelope encoding used by receipt producers and
/// contract fixtures. A verifier remains compatible with any valid JSON byte
/// layout because it verifies the decoded payload bytes verbatim.
public struct AgentLoopReceiptSigner: Sendable {
    public init() {}

    public func encodePayload(_ payload: AgentLoopReceiptPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(payload)
    }

    public func sign(
        payload: AgentLoopReceiptPayload,
        keyID: String,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws -> Data {
        try signExactPayload(
            encodePayload(payload),
            keyID: keyID,
            privateKey: privateKey
        )
    }

    public func signExactPayload(
        _ payload: Data,
        keyID: String,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws -> Data {
        let signature = try privateKey.signature(
            for: AgentLoopReceiptSignatureInput.make(
                schemaVersion: AgentLoopReceiptEnvelope.supportedSchemaVersion,
                algorithm: AgentLoopReceiptEnvelope.supportedAlgorithm,
                keyID: keyID,
                payload: payload
            )
        )
        let dto = EnvelopeDTO(
            schemaVersion: AgentLoopReceiptEnvelope.supportedSchemaVersion,
            algorithm: AgentLoopReceiptEnvelope.supportedAlgorithm,
            keyID: keyID,
            payload: payload.base64EncodedString(),
            signature: signature.base64EncodedString()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(dto)
    }
}

private struct EnvelopeDTO: Codable {
    let schemaVersion: String
    let algorithm: String
    let keyID: String
    let payload: String
    let signature: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case algorithm
        case keyID = "key_id"
        case payload
        case signature
    }
}

private enum AgentLoopReceiptWire {
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    static func parseTimestamp(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let value = fractional.date(from: raw) {
            return value
        }
        let wholeSeconds = ISO8601DateFormatter()
        wholeSeconds.formatOptions = [.withInternetDateTime]
        return wholeSeconds.date(from: raw)
    }
}

/// Domain-separated signature input. The decoded payload remains byte-exact,
/// while security-relevant envelope metadata is length-bound so a key ID or
/// future algorithm header cannot be substituted after signing.
enum AgentLoopReceiptSignatureInput {
    static func make(
        schemaVersion: String,
        algorithm: String,
        keyID: String,
        payload: Data
    ) -> Data {
        var result = Data("project-control-agent-loop-signature-v1".utf8)
        append(Data(schemaVersion.utf8), to: &result)
        append(Data(algorithm.utf8), to: &result)
        append(Data(keyID.utf8), to: &result)
        append(payload, to: &result)
        return result
    }

    private static func append(_ field: Data, to result: inout Data) {
        var size = UInt64(field.count).bigEndian
        withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
        result.append(field)
    }
}
