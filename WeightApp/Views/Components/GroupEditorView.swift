import SwiftUI
import SwiftData
import os

struct GroupEditorView: View {
    let exercises: [Exercise]
    @Binding var activeGroupId: UUID

    @Environment(\.modelContext) private var modelContext

    @Query(filter: #Predicate<ExerciseGroup> { !$0.deleted })
    private var allGroups: [ExerciseGroup]

    @State private var showNewGroupSheet = false
    @State private var editingGroup: ExerciseGroup?
    @State private var showDeleteConfirmation = false
    @State private var groupToDelete: ExerciseGroup?

    private let hapticFeedback = UIImpactFeedbackGenerator(style: .light)

    /// SPLIT BY WHO OWNS THE CONTENTS, not by `isCustom`.
    ///
    /// Your Lifts is `isCustom == false` so that `SeedService` creates it and can repair it if it
    /// goes missing — but its exercises are the user's choices, listed in
    /// `ExerciseGroup.userOwnedContentIds` so seeding never rewrites them. Filing it under Presets
    /// on the strength of that flag put it in the one section the editor refuses to edit, which
    /// made the group's whole purpose unreachable.
    ///
    /// It belongs with the user's groups, because that is what it is.
    /// Set true to bring the six shipped presets back into the list. See `builtInGroups`.
    ///
    /// A constant rather than deleting the block: the section still compiles, so reviving it is
    /// one word, and `if false &&` would have drawn an unreachable-code warning.
    private static let showsPresets = false

    /// Your Lifts, alone. It is the group the Lift tab is built around, so it gets its own
    /// section at the top rather than sitting as one row among the user's groups.
    private var yourLiftsGroup: ExerciseGroup? {
        allGroups.first { $0.groupId == ExerciseGroup.yourLiftsId }
    }

    /// NOT RENDERED ANY MORE — the six shipped presets (Strength Tier, Deadlifts+, Squats+,
    /// Bench Press+, Barbell Rows+, OHP+).
    ///
    /// They are still seeded on every launch and still live on the backend; only the section is
    /// gone. Removing the records would be the destructive version of this and buys nothing —
    /// `tierExercisesId` is still referenced by the Lift tab, and bringing the section back is
    /// deleting the `false &&` below.
    ///
    /// Hidden because the app now has one group that matters. A list where Your Lifts is the
    /// seventh row of a preset menu says the opposite of what the redesign is for.
    private var builtInGroups: [ExerciseGroup] {
        allGroups
            .filter { !$0.isCustom && !ExerciseGroup.userOwnedContentIds.contains($0.groupId) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    /// The user's own groups, below Your Lifts. Your Lifts is excluded here now that it has a
    /// section of its own — it used to be lumped in with these.
    private var customGroups: [ExerciseGroup] {
        allGroups
            .filter { $0.isCustom }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.14), Color(white: 0.10)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                // Header
                HStack {
                    Text("Exercise Groups")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)

                    Spacer()

                    Button {
                        showNewGroupSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .bold))
                            Text("New")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(Color.appAccent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.appAccent.opacity(0.15))
                        .cornerRadius(20)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 12)

                ScrollView {
                    VStack(spacing: 16) {
                        // Your Lifts — first, alone, and always present. `seedGroups` recreates
                        // it on any launch where it is missing, so the optional is defensive
                        // rather than a state anyone should reach.
                        if let yourLifts = yourLiftsGroup {
                            sectionHeader("Your Lifts")

                            groupCard(group: yourLifts, isEditable: true, isDeletable: false)
                        }

                        // Presets — deliberately not shown. See `builtInGroups`.
                        if Self.showsPresets, !builtInGroups.isEmpty {
                            sectionHeader("Presets")

                            ForEach(builtInGroups, id: \.groupId) { group in
                                groupCard(group: group, isEditable: false, isDeletable: false)
                            }
                        }

                        // Custom section
                        if !customGroups.isEmpty {
                            sectionHeader("Your Groups")

                            ForEach(customGroups, id: \.groupId) { group in
                                // All deletable: this list is now only the user's own groups,
                                // Your Lifts having moved to its own section above. Deleting a
                                // seeded group would undo itself at the next launch anyway.
                                groupCard(
                                    group: group,
                                    isEditable: true,
                                    isDeletable: true
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                    .padding(.top, 8)
                }
            }
        }
        .sheet(isPresented: $showNewGroupSheet) {
            GroupFormSheet(
                exercises: exercises,
                existingGroup: nil
            ) { name, selectedIds in
                createGroup(name: name, exerciseIds: selectedIds)
            }
        }
        // ITEM-DRIVEN, not `isPresented` + `if let editingGroup`. With the flag, the sheet could
        // build its content before `editingGroup` had propagated and open blank (seen editing the
        // active group from the legacy group manager). Presenting from the item makes the group
        // and the sheet arrive together.
        .sheet(item: $editingGroup) { group in
            GroupFormSheet(
                exercises: exercises,
                existingGroup: group
            ) { name, selectedIds in
                updateGroup(group, name: name, exerciseIds: selectedIds)
            }
        }
        .alert("Delete Group?", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) {
                groupToDelete = nil
            }
            Button("Delete", role: .destructive) {
                if let group = groupToDelete {
                    deleteGroup(group)
                }
                groupToDelete = nil
            }
        } message: {
            if let group = groupToDelete {
                Text("This will permanently delete \"\(group.name)\".")
            }
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.5))
                .textCase(.uppercase)
            Spacer()
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private func groupCard(group: ExerciseGroup, isEditable: Bool, isDeletable: Bool) -> some View {
        let isActive = activeGroupId == group.groupId

        VStack(alignment: .leading, spacing: 10) {
            // Title row
            HStack(spacing: 12) {
                Button {
                    hapticFeedback.impactOccurred()
                    activeGroupId = group.groupId
                } label: {
                    Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(isActive ? Color.appAccent : .white.opacity(0.3))
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(group.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)

                        // Not on Your Lifts: it is built in, but calling it a preset in the one
                        // section where everything else is editable would be the badge contradicting
                        // the pencil beside it.
                        if !group.isCustom,
                           !ExerciseGroup.userOwnedContentIds.contains(group.groupId) {
                            Text("PRESET")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white.opacity(0.4))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.08))
                                .cornerRadius(4)
                        }
                    }

                    Text("\(group.exerciseIds.count) exercise\(group.exerciseIds.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                }

                Spacer()

                if isEditable {
                    Button {
                        hapticFeedback.impactOccurred()
                        editingGroup = group
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.3))
                            .padding(8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if isDeletable {
                    Button {
                        hapticFeedback.impactOccurred()
                        groupToDelete = group
                        showDeleteConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.3))
                            .padding(8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            // Exercise icons row
            exerciseIconsRow(for: group)
        }
        .padding(14)
        .background(
            LinearGradient(
                colors: [Color(white: 0.18), Color(white: 0.14)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isActive ? Color.appAccent : Color.white.opacity(0.1), lineWidth: isActive ? 2 : 1)
        )
    }

    @ViewBuilder
    private func exerciseIconsRow(for group: ExerciseGroup) -> some View {
        let groupExercises = group.exerciseIds.compactMap { id in
            exercises.first(where: { $0.id == id })
        }

        if !groupExercises.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(groupExercises, id: \.id) { exercise in
                        VStack(spacing: 4) {
                            ExerciseIconView(exercise: exercise, size: 32)
                                .foregroundStyle(.white.opacity(0.6))
                            Text(exercise.name)
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.4))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(height: 24, alignment: .top)
                        }
                        .frame(width: 58)
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 2)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - Actions

    private func createGroup(name: String, exerciseIds: [UUID]) {
        SyncLogger.sync.info("createGroup: '\(name)' with \(exerciseIds.count) exercises; \(allGroups.count) groups visible before")
        let nextSortOrder = (allGroups.map(\.sortOrder).max() ?? 0) + 1
        let group = ExerciseGroup(
            name: name,
            exerciseIds: exerciseIds,
            sortOrder: nextSortOrder,
            isCustom: true
        )
        modelContext.insert(group)
        do {
            try modelContext.save()
            SyncLogger.sync.info("createGroup: saved \(group.groupId)")
        } catch {
            SyncLogger.sync.error("createGroup: save failed: \(error.localizedDescription)")
        }
        activeGroupId = group.groupId
        Task { await SyncService.shared.syncGroup(group) }
    }

    private func updateGroup(_ group: ExerciseGroup, name: String, exerciseIds: [UUID]) {
        group.name = name
        group.exerciseIds = exerciseIds
        group.lastModifiedDatetime = Date()
        try? modelContext.save()
        Task { await SyncService.shared.syncGroup(group) }
    }

    private func deleteGroup(_ group: ExerciseGroup) {
        group.deleted = true
        // Your Lifts, not Strength Tier: since 1.2.0 the Lift tab's home is Your Lifts, and
        // Strength Tier is a hidden preset with no way back out of it.
        if activeGroupId == group.groupId {
            activeGroupId = ExerciseGroup.yourLiftsId
        }
        try? modelContext.save()
        Task { await SyncService.shared.deleteGroup(group.groupId) }
    }
}

// MARK: - Group Form Sheet

struct GroupFormSheet: View {
    let exercises: [Exercise]
    let existingGroup: ExerciseGroup?
    let onSave: (_ name: String, _ exerciseIds: [UUID]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var selectedExerciseIds: Set<UUID> = []

    var body: some View {
        NavigationStack {
            ZStack {
                Color(white: 0.10).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 20) {
                        // Name field — HIDDEN FOR YOUR LIFTS, which is a fixed group. Offering
                        // a rename on a group whose name is re-applied from the template on every
                        // launch would be a field that silently reverts, and this form is now the
                        // Lift tab's own "add a lift" screen rather than a generic group editor.
                        //
                        // `name` is still populated in `onAppear`, so the Save button's non-empty
                        // check keeps passing and the value round-trips unchanged.
                        if !isFixedGroup {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("NAME")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.5))

                                TextField("Group name", text: $name)
                                    .textFieldStyle(.plain)
                                    .font(.body)
                                    .foregroundStyle(.white)
                                    .padding(12)
                                    .background(Color(white: 0.16))
                                    .cornerRadius(10)
                            }
                        }

                        // Exercise picker
                        VStack(alignment: .leading, spacing: 8) {
                            Text("EXERCISES (\(selectedExerciseIds.count))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.5))

                            ForEach(exercises.sorted { $0.name < $1.name }, id: \.id) { exercise in
                                exerciseRow(exercise)
                            }
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle(existingGroup != nil ? "Edit Group" : "New Group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(.white.opacity(0.7))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty, !selectedExerciseIds.isEmpty else { return }
                        // Preserve order: existing exercises keep their order, new ones appended
                        let orderedIds: [UUID]
                        if let existing = existingGroup {
                            let kept = existing.exerciseIds.filter { selectedExerciseIds.contains($0) }
                            let added = exercises.sorted { $0.name < $1.name }
                                .map(\.id)
                                .filter { selectedExerciseIds.contains($0) && !kept.contains($0) }
                            orderedIds = kept + added
                        } else {
                            orderedIds = exercises.sorted { $0.name < $1.name }
                                .map(\.id)
                                .filter { selectedExerciseIds.contains($0) }
                        }
                        // THE FLOOR IS RE-ASSERTED HERE, not just in the row's tap handler.
                        //
                        // A locked row renders ticked whether or not its id is actually in
                        // `selectedExerciseIds` — which is the right thing on screen, but it
                        // means a Your Lifts record that was already missing a fundamental
                        // would save still missing it. Prepending in tier order matches what
                        // `SeedService.restoreFloor` does, so the two cannot disagree about
                        // where the five belong.
                        let locked = TrendsCalculator.fundamentalExercises
                            .map(\.id)
                            .filter { lockedExerciseIds.contains($0) }
                        let finalIds = locked + orderedIds.filter { !lockedExerciseIds.contains($0) }
                        onSave(trimmed, finalIds)
                        dismiss()
                    }
                    // DIMMED WHEN DISABLED. An explicit gold foreground overrides the system's
                    // disabled styling, so a Save with no name or no exercises looked live,
                    // flashed on tap and did nothing.
                    .foregroundStyle(canSave ? Color.appAccent : Color.white.opacity(0.3))
                    .disabled(!canSave)
                }
            }
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
        .presentationDetents([.large])
        .onAppear {
            if let group = existingGroup {
                name = group.name
                // Union the floor in, so the "EXERCISES (n)" count and the tick state agree
                // with what will actually be saved.
                selectedExerciseIds = Set(group.exerciseIds).union(lockedExerciseIds)
            }
        }
    }

    /// A name and at least one exercise; Save is disabled (and visibly so) otherwise.
    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !selectedExerciseIds.isEmpty
    }

    /// True when this form is editing a group the user may not rename or restructure — Your
    /// Lifts today. Distinct from `lockedExerciseIds`, which is about CONTENTS: a fixed group's
    /// membership is still the user's to change, which is the whole purpose of this screen.
    private var isFixedGroup: Bool {
        existingGroup?.groupId == ExerciseGroup.yourLiftsId
    }

    /// The five strength-tier lifts, when this form is editing Your Lifts.
    ///
    /// Empty for every other group — a custom group may contain any of them and remove any of
    /// them freely. The floor belongs to Your Lifts alone, because that is the group the Lift
    /// tab reads its "STRENGTH TIER LIFTS" row from.
    private var lockedExerciseIds: Set<UUID> {
        guard existingGroup?.groupId == ExerciseGroup.yourLiftsId else { return [] }
        return Set(TrendsCalculator.fundamentalExercises.map(\.id))
    }

    // NO `@ViewBuilder`. It had one until the locked-row work gave this body an explicit
    // `return`, which result builders reject. Two `let`s and a single returned expression is a
    // perfectly ordinary function body, so the attribute is what has to go, not the `return`.
    private func exerciseRow(_ exercise: Exercise) -> some View {
        let isLocked = lockedExerciseIds.contains(exercise.id)
        let isSelected = selectedExerciseIds.contains(exercise.id) || isLocked

        return Button {
            // THE FIVE ARE A FLOOR, NOT A DEFAULT. Nothing in Your Lifts may drop below them:
            // the Lift tab's tier row, the strength-tier assessment and the onboarding figure
            // all assume those five are present, and each would degrade quietly rather than
            // visibly if they were not.
            //
            // Shown ticked and inert rather than hidden, so the floor is legible. A row that
            // simply vanishes from the list reads as a bug; one that is ticked and will not
            // untick reads as a rule.
            guard !isLocked else { return }
            if isSelected {
                selectedExerciseIds.remove(exercise.id)
            } else {
                selectedExerciseIds.insert(exercise.id)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? Color.appAccent : .white.opacity(0.3))
                    .opacity(isLocked ? 0.55 : 1)

                ExerciseIconView(exercise: exercise, size: 28)
                    .foregroundStyle(.white.opacity(0.7))

                Text(exercise.name)
                    .font(.subheadline)
                    .foregroundStyle(.white)

                Spacer()

                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.3))
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(isSelected ? Color.appAccent.opacity(0.08) : Color.clear)
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
        .accessibilityHint(isLocked ? "Always part of Your Lifts" : "")
    }
}
