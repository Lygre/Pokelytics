import Foundation

extension CompletionReport {
    /// Only expand provider dictionaries for a row the player opens. Both
    /// steps and the final comparison use the evidence tier of the same draft.
    public func preview(_ pair: CompletionPair) throws -> CompletionPreview {
        guard pair.requestID == requestID, contains(pair) else { throw RecommendationFailure.stale }
        return try expand(pair, first: pair.fifth?.source, second: pair.sixth.source,
                          comparison: comparison, catalog: catalog)
    }

    /// Resolve only the chosen records on the write path. Never enumerate all
    /// completions again on the main actor. The caller checks the live saved
    /// pool and anchor before supplying the active request.
    @discardableResult
    public func apply(_ pair: CompletionPair, currentRequest current: CompletionRequest, team: inout Team,
                      catalog: Catalog, firstOnly: Bool = false) throws -> UUID {
        guard current.id == requestID, team == current.team, current.savedTeams == request.savedTeams,
              current.constraints == request.constraints, current.profileVersion == request.profileVersion,
              current.anchor == request.anchor, current.anchor?.matches(team, catalog: catalog) != false,
              team.catalogRevision == catalog.revision, !firstOnly || pair.fifth != nil else {
            throw RecommendationFailure.stale
        }
        let original = try preview(pair)
        let options = current.constraints
        func resolve(_ selected: CompletionBuild, slot: CompletionSlot) throws -> CompiledCandidate {
            let record = selected.source.record
            let isSaved = record.id.hasPrefix("saved/")
            let liveRecord: CatalogSet?
            if isSaved {
                // Recheck the selected member and its catalog proof only.
                // Do not rebuild a large saved collection on the main actor.
                let parts = record.id.split(separator: "/")
                guard parts.count == 3,
                      let saved = current.savedTeams.first(where: { $0.id.uuidString == parts[1] }),
                      let member = saved.members.first(where: { $0.id.uuidString == parts[2] }),
                      let proof = catalog.sets.first(where: { $0.id == selected.candidate.key && $0.validated })
                else { throw RecommendationFailure.noLongerEligible }
                liveRecord = RecommendationEngine.savedCandidate(member, team: saved, catalog: catalog,
                    proven: [RecommendationEngine.validationKey(proof.set, catalog: catalog)])
            } else {
                liveRecord = catalog.sets.first { $0.id == record.id }
            }
            guard options.scope == .all || options.scope == (isSaved ? .saved : .catalog),
                  let value = liveRecord, value == record, value.validated,
                  !options.excludedSets.contains(record.id) else { throw RecommendationFailure.noLongerEligible }
            let build = CompiledCandidate(value, catalog: catalog)
            guard build.features.missing.isEmpty, slot.accepts(build),
                  !options.excludedSpecies.contains(where: { catalog.resolve($0) == build.speciesID }) else {
                throw RecommendationFailure.noLongerEligible
            }
            return build
        }
        let first = try pair.fifth.map { try resolve($0, slot: options.fifth) }
        let second = try resolve(pair.sixth, slot: options.sixth)
        let live = RecommendationEngine.Comparison(current.seed, catalog: catalog)
        guard live.readiness == readiness, live.baseline == baseline,
              try expand(pair, first: first, second: second, comparison: live, catalog: catalog) == original else {
            throw RecommendationFailure.noLongerEligible
        }
        var proposed = team
        if let first { proposed.members.append(Member(id: current.fifthID, set: first.record.set)) }
        if !firstOnly { proposed.members.append(Member(id: current.sixthID, set: second.record.set)) }
        proposed.editRevision += 1
        team = proposed
        return firstOnly ? current.fifthID : current.sixthID
    }

    private func contains(_ pair: CompletionPair) -> Bool {
        let last = pair.sixth.candidate
        guard availableSources[pair.second.id] === last, request.constraints.sixth.accepts(pair.sixth.source) else { return false }
        guard let first = pair.fifth else {
            return request.team.members.count == 5 && ranked.contains { $0.sixth.candidate === last }
        }
        guard request.constraints.fifth.accepts(first.source), let rows = partnerRows[first.candidate.key] else { return false }
        return rows.contains { index in
            let row = ranked[index]
            if row.fifth?.candidate === first.candidate && row.sixth.candidate === last { return true }
            return row.reversible && row.fifth?.candidate === last && row.sixth.candidate === first.candidate
        }
    }

    private func expand(_ pair: CompletionPair, first: CompiledCandidate?, second: CompiledCandidate,
                        comparison: RecommendationEngine.Comparison, catalog: Catalog) throws -> CompletionPreview {
        var proposed = request.team
        var roster = comparison.roster
        var incoming: Set<UUID> = [request.sixthID]
        if let first {
            proposed.members.append(Member(id: request.fifthID, set: first.record.set))
            roster.append((request.fifthID, first.features))
            incoming.insert(request.fifthID)
        }
        let middle = first == nil ? baseline : TeamAnalyzer.analyze(roster)
        proposed.members.append(Member(id: request.sixthID, set: second.record.set))
        roster.append((request.sixthID, second.features))
        guard proposed.members.count == 6 else { throw RecommendationFailure.noLongerEligible }
        for issue in TeamValidator.issues(proposed, catalog: catalog) where issue.severity != .warning {
            guard readiness.permits(issue, incomingIDs: incoming) else { throw RecommendationFailure.noLongerEligible }
        }

        let after = TeamAnalyzer.analyze(roster)
        let providers = Dictionary(uniqueKeysWithValues: moveIDs.map { move in
            (move, Set(proposed.members.compactMap { member in
                member.set.moves.contains(where: { catalog.resolve($0) == move }) ? member.id : nil
            }))
        })
        let options = request.constraints
        let matchups = try RequiredMatchups(options.requiredMatchupTests, team: request.team, catalog: catalog)
        guard matchups.passes(proposed.members.map(\.set)),
              moveIDs == options.moves.map(catalog.resolve), providers.values.allSatisfy({ !$0.isEmpty }),
              !options.differentProviders || Set(providers.values.joined()).count > 1,
              options.requiredRoles.allSatisfy({ after.roles[$0]?.isEmpty == false }),
              options.keepCoverage.allSatisfy({ (after.offense[$0]?.count ?? 0) > 0 }) else {
            throw RecommendationFailure.noLongerEligible
        }
        func score(_ from: TeamSnapshot, _ to: TeamSnapshot) -> ScoreBreakdown {
            TeamScorer.compare(before: from, after: to, profile: options.profile, evidence: readiness.evidence)
        }
        let total = score(baseline, after)
        guard total.quarterPoints == pair.quarterPoints else { throw RecommendationFailure.noLongerEligible }
        return CompletionPreview(before: baseline, intermediate: middle, after: after,
                                 firstScore: first == nil ? nil : score(baseline, middle),
                                 secondScore: first == nil ? total : score(middle, after),
                                 score: total, moveProviders: providers)
    }
}
