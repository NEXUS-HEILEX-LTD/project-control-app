import Foundation

public struct ProjectionInput: Hashable, Sendable {
    public let projectID: ProjectID
    public let displayName: String
    public let observations: [ProjectObservation]
    public let evidence: [EvidenceItem]
    public let sourceStatuses: [SourceStatus]
    public let repositoryState: RepositoryState?
    public let asOf: Date

    public init(
        projectID: ProjectID,
        displayName: String,
        observations: [ProjectObservation],
        evidence: [EvidenceItem],
        sourceStatuses: [SourceStatus],
        repositoryState: RepositoryState?,
        asOf: Date
    ) {
        self.projectID = projectID
        self.displayName = displayName
        self.observations = observations
        self.evidence = evidence
        self.sourceStatuses = sourceStatuses
        self.repositoryState = repositoryState
        self.asOf = asOf
    }
}

public struct ProjectionEngine: Sendable {
    public init() {}

    public func project(_ input: ProjectionInput) -> ProjectSnapshot {
        let sources = latestSourceStatuses(
            input.sourceStatuses,
            asOf: input.asOf
        )
        let observations = activeObservations(input.observations, for: input)

        let activity = projectActivity(from: observations)
        let presence = projectPresence(
            from: observations,
            sources: sources,
            asOf: input.asOf
        )
        let deliveryCandidates: [(ProjectObservation, DeliveryStage)] =
            observations.compactMap { observation in
                guard case let .deliveryStage(stage) = observation.payload else {
                    return nil
                }
                return (observation, stage)
            }
        let reportedDeliveryStage: DeliveryStage
        if let deliveryWinner = winner(deliveryCandidates) {
            reportedDeliveryStage = deliveryWinner.1
        } else {
            reportedDeliveryStage = .unknown
        }
        let gate = projectGate(from: observations)
        let blocker = projectBlocker(from: observations)
        // A failed or otherwise unusable source cannot vouch that its sessions
        // are still live (reconciliation invariant 4), here as in revalidation.
        let unusableSessionSources = Set(
            input.sourceStatuses.filter { !$0.health.isUsable }.map(\.id)
        )
        let sessions = projectSessions(from: observations).map { session in
            guard unusableSessionSources.contains(session.sourceID),
                  [.queued, .running, .needsInput].contains(session.lifecycle) else {
                return session
            }
            return SessionSnapshot(
                id: session.id, lifecycle: .stale,
                observedAt: session.observedAt, sourceID: session.sourceID
            )
        }
        let nextAction = projectNextAction(from: observations)
        let relationships = projectRelationships(
            from: observations,
            projectID: input.projectID
        )
        let projectedEvidence = projectEvidence(
            Self.currentEvidence(
                input.evidence.filter { $0.projectID == input.projectID }
            ),
            repositoryState: input.repositoryState,
            sourceStatuses: sources,
            asOf: input.asOf
        )
        let coverage = projectCoverage(from: sources)
        let isStale = projectIsStale(sources: sources, coverage: coverage)
        let deliveryStage: DeliveryStage =
            reportedDeliveryStage == .releaseReady && (gate.status != .go
                || isStale || projectedEvidence.isEmpty
                || !projectedEvidence.allSatisfy { $0.freshness.isCurrent })
            ? .releaseCandidate
            : reportedDeliveryStage
        let resolutions = Self.latestResolutions(in: observations)
        let attentionItems = makeAttentionItems(
            projectID: input.projectID,
            gate: gate,
            sources: sources,
            evidence: projectedEvidence,
            resolutions: resolutions,
            asOf: input.asOf
        )

        return ProjectSnapshot(
            id: input.projectID,
            displayName: input.displayName,
            asOf: input.asOf,
            activity: activity,
            reportedDeliveryStage: reportedDeliveryStage,
            deliveryStage: deliveryStage,
            gateStatus: gate.status,
            ownerGateOpen: gate.ownerGateOpen,
            blocker: blocker,
            sessions: sessions,
            evidence: projectedEvidence,
            sourceStatuses: sources,
            coverage: coverage,
            isStale: isStale,
            absenceConfirmed: presence == .absent,
            nextAction: nextAction,
            attentionItems: attentionItems,
            presence: presence,
            attentionResolutions: resolutions,
            gateObservedAt: gate.observedAt,
            gateSourceID: gate.sourceID,
            relationships: relationships
        )
    }

    /// Re-evaluates a persisted projection at a later point in time without
    /// promoting or inventing evidence.
    ///
    /// This allows startup hydration and a freshness-boundary timer to turn an
    /// otherwise healthy checkpoint stale even when no new scan has occurred.
    public func revalidate(
        _ snapshot: ProjectSnapshot,
        asOf: Date,
        freshness: FreshnessSettings? = nil
    ) -> ProjectSnapshot {
        revalidatedSnapshot(
            snapshot,
            sources: latestSourceStatuses(
                snapshot.sourceStatuses.map { source in
                    guard let freshness else { return source }
                    return source.withDefaultFreshness(seconds: source.id.rawValue == "local-git"
                        ? freshness.localGitSeconds : freshness.providerSeconds)
                },
                asOf: asOf
            ),
            asOf: asOf,
            forceStale: false
        )
    }

    public func revalidateSources(_ sources: [SourceStatus], asOf: Date) -> [SourceStatus] {
        latestSourceStatuses(sources, asOf: asOf)
    }

    /// Retains last-known project facts when a newer source read is not
    /// authoritative, while making the loss of freshness explicit.
    ///
    /// This is intentionally different from projecting a successful negative
    /// result: absence is not confirmed, active provider sessions become stale,
    /// and evidence from unavailable sources is no longer presented as current.
    public func retainLastKnown(
        _ snapshot: ProjectSnapshot,
        replacingSourceStatuses replacements: [SourceStatus],
        asOf: Date
    ) -> ProjectSnapshot {
        let replacementIDs = Set(replacements.map(\.id))
        let sources = latestSourceStatuses(
            snapshot.sourceStatuses.filter {
                !replacementIDs.contains($0.id)
            } + replacements,
            asOf: asOf
        )
        return revalidatedSnapshot(
            snapshot,
            sources: sources,
            asOf: asOf,
            forceStale: true
        )
    }
}

private extension ProjectionEngine {
    struct GateProjection {
        var status: GateStatus = .unknown
        var ownerGateOpen = false
        var manuallyProtected = false
        var sourceID: SourceID?
        var observedAt: Date?
    }

    func latestSourceStatuses(
        _ statuses: [SourceStatus],
        asOf: Date
    ) -> [SourceStatus] {
        var latest: [SourceID: SourceStatus] = [:]

        for status in statuses {
            guard let existing = latest[status.id] else {
                latest[status.id] = status
                continue
            }

            if status.observedAt > existing.observedAt
                || (status.observedAt == existing.observedAt
                    && sourceStatusTieBreaker(status) > sourceStatusTieBreaker(existing))
            {
                latest[status.id] = status
            }
        }

        return latest.values
            .map { effectiveSourceStatus($0, asOf: asOf) }
            .sorted { $0.id < $1.id }
    }

    func sourceStatusTieBreaker(_ status: SourceStatus) -> String {
        [
            status.health.rawValue,
            status.coverage.rawValue,
            status.currentScanID?.rawValue ?? "",
            status.freshUntil.map {
                String($0.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
            } ?? "",
            status.warnings
                .map { "\($0.code):\($0.detail)" }
                .sorted()
                .joined(separator: "|"),
        ].joined(separator: "|")
    }

    func effectiveSourceStatus(
        _ status: SourceStatus,
        asOf: Date
    ) -> SourceStatus {
        guard
            status.health == .healthy,
            let freshUntil = status.freshUntil,
            freshUntil <= asOf
        else {
            return status
        }

        var warnings = status.warnings
        if !warnings.contains(where: { $0.code == "freshness_expired" }) {
            warnings.append(
                SourceWarning(
                    code: "freshness_expired",
                    detail: "No successful refresh occurred before the source freshness deadline."
                )
            )
        }

        return SourceStatus(
            id: status.id,
            name: status.name,
            detail: status.detail,
            health: .stale,
            coverage: status.coverage,
            observedAt: status.observedAt,
            lastSuccessfulScanAt: status.lastSuccessfulScanAt,
            currentScanID: status.currentScanID,
            freshUntil: status.freshUntil,
            warnings: warnings
        )
    }

    func revalidatedSnapshot(
        _ snapshot: ProjectSnapshot,
        sources: [SourceStatus],
        asOf: Date,
        forceStale: Bool
    ) -> ProjectSnapshot {
        let unavailableSourceIDs = Set(
            sources.filter { !$0.health.isUsable }.map(\.id)
        )
        // Checkpoints written before evidence selection may still carry
        // superseded or duplicated items; keep only the current ones.
        let currentIDs = Set(Self.currentEvidence(snapshot.evidence.map(\.item)).map(\.id))
        var emittedIDs = Set<EvidenceID>()
        let evidence = snapshot.evidence.filter {
            currentIDs.contains($0.item.id) && emittedIDs.insert($0.item.id).inserted
        }.map { projected in
            let freshness: EvidenceFreshness
            if projected.item.expiresAt.map({ $0 <= asOf }) ?? false {
                freshness = .expired
            } else if projected.freshness == .expired {
                freshness = .expired
            } else if unavailableSourceIDs.contains(projected.item.sourceID) {
                freshness = .sourceUnavailable
            } else {
                // Revalidation can revoke freshness, but it cannot prove that
                // previously stale evidence has become current again.
                freshness = projected.freshness
            }
            return ProjectedEvidence(item: projected.item, freshness: freshness)
        }
        let sessions = snapshot.sessions.map { session in
            guard unavailableSourceIDs.contains(session.sourceID) else {
                return session
            }

            switch session.lifecycle {
            case .queued, .running, .needsInput:
                return SessionSnapshot(
                    id: session.id,
                    lifecycle: .stale,
                    observedAt: session.observedAt,
                    sourceID: session.sourceID
                )
            case .unknown, .succeeded, .failed, .cancelled, .stale:
                return session
            }
        }
        let coverage = projectCoverage(from: sources)
        let isStale = forceStale
            || snapshot.isStale
            || projectIsStale(sources: sources, coverage: coverage)
        let presence: PresenceState =
            snapshot.presence == .absent && isStale
            ? .unknown
            : snapshot.presence

        var gate = GateProjection()
        gate.status = snapshot.gateStatus
        gate.ownerGateOpen = snapshot.ownerGateOpen
        let priorGateAttention = snapshot.attentionItems.first {
            $0.kind == .ownerDecision || $0.kind == .releaseNoGo
        }
        // Prefer the provenance recorded at projection time: once a gate item
        // is resolved it is no longer in `attentionItems` to recover it from.
        gate.sourceID = snapshot.gateSourceID ?? priorGateAttention?.sourceIDs.first
        gate.observedAt = snapshot.gateObservedAt ?? priorGateAttention?.observedAt
        let attentionItems = makeAttentionItems(
            projectID: snapshot.id,
            gate: gate,
            sources: sources,
            evidence: evidence,
            resolutions: snapshot.attentionResolutions,
            asOf: asOf
        )

        return ProjectSnapshot(
            id: snapshot.id,
            displayName: snapshot.displayName,
            asOf: asOf,
            activity: snapshot.activity,
            reportedDeliveryStage: snapshot.reportedDeliveryStage,
            deliveryStage: snapshot.deliveryStage == .releaseReady
                && (snapshot.gateStatus != .go || isStale || evidence.isEmpty
                    || !evidence.allSatisfy { $0.freshness.isCurrent })
                ? .releaseCandidate : snapshot.deliveryStage,
            gateStatus: snapshot.gateStatus,
            ownerGateOpen: snapshot.ownerGateOpen,
            blocker: snapshot.blocker,
            sessions: sessions,
            evidence: evidence,
            sourceStatuses: sources,
            coverage: coverage,
            isStale: isStale,
            absenceConfirmed: presence == .absent,
            nextAction: snapshot.nextAction,
            attentionItems: attentionItems,
            presence: presence,
            attentionResolutions: snapshot.attentionResolutions,
            gateObservedAt: gate.observedAt,
            gateSourceID: gate.sourceID,
            relationships: snapshot.relationships
        )
    }

    func activeObservations(
        _ observations: [ProjectObservation],
        for input: ProjectionInput
    ) -> [ProjectObservation] {
        let eligible = observations
            .filter { observation in
                observation.projectID == input.projectID
                    && observation.observedAt <= input.asOf
                    && observation.effectiveAt <= input.asOf
                    && (observation.expiresAt.map { $0 > input.asOf } ?? true)
            }
            .sorted(by: observationIsEarlier)

        var active: [ObservationID: ProjectObservation] = [:]
        var deactivated: Set<ObservationID> = []
        let eligibleByID = Dictionary(
            eligible.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // A correction needs authority over what it corrects: the owner may
        // correct anything; any other source only its own observations, at no
        // lower trust. A provider can therefore never retract an owner decision.
        func mayCorrect(_ correction: ProjectObservation, _ targetID: ObservationID) -> Bool {
            guard let target = eligibleByID[targetID] else { return true }
            if correction.trust == .manualAssertion { return true }
            return correction.sourceID == target.sourceID
                && trustPrecedence(correction.trust) >= trustPrecedence(target.trust)
        }

        for observation in eligible {
            if let target = observation.retracts, mayCorrect(observation, target) {
                deactivated.insert(target)
                active.removeValue(forKey: target)
            }
            if let target = observation.supersedes, mayCorrect(observation, target) {
                deactivated.insert(target)
                active.removeValue(forKey: target)
            }

            if !deactivated.contains(observation.id) {
                active[observation.id] = observation
            }
        }

        return active.values.sorted(by: observationIsEarlier)
    }

    func observationIsEarlier(_ lhs: ProjectObservation, _ rhs: ProjectObservation) -> Bool {
        if lhs.effectiveAt != rhs.effectiveAt {
            return lhs.effectiveAt < rhs.effectiveAt
        }
        if trustPrecedence(lhs.trust) != trustPrecedence(rhs.trust) {
            return trustPrecedence(lhs.trust) < trustPrecedence(rhs.trust)
        }
        if lhs.observedAt != rhs.observedAt {
            return lhs.observedAt < rhs.observedAt
        }
        if lhs.sourceID != rhs.sourceID {
            return lhs.sourceID < rhs.sourceID
        }
        return lhs.id < rhs.id
    }

    func trustPrecedence(_ trust: EvidenceTrust) -> Int {
        switch trust {
        case .providerClaim:
            1
        case .structuredArtifact:
            2
        case .localObservation:
            3
        case .manualAssertion:
            4
        }
    }

    func winner<Value>(
        _ candidates: [(ProjectObservation, Value)]
    ) -> (ProjectObservation, Value)? {
        candidates.max { lhs, rhs in
            observationIsEarlier(lhs.0, rhs.0)
        }
    }

    func projectActivity(from observations: [ProjectObservation]) -> ActivityState {
        let candidates: [(ProjectObservation, ActivityState)] = observations.compactMap {
            observation in
            guard case let .activity(state) = observation.payload else {
                return nil
            }
            return (observation, state)
        }

        return winner(candidates)?.1 ?? .unknown
    }

    func projectPresence(
        from observations: [ProjectObservation],
        sources: [SourceStatus],
        asOf: Date
    ) -> PresenceState {
        let sourceByID = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        let candidates: [(ProjectObservation, PresenceState)] = observations.compactMap {
            observation in
            switch observation.payload {
            case .projectPresent:
                return (observation, .present)
            case .projectAbsent:
                guard absenceIsAuthoritative(
                    observation,
                    sourceStatus: sourceByID[observation.sourceID],
                    asOf: asOf
                ) else {
                    return nil
                }
                return (observation, .absent)
            default:
                return nil
            }
        }

        return winner(candidates)?.1 ?? .unknown
    }

    func absenceIsAuthoritative(
        _ observation: ProjectObservation,
        sourceStatus: SourceStatus?,
        asOf: Date
    ) -> Bool {
        guard
            let scan = observation.scanContext,
            scan.isCurrent,
            scan.coverage == .complete,
            scan.completedAt <= asOf,
            let sourceStatus,
            sourceStatus.health == .healthy,
            sourceStatus.coverage == .complete,
            sourceStatus.currentScanID == scan.scanID,
            sourceStatus.lastSuccessfulScanAt.map({ $0 >= scan.completedAt }) ?? false
        else {
            return false
        }

        return true
    }

    func projectGate(from observations: [ProjectObservation]) -> GateProjection {
        var projection = GateProjection()

        for observation in observations {
            guard case let .gate(status, ownerControlled) = observation.payload else {
                continue
            }

            if observation.trust != .manualAssertion {
                // Only the owner relaxes a gate. The projection keeps a single,
                // unscoped gate, so a non-manual "go", or a non-owner
                // "conditional" or "unknown" (from any provider, receipt, or
                // local source, including claims stored before this rule),
                // could otherwise erase a security, external, or release no-go
                // that another source recorded. Untrusted sources may only
                // tighten a gate: record a no-go, or open an owner decision.
                if status == .go || (!ownerControlled && status != .noGo) {
                    continue
                }
                if projection.ownerGateOpen || projection.manuallyProtected {
                    continue
                }
                if projection.status == .noGo && status != .noGo {
                    // Opening an owner decision over an existing no-go keeps
                    // the no-go visible instead of downgrading it.
                    projection.ownerGateOpen = true
                    projection.sourceID = observation.sourceID
                    projection.observedAt = observation.observedAt
                    continue
                }
            }

            projection.status = status
            projection.ownerGateOpen = ownerControlled && status != .go
            projection.manuallyProtected = observation.trust == .manualAssertion
                && status != .go
            projection.sourceID = observation.sourceID
            projection.observedAt = observation.observedAt
        }

        return projection
    }

    func projectBlocker(from observations: [ProjectObservation]) -> BlockerKind {
        let protectedKinds: Set<BlockerKind> = [.owner, .security, .external, .release]
        var blocker: BlockerKind = .unknown
        var ownerDecided = false

        for observation in observations {
            guard case let .blocker(candidate) = observation.payload else {
                continue
            }

            if observation.trust == .manualAssertion {
                blocker = candidate
                ownerDecided = true
                continue
            }
            // After an owner decision of any kind, a claim may only raise a
            // protected blocker (new owner, security, external, or release
            // information), never replace the owner's choice otherwise.
            if ownerDecided && !protectedKinds.contains(candidate) {
                continue
            }
            if protectedKinds.contains(blocker) && candidate != blocker {
                continue
            }
            blocker = candidate
        }

        return blocker
    }

    /// Projects typed links to other projects. Per kind and target, an owner
    /// (manual) assertion outranks every other source regardless of time, so
    /// an automatic proposal cannot override the owner; otherwise the latest
    /// assertion wins. Self-links are ignored.
    func projectRelationships(
        from observations: [ProjectObservation],
        projectID: ProjectID
    ) -> [ProjectRelationship] {
        struct Key: Hashable {
            let kind: ProjectRelationshipKind
            let target: ProjectID
        }
        var manual: [Key: (ProjectObservation, ProjectRelationshipAssertion)] = [:]
        var other: [Key: (ProjectObservation, ProjectRelationshipAssertion)] = [:]
        // `observations` is ordered earliest first, so later entries win.
        for observation in observations {
            guard case let .relationship(assertion) = observation.payload,
                  assertion.targetProjectID != projectID else {
                continue
            }
            let key = Key(kind: assertion.kind, target: assertion.targetProjectID)
            if observation.trust == .manualAssertion {
                manual[key] = (observation, assertion)
            } else {
                other[key] = (observation, assertion)
            }
        }

        let kindOrder = Dictionary(
            uniqueKeysWithValues: ProjectRelationshipKind.allCases.enumerated().map { ($1, $0) }
        )
        return Set(manual.keys).union(other.keys)
            .compactMap { key -> ProjectRelationship? in
                guard let (observation, assertion) = manual[key] ?? other[key],
                      assertion.holds else {
                    return nil
                }
                return ProjectRelationship(
                    kind: assertion.kind,
                    targetProjectID: assertion.targetProjectID,
                    trust: observation.trust,
                    sourceID: observation.sourceID,
                    observedAt: observation.observedAt
                )
            }
            .sorted {
                if $0.kind != $1.kind {
                    return kindOrder[$0.kind, default: 0] < kindOrder[$1.kind, default: 0]
                }
                return $0.targetProjectID < $1.targetProjectID
            }
    }

    func projectSessions(from observations: [ProjectObservation]) -> [SessionSnapshot] {
        var candidates: [SessionID: (ProjectObservation, SessionLifecycle)] = [:]

        for observation in observations {
            guard
                let sessionID = observation.sessionID,
                case let .sessionLifecycle(lifecycle) = observation.payload
            else {
                continue
            }

            if let existing = candidates[sessionID],
                !observationIsEarlier(existing.0, observation)
            {
                continue
            }
            candidates[sessionID] = (observation, lifecycle)
        }

        return candidates.map { sessionID, candidate in
            SessionSnapshot(
                id: sessionID,
                lifecycle: candidate.1,
                observedAt: candidate.0.observedAt,
                sourceID: candidate.0.sourceID
            )
        }
        .sorted { $0.id < $1.id }
    }

    func projectNextAction(from observations: [ProjectObservation]) -> String? {
        let candidate: (ProjectObservation, String?)? = observations.compactMap {
            observation -> (ProjectObservation, String?)? in
            switch observation.payload {
            case let .nextAction(value):
                return (observation, value)
            case .clearNextAction:
                return (observation, nil)
            default:
                return nil
            }
        }
        .max { lhs, rhs in
            observationIsEarlier(lhs.0, rhs.0)
        }

        return candidate?.1
    }

    func projectEvidence(
        _ evidence: [EvidenceItem],
        repositoryState: RepositoryState?,
        sourceStatuses: [SourceStatus],
        asOf: Date
    ) -> [ProjectedEvidence] {
        let sourceByID = Dictionary(
            uniqueKeysWithValues: sourceStatuses.map { ($0.id, $0) }
        )

        return evidence.map { item in
            ProjectedEvidence(
                item: item,
                freshness: evidenceFreshness(
                    item,
                    repositoryState: repositoryState,
                    sourceStatus: sourceByID[item.sourceID],
                    asOf: asOf
                )
            )
        }
        .sorted {
            if $0.item.observedAt != $1.item.observedAt {
                return $0.item.observedAt > $1.item.observedAt
            }
            return $0.id < $1.id
        }
    }

    func evidenceFreshness(
        _ evidence: EvidenceItem,
        repositoryState: RepositoryState?,
        sourceStatus: SourceStatus?,
        asOf: Date
    ) -> EvidenceFreshness {
        if evidence.expiresAt.map({ $0 <= asOf }) ?? false {
            return .expired
        }

        guard let repositoryState else {
            return .sourceUnavailable
        }

        let revisionChanged = evidence.revision != repositoryState.revision
        let dirtyStateChanged =
            evidence.dirtyFingerprint != repositoryState.dirtyFingerprint

        switch (revisionChanged, dirtyStateChanged) {
        case (true, true):
            return .staleRevisionAndDirtyFingerprint
        case (true, false):
            return .staleRevision
        case (false, true):
            return .staleDirtyFingerprint
        case (false, false):
            break
        }

        if let sourceStatus, !sourceStatus.health.isUsable {
            return .sourceUnavailable
        }

        return .current
    }

    func projectCoverage(from sources: [SourceStatus]) -> CoverageStatus {
        guard !sources.isEmpty else {
            return .notScanned
        }

        if sources.allSatisfy({
            $0.health == .unsupported || $0.coverage == .unsupported
        }) {
            return .unsupported
        }

        if sources.allSatisfy({
            $0.health == .healthy && $0.coverage == .complete
        }) {
            return .complete
        }

        if sources.allSatisfy({ $0.coverage == .failed }) {
            return .failed
        }

        // Mixed source outcomes remain partial. Previously observed state is
        // retained separately and never interpreted as a successful absence.
        return .partial
    }

    func projectIsStale(
        sources: [SourceStatus],
        coverage: CoverageStatus
    ) -> Bool {
        if coverage == .notScanned || coverage == .partial || coverage == .failed {
            return true
        }

        return sources.contains {
            $0.health == .stale
                || $0.health == .critical
                || $0.health == .failed
                || $0.health == .unknown
        }
    }

    func makeAttentionItems(
        projectID: ProjectID,
        gate: GateProjection,
        sources: [SourceStatus],
        evidence: [ProjectedEvidence],
        resolutions latestResolutionByItem: [AttentionItemID: Date],
        asOf: Date
    ) -> [AttentionItem] {
        var items: [AttentionItem] = []

        if gate.ownerGateOpen {
            items.append(
                AttentionItem(
                    id: attentionID(projectID, rule: "owner-gate"),
                    projectID: projectID,
                    priority: .p1,
                    kind: .ownerDecision,
                    title: "Owner decision required",
                    explanation: "An owner-controlled gate remains open and cannot be cleared automatically.",
                    ruleID: "owner-gate",
                    observedAt: gate.observedAt ?? asOf,
                    sourceIDs: gate.sourceID.map { [$0] } ?? []
                )
            )
        }

        if gate.status == .noGo {
            items.append(
                AttentionItem(
                    id: attentionID(projectID, rule: "release-no-go"),
                    projectID: projectID,
                    priority: .p1,
                    kind: .releaseNoGo,
                    title: "Release gate is no-go",
                    explanation: "Release-ready presentation is suppressed until a newer authoritative gate decision is recorded.",
                    ruleID: "release-no-go",
                    observedAt: gate.observedAt ?? asOf,
                    sourceIDs: gate.sourceID.map { [$0] } ?? []
                )
            )
        }

        for source in sources where !source.health.isUsable {
            let priority: AttentionPriority =
                source.health == .critical || source.health == .failed ? .p1 : .p2
            items.append(
                AttentionItem(
                    id: attentionID(
                        projectID,
                        rule: "source-unavailable",
                        suffix: source.id.rawValue
                    ),
                    projectID: projectID,
                    priority: priority,
                    kind: .sourceUnavailable,
                    title: "Source needs attention",
                    explanation: "\(source.name) is \(source.health.rawValue); last known project state was preserved.",
                    ruleID: "source-unavailable",
                    observedAt: source.observedAt,
                    sourceIDs: [source.id]
                )
            )
        }

        for projected in evidence where !projected.freshness.isCurrent {
            items.append(
                AttentionItem(
                    id: attentionID(
                        projectID,
                        rule: "stale-evidence",
                        suffix: projected.id.rawValue
                    ),
                    projectID: projectID,
                    priority: .p2,
                    kind: .staleEvidence,
                    title: "Evidence is no longer current",
                    explanation: "\(projected.item.summary) is \(projected.freshness.rawValue).",
                    ruleID: "stale-evidence",
                    observedAt: projected.item.observedAt,
                    sourceIDs: [projected.item.sourceID],
                    evidenceIDs: [projected.id]
                )
            )
        }

        return items.filter { item in
            guard let resolvedAt = latestResolutionByItem[item.id] else {
                return true
            }
            return item.observedAt > resolvedAt
        }
        .sorted {
            if $0.priority != $1.priority {
                return $0.priority < $1.priority
            }
            if $0.observedAt != $1.observedAt {
                return $0.observedAt > $1.observedAt
            }
            return $0.id < $1.id
        }
    }

    /// Latest manual resolution time per attention item.
    static func latestResolutions(
        in observations: [ProjectObservation]
    ) -> [AttentionItemID: Date] {
        observations.reduce(into: [AttentionItemID: Date]()) { result, observation in
            guard observation.trust == .manualAssertion,
                  case let .attentionResolution(itemID) = observation.payload
            else {
                return
            }
            result[itemID] = max(
                result[itemID] ?? .distantPast,
                observation.effectiveAt
            )
        }
    }

    /// Evidence is append-only, so a project's history holds every item ever
    /// recorded (Local Git adds one per workspace per scan). An item is
    /// superseded, not stale, once the same source has recorded newer
    /// evidence of the same kind, so only the newest observation time per
    /// source and kind is projected (ties are kept, e.g. several workspaces in
    /// one scan). The same ID is projected once.
    static func currentEvidence(_ evidence: [EvidenceItem]) -> [EvidenceItem] {
        struct Key: Hashable {
            let sourceID: SourceID
            let kind: EvidenceKind
        }
        var seen = Set<EvidenceID>()
        let unique = evidence.filter { seen.insert($0.id).inserted }
        var newest: [Key: Date] = [:]
        for item in unique {
            let key = Key(sourceID: item.sourceID, kind: item.kind)
            if let current = newest[key], current >= item.observedAt { continue }
            newest[key] = item.observedAt
        }
        return unique.filter {
            newest[Key(sourceID: $0.sourceID, kind: $0.kind)] == $0.observedAt
        }
    }

    func attentionID(
        _ projectID: ProjectID,
        rule: String,
        suffix: String? = nil
    ) -> AttentionItemID {
        AttentionItemID(
            [projectID.rawValue, rule, suffix]
                .compactMap { $0 }
                .joined(separator: ":")
        )
    }
}
