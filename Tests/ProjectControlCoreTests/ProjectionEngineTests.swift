import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Deterministic project projection")
struct ProjectionEngineTests {
    private let projectID = ProjectID("project")
    private let sourceID = SourceID("git")
    private let engine = ProjectionEngine()
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("A late-arriving older observation cannot regress newer state")
    func lateObservationDoesNotRegressState() {
        let active = observation(
            id: "active",
            trust: .localObservation,
            payload: .activity(.active),
            observedOffset: 20,
            effectiveOffset: 20
        )
        let lateDormantClaim = observation(
            id: "late-dormant",
            trust: .providerClaim,
            payload: .activity(.dormant),
            observedOffset: 40,
            effectiveOffset: 10
        )

        let snapshot = project(observations: [lateDormantClaim, active])

        #expect(snapshot.activity == .active)
    }

    @Test("Higher trust wins when observations have the same effective time")
    func trustBreaksEffectiveTimeTie() {
        let manual = observation(
            id: "manual",
            trust: .manualAssertion,
            payload: .activity(.paused),
            observedOffset: 10,
            effectiveOffset: 10
        )
        let laterProviderClaim = observation(
            id: "provider",
            trust: .providerClaim,
            payload: .activity(.active),
            observedOffset: 20,
            effectiveOffset: 10
        )

        let snapshot = project(observations: [laterProviderClaim, manual])

        #expect(snapshot.activity == .paused)
    }

    @Test("Repository presence is independent from project activity")
    func presenceDoesNotInventActivity() {
        let present = observation(
            id: "present",
            payload: .projectPresent,
            observedOffset: 20,
            effectiveOffset: 20
        )

        let presentSnapshot = project(observations: [present])

        #expect(presentSnapshot.presence == .present)
        #expect(presentSnapshot.activity == .unknown)
        #expect(!presentSnapshot.absenceConfirmed)

        let active = observation(
            id: "active",
            payload: .activity(.active),
            observedOffset: 10,
            effectiveOffset: 10
        )
        let absence = observation(
            id: "absent",
            payload: .projectAbsent,
            observedOffset: 30,
            effectiveOffset: 30,
            scanContext: ScanContext(
                scanID: ScanID("scan"),
                completedAt: date(30),
                coverage: .complete,
                isCurrent: true
            )
        )
        let absentSnapshot = project(
            observations: [active, present, absence],
            sourceStatuses: [healthySource()]
        )

        #expect(absentSnapshot.presence == .absent)
        #expect(absentSnapshot.activity == .active)
        #expect(absentSnapshot.absenceConfirmed)
    }

    @Test("Blocker remains unknown until a source explicitly clears it")
    func blockerDefaultsToUnknown() {
        #expect(project().blocker == .unknown)

        let clear = observation(
            id: "no-blocker",
            payload: .blocker(.none),
            observedOffset: 10,
            effectiveOffset: 10
        )
        #expect(project(observations: [clear]).blocker == .none)
    }

    @Test("Owner gates and owner blockers require a manual clear")
    func ownerStateDoesNotAutoClear() {
        let gate = observation(
            id: "owner-gate",
            trust: .structuredArtifact,
            payload: .gate(status: .conditional, ownerControlled: true),
            observedOffset: 10,
            effectiveOffset: 10
        )
        let automatedClear = observation(
            id: "auto-clear",
            trust: .localObservation,
            payload: .gate(status: .go, ownerControlled: false),
            observedOffset: 20,
            effectiveOffset: 20
        )
        let ownerBlocker = observation(
            id: "owner-blocker",
            trust: .structuredArtifact,
            payload: .blocker(.owner),
            observedOffset: 10,
            effectiveOffset: 10
        )
        let automatedBlockerClear = observation(
            id: "auto-blocker-clear",
            trust: .localObservation,
            payload: .blocker(.none),
            observedOffset: 20,
            effectiveOffset: 20
        )

        let stillOpen = project(
            observations: [gate, automatedClear, ownerBlocker, automatedBlockerClear]
        )
        #expect(stillOpen.gateStatus == .conditional)
        #expect(stillOpen.ownerGateOpen)
        #expect(stillOpen.blocker == .owner)

        let manualClear = observation(
            id: "manual-clear",
            trust: .manualAssertion,
            payload: .gate(status: .go, ownerControlled: false),
            observedOffset: 30,
            effectiveOffset: 30
        )
        let manualBlockerClear = observation(
            id: "manual-blocker-clear",
            trust: .manualAssertion,
            payload: .blocker(.none),
            observedOffset: 30,
            effectiveOffset: 30
        )
        let cleared = project(
            observations: [
                gate,
                automatedClear,
                manualClear,
                ownerBlocker,
                automatedBlockerClear,
                manualBlockerClear,
            ]
        )

        #expect(cleared.gateStatus == .go)
        #expect(!cleared.ownerGateOpen)
        #expect(cleared.blocker == .none)
    }

    @Test("A no-go gate suppresses release-ready presentation")
    func noGoSuppressesReleaseReady() {
        let delivery = observation(
            id: "release-ready",
            payload: .deliveryStage(.releaseReady),
            observedOffset: 10,
            effectiveOffset: 10
        )
        let gate = observation(
            id: "no-go",
            payload: .gate(status: .noGo, ownerControlled: false),
            observedOffset: 20,
            effectiveOffset: 20
        )

        let snapshot = project(observations: [delivery, gate])

        #expect(snapshot.reportedDeliveryStage == .releaseReady)
        #expect(snapshot.deliveryStage == .releaseCandidate)
        #expect(snapshot.attentionItems.contains { $0.kind == .releaseNoGo })
    }

    @Test("Manual resolution hides only the reviewed attention occurrence")
    func manualAttentionResolutionIsAppendOnlyAndRecurs() throws {
        let unavailable = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Unavailable",
            health: .failed,
            coverage: .failed,
            observedAt: date(30)
        )
        let initial = project(sourceStatuses: [unavailable], asOf: date(35))
        let item = try #require(initial.attentionItems.first(where: {
            $0.kind == .sourceUnavailable
        }))
        let resolution = observation(
            id: "manual-attention-resolution",
            trust: .manualAssertion,
            payload: .attentionResolution(item.id),
            observedOffset: 40,
            effectiveOffset: 40
        )

        let resolved = project(
            observations: [resolution],
            sourceStatuses: [unavailable],
            asOf: date(45)
        )
        #expect(resolved.attentionItems.allSatisfy { $0.id != item.id })
        #expect(resolved.coverage == .failed)
        #expect(resolved.isStale)

        let recurringFailure = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Still unavailable",
            health: .failed,
            coverage: .failed,
            observedAt: date(50)
        )
        let recurring = project(
            observations: [resolution],
            sourceStatuses: [recurringFailure],
            asOf: date(55)
        )
        #expect(recurring.attentionItems.contains { $0.id == item.id })
    }

    @Test("A resolved occurrence stays hidden through revalidation and relaunch")
    func resolutionSurvivesRevalidation() throws {
        let unavailable = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Unavailable",
            health: .failed,
            coverage: .failed,
            observedAt: date(30)
        )
        let initial = project(sourceStatuses: [unavailable], asOf: date(35))
        let item = try #require(initial.attentionItems.first(where: {
            $0.kind == .sourceUnavailable
        }))
        let resolution = observation(
            id: "manual-attention-resolution",
            trust: .manualAssertion,
            payload: .attentionResolution(item.id),
            observedOffset: 40,
            effectiveOffset: 40
        )
        let resolved = project(
            observations: [resolution],
            sourceStatuses: [unavailable],
            asOf: date(45)
        )
        #expect(resolved.attentionItems.allSatisfy { $0.id != item.id })

        // The freshness timer and launch hydration revalidate without the
        // underlying observations; a relaunch also round-trips the checkpoint.
        let engine = ProjectionEngine()
        let revalidated = engine.revalidate(resolved, asOf: date(60))
        #expect(revalidated.attentionItems.allSatisfy { $0.id != item.id })
        let relaunched = try JSONDecoder().decode(
            ProjectSnapshot.self,
            from: JSONEncoder().encode(resolved)
        )
        #expect(engine.revalidate(relaunched, asOf: date(60))
            .attentionItems.allSatisfy { $0.id != item.id })
        #expect(engine.retainLastKnown(resolved, replacingSourceStatuses: [], asOf: date(60))
            .attentionItems.allSatisfy { $0.id != item.id })

        // A newer occurrence still reopens after revalidation.
        let recurringFailure = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Still unavailable",
            health: .failed,
            coverage: .failed,
            observedAt: date(50)
        )
        let reopened = engine.retainLastKnown(
            resolved,
            replacingSourceStatuses: [recurringFailure],
            asOf: date(60)
        )
        #expect(reopened.attentionItems.contains { $0.id == item.id })
    }

    @Test("Source failure preserves known state and invalidates negative absence")
    func sourceFailurePreservesKnownState() {
        let active = observation(
            id: "active",
            payload: .activity(.active),
            observedOffset: 10,
            effectiveOffset: 10
        )
        let failedScanAbsence = observation(
            id: "absent",
            payload: .projectAbsent,
            observedOffset: 30,
            effectiveOffset: 30,
            scanContext: ScanContext(
                scanID: ScanID("failed-scan"),
                completedAt: date(30),
                coverage: .complete,
                isCurrent: true
            )
        )
        let failedSource = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Permission denied",
            health: .failed,
            coverage: .failed,
            observedAt: date(30),
            lastSuccessfulScanAt: date(10),
            currentScanID: ScanID("failed-scan")
        )

        let snapshot = project(
            observations: [active, failedScanAbsence],
            sourceStatuses: [failedSource]
        )

        #expect(snapshot.activity == .active)
        #expect(!snapshot.absenceConfirmed)
        #expect(snapshot.coverage == .failed)
        #expect(snapshot.isStale)
        #expect(snapshot.attentionItems.contains { $0.kind == .sourceUnavailable })
    }

    @Test("A partial refresh marks retained project evidence unavailable")
    func partialRefreshInvalidatesRetainedEvidence() throws {
        let absence = observation(
            id: "authoritative-absence",
            payload: .projectAbsent,
            observedOffset: 40,
            effectiveOffset: 40,
            scanContext: ScanContext(
                scanID: ScanID("scan"),
                completedAt: date(40),
                coverage: .complete,
                isCurrent: true
            )
        )
        let evidence = EvidenceItem(
            id: EvidenceID("git-evidence"),
            projectID: projectID,
            sourceID: sourceID,
            kind: .gitState,
            trust: .localObservation,
            summary: "Git abc, clean",
            revision: "abc",
            dirtyFingerprint: "clean",
            observedAt: date(40)
        )
        let original = project(
            observations: [absence],
            evidence: [evidence],
            sourceStatuses: [healthySource()],
            repositoryState: RepositoryState(
                revision: "abc",
                dirtyFingerprint: "clean",
                observedAt: date(40)
            )
        )
        #expect(original.absenceConfirmed)
        #expect(original.isEvidenceCurrent)

        let partialSource = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Latest repository read failed",
            health: .critical,
            coverage: .partial,
            observedAt: date(110),
            lastSuccessfulScanAt: date(40),
            currentScanID: ScanID("scan-partial")
        )
        let retained = engine.retainLastKnown(
            original,
            replacingSourceStatuses: [partialSource],
            asOf: date(110)
        )

        #expect(retained.activity == original.activity)
        #expect(!retained.absenceConfirmed)
        #expect(retained.coverage == .partial)
        #expect(retained.isStale)
        #expect(!retained.isEvidenceCurrent)
        #expect(
            try #require(retained.evidence.first).freshness
                == .sourceUnavailable
        )
        #expect(
            retained.attentionItems.contains {
                $0.kind == .sourceUnavailable && $0.priority == .p1
            }
        )
    }

    @Test("A failed refresh marks retained project coverage failed")
    func failedRefreshInvalidatesRetainedProject() throws {
        let evidence = EvidenceItem(
            id: EvidenceID("git-evidence"),
            projectID: projectID,
            sourceID: sourceID,
            kind: .gitState,
            trust: .localObservation,
            summary: "Git abc, clean",
            revision: "abc",
            dirtyFingerprint: "clean",
            observedAt: date(40)
        )
        let original = project(
            evidence: [evidence],
            sourceStatuses: [healthySource()],
            repositoryState: RepositoryState(
                revision: "abc",
                dirtyFingerprint: "clean",
                observedAt: date(40)
            )
        )
        let failedSource = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Approved-root scan failed",
            health: .failed,
            coverage: .failed,
            observedAt: date(110),
            lastSuccessfulScanAt: date(40),
            currentScanID: ScanID("scan-failed")
        )
        let retained = engine.retainLastKnown(
            original,
            replacingSourceStatuses: [failedSource],
            asOf: date(110)
        )

        #expect(retained.coverage == .failed)
        #expect(retained.isStale)
        #expect(!retained.absenceConfirmed)
        #expect(
            try #require(retained.evidence.first).freshness
                == .sourceUnavailable
        )
    }

    @Test("Only absence from the complete current successful scan is authoritative")
    func absenceRequiresCompleteCurrentScan() {
        let active = observation(
            id: "active",
            payload: .activity(.active),
            observedOffset: 10,
            effectiveOffset: 10
        )
        let absence = observation(
            id: "absent",
            payload: .projectAbsent,
            observedOffset: 30,
            effectiveOffset: 30,
            scanContext: ScanContext(
                scanID: ScanID("scan-2"),
                completedAt: date(30),
                coverage: .complete,
                isCurrent: true
            )
        )
        let staleStatus = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Older scan",
            health: .healthy,
            coverage: .complete,
            observedAt: date(30),
            lastSuccessfulScanAt: date(30),
            currentScanID: ScanID("scan-1")
        )
        let currentStatus = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Current",
            health: .healthy,
            coverage: .complete,
            observedAt: date(31),
            lastSuccessfulScanAt: date(30),
            currentScanID: ScanID("scan-2")
        )

        let staleSnapshot = project(
            observations: [active, absence],
            sourceStatuses: [staleStatus]
        )
        #expect(staleSnapshot.activity == .active)
        #expect(staleSnapshot.presence == .unknown)
        #expect(!staleSnapshot.absenceConfirmed)

        let currentSnapshot = project(
            observations: [active, absence],
            sourceStatuses: [currentStatus]
        )
        #expect(currentSnapshot.activity == .active)
        #expect(currentSnapshot.presence == .absent)
        #expect(currentSnapshot.absenceConfirmed)
    }

    @Test("An expired source invalidates evidence and authoritative absence")
    func sourceFreshnessDeadlineExpires() throws {
        let absence = observation(
            id: "absence-before-deadline",
            payload: .projectAbsent,
            observedOffset: 40,
            effectiveOffset: 40,
            scanContext: ScanContext(
                scanID: ScanID("scan"),
                completedAt: date(40),
                coverage: .complete,
                isCurrent: true
            )
        )
        let evidence = EvidenceItem(
            id: EvidenceID("freshness-bound-evidence"),
            projectID: projectID,
            sourceID: sourceID,
            kind: .gitState,
            trust: .localObservation,
            summary: "Git abc, clean",
            revision: "abc",
            dirtyFingerprint: "clean",
            observedAt: date(40)
        )
        let expiredSource = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Latest complete scan",
            health: .healthy,
            coverage: .complete,
            observedAt: date(40),
            lastSuccessfulScanAt: date(40),
            currentScanID: ScanID("scan"),
            freshUntil: date(90)
        )

        let snapshot = project(
            observations: [absence],
            evidence: [evidence],
            sourceStatuses: [expiredSource],
            repositoryState: RepositoryState(
                revision: "abc",
                dirtyFingerprint: "clean",
                observedAt: date(40)
            )
        )

        let source = try #require(snapshot.sourceStatuses.first)
        #expect(source.health == .stale)
        #expect(source.warnings.contains { $0.code == "freshness_expired" })
        #expect(snapshot.presence == .unknown)
        #expect(!snapshot.absenceConfirmed)
        #expect(snapshot.isStale)
        #expect(snapshot.coverage == .partial)
        #expect(
            try #require(snapshot.evidence.first).freshness
                == .sourceUnavailable
        )
        #expect(snapshot.attentionItems.contains { $0.kind == .sourceUnavailable })
        #expect(snapshot.attentionItems.contains { $0.kind == .staleEvidence })
    }

    @Test("Persisted snapshots can be revalidated after freshness expires")
    func revalidatesPersistedSnapshot() throws {
        let active = observation(
            id: "persisted-active",
            payload: .activity(.active),
            observedOffset: 10,
            effectiveOffset: 10
        )
        let absence = observation(
            id: "persisted-absence",
            payload: .projectAbsent,
            observedOffset: 40,
            effectiveOffset: 40,
            scanContext: ScanContext(
                scanID: ScanID("scan"),
                completedAt: date(40),
                coverage: .complete,
                isCurrent: true
            )
        )
        let evidence = EvidenceItem(
            id: EvidenceID("persisted-evidence"),
            projectID: projectID,
            sourceID: sourceID,
            kind: .gitState,
            trust: .localObservation,
            summary: "Git abc, clean",
            revision: "abc",
            dirtyFingerprint: "clean",
            observedAt: date(40)
        )
        let source = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Current",
            health: .healthy,
            coverage: .complete,
            observedAt: date(40),
            lastSuccessfulScanAt: date(40),
            currentScanID: ScanID("scan"),
            freshUntil: date(120)
        )
        let original = project(
            observations: [active, absence],
            evidence: [evidence],
            sourceStatuses: [source],
            repositoryState: RepositoryState(
                revision: "abc",
                dirtyFingerprint: "clean",
                observedAt: date(40)
            ),
            asOf: date(100)
        )
        #expect(original.presence == .absent)
        #expect(original.isEvidenceCurrent)
        #expect(!original.isStale)

        let revalidated = engine.revalidate(original, asOf: date(130))

        #expect(revalidated.asOf == date(130))
        #expect(revalidated.activity == .active)
        #expect(revalidated.presence == .unknown)
        #expect(!revalidated.absenceConfirmed)
        #expect(revalidated.isStale)
        #expect(
            try #require(revalidated.sourceStatuses.first).health == .stale
        )
        #expect(
            try #require(revalidated.evidence.first).freshness
                == .sourceUnavailable
        )
        #expect(
            revalidated.attentionItems.contains {
                $0.kind == .sourceUnavailable
            }
        )
    }

    @Test("Source status decoding defaults newly added freshness fields")
    func sourceStatusDecodesLegacyPayload() throws {
        let source = SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Legacy status",
            health: .healthy,
            coverage: .complete,
            observedAt: date(40),
            lastSuccessfulScanAt: date(40),
            currentScanID: ScanID("scan")
        )
        let encoded = try JSONEncoder().encode(source)
        var object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "freshUntil")
        object.removeValue(forKey: "warnings")
        let legacyPayload = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(
            SourceStatus.self,
            from: legacyPayload
        )

        #expect(decoded.freshUntil == nil)
        #expect(decoded.warnings.isEmpty)
        #expect(decoded.id == source.id)
        #expect(decoded.health == .healthy)
    }

    @Test("Legacy snapshots derive presence from confirmed absence")
    func projectSnapshotDecodesLegacyPresence() throws {
        let absence = observation(
            id: "legacy-absence",
            payload: .projectAbsent,
            observedOffset: 40,
            effectiveOffset: 40,
            scanContext: ScanContext(
                scanID: ScanID("scan"),
                completedAt: date(40),
                coverage: .complete,
                isCurrent: true
            )
        )
        let snapshot = project(
            observations: [absence],
            sourceStatuses: [healthySource()]
        )
        #expect(snapshot.presence == .absent)

        let encoded = try JSONEncoder().encode(snapshot)
        var object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "presence")
        let legacyPayload = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(
            ProjectSnapshot.self,
            from: legacyPayload
        )

        #expect(decoded.presence == .absent)
        #expect(decoded.absenceConfirmed)
    }

    @Test("Evidence requires the exact revision and dirty-state fingerprint")
    func evidenceFreshnessTracksRepositoryDrift() throws {
        let evidence = EvidenceItem(
            id: EvidenceID("tests"),
            projectID: projectID,
            sourceID: sourceID,
            kind: .test,
            trust: .localObservation,
            summary: "Unit tests passed",
            revision: "abc",
            dirtyFingerprint: "clean",
            observedAt: date(10)
        )
        let source = healthySource()

        let current = project(
            evidence: [evidence],
            sourceStatuses: [source],
            repositoryState: RepositoryState(
                revision: "abc",
                dirtyFingerprint: "clean",
                observedAt: date(40)
            )
        )
        #expect(try #require(current.evidence.first).freshness == .current)
        #expect(current.isEvidenceCurrent)

        let revisionDrift = project(
            evidence: [evidence],
            sourceStatuses: [source],
            repositoryState: RepositoryState(
                revision: "def",
                dirtyFingerprint: "clean",
                observedAt: date(40)
            )
        )
        #expect(
            try #require(revisionDrift.evidence.first).freshness == .staleRevision
        )

        let dirtyDrift = project(
            evidence: [evidence],
            sourceStatuses: [source],
            repositoryState: RepositoryState(
                revision: "abc",
                dirtyFingerprint: "dirty:1",
                observedAt: date(40)
            )
        )
        #expect(
            try #require(dirtyDrift.evidence.first).freshness
                == .staleDirtyFingerprint
        )
    }

    @Test("Superseding and retracting observations preserve an auditable result")
    func correctionsAreAppendOnly() {
        let original = observation(
            id: "original",
            payload: .activity(.active),
            observedOffset: 10,
            effectiveOffset: 10
        )
        let correction = observation(
            id: "correction",
            trust: .manualAssertion,
            payload: .activity(.paused),
            observedOffset: 20,
            effectiveOffset: 20,
            supersedes: original.id
        )
        let retraction = observation(
            id: "retraction",
            trust: .manualAssertion,
            payload: .clearNextAction,
            observedOffset: 30,
            effectiveOffset: 30,
            retracts: correction.id
        )

        let corrected = project(observations: [original, correction])
        #expect(corrected.activity == .paused)

        let retracted = project(observations: [original, correction, retraction])
        #expect(retracted.activity == .unknown)
    }

    @Test("Only the owner relaxes a gate: a later provider or receipt go, conditional, or unknown cannot clear a no-go")
    func untrustedSourcesCannotRelaxGates() {
        let securityNoGo = observation(
            id: "receipt-security-no-go",
            trust: .structuredArtifact,
            payload: .gate(status: .noGo, ownerControlled: false),
            observedOffset: 10,
            effectiveOffset: 10
        )
        for relaxed in [GateStatus.go, .conditional, .unknown] {
            for trust in [EvidenceTrust.providerClaim, .structuredArtifact, .localObservation] {
                let later = observation(
                    id: "later-\(relaxed.rawValue)-\(trust.rawValue)",
                    trust: trust,
                    payload: .gate(status: relaxed, ownerControlled: false),
                    observedOffset: 20,
                    effectiveOffset: 20
                )
                let snapshot = project(observations: [securityNoGo, later])
                #expect(snapshot.gateStatus == .noGo)
                #expect(snapshot.attentionItems.contains { $0.kind == .releaseNoGo })
            }
        }

        // Opening an owner decision over the no-go keeps the no-go visible.
        let ownerHoldClaim = observation(
            id: "provider-owner-hold",
            trust: .providerClaim,
            payload: .gate(status: .conditional, ownerControlled: true),
            observedOffset: 25,
            effectiveOffset: 25
        )
        let held = project(observations: [securityNoGo, ownerHoldClaim])
        #expect(held.gateStatus == .noGo)
        #expect(held.ownerGateOpen)

        // Untrusted sources can still add a no-go, and the owner can clear it.
        let providerNoGo = observation(
            id: "provider-no-go",
            trust: .providerClaim,
            payload: .gate(status: .noGo, ownerControlled: false),
            observedOffset: 5,
            effectiveOffset: 5
        )
        #expect(project(observations: [providerNoGo]).gateStatus == .noGo)
        let ownerGo = observation(
            id: "owner-go",
            trust: .manualAssertion,
            payload: .gate(status: .go, ownerControlled: true),
            observedOffset: 30,
            effectiveOffset: 30
        )
        #expect(project(observations: [securityNoGo, providerNoGo, ownerGo]).gateStatus == .go)
    }

    @Test("Every owner blocker decision outranks later claims, which may only raise a protected blocker")
    func ownerBlockerDecisionsAreSticky() {
        func blocker(_ id: String, _ kind: BlockerKind, _ trust: EvidenceTrust, _ at: TimeInterval) -> ProjectObservation {
            observation(id: id, trust: trust, payload: .blocker(kind), observedOffset: at, effectiveOffset: at)
        }
        #expect(project(observations: [
            blocker("owner", .technical, .manualAssertion, 10),
            blocker("claim", .none, .providerClaim, 20),
        ]).blocker == .technical)
        #expect(project(observations: [
            blocker("owner", .none, .manualAssertion, 10),
            blocker("claim", .technical, .structuredArtifact, 20),
        ]).blocker == .none)
        #expect(project(observations: [
            blocker("owner", .none, .manualAssertion, 10),
            blocker("claim", .security, .providerClaim, 20),
        ]).blocker == .security)
    }

    @Test("A correction needs authority: a provider cannot retract or supersede an owner observation")
    func correctionsNeedAuthority() {
        let ownerHold = observation(
            id: "owner-hold", trust: .manualAssertion,
            payload: .gate(status: .noGo, ownerControlled: false),
            observedOffset: 10, effectiveOffset: 10
        )
        let providerRetraction = observation(
            id: "provider-retraction", trust: .providerClaim,
            payload: .activity(.active), observedOffset: 20, effectiveOffset: 20,
            retracts: ObservationID("owner-hold")
        )
        let providerSupersession = observation(
            id: "provider-supersession", trust: .providerClaim,
            payload: .activity(.active), observedOffset: 21, effectiveOffset: 21,
            supersedes: ObservationID("owner-hold")
        )
        #expect(project(observations: [ownerHold, providerRetraction, providerSupersession]).gateStatus == .noGo)
    }

    @Test("A running session from an unusable source projects as stale")
    func sessionsFromUnusableSourcesAreStale() {
        let running = ProjectObservation(
            id: ObservationID("running"), projectID: projectID, sessionID: SessionID("session"),
            sourceID: sourceID, trust: .providerClaim, payload: .sessionLifecycle(.running),
            observedAt: date(10), effectiveAt: date(10)
        )
        let failed = SourceStatus(
            id: sourceID, name: "Git", detail: "Failed", health: .failed, coverage: .failed,
            observedAt: date(40), lastSuccessfulScanAt: date(5), currentScanID: ScanID("scan")
        )
        #expect(project(observations: [running], sourceStatuses: [healthySource()]).sessions.first?.lifecycle == .running)
        #expect(project(observations: [running], sourceStatuses: [failed]).sessions.first?.lifecycle == .stale)
    }

    private func project(
        observations: [ProjectObservation] = [],
        evidence: [EvidenceItem] = [],
        sourceStatuses: [SourceStatus] = [],
        repositoryState: RepositoryState? = nil,
        asOf: Date? = nil
    ) -> ProjectSnapshot {
        engine.project(
            ProjectionInput(
                projectID: projectID,
                displayName: "Project",
                observations: observations,
                evidence: evidence,
                sourceStatuses: sourceStatuses,
                repositoryState: repositoryState,
                asOf: asOf ?? date(100)
            )
        )
    }

    private func observation(
        id: String,
        trust: EvidenceTrust = .localObservation,
        payload: ObservationPayload,
        observedOffset: TimeInterval,
        effectiveOffset: TimeInterval,
        supersedes: ObservationID? = nil,
        retracts: ObservationID? = nil,
        scanContext: ScanContext? = nil
    ) -> ProjectObservation {
        ProjectObservation(
            id: ObservationID(id),
            projectID: projectID,
            sourceID: sourceID,
            trust: trust,
            payload: payload,
            observedAt: date(observedOffset),
            effectiveAt: date(effectiveOffset),
            supersedes: supersedes,
            retracts: retracts,
            scanContext: scanContext
        )
    }

    private func healthySource() -> SourceStatus {
        SourceStatus(
            id: sourceID,
            name: "Git",
            detail: "Current",
            health: .healthy,
            coverage: .complete,
            observedAt: date(40),
            lastSuccessfulScanAt: date(40),
            currentScanID: ScanID("scan")
        )
    }

    private func date(_ offset: TimeInterval) -> Date {
        start.addingTimeInterval(offset)
    }
}
