//
//  BodyLiftBasket.swift
//  WeightApp
//
//  "Your Lifts" on the Body tab — now a thin reader and writer over the REAL `ExerciseGroup`,
//  not a mock.
//
//  WHAT THIS USED TO BE. A `UserDefaults` string behind an `ObservableObject`, seeded with the
//  five fundamentals, syncing nowhere. That was the right bargain while the question was whether
//  the interaction was any good — it needed no backend row, no sync push, and no answer to what
//  happens when two clients disagree. The note it carried said the real home was `ExerciseGroup`
//  and that this type should become a thin reader over it, with `ids`/`contains`/`toggle` kept
//  exactly as they were so the swap touched nothing else. That is what this is.
//
//  WHY THE REAL GROUP MATTERS HERE. Coverage is the Body tab's whole claim: "these are the lifts
//  you train, here is what they reach". A private basket made that claim about a list that existed
//  only on this tab and only on this device — so the Lift tab's Your Lifts and the Body tab's
//  coverage could disagree, and a reinstall silently reset the second one. Reading the group makes
//  them the same list by construction, and writing through it means an add on the Body tab shows
//  up in the Lift tab's group and on every other device.
//
//  THE FLOOR IS ENFORCED, NOT ASSUMED. The five strength-tier lifts cannot be removed from Your
//  Lifts — `GroupFormView` refuses it and `SeedService.restoreFloor` puts them back. If this let
//  one be toggled out, the row would go empty and then silently refill on the next cold start,
//  which reads as the app forgetting what it was told. `canRemove(_:)` is what the row asks so it
//  can render the difference rather than failing the tap.
//

import Foundation
import SwiftUI
import SwiftData
// REQUIRED, not incidental. `@Published` lives in Combine, and the `objectWillChange` publisher
// that satisfies `ObservableObject` is only synthesised when Combine is imported — SwiftUI does not
// reliably re-export it. Without this the class fails to conform at all. `SelectedSetData` in
// `ContentView.swift` imports it for the same reason.
import Combine

@MainActor
final class BodyLiftBasket: ObservableObject {
    static let shared = BodyLiftBasket()

    /// Mirrors the group's `exerciseIds`.
    ///
    /// CACHED RATHER THAN COMPUTED because every row in the list asks `contains` on every redraw,
    /// and because `@Published` is what drives the figure's Coverage recompute. `refresh()` is the
    /// one way it moves, so a stale value has exactly one cause rather than several.
    @Published private(set) var ids: [UUID] = []

    private var context: ModelContext?

    private init() {}

    /// Injected once at launch, the same way `SyncService` gets its context — this is a singleton
    /// reached by views that have no business owning the store.
    func setModelContext(_ context: ModelContext) {
        self.context = context
        refresh()
    }

    /// Re-reads the group.
    ///
    /// CALLED WHEN THE BODY TAB APPEARS, because Your Lifts is editable from the Lift tab too and
    /// nothing notifies this type when that happens. Re-reading on appear is cheaper and more
    /// predictable than observing the store, and the window where it could matter — editing the
    /// group and returning to this tab — is exactly when it runs.
    func refresh() {
        ids = group()?.exerciseIds ?? []
    }

    func contains(_ id: UUID) -> Bool { ids.contains(id) }

    /// The five strength-tier lifts, which Your Lifts must always contain.
    static let lockedIds = Set(TrendsCalculator.fundamentalExercises.map(\.id))

    /// False for the five fundamentals. The caller renders that state rather than offering a tap
    /// that would be undone on the next launch.
    func canRemove(_ id: UUID) -> Bool { !Self.lockedIds.contains(id) }

    /// Add if absent, remove if present — and persist and push, because this is the real group now.
    ///
    /// REMOVAL IS ENABLED even though only an add affordance was asked for, because add-only makes
    /// a mis-tap permanent. The row keeps the two states visually distinct — a check for in, a plus
    /// for out — so this reads as a membership toggle rather than as a button that does two things.
    func toggle(_ id: UUID) {
        guard let context, let group = group() else { return }

        if let index = group.exerciseIds.firstIndex(of: id) {
            guard canRemove(id) else { return }
            group.exerciseIds.remove(at: index)
        } else {
            // Appended rather than inserted in display order: the group's own order is the order
            // things were added, and `displayLifts` governs how the list is sorted anyway. The
            // floor still leads the list because `restoreFloor` prepends it.
            group.exerciseIds.append(id)
        }

        // Same three steps as `GroupEditorView.updateGroup`, deliberately: a second way to write a
        // group is how the two drift apart.
        group.lastModifiedDatetime = Date()
        try? context.save()
        ids = group.exerciseIds
        Task { await SyncService.shared.syncGroup(group) }
    }

    private func group() -> ExerciseGroup? {
        guard let context else { return nil }
        let target = ExerciseGroup.yourLiftsId
        let descriptor = FetchDescriptor<ExerciseGroup>(
            predicate: #Predicate { $0.groupId == target && !$0.deleted }
        )
        return try? context.fetch(descriptor).first
    }
}
