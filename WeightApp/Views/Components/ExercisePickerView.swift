//
//  ExercisePickerView.swift
//  WeightApp
//
//  Choosing which exercises are yours.
//
//  WHAT IT REPLACES. The "+" on Your Lifts opened `GroupFormSheet`, titled "Edit Group" — a name
//  field over a flat alphabetical `ForEach` of all 137 exercises with no search. Finding Cable Hip
//  Flexions meant scrolling past a hundred and thirty others, and the screen framed the task as
//  editing a GROUP, which is a concept a new account cannot even reach: group creation, switching
//  and deletion are all locked, so the only group anyone edits is Your Lifts.
//
//  SO IT IS NOT A GROUP EDITOR. No name field, no group vocabulary, no mention of membership as a
//  set-operation. It is a catalogue you search and tick.
//
//  THREE THINGS THE OLD SHEET HAD NO ANSWER FOR:
//
//    1. FINDING ONE. A search field that matches on name, and the sections collapse to just the
//       matches as you type.
//    2. BROWSING BY KIND, TWO WAYS. Sections cut either by movement pattern — Push, Pull, Hinge,
//       Squat, Core — or by muscle group, on a toggle. "I need another pull" and "I need something
//       for calves" are both real questions and neither is answerable from an alphabetical list.
//       The muscle cut matters particularly because the Body Map's gap panel names families, so a
//       reader arrives here already thinking in them.
//    3. KNOWING WHAT IT DOES. Each row carries the muscle families it trains, and tapping one
//       opens the figure with that exercise's involvement lit. The anatomy data has existed for
//       every one of the 137 since the body map shipped; this screen is the first place it is used
//       to help someone CHOOSE.
//
//  PICK ONLY. No creating, renaming or deleting exercises — the old sheet carried all three and
//  they are deliberately not here. Custom exercises already in Your Lifts still show and still log;
//  only managing them has moved out, to a later pass.
//
//  YOUR LIFTS COME FIRST AND CANNOT BE LOST. The five fundamentals are pinned in their own section
//  at the top and are not removable — `ExerciseGroup`'s own floor, surfaced here rather than
//  enforced by a silent failure when a tap does nothing.
//
//  NOT A DRAG-TO-REORDER SURFACE. Ordering stays where it already works, on the Your Lifts tray's
//  long-press. Two places to reorder the same list would be two places for it to disagree.
//

import SwiftUI
import SwiftData
import BullMuscleMap

struct ExercisePickerView: View {
    /// Everything in the catalogue, already filtered to non-deleted by the caller.
    let exercises: [Exercise]
    /// Currently in Your Lifts. The picker edits this and hands it back.
    @Binding var selectedIds: Set<UUID>
    /// Cannot be removed — the five fundamentals.
    let lockedIds: Set<UUID>

    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var detail: Exercise?
    @State private var grouping: Grouping = .pattern
    /// Name of the exercise just added, for the confirmation. Nil when nothing is showing.
    @State private var addedName: String?
    @State private var toastTask: Task<Void, Never>?

    /// How the sections are cut.
    ///
    /// TWO WAYS OF ASKING THE SAME QUESTION, and both get asked. "I need another pull" is a
    /// movement-pattern question; "I need something for calves" is a muscle question, and it is the
    /// one the Body Map's gaps put in the reader's head — a gap panel naming Lower legs leads
    /// straight here, and Pattern sections cannot answer it.
    enum Grouping: String, CaseIterable, Identifiable {
        case pattern, muscle
        var id: String { rawValue }
        /// "MOVEMENT", not "PATTERN". The data behind it is `ExerciseMovementType` and the app says
        /// "movement" everywhere else it refers to this — the exercise form's own field, the session
        /// generator's payload. "Pattern" was a word only this screen used.
        var label: String { self == .pattern ? "MOVEMENT" : "MUSCLE" }
    }

    // MARK: Grouping

    /// Name match only, case- and diacritic-insensitive.
    ///
    /// NOT MATCHING ON MUSCLE, deliberately — "chest" would return thirty exercises and the row's
    /// muscle line would then be the only thing explaining why, which is a worse answer than no
    /// answer. The sections already provide the by-kind route.
    private var matches: [Exercise] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return exercises }
        return exercises.filter {
            $0.name.localizedCaseInsensitiveContains(q)
        }
    }

    /// Your Lifts first, then one section per group, each alphabetical.
    ///
    /// YOUR LIFTS IS ABOVE BOTH GROUPINGS and is not re-cut by either — what you already have is
    /// one list however you are browsing, and splitting your own five across Push and Pull would
    /// bury the thing you came to check.
    ///
    /// EMPTY SECTIONS ARE DROPPED, which is what makes search feel like filtering rather than like
    /// a list that has gone quiet — type "row" and only Pull survives.
    private var sections: [(title: String, items: [Exercise])] {
        var out: [(String, [Exercise])] = []

        let mine = matches.filter { selectedIds.contains($0.id) }
            .sorted { $0.name < $1.name }
        if !mine.isEmpty { out.append(("YOUR LIFTS", mine)) }

        let rest = matches.filter { !selectedIds.contains($0.id) }

        switch grouping {
        case .pattern:
            for kind in ExerciseMovementType.allCases {
                let items = rest.filter { $0.exerciseMovementType == kind }
                    .sorted { $0.name < $1.name }
                if !items.isEmpty { out.append((kind.rawValue.uppercased(), items)) }
            }

        case .muscle:
            // Bucketed by the family of the exercise's STRONGEST primary — see `primaryFamily`.
            var buckets: [String: [Exercise]] = [:]
            for exercise in rest {
                buckets[Self.primaryFamily(for: exercise.id) ?? "OTHER", default: []].append(exercise)
            }
            // Families in the asset's own declaration order, so Chest/Back/Shoulders read the same
            // here as they do on the Body Map's lift list. "OTHER" last, whatever it holds.
            var seen = Set<String>()
            var ordered = BullAsset.regions.map(\.family).filter { seen.insert($0).inserted }
            ordered.append("OTHER")
            for family in ordered {
                guard let items = buckets[family], !items.isEmpty else { continue }
                out.append((family.uppercased(), items.sorted { $0.name < $1.name }))
            }
        }
        return out
    }

    /// The family an exercise belongs to under Muscle grouping.
    ///
    /// THE STRONGEST PRIMARY WINS, AND TIES GO ALPHABETICALLY. An exercise can have two primaries —
    /// a deadlift drives glute max and the spinal erectors both — and a section list has to put it
    /// in exactly one place. Highest involvement value is the honest choice: it is the muscle the
    /// lift is most FOR. The alphabetical tiebreak exists because `sorted` is not stable in Swift,
    /// so without it an exercise with two equal primaries would move between redraws.
    ///
    /// Nil only for an exercise with no primary at all, which the anatomy data does not currently
    /// contain — handled rather than trusted.
    static func primaryFamily(for exerciseId: UUID) -> String? {
        guard let involvement = MuscleActivation.byExercise[exerciseId] else { return nil }

        let primaries = involvement
            .filter { $0.value.tier == .primary }
            .compactMap { entry -> (family: String, value: Double)? in
                guard let family = BullAsset.regions.first(where: { $0.id == entry.key })?.family
                else { return nil }
                return (family, entry.value.value)
            }
        guard !primaries.isEmpty else { return nil }

        return primaries
            .sorted { $0.value == $1.value ? $0.family < $1.family : $0.value > $1.value }
            .first?.family
    }

    // MARK: Body

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 0) {
                    searchField
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)

                    groupingToggle
                        .padding(.horizontal, 16)
                        .padding(.bottom, 4)

                    if sections.isEmpty {
                        emptyState
                    } else {
                        list
                    }
                }
                .padding(.top, 10)
            }
            .navigationTitle("Your Lifts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(.interSemiBold(size: 15))
                        .foregroundStyle(Color.appAccent)
                }
            }
            .overlay(alignment: .bottom) { confirmation }
            .sheet(item: $detail) { ExerciseDetailSheet(exercise: $0) }
            .onDisappear { toastTask?.cancel() }
        }
        .preferredColorScheme(.dark)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))

            // EVERY CORRECTION BEHAVIOUR OFF, because exercise names are not dictionary words and
            // the keyboard fights them: "Pendlay" becomes "Pendley", "Zercher" becomes "Archer",
            // and a half-typed "incl" gets completed to something that matches nothing.
            //
            // THREE SEPARATE SWITCHES, and they are not the same one:
            //   `autocorrectionDisabled`  stops the silent substitution on space or return
            //   `textInputAutocapitalization(.never)` stops a leading capital that search ignores
            //       anyway but which makes the field look like it edited you
            //   `keyboardType(.asciiCapable)` is what removes the PREDICTIVE strip — the row of
            //       suggestions above the keys. Disabling autocorrection alone leaves it there,
            //       still offering to replace the word.
            TextField("Search exercises", text: $query)
                .font(.inter(size: 15))
                .foregroundStyle(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                .submitLabel(.search)

            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.3))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.12))
        )
    }

    /// SEGMENTED, NOT A MENU. Two options that the reader will flip between while scanning the
    /// same list — a menu would hide the alternative behind a tap and give no hint that the other
    /// cut exists.
    private var groupingToggle: some View {
        HStack(spacing: 4) {
            ForEach(Grouping.allCases) { option in
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { grouping = option }
                } label: {
                    Text(option.label)
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(grouping == option ? Color.black : .white.opacity(0.5))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule().fill(grouping == option ? Color.appAccent : Color.white.opacity(0.07))
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(sections, id: \.title) { section in
                    sectionHeader(section.title, count: section.items.count)

                    ForEach(section.items, id: \.id) { exercise in
                        // IDENTITY INCLUDES THE SELECTED STATE, and without it the row does not
                        // redraw. `ForEach(sections, id: \.title)` identifies a section by its
                        // title alone, so adding a lift changes YOUR LIFTS' CONTENTS while its
                        // identity stays the same — SwiftUI then reuses the child views it already
                        // built. The row floated up into the right section and kept its grey icon
                        // and its plus, because the view drawing it was never rebuilt.
                        //
                        // Folding the state into the id forces a new identity the moment membership
                        // flips, which is the cheapest correct fix here; the alternative is making
                        // the section a struct whose id hashes its items, which rebuilds every row
                        // in the section on any change.
                        row(exercise)
                            .id("\(exercise.id)-\(selectedIds.contains(exercise.id))")
                        if exercise.id != section.items.last?.id {
                            Divider()
                                .overlay(Color.white.opacity(0.06))
                                .padding(.leading, 60)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 9, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(title == "YOUR LIFTS" ? Color.appAccent : .white.opacity(0.4))
            Spacer()
            Text("\(count)")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(0.25))
        }
        .padding(.top, 18)
        .padding(.bottom, 8)
    }

    /// Icon, name, what it trains, and a membership control.
    ///
    /// THE WHOLE ROW IS NOT THE TOGGLE. Tapping the row opens the detail; only the trailing control
    /// adds or removes. The old sheet toggled on row tap, which meant there was nowhere to put
    /// "tell me about this exercise" — and for a catalogue of 137, most of which a reader has never
    /// done, that is the more common intent.
    private func row(_ exercise: Exercise) -> some View {
        let isSelected = selectedIds.contains(exercise.id)
        let isLocked = lockedIds.contains(exercise.id)

        return HStack(spacing: 12) {
            Button { detail = exercise } label: {
                HStack(spacing: 12) {
                    Image(exercise.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 32, height: 32)
                        .foregroundStyle(isSelected ? Color.appAccent : .white.opacity(0.55))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(exercise.name)
                            .font(.inter(size: 14))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)

                        Text(Self.muscleSummary(for: exercise.id))
                            .font(.inter(size: 11))
                            .foregroundStyle(.white.opacity(0.42))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            membershipControl(
                isSelected: isSelected, isLocked: isLocked,
                id: exercise.id, name: exercise.name
            )
        }
        .padding(.vertical, 10)
    }

    /// A LOCK, NOT A DISABLED TICK. The five fundamentals cannot leave Your Lifts, and a greyed
    /// checkmark would read as a bug the first time someone tapped it. The glyph says why.
    @ViewBuilder
    private func membershipControl(isSelected: Bool, isLocked: Bool, id: UUID, name: String) -> some View {
        if isLocked {
            Image(systemName: "lock.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.appAccent.opacity(0.45))
                .frame(width: 30, height: 30)
                .accessibilityLabel("Always in Your Lifts")
        } else {
            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    if isSelected {
                        selectedIds.remove(id)
                    } else {
                        selectedIds.insert(id)
                        confirm(name)
                    }
                }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(isSelected ? Color.appAccent : .white.opacity(0.3))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Remove from Your Lifts" : "Add to Your Lifts")
        }
    }

    /// ONLY ON ADD, NOT ON REMOVE. Removing is self-evident — the row leaves YOUR LIFTS in front
    /// of you. Adding is the one that needs saying, because the row flies up to a section that may
    /// already be scrolled off the top, so the only feedback otherwise is a checkmark you are no
    /// longer looking at.
    ///
    /// REPLACES RATHER THAN QUEUES. Tapping four exercises quickly should leave one confirmation
    /// naming the fourth, not four waiting their turn — so each add cancels the last timer.
    private func confirm(_ name: String) {
        toastTask?.cancel()
        addedName = name
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.25)) { addedName = nil }
            }
        }
    }

    /// The confirmation.
    ///
    /// A CARD, NOT A SYSTEM ALERT. An alert would need dismissing, which is a tap charged for
    /// information the reader did not ask for. This states the fact and leaves.
    ///
    /// NAMES THE LIFT, which is the whole point — "Added to Your Lifts" after four quick taps does
    /// not tell you WHICH four, and the sections have already moved underneath you.
    @ViewBuilder
    private var confirmation: some View {
        if let addedName {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.appAccent)

                VStack(alignment: .leading, spacing: 1) {
                    Text(addedName)
                        .font(.interSemiBold(size: 13))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("Added to Your Lifts")
                        .font(.inter(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(white: 0.15))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(Color.appAccent.opacity(0.35), lineWidth: 1)
                    )
                    // Lifts it off the list rather than letting it sit flat on the rows behind.
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.white.opacity(0.25))
            Text("No exercises match “\(query)”")
                .font(.inter(size: 13))
                .foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Muscles

    /// The families an exercise trains, strongest first, as one line.
    ///
    /// FAMILIES RATHER THAN REGIONS, and stabilisers excluded — the same two rules
    /// `LiftDetailView.muscleFamilies` uses, for the same reasons: the asset's 37 region names are
    /// unreadable as a row of tags, and everything braces in everything, so admitting stabilisers
    /// would make most rows say "Back, Core" regardless of the lift.
    static func muscleSummary(for exerciseId: UUID) -> String {
        guard let involvement = MuscleActivation.byExercise[exerciseId] else { return "—" }

        var best: [String: MuscleActivation.Tier] = [:]
        for (regionId, value) in involvement where value.tier != .stabilizer {
            guard let family = BullAsset.regions.first(where: { $0.id == regionId })?.family
            else { continue }
            if let existing = best[family] {
                best[family] = min(existing, value.tier)
            } else {
                best[family] = value.tier
            }
        }
        guard !best.isEmpty else { return "—" }

        return best
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }
            .map(\.key)
            .joined(separator: " · ")
    }
}

// MARK: - Detail

/// One exercise, with the figure showing what it works.
///
/// THE FIGURE IS THE POINT OF OPENING THIS. A name and a muscle list are already on the row; what
/// the row cannot do is show WHERE. `MuscleMapPanel` with this exercise's coverage is the same
/// reading the Body tab gives for a focused lift, so it is a view of the product rather than an
/// illustration made for a picker.
private struct ExerciseDetailSheet: View {
    let exercise: Exercise

    @Environment(\.dismiss) private var dismiss
    @State private var ready = false
    @State private var idle = true

    private var weights: [String: Float] {
        MuscleActivation.coverageWeights(exerciseIds: [exercise.id])
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    Image(exercise.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 38, height: 38)
                        .foregroundStyle(Color.appAccent)

                    Text(exercise.name.uppercased())
                        .font(.bebasNeue(size: 30))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                    Spacer(minLength: 0)
                }

                MuscleMapPanel(
                    reading: .coverage,
                    weights: weights,
                    selectedRegion: .constant(nil),
                    background: Color(white: 0.12),
                    locksSelection: false,
                    autoRotate: idle,
                    onUserTurn: { idle = false },
                    onFirstDraw: { ready = true }
                )
                .frame(maxWidth: .infinity)
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .opacity(ready ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: ready)

                VStack(alignment: .leading, spacing: 6) {
                    Text("MUSCLES WORKED")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.42))

                    Text(ExercisePickerView.muscleSummary(for: exercise.id))
                        .font(.inter(size: 13))
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Text("Done")
                    .font(.interSemiBold(size: 15))
                    .foregroundStyle(Color.appAccent)
                    .padding(16)
            }
            .buttonStyle(.plain)
        }
        .preferredColorScheme(.dark)
    }
}
