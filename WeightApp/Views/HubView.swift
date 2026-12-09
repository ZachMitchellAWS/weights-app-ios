import SwiftUI
import SwiftData

enum HubSection: Int, CaseIterable {
    case groups = 0
    case exercises = 1

    var label: String {
        switch self {
        case .groups: return "Groups"
        case .exercises: return "Exercises"
        }
    }
}

struct HubView: View {
    let exercises: [Exercise]
    @Binding var selectedExercisesId: UUID?
    @Binding var selectedSection: HubSection
    @Binding var activeGroupId: UUID
    let deepLinkExerciseId: UUID?
    let onExerciseCreated: (_ name: String, _ loadType: ExerciseLoadType, _ movementType: ExerciseMovementType, _ icon: String) -> Void
    let onExerciseSaved: (_ exercise: Exercise, _ name: String, _ movementType: ExerciseMovementType, _ icon: String, _ notes: String?, _ barbellWeight: Double?) -> Void
    let onExerciseDeleted: (_ exercise: Exercise) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pendingExerciseSave: (() -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Query(filter: #Predicate<ExerciseGroup> { !$0.deleted })
    private var allGroups: [ExerciseGroup]

    private var yourLiftsGroup: ExerciseGroup? {
        allGroups.first { $0.groupId == ExerciseGroup.yourLiftsId }
    }

    /// Your Lifts membership, as a set the picker can edit.
    ///
    /// WRITES STRAIGHT THROUGH, no staging and no Cancel — each tap saves and queues a sync, the
    /// same `updateGroup` path the old group editor used. That matches every other mutation in the
    /// app: logging a set, switching a plan and reordering the tray all commit on the gesture.
    ///
    /// ORDER IS PRESERVED FOR EXISTING MEMBERS. `exerciseIds` is an ARRAY and the tray's long-press
    /// reorder is the thing that owns it — rebuilding it from an unordered `Set` would silently
    /// reshuffle a list the user had arranged by hand. So removals filter in place and additions
    /// append, which leaves everything already there exactly where it was.
    private var yourLiftsBinding: Binding<Set<UUID>> {
        Binding(
            get: { Set(yourLiftsGroup?.exerciseIds ?? []) },
            set: { newValue in
                guard let group = yourLiftsGroup else { return }
                var ids = group.exerciseIds.filter { newValue.contains($0) }
                for id in newValue where !ids.contains(id) { ids.append(id) }
                group.exerciseIds = ids
                group.lastModifiedDatetime = Date()
                try? modelContext.save()
                Task { await SyncService.shared.syncGroup(group) }
            }
        )
    }

    /// Sections the segmented control offers.
    ///
    /// GROUPS IS HIDDEN. Your Lifts is now the one group the Lift tab works with, fixed and not
    /// switchable, so a picker offering six others was offering a choice the rest of the tab no
    /// longer honours. `GroupEditorView` is the only writer of `activeGroupId` that was still
    /// reachable, which is also why hiding it is what makes "fixed" actually true rather than
    /// merely intended.
    ///
    /// The case, the enum and the `switch` arm below all stay. Reviving the tab is adding
    /// `.groups` back to this array and nothing else.
    private var visibleSections: [HubSection] { [.exercises] }

    var body: some View {
        VStack(spacing: 0) {
            // A one-item segmented control is a label that looks like a choice, so it is not
            // drawn at all. The top padding it carried moves onto the content below.
            if visibleSections.count > 1 {
                Picker("Section", selection: $selectedSection) {
                    ForEach(visibleSections, id: \.self) { section in
                        Text(section.label).tag(section)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 8)
                .onChange(of: selectedSection) { _, _ in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            }

            // Content
            //
            // GUARDED, not trusted. `selectedSection` is a binding owned by `CheckInView`, which
            // still holds `.groups` in dead revival code — so a stale value could otherwise open
            // a tab the picker no longer offers and that nothing can navigate away from.
            switch visibleSections.contains(selectedSection) ? selectedSection : .exercises {
            case .groups:
                GroupEditorView(exercises: exercises, activeGroupId: $activeGroupId)
            case .exercises:
                // THE NEW PICKER. `ExercisesSelectionView` is retained, still compiles, and is
                // simply no longer reached — restoring it is swapping this case back.
                //
                // Its create / rename / delete callbacks are not passed on: the new screen picks
                // only. `onExerciseCreated`, `onExerciseSaved` and `onExerciseDeleted` stay on
                // `HubView`'s signature because `CheckInView` still supplies them and a later pass
                // will want them back.
                ExercisePickerView(
                    exercises: exercises,
                    selectedIds: yourLiftsBinding,
                    lockedIds: Set(TrendsCalculator.fundamentalExercises.map(\.id))
                )
            }

            // Done / Save button
            Button {
                if let save = pendingExerciseSave {
                    save()
                    pendingExerciseSave = nil
                }
                dismiss()
            } label: {
                Text(pendingExerciseSave != nil ? "Save" : "Done")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color.appAccent)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .padding(.top, 8)
        }
        .background(
            LinearGradient(
                colors: [Color(white: 0.14), Color(white: 0.10)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
        .onAppear {
            // Style the segmented control to match dark theme
            UISegmentedControl.appearance().backgroundColor = UIColor(white: 0.12, alpha: 1)
            UISegmentedControl.appearance().selectedSegmentTintColor = UIColor(Color.appAccent)
            UISegmentedControl.appearance().setTitleTextAttributes([.foregroundColor: UIColor.white.withAlphaComponent(0.7)], for: .normal)
            UISegmentedControl.appearance().setTitleTextAttributes([.foregroundColor: UIColor.black], for: .selected)
        }
    }
}
