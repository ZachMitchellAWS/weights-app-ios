//
//  ContentView.swift
//  WeightApp
//
//  Created by Zach Mitchell on 1/13/26.
//

import SwiftUI
import Combine
import Sentry

class SelectedSetData: ObservableObject {
    @Published var exerciseId: UUID?
    @Published var reps: Int?
    @Published var weight: Double?
    @Published var shouldPopulate: Bool = false
    @Published var pendingScrollToStrengthTop: Bool = false
    @Published var pendingScrollToMilestones: Bool = false
    @Published var pendingShowSettings: Bool = false
}

struct LazyView<Content: View>: View {
    let build: () -> Content
    init(_ build: @autoclosure @escaping () -> Content) { self.build = build }
    var body: some View { build() }
}

struct ContentView: View {
    @ObservedObject var authViewModel: AuthViewModel
    var initialExerciseId: UUID? = nil

    @State private var selectedTab: AppTab = .lift
    @StateObject private var selectedSetData = SelectedSetData()
    private let hapticFeedback = UIImpactFeedbackGenerator(style: .light)
    @ObservedObject private var notificationRouter = NotificationRouter.shared

    /// One label for every tab, so a tab whose icon is an asset rather than an SF Symbol needs no
    /// call site of its own. `Label(_:image:)` applies the tab bar's own tint to a
    /// template-rendered asset exactly as it does to a symbol, which is what makes the Body tab's
    /// figure light up and dim with the rest of them.
    @ViewBuilder
    private func tabLabel(_ tab: AppTab) -> some View {
        switch tab.icon {
        case .system(let name):
            Label(tab.label, systemImage: name)
        case .asset(let name):
            Label(tab.label, image: name)
        }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            LazyView(StrengthTabView(selectedSetData: selectedSetData, selectedTab: $selectedTab))
                .tabItem { tabLabel(.strength) }
                .tag(AppTab.strength)

            LazyView(ProgramTabView(selectedTab: $selectedTab))
                .tabItem { tabLabel(.session) }
                .tag(AppTab.session)

            Group {
                if UITestMode.isEnabled {
                    LegacyCheckInView(selectedSetData: selectedSetData, initialExerciseId: initialExerciseId, selectedTab: $selectedTab)
                } else {
                    CheckInView(selectedSetData: selectedSetData, selectedTab: $selectedTab)
                }
            }
                .tabItem { tabLabel(.lift) }
                .tag(AppTab.lift)

            // ANALYTICS IS TEMPORARILY OUT OF THE BAR — 2026-11-20 — so the Body tab can be
            // built without disturbing it. iPhone shows five tab items and a sixth makes UIKit
            // collapse the overflow into its own system "More" list, which would clash with the
            // app's More tab, so this had to be a swap rather than an addition.
            //
            // `AnalyticsTabView` and `AnalyticsView` are untouched and `AppTab.analytics` still
            // exists. TO RESTORE: delete the Body entry below, uncomment these three lines, and
            // uncomment the matching "View Full Analytics" button in `CheckInView`.
            //
            // LazyView(AnalyticsTabView(selectedSetData: selectedSetData, selectedTab: $selectedTab))
            //     .tabItem { tabLabel(.analytics) }
            //     .tag(AppTab.analytics)

            LazyView(BodyTabView(selectedTab: $selectedTab))
                .tabItem { tabLabel(.body) }
                .tag(AppTab.body)

            MoreView(authViewModel: authViewModel, selectedSetData: selectedSetData, selectedTab: $selectedTab)
                .tabItem { tabLabel(.more) }
                .tag(AppTab.more)
        }
        .tint(Color.appAccent)
        .toolbarBackground(Color.black, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .onChange(of: selectedSetData.pendingShowSettings) { _, pending in
            if pending {
                selectedTab = .more
            }
        }
        // A tapped session reminder lands on the Lift tab. Handled here rather than in
        // the tap handler because AppDelegate has no access to the tab selection.
        .onChange(of: notificationRouter.pendingDestination) { _, destination in
            guard destination == .liftTab else { return }
            selectedTab = .lift
            notificationRouter.pendingDestination = nil
        }
        .onAppear {
            // Covers a cold launch from a notification tap, where the destination is
            // published before this view exists to observe the change.
            if notificationRouter.pendingDestination == .liftTab {
                selectedTab = .lift
                notificationRouter.pendingDestination = nil
            }
            // A new user's first Lift tab means they got past the post-onboarding paywall. This
            // view only mounts once the post-auth flow has ended, and it opens on the Lift tab.
            // A no-op unless this install just finished onboarding — see `armFirstLiftTabSeen`.
            if selectedTab == .lift { SyncService.shared.recordFirstLiftTabSeenIfArmed() }
        }
        .onChange(of: selectedTab) { _, newTab in
            hapticFeedback.impactOccurred()
            let crumb = Breadcrumb(level: .info, category: "navigation")
            crumb.message = "Tab: \(newTab.analyticsName)"
            SentrySDK.addBreadcrumb(crumb)
            AmplitudeService.shared.track(.tabSwitched(tab: newTab.analyticsName))
            if newTab == .lift { SyncService.shared.recordFirstLiftTabSeenIfArmed() }
        }
    }
}
