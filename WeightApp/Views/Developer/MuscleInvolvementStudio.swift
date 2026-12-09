//
//  MuscleInvolvementStudio.swift
//  WeightApp
//
//  Developer tool. Pick an exercise, see exactly which muscles `muscle_involvement.json` says it
//  trains, lit on the real figure at the real values.
//
//  WHY IT EXISTS. The muscle data is authored by round-tripping a JSON file through a model, and
//  no amount of reading JSON tells you whether the shoulder looks right. This is the step between
//  "the file validates" and "the file is correct" — validation catches a tertiary scored like a
//  primary, but only a person looking at the figure catches a tertiary that should not be there
//  at all.
//
//  STAGING ONLY, reached from the developer section of the More tab. Nothing here is reachable
//  by a user and nothing here writes.
//
//  THE UNMAPPED MARKER IS THE MOST IMPORTANT THING ON SCREEN. An unmapped exercise renders
//  identically to a broken one: a dark figure. Saying so explicitly is what stops half an hour
//  being spent debugging a renderer that is working perfectly. All 137 are mapped today, so the
//  marker is now an early warning for the next exercise added rather than a running tally.
//

import SwiftUI
import BullMuscleMap

struct MuscleInvolvementStudio: View {
    @Environment(\.dismiss) private var dismiss

    @State private var selectedId: UUID?
    @State private var figureAngle: Double = 0
    @State private var search = ""

    /// Every built-in, in `builtInTemplates` order — NOT `MuscleActivation.displayLifts`, which
    /// contains only the mapped ones. Seeing what is missing is half the job.
    private let catalog: [(id: UUID, name: String, icon: String)] =
        Exercise.builtInTemplates.map { (id: $0.id, name: $0.name, icon: $0.icon) }

    private var filtered: [(id: UUID, name: String, icon: String)] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return catalog }
        return catalog.filter { $0.name.lowercased().contains(query) }
    }

    private var involvement: [String: MuscleActivation.Involvement] {
        guard let selectedId else { return [:] }
        return MuscleActivation.byExercise[selectedId] ?? [:]
    }

    private var weights: [String: Float] {
        guard let selectedId else { return [:] }
        return MuscleActivation.coverageWeights(exerciseIds: [selectedId])
    }

    /// Strongest first, then alphabetically — the order someone reviewing the data reads in.
    private var rows: [(region: String, value: MuscleActivation.Involvement)] {
        involvement
            .map { (region: $0.key, value: $0.value) }
            .sorted {
                $0.value.tier == $1.value.tier
                    ? ($0.value.value == $1.value.value ? $0.region < $1.region
                                                        : $0.value.value > $1.value.value)
                    : $0.value.tier < $1.value.tier
            }
    }

    private var mappedCount: Int { MuscleActivation.byExercise.count }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                figure
                detail
                Divider().overlay(Color.white.opacity(0.08))
                list
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Muscle Involvement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Muscle Involvement")
                            .font(.interSemiBold(size: 15))
                            .foregroundStyle(.white)
                        Text("\(mappedCount) of \(catalog.count) mapped")
                            .font(.inter(size: 10))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Figure

    private var figure: some View {
        BullMuscleMapView(
            highlight: .weights(weights),
            softness: 0.5,
            angle: figureAngle,
            lockTilt: true,
            shade: 0.60,
            background: .black,
            tint: UIColor(Color.appAccent),
            autoRotate: false
        )
        .frame(height: 260)
        .animation(.easeInOut(duration: 0.35), value: selectedId)
        .overlay(alignment: .bottom) {
            HStack {
                MuscleMapFlipButton {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.easeInOut(duration: 0.45)) {
                        figureAngle = figureAngle == 0 ? 180 : 0
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: 200)
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if selectedId == nil {
            caption("Select an exercise")
        } else if rows.isEmpty {
            // SAID OUT LOUD. This is the common case right now, and an unmapped exercise is
            // visually identical to a rendering failure.
            caption("No muscles mapped — this exercise lights nothing", tint: .orange)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(rows, id: \.region) { row in
                        HStack(spacing: 4) {
                            Text(row.region)
                                .font(.inter(size: 10))
                                .foregroundStyle(.white.opacity(0.85))
                            // The number as written in the file, so a wrong one can be reported
                            // precisely rather than as "the shoulder looks a bit much".
                            Text(String(format: "%.2f", row.value.value))
                                .font(.interSemiBold(size: 10))
                                .foregroundStyle(row.value.tier.color)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(row.value.tier.color.opacity(0.14),
                                    in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 34)
            .padding(.vertical, 6)
        }
    }

    private func caption(_ text: String, tint: Color = .white.opacity(0.4)) -> some View {
        Text(text)
            .font(.inter(size: 11))
            .foregroundStyle(tint)
            .frame(height: 34)
            .padding(.vertical, 6)
    }

    // MARK: - List

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(filtered, id: \.id) { item in
                    let isMapped = MuscleActivation.byExercise[item.id] != nil
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        selectedId = item.id
                    } label: {
                        HStack(spacing: 12) {
                            Image(item.icon)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 28, height: 28)
                                .foregroundStyle(isMapped ? Color.appAccent : .white.opacity(0.22))

                            Text(item.name)
                                .font(.inter(size: 13))
                                .foregroundStyle(isMapped ? .white.opacity(0.9) : .white.opacity(0.4))
                                .lineLimit(1)

                            Spacer(minLength: 8)

                            if isMapped {
                                Text("\(MuscleActivation.byExercise[item.id]?.count ?? 0)")
                                    .font(.inter(size: 10))
                                    .foregroundStyle(.white.opacity(0.35))
                            } else {
                                Text("—")
                                    .font(.inter(size: 11))
                                    .foregroundStyle(.white.opacity(0.25))
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(selectedId == item.id
                                    ? Color.appAccent.opacity(0.10) : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .searchable(text: $search, prompt: "Search exercises")
    }
}
