//
//  AnalyticsView.swift
//  WeightApp
//
//  Created by Zach Mitchell on 2/6/26.
//

import SwiftUI
import SwiftData

struct AnalyticsView: View {
    private static let queryMonths = -6

    private static var setsDescriptor: FetchDescriptor<LiftSet> {
        let cutoff = Calendar.current.date(byAdding: .month, value: queryMonths, to: Date())!
        return FetchDescriptor<LiftSet>(
            predicate: #Predicate { !$0.deleted && $0.createdAt >= cutoff },
            sortBy: [SortDescriptor(\.createdAt)]
        )
    }
    @Query(setsDescriptor) private var allSets: [LiftSet]

    private static var estimated1RMsDescriptor: FetchDescriptor<Estimated1RM> {
        let cutoff = Calendar.current.date(byAdding: .month, value: queryMonths, to: Date())!
        return FetchDescriptor<Estimated1RM>(
            predicate: #Predicate { !$0.deleted && $0.createdAt >= cutoff }
        )
    }
    @Query(estimated1RMsDescriptor) private var allEstimated1RM: [Estimated1RM]

    @Query(filter: #Predicate<Exercise> { !$0.deleted }, sort: \Exercise.createdAt) private var exercises: [Exercise]

    @Query private var entitlementRecords: [EntitlementGrant]
    @Query private var userPropertiesArray: [UserProperties]
    @Environment(\.modelContext) private var modelContext
    @State private var showUpsell = false

    // Static flag to track if we've ever loaded (persists across view recreation)
    private static var hasEverLoaded = false
    @State private var isLoaded = AnalyticsView.hasEverLoaded

    private var isPremium: Bool {
        if FreeOverride.isEnabled { return false }
        return PremiumOverride.isEnabled || EntitlementGrant.isPremium(entitlementRecords)
    }

    private var userProperties: UserProperties? {
        userPropertiesArray.first
    }

    /// Page index for the Advanced Analytics feature in the upsell carousel
    private var analyticsUpsellPage: Int {
        SubscriptionConfig.upsellPage(for: SubscriptionConfig.analyticsTitle)
    }

    var body: some View {
        Group {
            if isLoaded {
                ScrollView {
                    LazyVStack(spacing: 16) {
                        // First widget on purpose. Every other one here reports what has
                        // already happened; this is the only one that answers a question
                        // about today, and it is the same signal the Session generator picks
                        // lifts from — so putting it up top makes the app's own reasoning
                        // visible rather than hidden behind a Generate button.
                        LiftMomentumWidget(allSets: allSets, allEstimated1RM: allEstimated1RM)

                        MonthlySnapshotWidget(allSets: allSets, allEstimated1RM: allEstimated1RM)

                        FrequencyCalendarWidget(allSets: allSets, isPremium: isPremium, showUpsell: $showUpsell)

                        TierProgressionWidget(
                            allEstimated1RM: allEstimated1RM,
                            bodyweight: userProperties?.bodyweight ?? 200.0,
                            sex: BiologicalSex(rawValue: userProperties?.biologicalSex ?? "male") ?? .male,
                            isPremium: isPremium,
                            weightUnit: userProperties?.preferredWeightUnit ?? .lbs,
                            showUpsell: $showUpsell
                        )

                        OneRMProgressionWidget(allEstimated1RM: allEstimated1RM, allExerciseNames: exercises.map(\.name))

                        WeeklyVolumeWidget(allSets: allSets, weightUnit: userProperties?.preferredWeightUnit ?? .lbs, isPremium: isPremium, showUpsell: $showUpsell)

                        ExerciseVolumeWidget(allSets: allSets, weightUnit: userProperties?.preferredWeightUnit ?? .lbs, isPremium: isPremium, showUpsell: $showUpsell)

                        SetIntensityWidget(allSets: allSets, allEstimated1RM: allEstimated1RM, weightUnit: userProperties?.preferredWeightUnit ?? .lbs, isPremium: isPremium, showUpsell: $showUpsell)

                        PRTimelineWidget(allEstimated1RM: allEstimated1RM, isPremium: isPremium, showUpsell: $showUpsell, weightUnit: userProperties?.preferredWeightUnit ?? .lbs)

                        // Last on purpose: its height grows with every exercise the
                        // user has ever logged, so it's the most verbose widget here.
                        TrainingRecencyWidget(allSets: allSets, isPremium: isPremium, showUpsell: $showUpsell)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .padding(.bottom, 16)
                }
                .fullScreenCover(isPresented: $showUpsell) {
                    PremiumPaywall(source: .lockedAnalytics) { _ in showUpsell = false }
                }
            } else {
                VStack {
                    Spacer()
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: Color.appAccent))
                    Spacer()
                }
            }
        }
        .background(Color.black)
        .task {
            guard !isLoaded else { return }
            // Small delay to allow tab switch animation to complete
            try? await Task.sleep(nanoseconds: 50_000_000) // 50ms
            await MainActor.run {
                AnalyticsView.hasEverLoaded = true
                isLoaded = true
            }
        }
    }
}
