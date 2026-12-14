//
//  ExerciseModelViewer.swift
//  WeightApp
//
//  Developer tool. The 3D figure, as large as the screen allows, slowly turning, with one
//  exercise's muscles lit. For looking at the model, not reviewing data — that is
//  `MuscleInvolvementStudio`, which spends half the screen on lists and numbers.
//
//  THE CONTROLS ARE DELIBERATELY ALMOST NOT THERE. Collapsed, the only thing over the figure is a
//  small faint button in the top-right corner, and the figure itself takes no touches at all: it
//  only turns. Tapping the button opens a compact panel with a search
//  field, the exercise list, and the way out; picking an exercise collapses it again.
//
//  "BONES" are the skull and horns, which are part of the figure itself (parts 1-3 of the asset).
//  The model has no separate skeleton layer to toggle.
//
//  STAGING ONLY, reached from the developer section of the More tab. Nothing here writes.
//

import SwiftUI
import BullMuscleMap

struct ExerciseModelViewer: View {
    @Environment(\.dismiss) private var dismiss

    @State private var selectedId: UUID = Exercise.deadliftsId
    @State private var isExpanded = false
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    private let catalog: [(id: UUID, name: String, icon: String)] =
        Exercise.builtInTemplates
            .map { (id: $0.id, name: $0.name, icon: $0.icon) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

    private var filtered: [(id: UUID, name: String, icon: String)] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return catalog }
        return catalog.filter { $0.name.lowercased().contains(query) }
    }

    private var selectedName: String {
        catalog.first { $0.id == selectedId }?.name ?? ""
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            BullMuscleMapView(
                highlight: .weights(MuscleActivation.coverageWeights(exerciseIds: [selectedId])),
                softness: 0.5,
                lockTilt: true,
                shade: 0.60,
                background: .black,
                tint: UIColor(Color.appAccent),
                autoRotate: true
            )
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.35), value: selectedId)
            // DISPLAY ONLY. No drag, pinch or tap reaches the figure, so the turntable spin can
            // never be stopped or knocked off its fixed tilt. The panel is the only interactive
            // thing on screen.
            .allowsHitTesting(false)

            control
                .padding(.top, 6)
                .padding(.trailing, 10)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
    }

    // MARK: - Control

    @ViewBuilder
    private var control: some View {
        if isExpanded {
            panel
                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .topTrailing)))
        } else {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { isExpanded = true }
                searchFocused = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.28))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.05)))
                    // Bigger hit area than the mark, so the near-invisible button is still easy
                    // to tap.
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose exercise")
            .transition(.opacity)
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.4))
                TextField("Search exercises", text: $search)
                    .font(.inter(size: 13))
                    .foregroundStyle(.white)
                    .focused($searchFocused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                Button {
                    collapse()
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Collapse")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider().overlay(Color.white.opacity(0.08))

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(filtered, id: \.id) { item in
                        let isMapped = MuscleActivation.byExercise[item.id] != nil
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            selectedId = item.id
                            collapse()
                        } label: {
                            HStack(spacing: 10) {
                                Image(item.icon)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 22, height: 22)
                                    .foregroundStyle(isMapped ? Color.appAccent : .white.opacity(0.22))
                                Text(item.name)
                                    .font(.inter(size: 13))
                                    .foregroundStyle(isMapped ? .white.opacity(0.9) : .white.opacity(0.4))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if item.id == selectedId {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Color.appAccent)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 320)

            Divider().overlay(Color.white.opacity(0.08))

            HStack {
                Text(selectedName)
                    .font(.inter(size: 10))
                    .foregroundStyle(.white.opacity(0.4))
                    .lineLimit(1)
                Spacer()
                Button("Close viewer") { dismiss() }
                    .font(.interSemiBold(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .frame(width: 270)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func collapse() {
        searchFocused = false
        withAnimation(.easeOut(duration: 0.2)) { isExpanded = false }
        search = ""
    }
}
