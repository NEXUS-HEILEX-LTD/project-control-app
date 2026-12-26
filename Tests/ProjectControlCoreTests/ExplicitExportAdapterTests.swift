import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Passive explicit-export adapters")
struct ExplicitExportAdapterTests {
    private let importedAt = Date(timeIntervalSince1970: 1_777_309_200)
    private let sourceID = SourceID("explicit-export-source")
    private let scanID = ScanID("explicit-export-scan")

    @Test("Codex v1 normalizes bounded claims and excludes raw transcript fields")
    func codexNormalizesWithoutTranscriptContent() throws {
        let sentinel = "RAW-TRANSCRIPT-SECRET-MUST-NOT-ESCAPE"
        let record = validRecord(
            extra: """
                ,"prompt":{"text":"\(sentinel)"}
                ,"response":"\(sentinel)"
                ,"transcript":["\(sentinel)"]
                """
        )
        let data = makeEnvelope(
            capabilities: capabilities(includeTranscripts: true),
            records: "[\(record)]",
            recordCount: 1
        )

        let result = CodexExplicitExportAdapter().scan(
            data,
            sourceID: sourceID,
            scanID: scanID,
            importedAt: importedAt,
            limits: .default
        )

        #expect(result.health == .healthy)
        #expect(result.coverage == .complete)
        #expect(result.authorizationState == .active)
        #expect(result.continuationCursor == "cursor-1")
        #expect(result.statistics.acceptedRecords == 1)
        #expect(result.observations.count == 6)
        #expect(result.evidence.count == 1)
        #expect(
            result.observations.contains { $0.payload == .activity(.active) }
        )
        #expect(
            result.observations.contains {
                $0.payload == .sessionLifecycle(.running)
            }
        )
        #expect(result.evidence.first?.kind == .test)
        #expect(result.evidence.first?.trust == .providerClaim)
        #expect(
            result.warnings.contains {
                $0.code == .rawTranscriptContentExcluded
                    && $0.severity == .informational
            }
        )

        let exposedText = result.observations.map(\.id).joined()
            + result.evidence.map { $0.id + $0.summary }.joined()
            + result.warnings.map { $0.message }.joined()
        #expect(!exposedText.contains(sentinel))
        #expect(!exposedText.contains("native-task-SECRET"))
        #expect(!exposedText.contains("native-session-SECRET"))
        #expect(result.observations.first?.subject.opaqueTaskID?.count == 64)
    }

    @Test("Claude v1 is accepted only by the Claude adapter")
    func providerSpecificSchemaAndProbe() {
        let data = makeEnvelope(
            provider: "claude",
            schemaVersion: "project-control.claude-export.v1",
            records: "[\(validRecord())]",
            recordCount: 1
        )

        let claudeProbe = ClaudeExplicitExportAdapter().discoverCapabilities(
            in: data,
            limits: .default
        )
        let codexProbe = CodexExplicitExportAdapter().discoverCapabilities(
            in: data,
            limits: .default
        )
        let result = ClaudeExplicitExportAdapter().scan(
            data,
            sourceID: sourceID,
            scanID: scanID,
            importedAt: importedAt,
            limits: .default
        )

        #expect(claudeProbe.support == .supported)
        #expect(codexProbe.support == .providerMismatch)
        #expect(result.provider == .claude)
        #expect(result.coverage == .complete)
    }

    @Test("Unsupported schema and required capabilities fail closed")
    func unsupportedVersionAndRequiredCapability() {
        let unsupportedSchema = makeEnvelope(
            schemaVersion: "project-control.codex-export.v2",
            records: "[\(validRecord())]",
            recordCount: 1
        )
        let requiredUnknown = makeEnvelope(
            capabilities: """
                [{"name":"future_required","version":1,"access":"granted","required":true}]
                """,
            records: "[\(validRecord())]",
            recordCount: 1
        )

        for data in [unsupportedSchema, requiredUnknown] {
            let result = scan(data)
            #expect(result.health == .unsupported)
            #expect(result.coverage == .unsupported)
            #expect(result.observations.isEmpty)
            #expect(result.evidence.isEmpty)
        }

        let optionalUnknown = makeEnvelope(
            capabilities: """
                [{"name":"future_optional","version":1,"access":"granted","required":false}]
                """,
            records: "[\(validRecord())]",
            recordCount: 1
        )
        let optionalResult = scan(optionalUnknown)
        #expect(optionalResult.coverage == .complete)
        #expect(
            optionalResult.warnings.contains {
                $0.code == .unknownOptionalCapability
                    && $0.severity == .informational
            }
        )
    }

    @Test("Truncation, count mismatch, and partial permissions stay partial")
    func incompleteExportsNeverLookComplete() {
        let truncated = makeEnvelope(
            coverage: "complete",
            truncated: true,
            records: "[\(validRecord())]",
            recordCount: 2
        )
        let partialPermission = makeEnvelope(
            authorization: "partial_permissions",
            records: "[\(validRecord())]",
            recordCount: 1
        )

        for result in [scan(truncated), scan(partialPermission)] {
            #expect(result.health == .critical)
            #expect(result.coverage == .partial)
            #expect(!result.observations.isEmpty)
        }
        let warnings = scan(truncated).warnings
        #expect(warnings.contains { $0.code == .exportTruncated })
        #expect(warnings.contains { $0.code == .recordCountMismatch })
    }

    @Test("Unavailable authorization and exporter failure emit no facts")
    func failedSourceCannotFreshenFacts() {
        for authorization in [
            "logged_out",
            "revoked",
            "provider_unavailable",
            "unknown",
        ] {
            let result = scan(
                makeEnvelope(
                    authorization: authorization,
                    records: "[\(validRecord())]",
                    recordCount: 1
                )
            )
            #expect(result.health == .failed)
            #expect(result.coverage == .failed)
            #expect(result.observations.isEmpty)
            #expect(result.evidence.isEmpty)
            #expect(result.continuationCursor == nil)
        }

        let exporterFailure = scan(
            makeEnvelope(
                coverage: "failed",
                records: "[\(validRecord())]",
                recordCount: 1
            )
        )
        #expect(exporterFailure.coverage == .failed)
        #expect(exporterFailure.observations.isEmpty)
        #expect(
            exporterFailure.warnings.contains {
                $0.code == .exportReportedFailure
            }
        )
    }

    @Test("Duplicate events are idempotent and content collisions are visible")
    func duplicateAndCollisionHandling() {
        let record = minimalRecord(activity: "active")
        let duplicate = scan(
            makeEnvelope(
                records: "[\(record),\(record)]",
                recordCount: 2
            )
        )
        #expect(duplicate.coverage == .complete)
        #expect(duplicate.statistics.acceptedRecords == 1)
        #expect(duplicate.statistics.duplicateRecords == 1)
        #expect(duplicate.observations.count == 1)

        let collision = scan(
            makeEnvelope(
                records: "[\(record),\(minimalRecord(activity: "blocked"))]",
                recordCount: 2
            )
        )
        #expect(collision.coverage == .partial)
        #expect(collision.statistics.acceptedRecords == 1)
        #expect(collision.statistics.duplicateRecords == 1)
        #expect(
            collision.warnings.contains {
                $0.code == .duplicateContentCollision
            }
        )
        #expect(
            collision.observations.contains { $0.payload == .activity(.active) }
        )
        #expect(
            !collision.observations.contains { $0.payload == .activity(.blocked) }
        )
    }

    @Test("Transcript-only duplicate differences never become normalized content")
    func transcriptOnlyDifferenceIsIgnored() {
        let first = minimalRecord(
            activity: "active",
            extra: ",\"transcript\":{\"text\":\"FIRST-RAW-SECRET\"}"
        )
        let second = minimalRecord(
            activity: "active",
            extra: ",\"transcript\":{\"text\":\"SECOND-RAW-SECRET\"}"
        )
        let result = scan(
            makeEnvelope(records: "[\(first),\(second)]", recordCount: 2)
        )

        #expect(result.coverage == .complete)
        #expect(result.statistics.duplicateRecords == 1)
        #expect(
            !result.warnings.contains {
                $0.code == .duplicateContentCollision
            }
        )
    }

    @Test("Future timestamps are bounded to import time")
    func clockSkewIsBounded() throws {
        let futureRecord = """
            {
              "id":"future-event",
              "type":"session",
              "sessionID":"future-session",
              "observedAt":"2036-08-27T17:00:00Z",
              "effectiveAt":"2036-08-27T17:01:00Z",
              "activity":"active",
              "evidence":[{
                "id":"future-evidence",
                "kind":"test",
                "summary":"Future-dated test",
                "revision":"abc",
                "dirtyFingerprint":"clean",
                "observedAt":"2036-08-27T17:02:00Z"
              }]
            }
            """
        let result = scan(
            makeEnvelope(records: "[\(futureRecord)]", recordCount: 1)
        )

        let observation = try #require(result.observations.first)
        let evidence = try #require(result.evidence.first)
        #expect(observation.observedAt == importedAt)
        #expect(observation.effectiveAt == importedAt)
        #expect(evidence.observedAt == importedAt)
        #expect(result.coverage == .partial)
        #expect(result.warnings.contains { $0.code == .clockSkewAdjusted })
    }

    @Test("Provider release-ready and owner-gate promotion claims are constrained")
    func providerAuthorityIsConstrained() {
        let record = """
            {
              "id":"authority-event",
              "type":"task",
              "taskID":"authority-task",
              "observedAt":"2026-04-27T16:58:00Z",
              "deliveryStage":"release_ready",
              "gate":{"status":"go","ownerControlled":true}
            }
            """
        let result = scan(
            makeEnvelope(records: "[\(record)]", recordCount: 1)
        )

        #expect(
            result.observations.contains {
                $0.payload == .deliveryStage(.releaseCandidate)
            }
        )
        #expect(
            !result.observations.contains {
                $0.payload == .gate(status: .go, ownerControlled: true)
            }
        )
        #expect(
            result.warnings.contains {
                $0.code == .releaseReadyClaimDowngraded
            }
        )
        #expect(
            result.warnings.contains {
                $0.code == .forbiddenOwnerGatePromotion
            }
        )
        #expect(result.coverage == .partial)
    }

    @Test("A provider gate claim can add a no-go but never relax a gate")
    func providerGateRelaxationIsNotApplied() {
        func gateRecord(_ id: String, _ status: String) -> String {
            """
            {"id":"\(id)","type":"task","taskID":"\(id)-task","observedAt":"2026-04-27T16:58:00Z",
             "gate":{"status":"\(status)","ownerControlled":false}}
            """
        }
        let records = ["go", "conditional", "unknown", "no_go"]
            .map { gateRecord("gate-\($0)", $0) }
            .joined(separator: ",")
        let result = scan(makeEnvelope(records: "[\(records)]", recordCount: 4))

        let gates = result.observations.compactMap { observation -> GateStatus? in
            guard case let .gate(status, _) = observation.payload else { return nil }
            return status
        }
        #expect(gates == [.noGo])
        #expect(result.warnings.filter { $0.code == .gateRelaxationNotApplied }.count == 3)
        #expect(result.warnings.filter { $0.code == .gateRelaxationNotApplied }
            .allSatisfy { $0.severity == .informational })
    }

    @Test("Malformed individual records are skipped without erasing valid records")
    func lossyRecordDecoding() {
        let malformed = """
            {"type":"session","sessionID":"missing-id","observedAt":42}
            """
        let result = scan(
            makeEnvelope(
                records: "[\(minimalRecord(activity: "active")),\(malformed)]",
                recordCount: 2
            )
        )

        #expect(result.statistics.encounteredRecords == 2)
        #expect(result.statistics.acceptedRecords == 1)
        #expect(result.statistics.rejectedRecords == 1)
        #expect(result.coverage == .partial)
        #expect(result.warnings.contains { $0.code == .recordDecodeFailed })
    }

    @Test("Byte and nesting limits reject input before decoding")
    func boundedInputValidation() {
        let data = makeEnvelope(records: "[]", recordCount: 0)
        let tinyByteLimit = ExplicitExportLimits(maximumBytes: 10)
        let tooLarge = CodexExplicitExportAdapter().scan(
            data,
            sourceID: sourceID,
            scanID: scanID,
            importedAt: importedAt,
            limits: tinyByteLimit
        )
        #expect(tooLarge.coverage == .failed)
        #expect(tooLarge.warnings.first?.code == .inputTooLarge)

        let nested = Data("{\"a\":[[[[]]]]}".utf8)
        let shallowLimit = ExplicitExportLimits(maximumNestingDepth: 2)
        let tooDeep = CodexExplicitExportAdapter().scan(
            nested,
            sourceID: sourceID,
            scanID: scanID,
            importedAt: importedAt,
            limits: shallowLimit
        )
        #expect(tooDeep.coverage == .failed)
        #expect(tooDeep.warnings.first?.code == .nestingLimitExceeded)
    }

    @Test("Artifact reader rejects symbolic links and rechecks size")
    func boundedArtifactReader() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let exportURL = directory.appendingPathComponent("export.json")
        let linkURL = directory.appendingPathComponent("link.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let data = makeEnvelope(records: "[]", recordCount: 0)
        try data.write(to: exportURL)
        try FileManager.default.createSymbolicLink(
            at: linkURL,
            withDestinationURL: exportURL
        )

        let reader = BoundedExportArtifactReader()
        #expect(try reader.read(from: exportURL) == data)
        #expect(throws: BoundedExportArtifactError.symbolicLinkRejected) {
            _ = try reader.read(from: linkURL)
        }
        #expect(throws: BoundedExportArtifactError.nonRegularFileRejected) {
            _ = try reader.read(from: directory)
        }
        #expect(
            throws: BoundedExportArtifactError.inputTooLarge(maximumBytes: 10)
        ) {
            _ = try reader.read(
                from: exportURL,
                limits: ExplicitExportLimits(maximumBytes: 10)
            )
        }

        try Data(#"{"provider":"codex","provider":"claude"}"#.utf8)
            .write(to: exportURL)
        #expect(throws: BoundedExportArtifactError.ambiguousJSON) {
            _ = try reader.read(from: exportURL)
        }

        try Data(#"{"provider":"codex","prov\u0069der":"claude"}"#.utf8)
            .write(to: exportURL)
        #expect(throws: BoundedExportArtifactError.ambiguousJSON) {
            _ = try reader.read(from: exportURL)
        }
    }

    @Test("Adapters reject duplicate JSON keys before decoding")
    func duplicateJSONKeysFailClosed() {
        let duplicate = Data(
            #"{"schemaVersion":"project-control.codex-export.v1","schemaVersion":"project-control.claude-export.v1"}"#.utf8
        )
        let result = scan(duplicate)
        #expect(result.coverage == .failed)
        #expect(result.warnings == [
            ExplicitExportWarning(code: .malformedEnvelope, severity: .failure),
        ])
    }

    private func scan(_ data: Data) -> ExplicitExportScanEnvelope {
        CodexExplicitExportAdapter().scan(
            data,
            sourceID: sourceID,
            scanID: scanID,
            importedAt: importedAt,
            limits: .default
        )
    }

    private func capabilities(includeTranscripts: Bool = false) -> String {
        var values = [
            "{\"name\":\"tasks\",\"version\":1,\"access\":\"granted\",\"required\":true}",
            "{\"name\":\"sessions\",\"version\":1,\"access\":\"granted\",\"required\":true}",
            "{\"name\":\"workspaces\",\"version\":1,\"access\":\"granted\",\"required\":false}",
            "{\"name\":\"evidence\",\"version\":1,\"access\":\"granted\",\"required\":false}",
        ]
        if includeTranscripts {
            values.append(
                "{\"name\":\"transcripts\",\"version\":1,\"access\":\"granted\",\"required\":false}"
            )
        }
        return "[" + values.joined(separator: ",") + "]"
    }

    private func makeEnvelope(
        provider: String = "codex",
        schemaVersion: String = "project-control.codex-export.v1",
        coverage: String = "complete",
        truncated: Bool = false,
        authorization: String = "active",
        capabilities: String? = nil,
        records: String,
        recordCount: Int
    ) -> Data {
        let json = """
            {
              "schemaVersion":"\(schemaVersion)",
              "provider":"\(provider)",
              "export":{
                "id":"export-1",
                "createdAt":"2026-04-27T17:00:00Z",
                "coverage":"\(coverage)",
                "truncated":\(truncated),
                "recordCount":\(recordCount),
                "cursor":"cursor-1",
                "authorization":"\(authorization)"
              },
              "capabilities":\(capabilities ?? self.capabilities()),
              "records":\(records)
            }
            """
        return Data(json.utf8)
    }

    private func validRecord(extra: String = "") -> String {
        """
        {
          "id":"event-1",
          "type":"session",
          "taskID":"native-task-SECRET",
          "sessionID":"native-session-SECRET",
          "workspace":{
            "path":"/private/project-control-fixture",
            "gitCommonDirectory":"/private/project-control-fixture/.git",
            "repositoryFingerprint":"repository-fingerprint"
          },
          "observedAt":"2026-04-27T16:58:00Z",
          "effectiveAt":"2026-04-27T16:57:00Z",
          "revision":"abc123",
          "dirtyFingerprint":"clean",
          "activity":"active",
          "deliveryStage":"working_mvp",
          "gate":{"status":"no_go","ownerControlled":false},
          "blocker":"technical",
          "sessionLifecycle":"running",
          "nextAction":"Review current evidence",
          "evidence":[{
            "id":"evidence-1",
            "kind":"test",
            "summary":"Focused tests passed",
            "revision":"abc123",
            "dirtyFingerprint":"clean",
            "observedAt":"2026-04-27T16:56:00Z"
          }]
          \(extra)
        }
        """
    }

    private func minimalRecord(
        activity: String,
        extra: String = ""
    ) -> String {
        """
        {
          "id":"duplicate-event",
          "type":"session",
          "sessionID":"duplicate-session",
          "observedAt":"2026-04-27T16:58:00Z",
          "activity":"\(activity)"
          \(extra)
        }
        """
    }
}
