//
//  MoreHistoryScreen.swift
//  WeightApp
//
//  The set history as a destination of its own, pushed from the More tab.
//
//  WHY A WRAPPER AND NOT JUST `HistoryView`. `HistoryView` takes `isDeleteModeActive` as a
//  `Binding` — it renders the delete affordances but does not own the mode — so somebody above it
//  has to hold that state and offer the control that flips it. That somebody used to be
//  `AnalyticsTabView`, which drew a custom header with a back button, a title and a minus-circle
//  toggle. Pushed into the More tab's own `NavigationStack`, the back button and title come free
//  and only the toggle needs a home: the toolbar.
//
//  `AnalyticsTabView` is untouched and still carries its version, because it is the revert path for
//  putting Analytics back in the tab bar.
//

import SwiftUI

struct MoreHistoryScreen: View {
    @ObservedObject var selectedSetData: SelectedSetData
    @Binding var selectedTab: AppTab
    let weightUnit: WeightUnit

    @State private var isDeleteModeActive = false

    var body: some View {
        HistoryView(
            selectedSetData: selectedSetData,
            selectedTab: $selectedTab,
            // Always true here: in the Analytics tab this view shared its parent with the feed and
            // had to be told when it was the one on screen. As a pushed destination, being built at
            // all means being visible.
            isVisible: true,
            weightUnit: weightUnit,
            isDeleteModeActive: $isDeleteModeActive
        )
        .background(Color.black)
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    isDeleteModeActive.toggle()
                } label: {
                    // Same glyph and the same red-when-armed treatment the Analytics header used,
                    // so the control is recognisable to anyone who has met it there.
                    Image(systemName: isDeleteModeActive ? "minus.circle.fill" : "minus.circle")
                        .font(.title3)
                        .foregroundStyle(isDeleteModeActive ? .red : Color.appAccent)
                }
                .accessibilityLabel(isDeleteModeActive ? "Finish deleting sets" : "Delete sets")
            }
        }
        // LEAVING DISARMS IT. Delete mode is a loaded state, and a screen that remembers it between
        // visits hands someone a tap-to-delete list they did not ask for.
        .onDisappear { isDeleteModeActive = false }
    }
}
