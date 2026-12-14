//
//  YourLiftsOrder.swift
//  WeightApp
//
//  The order of the Your Lifts tray, as the user arranged it.
//
//  WHY NOT JUST WRITE TO `ExerciseGroup.exerciseIds`. That array IS an order, it is already synced,
//  and reordering it would be the "real" integration — but two things make it the wrong target
//  today:
//
//   * `CheckInView.selectedLiftIndex` indexes `activeGroupExercises`, which is derived straight from
//     `exerciseIds`. Reordering the group would silently change which lift is selected, because the
//     index would now point at a different exercise. A dragged cell must not move the focused panel.
//   * Every drag would be a SwiftData write plus a sync push. A reorder gesture that fires network
//     traffic per drop is the kind of thing that is fine until someone rearranges nine lifts.
//
//  So this holds a DISPLAY order alongside the group rather than inside it, keyed by group id so
//  each group remembers its own arrangement. UserDefaults, local, syncing nowhere — the same
//  bargain as `BodyLiftBasket`, and the same upgrade path if it earns one.
//
//  SELF-HEALING AGAINST GROUP EDITS. The saved order is filtered to current members and any member
//  it has never seen is appended in default position, so adding or removing exercises in the Hub
//  cannot leave a lift missing from the tray or a ghost id in the order.
//

import Foundation
import SwiftUI
// `@Published`'s `objectWillChange` synthesis needs Combine imported — SwiftUI does not reliably
// re-export it, and without this the class fails to conform to `ObservableObject` at all.
import Combine

@MainActor
final class YourLiftsOrder: ObservableObject {
    static let shared = YourLiftsOrder()

    private static let storageKey = "yourLiftsOrderByGroup"

    /// Group id string → the exercise ids in the order the user left them.
    @Published private var stored: [String: [UUID]]

    private init() {
        let raw = UserDefaults.standard.dictionary(forKey: Self.storageKey) as? [String: [String]] ?? [:]
        stored = raw.mapValues { $0.compactMap(UUID.init(uuidString:)) }
    }

    // MARK: - Reading

    /// THE DEFAULT ARRANGEMENT: the five strength-tier lifts first, in tier order, then everything
    /// else alphabetically.
    ///
    /// Alphabetical for the tail is a placeholder and is meant to be — it only has to be STABLE, so
    /// that the tray does not rearrange itself between launches before the user has expressed a
    /// preference. Anything consistent would do; nothing about the rest of the design depends on it.
    private func defaultOrder(members: [Exercise], fundamentalIds: [UUID]) -> [UUID] {
        let fundamentalSet = Set(fundamentalIds)
        let memberIds = Set(members.map(\.id))

        let tier = fundamentalIds.filter(memberIds.contains)
        let rest = members
            .filter { !fundamentalSet.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(\.id)

        return tier + rest
    }

    /// The order to draw, reconciled against the group's current membership.
    func resolvedIds(groupId: UUID, members: [Exercise], fundamentalIds: [UUID]) -> [UUID] {
        let fallback = defaultOrder(members: members, fundamentalIds: fundamentalIds)
        guard let saved = stored[groupId.uuidString] else { return fallback }

        let memberIds = Set(members.map(\.id))
        let kept = saved.filter(memberIds.contains)
        let keptSet = Set(kept)

        // Newly added members land where the default rule would have put them — which means a
        // fundamental added later joins the front rather than the end.
        return kept + fallback.filter { !keptSet.contains($0) }
    }

    // MARK: - Writing

    /// Move `dragged` so it sits immediately before `target`, or to the end when `target` is nil.
    ///
    /// INSERT-BEFORE, NOT SWAP. Swapping is easier and wrong: dropping Arnold Presses between two
    /// accessories should push the rest along by one, not fling one of them to wherever Arnold
    /// Presses came from. Insertion is what "and then everything else has to float accordingly"
    /// describes.
    ///
    /// `lockedPrefix` IS AN INVARIANT, NOT A UI DETAIL, which is why it is enforced here rather
    /// than only by hiding the gestures. The first five entries are the strength-tier lifts and
    /// they own row one; the captions and the rule above them are a claim about exactly that. A
    /// reorder that could move one of them, or land an accessory among them, would make the label
    /// lie — so the store refuses both regardless of what the view allows.
    func move(
        _ dragged: UUID,
        before target: UUID?,
        within ids: [UUID],
        groupId: UUID,
        lockedPrefix: Int
    ) {
        guard let from = ids.firstIndex(of: dragged), from >= lockedPrefix else { return }
        guard dragged != target else { return }

        var next = ids.filter { $0 != dragged }

        if let target, let index = next.firstIndex(of: target) {
            // Clamped, so a drop aimed at a locked cell lands at the first free one instead of
            // displacing it.
            next.insert(dragged, at: max(index, lockedPrefix))
        } else {
            next.append(dragged)
        }

        stored[groupId.uuidString] = next
        persist()
    }

    /// Replace the whole arrangement for one group. For seeding (`ShowcaseYearSeeder`), not the
    /// drag gesture: it does not enforce `lockedPrefix`, so the caller must put the five
    /// strength-tier lifts first itself.
    func setOrder(groupId: UUID, ids: [UUID]) {
        stored[groupId.uuidString] = ids
        persist()
    }

    /// Forget the arrangement for one group, so the default rule applies again.
    func reset(groupId: UUID) {
        stored[groupId.uuidString] = nil
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(
            stored.mapValues { $0.map(\.uuidString) },
            forKey: Self.storageKey
        )
    }
}

/// Downward-pointing caret for the focused panel's Due-to-Worked scale.
///
/// A `Path` rather than `Image(systemName: "triangle.fill")` because the SF symbol carries its own
/// optical padding and baseline, which at 5pt tall leaves the point several points away from the
/// scale it is indicating — close enough to look like a misalignment bug.
struct FocusedSpectrumCaret: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
