//
//  TierProgressionWidget.swift
//  WeightApp
//
//  Created by Zach Mitchell on 3/25/26.
//

import SwiftUI
import Charts

struct TierProgressionWidget: View {
    let allEstimated1RM: [Estimated1RM]
    let bodyweight: Double
    let sex: BiologicalSex
    let isPremium: Bool
    let weightUnit: WeightUnit
    @Binding var showUpsell: Bool

    @State private var selectedExercise: String

    init(
        allEstimated1RM: [Estimated1RM],
        bodyweight: Double,
        sex: BiologicalSex,
        isPremium: Bool,
        weightUnit: WeightUnit,
        showUpsell: Binding<Bool>
    ) {
        self.allEstimated1RM = allEstimated1RM
        self.bodyweight = bodyweight
        self.sex = sex
        self.isPremium = isPremium
        self.weightUnit = weightUnit
        self._showUpsell = showUpsell
        self._selectedExercise = State(initialValue: TrendsCalculator.fundamentalExercises.first?.name ?? "Bench Press")
    }

    private var exerciseNames: [String] {
        TrendsCalculator.fundamentalExercises.map(\.name)
    }

    @State private var dataPoints: [TrendsCalculator.OneRMDataPoint] = []
    @State private var currentTier: StrengthTier = .novice

    var body: some View {
        if isPremium {
            WidgetCard(title: "Tier Progression", subtitle: "e1RM over time") {
                premiumContent
            } trailing: {
                exercisePicker
            }
            .task(id: "\(allEstimated1RM.count)-\(selectedExercise)") {
                dataPoints = TrendsCalculator.oneRMProgression(from: allEstimated1RM, exerciseName: selectedExercise)
                if let latest = dataPoints.last {
                    currentTier = StrengthTierData.tierForExercise(
                        name: selectedExercise,
                        e1rm: latest.value,
                        bodyweight: bodyweight,
                        sex: sex
                    )
                } else {
                    currentTier = .novice
                }
            }
        } else {
            lockedContent
        }
    }

    // MARK: - Premium Content

    @ViewBuilder
    private var premiumContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if dataPoints.isEmpty {
                EmptyWidgetState(
                    icon: "chart.line.uptrend.xyaxis",
                    message: "Log sets for \(selectedExercise) to see tier progression"
                )
            } else {
                tierChart(
                    dataPoints: dataPoints,
                    exercise: selectedExercise,
                    bw: bodyweight,
                    userSex: sex,
                    showAllTiers: false
                )
            }
        }
    }

    // MARK: - Locked Content

    private var lockedContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            exercisePicker
            tierChart(
                dataPoints: Self.fakeDataPoints,
                exercise: "Bench Press",
                bw: 180,
                userSex: .male,
                showAllTiers: true,
                fakeBandOpacity: 0.20,
                lineColor: StrengthTier.advanced.color
            )
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.14))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .premiumLocked(
            title: "Unlock Tier Progression",
            subtitle: "Track your strength journey through the tiers",
            feature: "tier_progression",
            showUpsell: $showUpsell
        )
    }

    // MARK: - Exercise Picker

    private var exercisePicker: some View {
        Menu {
            ForEach(exerciseNames, id: \.self) { name in
                Button(name) {
                    selectedExercise = name
                }
            }
        } label: {
            HStack {
                Text(selectedExercise)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isPremium ? currentTier.color : StrengthTier.advanced.color)

                Image(systemName: "chevron.down")
                    .font(.caption)
                    .foregroundStyle(isPremium ? currentTier.color : StrengthTier.advanced.color)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(white: 0.2))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Chart

    /// Thin wrapper over `TierProgressionChart`, which is where the bands and the y domain now
    /// live — see that file for why they moved. Kept as a function so the two call sites below
    /// read unchanged.
    private func tierChart(
        dataPoints: [TrendsCalculator.OneRMDataPoint],
        exercise: String,
        bw: Double,
        userSex: BiologicalSex,
        showAllTiers: Bool,
        fakeBandOpacity: Double? = nil,
        lineColor: Color? = nil
    ) -> some View {
        TierProgressionChart(
            dataPoints: dataPoints,
            exerciseName: exercise,
            bodyweight: bw,
            sex: userSex,
            currentTier: currentTier,
            showAllTiers: showAllTiers,
            fakeBandOpacity: fakeBandOpacity,
            lineColor: lineColor
        )
    }

    // MARK: - Fake Data (locked state)

    private static let fakeDataPoints: [TrendsCalculator.OneRMDataPoint] = {
        let calendar = Calendar.current
        let now = Date()
        let points: [(monthsAgo: Int, value: Double, isPR: Bool)] = [
            (6, 95, true),
            (5, 115, true),
            (4, 135, true),
            (3, 165, true),
            (2, 200, true),
            (1, 245, true),
            (0, 275, true),
        ]
        return points.map { p in
            TrendsCalculator.OneRMDataPoint(
                date: calendar.date(byAdding: .month, value: -p.monthsAgo, to: now)!,
                value: p.value,
                isPR: p.isPR
            )
        }
    }()
}
