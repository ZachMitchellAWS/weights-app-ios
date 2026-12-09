import Foundation
import SwiftData

enum SeedService {

    // MARK: - Default Exercises (upsert-based seeding)

    /// Upserts all built-in exercises: updates existing ones (preserving notes), inserts missing ones.
    ///
    /// **Returns everything the backend has not seen** — rows newly inserted, AND rows whose
    /// template-derived fields had drifted from the current `builtInTemplates`. Both need the
    /// same push; see the drift note inline for why returning only insertions silently reverted
    /// every rename and icon change.
    @MainActor
    static func seedExercises(context: ModelContext) -> [Exercise] {
        let existing = (try? context.fetch(FetchDescriptor<Exercise>())) ?? []
        let existingById = Dictionary(uniqueKeysWithValues: existing.compactMap { e -> (UUID, Exercise)? in
            (e.id, e)
        })

        var inserted: [Exercise] = []
        var updated: [Exercise] = []

        for def in Exercise.builtInTemplates {
            if let ex = existingById[def.id] {
                // DRIFT IS DETECTED, NOT JUST CORRECTED.
                //
                // Rewriting these locally was never the hard part — this function has always
                // done that. The gap was that nothing told the sync layer, so a built-in that
                // was RENAMED or RE-ICONED in a release reached the local store and stopped
                // there, and the next `importExercisesFromBackend` — which assigns name, icon,
                // loadType and movementType straight from the DTO — put the old value back.
                // The template change was reverted by the very next fetch, silently.
                //
                // That is not hypothetical: four built-ins have been renamed and three
                // re-iconed in this file's history. They are harmless only because every one
                // of them predates the first production signup. The next one would not be, and
                // "Barbell Rows" is matched BY NAME by both the insights and sessions services
                // (`CORE_EXERCISES`), so a stale name there silently drops a strength-tier lift
                // out of session generation.
                //
                // Comparing before assigning keeps this cheap: a launch where nothing moved
                // returns an empty list rather than queueing 132 redundant upserts.
                let drifted = ex.name != def.name
                    || ex.loadType != def.loadType.rawValue
                    || ex.movementType != def.movementType.rawValue
                    || ex.icon != def.icon
                    || ex.isCustom

                ex.name = def.name
                ex.loadType = def.loadType.rawValue
                ex.movementType = def.movementType.rawValue
                ex.icon = def.icon
                ex.isCustom = false

                if drifted { updated.append(ex) }
            } else {
                let exercise = Exercise(
                    id: def.id,
                    name: def.name,
                    isCustom: false,
                    loadType: def.loadType,
                    movementType: def.movementType,
                    icon: def.icon
                )
                context.insert(exercise)
                inserted.append(exercise)
            }
        }

        try? context.save()

        // SYNCING IS THE CALLER'S JOB, not this function's.
        //
        // It used to fire `syncExercise` for each insertion itself, from a detached Task. That
        // was fine while this only ran from a debug button and is not now it runs at launch:
        // seeding happens BEFORE any fetch, so on a device that has never synced — a reinstall,
        // a second phone — it would push the full template set over the account's real rows,
        // wiping notes and weight increments before the import could arrive.
        //
        // `SyncService.queueExerciseUpserts` makes that decision instead, and refuses until the
        // initial sync has completed. Matches `seedGroups`, which has always left it to its
        // caller.
        return inserted + updated
    }


    // MARK: - Built-in Groups

    /// Upserts the built-in groups. **Returns everything the backend has not seen** — groups it
    /// had to create, groups whose name/sortOrder/contents drifted from the template, and
    /// user-owned groups whose fundamental floor it had to restore — for the caller to sync.
    ///
    /// The return value is the whole reason Your Lifts reaches existing users. Creating the group
    /// locally has always worked — this runs on every launch, gated on neither `syncComplete` nor
    /// authentication — but nothing told anyone a group had appeared, so it never left the device.
    /// `createAndSyncDefaultGroups` is the only code that pushes groups up and it lives inside
    /// `performInitialSync`, which returns immediately for anyone who already has an account.
    ///
    /// Shaped to match `seedExercises`, which has returned its insertions for exactly this reason
    /// since it was written.
    ///
    /// SAFE TO RUN AT ANY POINT, including before a sync has finished or with no network at all.
    /// Every built-in carries a reserved, hard-coded id, so this inserts only when a row with that
    /// exact id is absent; a later import matches on the same id and updates the row rather than
    /// adding a second one.
    @MainActor
    @discardableResult
    static func seedGroups(context: ModelContext) -> [ExerciseGroup] {
        let existingDescriptor = FetchDescriptor<ExerciseGroup>(
            predicate: #Predicate { $0.isCustom == false }
        )
        let existing = (try? context.fetch(existingDescriptor)) ?? []
        let existingIds = Set(existing.map { $0.groupId })

        var inserted: [ExerciseGroup] = []
        var repaired: [ExerciseGroup] = []

        for def in ExerciseGroup.builtInTemplates {
            if existingIds.contains(def.groupId) {
                if let group = existing.first(where: { $0.groupId == def.groupId }) {
                    // SORT ORDER AND NAME DRIFT HAVE TO BE REPORTED, not just fixed locally.
                    //
                    // Inserting Your Lifts at `sortOrder: 0` pushed all six presets down by one.
                    // Those are UPDATES to rows the backend already has, and this function used
                    // to return only insertions — so the renumbering reached the local store and
                    // nowhere else, while `importGroupsFromBackend` assigns `sortOrder` straight
                    // from the DTO and put the old numbers back.
                    //
                    // Measured against production: all 728 users have Strength Tier Lifts stored
                    // at 0, which is the slot Your Lifts now claims. Unreported, the first fetch
                    // leaves TWO groups at 0, and the Lift tab orders them with
                    // `sorted { $0.sortOrder < $1.sortOrder }` — not a stable sort — so "Your
                    // Lifts comes first", the entire point of the group, becomes a coin flip.
                    var drifted = group.name != def.name || group.sortOrder != def.sortOrder

                    group.name = def.name
                    group.sortOrder = def.sortOrder

                    // CONTENTS ARE NOT ALWAYS OURS TO REWRITE. The presets are authoritative and
                    // get re-applied every launch, which is how a corrupted one heals. Your Lifts
                    // is seeded once and then belongs to the user — re-applying its template here
                    // would delete every accessory they had added, on every cold start, silently.
                    if !ExerciseGroup.userOwnedContentIds.contains(def.groupId) {
                        if group.exerciseIds != def.exerciseIds {
                            group.exerciseIds = def.exerciseIds
                            drifted = true
                        }
                    } else if restoreFloor(of: group) {
                        drifted = true
                    }

                    if drifted { repaired.append(group) }
                }
                continue
            }

            let group = ExerciseGroup(
                groupId: def.groupId,
                name: def.name,
                exerciseIds: def.exerciseIds,
                sortOrder: def.sortOrder,
                isCustom: false
            )
            context.insert(group)
            inserted.append(group)
        }

        try? context.save()
        // A repair or a template change is something the backend has not seen either, so it
        // leaves on the same path as an insertion.
        return inserted + repaired
    }

    /// Puts back any strength-tier lift missing from a user-owned group, leaving everything else
    /// exactly as it is. Returns true if anything changed.
    ///
    /// The five are a floor, not a default. `GroupFormView` now refuses to deselect them, but that
    /// guard cannot reach a record written before it existed, or one that arrives from an older
    /// client still syncing. The Lift tab's "STRENGTH TIER LIFTS" row trusts that the first five
    /// entries ARE the five, so this is what keeps that trust earned rather than assumed.
    ///
    /// PREPENDS rather than appends: the tier row is the head of the list, and a fundamental
    /// restored to the end would sit among the accessories and break the caption's gate.
    @MainActor
    private static func restoreFloor(of group: ExerciseGroup) -> Bool {
        let required = TrendsCalculator.fundamentalExercises.map(\.id)
        let present = Set(group.exerciseIds)
        let missing = required.filter { !present.contains($0) }
        guard !missing.isEmpty else { return false }

        // Rebuild as [the five, in tier order] + [everything else, in the user's order], so a
        // repair also corrects the ordering rather than only the membership.
        let rest = group.exerciseIds.filter { !required.contains($0) }
        group.exerciseIds = required + rest
        return true
    }

    // MARK: - Built-in Set Plans

    @MainActor
    static func seedSetPlans(context: ModelContext) {
        let existingDescriptor = FetchDescriptor<SetPlan>(
            predicate: #Predicate { $0.isCustom == false }
        )
        let existing = (try? context.fetch(existingDescriptor)) ?? []
        let existingIds = Set(existing.map { $0.id })

        for def in SetPlan.builtInPlans {
            if existingIds.contains(def.id) {
                if let plan = existing.first(where: { $0.id == def.id }) {
                    plan.name = def.name
                    plan.effortSequence = def.sequence
                    plan.planDescription = def.description
                }
                continue
            }

            let plan = SetPlan(
                id: def.id,
                name: def.name,
                effortSequence: def.sequence,
                isCustom: false,
                planDescription: def.description
            )
            context.insert(plan)
        }

        try? context.save()

        // DEFAULTING THE ACTIVE PLAN IS NOT SEEDING'S JOB — see
        // `SyncService.applyActiveSetPlanDefaultIfNeeded`, which the callers invoke next.
        //
        // This used to read "if the local active plan is nil, set it to Standard and push that",
        // from a detached Task with no gate. The flaw is what a nil means here: seeding runs at
        // launch BEFORE anything is fetched, so on a device whose initial sync has not finished
        // the field is nil because nothing has arrived yet, not because the user has no plan.
        // Pushing Standard at that point overwrites whatever they had actually chosen.
    }
}
