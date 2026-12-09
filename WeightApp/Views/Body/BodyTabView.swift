//
//  BodyTabView.swift
//  WeightApp
//
//  Top-level Body tab — the anatomical reading of "what have I trained?".
//
//  A WHOLE TAB RATHER THAN A WIDGET, and that is the entire reason this exists. The 3D figure
//  first went in at the top of the Analytics feed, where it was the tallest thing on a tab of
//  eleven widgets and every iteration on it disturbed a surface the user relies on. Analytics has
//  been reverted to exactly what it shipped as — Progress Card, history button, the original
//  five-icon Training Status widget — and the figure moved here, where it can be rebuilt without
//  risk to any of that.
//
//  THIS TAB CURRENTLY OCCUPIES ANALYTICS' SLOT IN THE BAR. iPhone shows five tab items; a sixth
//  makes UIKit collapse the overflow into its own system "More" list, which would both clash with
//  the app's existing More tab and nest `MoreView` inside a navigation controller it was never
//  written for. So this is a swap, not an addition. `AppTab.analytics` still exists and
//  `AnalyticsTabView` is untouched — restoring it is uncommenting one entry in `ContentView` and
//  one in `CheckInView`. See the notes at both sites.
//
//  Deliberately thin. The queries live here and the content lives in `BodyMapWidget`, so iterating
//  on the figure does not mean reading past a fetch descriptor.
//

import SwiftUI
import SwiftData

struct BodyTabView: View {
    @Binding var selectedTab: AppTab

    // SAME WINDOW AS ANALYTICS (`AnalyticsView.queryMonths`). Momentum only looks back 14 days, so
    // six months is far more than this needs — but matching means the two tabs read from identical
    // data and cannot disagree about a lift's heat, which is the one thing a user would notice.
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

    // MARK: - Premium gate

    @Query private var entitlementRecords: [EntitlementGrant]

    /// Mirrors `BodyMapAccess.previewSpent` into view state so the gate re-resolves when it flips.
    /// `UserDefaults` is not observable, so reading it directly would leave the tab looking
    /// unlocked until something else happened to redraw.
    @State private var previewSpent = BodyMapAccess.previewSpent
    @State private var showPaywall = false
    /// The ten-second countdown. Held so a second touch cannot start a second one.
    @State private var previewCountdown: Task<Void, Never>?

    /// Same expression as every other gated surface, overrides included — see `AnalyticsView`.
    private var isPremium: Bool {
        if FreeOverride.isEnabled { return false }
        return PremiumOverride.isEnabled || EntitlementGrant.isPremium(entitlementRecords)
    }

    private var gate: BodyMapGate {
        BodyMapGate.resolve(isPremium: isPremium, previewSpent: previewSpent)
    }

    var body: some View {
        NavigationStack {
            // NO SCROLL VIEW. The tab has exactly one thing on it, so there is nothing to scroll
            // past — and an outer scroll view actively fought the figure, whose own pan gesture had
            // to win horizontal drags while yielding vertical ones. With nothing to yield to, that
            // conflict stops existing.
            //
            // The widget fills the tab instead: the figure's viewport is now flexible and absorbs
            // whatever height is left after the lift row, so there is no fixed number to re-tune
            // per device. See `BodyMapWidget`.
            // THE GEOMETRY READER IS HERE TO MEASURE, and it has to sit OUTSIDE the view that
            // ignores the safe area — otherwise there is nothing left to measure. A `TabView`
            // child's bottom safe-area inset is the tab bar plus the home indicator, which is
            // exactly how far the card has to reach to touch the screen's edge.
            //
            // Measured rather than hardcoded because it is not one number: 49 + 34 on a notched
            // iPhone, 49 + 0 on an SE, different again on iPad. A constant would leave a black
            // stripe on some devices and overshoot on others.
            GeometryReader { proxy in
                BodyMapWidget(
                    allSets: allSets,
                    allEstimated1RM: allEstimated1RM,
                    bottomInset: proxy.safeAreaInsets.bottom,
                    // FULL WHEN LOCKED. The lock is the one state nobody chose to be in, so it gets
                    // the reading with the most on screen: Full lights all 37 groups in their own
                    // hues, where Coverage and Trained are mostly dark for a reader with little
                    // history — and a blurred dark figure under a lock reads as an error rather
                    // than as something worth buying.
                    initialReading: gate == .locked ? .anatomy : .coverage
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                // THE CARD NOW RUNS UNDER THE TAB BAR. There is no bottom padding at all and the
                // safe area is ignored, so the card reaches the physical bottom of the screen and
                // the list is clipped by the tab bar rather than by a card edge — which is what
                // makes rows read as passing behind it rather than as stopping.
                //
                // The list compensates internally so the last row is still reachable; see
                // `LiftListSection`.
                .ignoresSafeArea(.container, edges: .bottom)
                // THE LOCK GOES ON THE WIDGET, INSIDE THE GEOMETRY READER, so it covers exactly the
                // card — including the strip under the tab bar the card deliberately runs beneath.
                // Applied outside, it would stop at the safe area and leave a sharp unblurred band
                // at the bottom of an otherwise frosted tab.
                .modifier(
                    BodyMapLockModifier(
                        isLocked: gate == .locked,
                        showPaywall: $showPaywall
                    )
                )
                // ANY TOUCH STARTS THE CLOCK, which is why this is one gesture on the whole tab
                // rather than a callback per control. "Scrolls, rotates, taps a muscle, picks a
                // reading, toggles a lift" is every interactive element on the screen, and a
                // minimum-distance-zero drag sees all of them on touch-down. Simultaneous, so it
                // observes without competing — the figure's own pan and the list's scroll both
                // still work.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in startPreviewCountdown() },
                    including: gate == .preview ? .all : .subviews
                )
            }
            .background(Color.black)
            .navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(isPresented: $showPaywall, onDismiss: spendPreview) {
                // Through the presenter like every other CTA, rather than naming the body-map
                // design directly. It is tempting to pin this one — it is the screen that sells
                // this tab — but a reader who meets two different paywalls depending on which lock
                // they tapped is the exact problem the presenter exists to remove.
                PremiumPaywall(source: paywallSource) { _ in showPaywall = false }
            }
            // A TAB SWITCH CANCELS AN UNSPENT COUNTDOWN. Without this, a reader who touches the tab
            // and leaves gets the paywall thrown at them from wherever they went next — the same
            // failure the timer starting on touch rather than on appear was meant to avoid.
            .onDisappear {
                previewCountdown?.cancel()
                previewCountdown = nil
            }
        }
    }

    // MARK: - Gate behaviour

    /// Which funnel row this presentation belongs in.
    ///
    /// TWO SOURCES FOR ONE SCREEN, because they are two different events: the preview expiring is
    /// unprompted, and tapping the lock is a tap by someone who has already seen it. Averaging them
    /// would make both numbers meaningless — see the notes on the cases.
    private var paywallSource: SubscriptionConfig.UpsellSource {
        gate == .locked ? .lockedBodyMap : .bodyMapPreviewExpired
    }

    /// Starts the free look's countdown, once.
    private func startPreviewCountdown() {
        guard gate == .preview, previewCountdown == nil else { return }
        previewCountdown = Task {
            try? await Task.sleep(nanoseconds: UInt64(BodyMapAccess.previewSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run { showPaywall = true }
        }
    }

    /// Called when the paywall closes, however it closed.
    ///
    /// SPENT ON DISMISSAL, NOT ON PRESENTATION. If it were marked when the paywall opened, a reader
    /// who bought would momentarily be both premium and spent — harmless today because premium
    /// outranks it, but it would also mean a crash or a backgrounding during the paywall silently
    /// consumed the look without the reader ever having seen the offer resolve.
    ///
    /// Marked even on a purchase, deliberately: the flag records that the free look happened, and
    /// `BodyMapGate` ignores it entirely while premium is live. Writing it unconditionally keeps
    /// one path instead of two, and it is the correct value if the subscription ever lapses.
    private func spendPreview() {
        previewCountdown?.cancel()
        previewCountdown = nil
        guard !BodyMapAccess.previewSpent else { return }
        BodyMapAccess.previewSpent = true
        previewSpent = true
    }
}

// MARK: - Lock

/// The Body Map's locked state.
///
/// A MODIFIER RATHER THAN AN `if` AROUND THE CONTENT, so the widget is built once either way. Two
/// branches would give SwiftUI two different view identities, and switching between them on
/// purchase would tear down the figure and pay for the 14.6MB vertex bake again — a reader who has
/// just bought premium would watch the thing they bought disappear and reload.
///
/// `premiumLocked` DOES THE WORK. Blur, dim, lock glyph, title, CTA and tap-anywhere are all its
/// behaviour, shared with the Analytics widgets — so the Body Map's lock looks like the locks the
/// reader has already met rather than like a bespoke screen.
private struct BodyMapLockModifier: ViewModifier {
    let isLocked: Bool
    @Binding var showPaywall: Bool

    func body(content: Content) -> some View {
        if isLocked {
            content.premiumLocked(
                title: "Unlock the Body Map",
                // NAMES WHAT IT DOES, NOT WHAT IT IS. "A 3D muscle map" describes the object; what
                // a reader is buying is two readings of their own body.
                //
                // ONE CLAUSE PER READING, and they are the two that answer a question. Coverage
                // says which muscle groups the lifts you have chosen can reach — so its useful form
                // is the inverse, the ones they never touch. Trained says what you have actually
                // worked inside the last fortnight. Full is the reference atlas and is deliberately
                // left out: it is the most impressive thing on the tab and the least useful, so
                // selling on it would promise a diagram rather than an answer.
                //
                // "GAPS" AND "NOT TRAINED LATELY" ARE THE APP'S OWN WORDS — the paywall this opens
                // already says "YOUR GAPS TODAY" over the same list, and the Trained scale runs
                // "Due" to "Worked" over fourteen days. A reader who buys meets both phrases again
                // within one screen, which is what makes a subtitle a promise rather than a pitch.
                subtitle: "See where your gaps are and what needs to be trained",
                // 7, DOWN FROM 14. The house value for a locked widget is 6 and nothing else goes
                // past it; 14 did not read as "blurred", it read as "broken". One point above the
                // default because the figure is a single large smooth object rather than text and
                // rows — it needs slightly more to stop looking merely out of focus — but the point
                // of a teaser is that the thing is recognisably there.
                blurRadius: 5,
                feature: "body_map",
                showUpsell: $showPaywall
            )
        } else {
            content
        }
    }
}
