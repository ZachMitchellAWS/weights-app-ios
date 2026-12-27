import SwiftUI
import SwiftData
import Sentry
import StoreKit

/// Global-space bottom edge of the auto-highlighted "next" set row, and top edge of the
/// floating log bar. Together they answer one question: has the row the app just moved the
/// highlight to slid underneath the log bar where the user cannot see it?
///
/// FEATURE: next-set auto-nudge. Everything for it is tagged `NEXT-SET NUDGE` so it can be
/// pulled out in one pass if it proves more hindrance than help.
struct NextSetRowMaxYKey: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

struct LogBarMinYKey: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

struct ScrollViewportKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Tags the highlighted row for `scrollTo` and reports its bottom edge.
///
/// A modifier rather than inline chrome so the row's own view code stays about the row.
/// `.id()` is applied unconditionally-but-only-when-next: an id that jumps between rows as
/// the highlight advances is exactly what `scrollTo` needs to follow it.
struct NextSetRowTracker: ViewModifier {
    let isNext: Bool
    let id: String

    func body(content: Content) -> some View {
        if isNext {
            content
                .id(id)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: NextSetRowMaxYKey.self,
                                               value: geo.frame(in: .global).maxY)
                    }
                )
        } else {
            content
        }
    }
}

struct CheckInView: View {
    @Environment(\.modelContext) private var modelContext

    /// How many months of Estimated1RM history to query for hybrid e1RM lookups.
    private static let e1rmQueryMonths = -3

    private static var estimated1RMsDescriptor: FetchDescriptor<Estimated1RM> {
        let cutoff = Calendar.current.date(byAdding: .month, value: e1rmQueryMonths, to: Date())!
        return FetchDescriptor<Estimated1RM>(
            predicate: #Predicate { !$0.deleted && $0.createdAt >= cutoff },
            sortBy: [SortDescriptor(\.createdAt)]
        )
    }

    @Query(filter: #Predicate<Exercise> { !$0.deleted }, sort: \Exercise.createdAt) private var exercises: [Exercise]
    @Query(filter: #Predicate<LiftSet> { !$0.deleted }) private var allLiftSets: [LiftSet]
    @Query private var userPropertiesItems: [UserProperties]
    @Query(filter: #Predicate<SetPlan> { !$0.deleted }) private var allPlans: [SetPlan]
    @Query(filter: #Predicate<ExerciseGroup> { !$0.deleted }) private var allGroups: [ExerciseGroup]
    @Query private var entitlementRecords: [EntitlementGrant]
    @Query(estimated1RMsDescriptor) private var allEstimated1RM: [Estimated1RM]

    @ObservedObject var selectedSetData: SelectedSetData
    @ObservedObject private var syncService = SyncService.shared
    @Binding var selectedTab: AppTab

    // MARK: - State

    @State private var selectedLiftIndex: Int = 0

    /// Due-to-Worked score per exercise, 0...1, for the Your Lifts tray's icon tints.
    ///
    /// CACHED, not computed in `body`. `heatByExercise` is an O(sets) scan and the tray re-renders
    /// on every selection change, every set logged and every keystroke in the panel below it.
    /// Derived in the same `.task(id:)` that already produces `strengthTierResult`, whose key —
    /// group id, e1RM count, set count — is exactly what this depends on too.
    @State private var liftHeat: [UUID: Double] = [:]

    /// User-arranged order for the Your Lifts tray. Observed so a drop redraws the grid.
    @ObservedObject private var liftOrder = YourLiftsOrder.shared

    /// Cell currently under a drag, for the insertion feedback. Nil when nothing is being dragged
    /// over the grid.
    @State private var liftDropTarget: UUID?

    /// Hides the tray's selected-cell treatment WITHOUT changing the selection.
    ///
    /// Tapping the already-selected cell sets this, which drops the border and the accent label
    /// while the focused panel below carries on showing the same lift. It is a view-only state on
    /// purpose: the alternative — an actual deselection — would leave the panel describing a lift
    /// nothing in the tray claims, or force the panel to empty, and neither is what "just make the
    /// border go away" means.
    ///
    /// Cleared whenever the selection genuinely moves, so a new pick always announces itself.
    @State private var isLiftSelectionMuted = false

    /// Whether the exercise card's figure is turning on its own.
    ///
    /// RESTARTS ON EVERY NEW EXERCISE, and stops only when the user takes hold of the figure — the
    /// flip button, a drag, or a pinch. It was a one-shot that ended at the first selection, which
    /// meant the rotation only ever showed the first lift you looked at; a new subject deserves the
    /// same look around, and the figure is the one thing on the card that changes completely when
    /// the selection does.
    ///
    /// It is NOT stopped by anything else: logging a set, editing the group, scrolling. Only a
    /// deliberate turn means "I will do this myself".
    @State private var isFigureIdle = true

    /// Whether the Your Lifts icons are tinted by training recency instead of plain accent.
    ///
    /// OFF BY DEFAULT, which is the change: the heat ramp spends the icon's entire colour channel
    /// on one reading, and a tray of greys and half-ambers is a worse answer to "which lift am I
    /// picking" than five identical accent glyphs. It is a lens you turn on, not the resting state.
    ///
    /// `@AppStorage` rather than `@State` — a display preference that reset on every launch would
    /// have to be re-enabled by anyone who wanted it, which is most of the reason they would stop.
    @AppStorage("liftTrayShowsRecency") private var showsRecencyTint = false

    /// How much of the Your Lifts tray is showing. See `LiftsTrayHeight`.
    ///
    /// THE STORED CHOICE, NOT NECESSARILY WHAT IS DRAWN. Read `effectiveLiftsTrayHeight` for that:
    /// a remembered `.expanded` is shown as `.default` while there is nothing beyond two rows to
    /// reveal. Restored from `LiftsTrayHeight.persisted` on appear.
    @State private var liftsTrayHeight: LiftsTrayHeight = .default

    /// Facing angle for the focused panel's figure, front (0) or back (180). Independent of the
    /// Body tab's — the two figures are different instances answering different questions, and a
    /// shared heading would make turning one silently turn the other.
    @State private var focusedFigureAngle: Double = 0

    @State private var viewingDate = Calendar.current.startOfDay(for: Date())
    @State private var setsForExercise: [LiftSet] = []
    @State private var estimated1RMsForExercise: [Estimated1RM] = []
    @State private var weight: Double = 92.5
    @State private var reps: Int = 6
    @State private var showAccessories = false
    @State private var selectedAccessoryId: UUID? = nil
    @State private var isAccessoryMode = false
    @State private var showHub = false

    /// Presents the Your Lifts membership editor — what the tray's plus now opens.
    @State private var showYourLiftsEditor = false
    /// LEGACY GROUPS. The custom group the tray's plus is editing, when a custom group is the
    /// active one. See `hasLegacyCustomGroups`.
    @State private var editingCustomGroup: ExerciseGroup?
    /// LEGACY GROUPS. Presents `GroupEditorView` (switch, create, edit, rename, delete).
    @State private var showGroupManager = false
    /// The standalone set-plan catalog, split out of the Hub. `showSetPlanCatalog` opens it;
    /// `sessionPlanItem` decides whether a selection lands on the session or the global
    /// default, so no second flag is needed to tell the two cases apart.
    @State private var showSetPlanCatalog = false

    // SESSION CELEBRATION -------------------------------------------------------------
    /// What the celebration card is showing, if anything.
    ///
    /// Carries its OWN copy of the items rather than reading `sessionStore.items` live. The
    /// session CTA calls `finish()`, which empties that array — and the card is still
    /// animating out at that moment, so a live read collapsed the chain to nothing mid-fade.
    /// A snapshot is also simply correct: this card describes the session as it was when the
    /// set landed.
    ///
    /// One optional holding both, rather than a kind plus a separate array, so the two can
    /// never disagree about what is on screen.
    private struct SessionCelebrationState {
        let kind: SessionCelebrationCard.Kind
        let items: [ProgramSessionStore.Item]
    }
    @State private var sessionCelebration: SessionCelebrationState?
    // ----------------------------------------------------------------------------------
    @State private var hubSection: HubSection = .exercises
    @State private var hubDeepLinkExerciseId: UUID? = nil
    @State private var hubSelectedExerciseId: UUID? = nil
    /// FIXED TO YOUR LIFTS for everyone except accounts with custom groups, whose
    /// `legacyGroupMenu` and group manager can switch it (see `hasLegacyCustomGroups`). Still
    /// reset to Your Lifts on every cold start, for them too.
    ///
    /// Still `@State` rather than a `let` because `$activeGroupId` is handed to `HubView`, and
    /// because the dead `groupSelector` revival block reads and writes it. Both of its former
    /// live writers are gone: the Hub's Groups tab is hidden, and `navigateToTierExercise` now
    /// selects within this group instead of swapping to Strength Tier.
    @State private var activeGroupId: UUID = CheckInView.restoredActiveGroupId()

    // Weight/Reps picker state
    @State private var showWeightPicker = false
    @State private var showRepsPicker = false
    @State private var calculatorTokens: [String] = []
    @State private var currentCalcInput: String = ""
    @State private var repsInput: String = ""
    @State private var weightInputIsFirstKeypress = false
    @State private var repsInputIsFirstKeypress = false

    // Progress options state
    @State private var showExpandedProgressOptions = false
    @State private var sortColumn: SortColumn = .gain
    @State private var sortAscending = true
    @State private var columnHighlighted = false
    @State private var weightDelta: Double = 5.0
    @State private var initialWeightDelta: Double = 5.0
    @State private var repRangeDebounceTask: Task<Void, Never>?

    // Overlay state
    @State private var showSubmitOverlay = false
    @State private var overlayDidIncrease = false
    @State private var overlayDelta: Double = 0
    @State private var overlayNew1RM: Double = 0
    @State private var overlayIntensityColor: Color = .setEasy
    @State private var overlayIntensityLabel: String = "Easy"
    @State private var overlayIsMilestone = false
    /// Third overlay state: the first post-unlock progress set on a fundamental. Once ever.
    @State private var overlayIsFirstProgress = false
    @State private var overlayFirstProgressIcon = ""
    @State private var overlayFirstProgressName = ""
    /// ANALYTICS ONLY. The card is deliberately tier-agnostic and never displays this, but
    /// which tier a user is on when they first progress is worth knowing.
    @State private var overlayFirstProgressTier: StrengthTier = .none
    @State private var overlayMilestoneTier: StrengthTier = .novice
    @State private var overlayMilestoneExerciseIcon: String = ""
    @State private var overlayMilestoneExerciseName: String = ""
    @State private var overlayMilestoneTargetLabel: String = ""

    // Sync overlay state
    @State private var showSyncOverlay = false
    @State private var syncOverlayDismissed = false
    @State private var showSyncDismissConfirmation = false
    @State private var syncPulsePhase = false
    @State private var showSyncFailedAlert = false

    // Tier journey overlay state
    @AppStorage("hasSeenTierIntro") private var hasSeenTierIntro = false
    @State private var showTierJourneyOverlay = false
    @State private var tierJourneyMode: TierJourneyMode = .intro
    // Hide the tier name on the completion overlay only for the first (starting-tier) unlock.
    @State private var tierJourneyHideTierName = false
    @State private var suppressTierDisplay = false

    // TIER GUIDE EXPERIMENT — see `TierGuideExperiment` (APIConfig.swift). Delete this block
    // and every other `// TIER GUIDE EXPERIMENT` line to revert.
    @AppStorage(TierGuideExperiment.key) private var tierGuideStoredFlag = true  // TIER GUIDE EXPERIMENT
    @Namespace private var tierGuideNS  // TIER GUIDE EXPERIMENT
    /// Which surface the open journey card was raised from, for analytics.  // TIER GUIDE EXPERIMENT
    @State private var tierGuideJourneySurface: TierGuideSurface?  // TIER GUIDE EXPERIMENT (nil = raised automatically)
    private var tierGuideEnabled: Bool { TierGuideExperiment.enabled(stored: tierGuideStoredFlag) }  // TIER GUIDE EXPERIMENT
    /// `.completion` (later tier-ups) always stays on `TierJourneyOverlay`.  // TIER GUIDE EXPERIMENT
    private var tierGuideOwnsJourneyCard: Bool {  // TIER GUIDE EXPERIMENT
        guard tierGuideEnabled else { return false }  // TIER GUIDE EXPERIMENT
        if case .completion = tierJourneyMode { return false }  // TIER GUIDE EXPERIMENT
        return true  // TIER GUIDE EXPERIMENT
    }  // TIER GUIDE EXPERIMENT
    private var tierGuideCardShowing: Bool {  // TIER GUIDE EXPERIMENT
        (showTierJourneyOverlay && tierGuideOwnsJourneyCard) || (showBaselineReveal && tierGuideEnabled)  // TIER GUIDE EXPERIMENT
    }  // TIER GUIDE EXPERIMENT
    private var tierGuideLoggedCount: Int {  // TIER GUIDE EXPERIMENT
        strengthTierResult.exerciseTiers.filter { $0.e1rm != nil }.count  // TIER GUIDE EXPERIMENT
    }  // TIER GUIDE EXPERIMENT
    private var tierGuideWidgetVisible: Bool {  // TIER GUIDE EXPERIMENT
        tierGuideEnabled && hasSeenTierIntro && !userProperties.hasMetStrengthTierConditions && !sessionVisible  // TIER GUIDE EXPERIMENT
    }  // TIER GUIDE EXPERIMENT
    /// The spring every Tier Guide card exit uses, so the poster's flight into the widget  // TIER GUIDE EXPERIMENT
    /// reads as one motion rather than the 0.18s fade the shipped cards use.  // TIER GUIDE EXPERIMENT
    private static let tierGuideSpring = Animation.spring(response: 0.45, dampingFraction: 0.82)  // TIER GUIDE EXPERIMENT

    // Baseline reveal overlay: the "this lift now has a number" moment, which replaces the
    // tier journey's "Nice Work" counter for the just-logged case and for the starting-tier
    // unlock. See `BaselineRevealOverlay` for what it does and does not take over.
    //
    // `baselineRevealSet` is what Undo deletes — captured at the trigger rather than looked
    // up later, because by then the set is one of several on the exercise and "the newest"
    // is a guess.
    @State private var showBaselineReveal = false
    @State private var baselineRevealMode: BaselineRevealMode = .progress(nextUp: nil)
    @State private var baselineRevealExercise: TrendsCalculator.FundamentalExercise?
    /// Analytics only — the card itself deliberately shows no tier. Recorded because "what
    /// tier do people start at" is the question this popup's data can answer.
    @State private var baselineRevealTier: StrengthTier = .novice
    @State private var baselineRevealE1RM: Double = 0
    @State private var baselineRevealSet: LiftSet?

    // One-shot tutorial popup shown the first time the Lift tab appears
    // after the strength tier is unlocked. Cleared on logout so a re-login
    // on the same install can show it again.
    @AppStorage("hasSeenLiftTutorialAfterTierUnlock") private var hasSeenLiftTutorialAfterTierUnlock = false

    // App Store review prompt: requested once, ever, after the user's first e1RM progress on a
    // fundamental lift once their starting tier is already unlocked. Survives logout (device-lifetime).
    @AppStorage("hasRequestedAppStoreReview") private var hasRequestedAppStoreReview = false
    @AppStorage("hasSeenFirstProgressCelebration") private var hasSeenFirstProgressCelebration = false
    @Environment(\.requestReview) private var requestReview
    @State private var pendingReviewAfterProgress = false

    // Baseline calibration state
    @State private var pendingCalibrationSet: LiftSet? = nil
    @State private var pendingCalibrationEstimated: Estimated1RM? = nil
    @State private var showCalibrationAlert = false

    // Info sheet for the unlocked-state Sets widget
    @State private var showSetsInfoSheet = false

    // The NEXT badge rasterized so it can sit INSIDE a Text run in the "How this
    // works" explainer. An image inside Text flows as a single unbreakable glyph,
    // which is what lets the sentence wrap underneath it as a normal paragraph —
    // a real SwiftUI view in an HStack can't do that, and an AttributedString
    // background can't be corner-rounded. Rendered once, on first expansion.
    @State private var nextBadgeRendered: Image? = nil
    @Environment(\.displayScale) private var displayScale

    // Inline "How this works" expansion below the rows. Deliberately @State, not
    // @AppStorage: it always starts collapsed on launch so the widget opens compact,
    // and only stays open for as long as the user keeps it open this session.
    // (The old "setsWidgetRangesExpanded" UserDefaults key is now unused.)
    @State private var isSetsRangesExpanded: Bool = false
    // FEATURE FLAG: selectable SETS-widget style variant (see SetsWidgetStyle).
    // Isolated + reversible — pick "Original" (or change in More → Developer →
    // Experimental) to restore the shipping compact tile row exactly.
    @AppStorage("setsWidgetStyle") private var setsWidgetStyleRaw: String = SetsWidgetStyle.verticalRows.rawValue
    private var setsWidgetStyle: SetsWidgetStyle { SetsWidgetStyle(rawValue: setsWidgetStyleRaw) ?? .verticalRows }
    @State private var setsRangesChevronBob = false
    // Guards the bob animation from restarting if the view re-renders —
    // a one-shot per view-instance, not persisted (the user gets the
    // attention nudge once per session, not every cell update).
    @State private var hasBobbedChevron: Bool = false

    // Effort preset hint alert — fires when the user taps an empty effort tile
    // (easy/moderate/hard/redline) in the Sets widget but no preset can be
    // computed for the current exercise/state.
    @State private var presetHintTitle: String = ""
    @State private var presetHintMessage: String = ""
    @State private var showPresetHintAlert: Bool = false

    private let hapticFeedback = UIImpactFeedbackGenerator(style: .light)
    // Retained like `hapticFeedback` above. The next-focus chip and the "LET'S GO"
    // CTA previously built a generator inline and let it deallocate immediately,
    // which leaves the Taptic Engine cold and frequently drops the first tap —
    // `prepare()` + a persistent instance is what makes these land reliably.
    private let mediumHaptic = UIImpactFeedbackGenerator(style: .medium)
    @State private var tappedTileIndex: Int? = nil
    @State private var scrollProxy: ScrollViewProxy?

    // NEXT-SET NUDGE ------------------------------------------------------------------
    /// Set only by `logSet()`. The measurement below fires constantly as the user scrolls,
    /// so without a one-shot latch the view would fight them for control of the scroll
    /// position. Consumed by the first measurement after the highlight moves.
    @State private var pendingNextSetNudge = false
    @State private var nextSetRowMaxY: CGFloat?
    @State private var logBarMinY: CGFloat?
    @State private var scrollViewport: CGRect = .zero
    private static let nextSetRowId = "nextSetRow"
    /// Clearance left between the row and the log bar, so the row is comfortably visible
    /// rather than touching the chrome.
    private static let nextSetNudgeMargin: CGFloat = 12
    // ----------------------------------------------------------------------------------
    @State private var progressOptionsHighlighted = false
    @State private var logSetFlashActive = false
    @State private var hasAppeared = false
    @State private var weightIsSet: Bool = false
    @State private var repsIsSet: Bool = false
    @State private var weightHighlight: Bool = false
    @State private var repsHighlight: Bool = false
    @State private var focusedPanelVisible: Bool = true
    /// Whether the session rail at the very top of the tab is still on screen.
    ///
    /// Tracked separately from `focusedPanelVisible` because the two banners are replacing
    /// two different things. The default banner stands in for the focused lift panel, so it
    /// waits until that panel leaves. The session banner stands in for the RAIL — which sits
    /// three widgets higher — and made you scroll past the lift panel before it appeared,
    /// leaving the session invisible for most of a screen's worth of scrolling.
    @State private var sessionRailVisible: Bool = true
    /// Retained for the commented-out popup above — see the feature-flag block in `body`.
    @State private var showE1RMPopup: Bool = false
    /// The full-screen lift detail. Opened by the chart button and by tapping the figure.
    @State private var showLiftDetail: Bool = false
    /// The full-screen set-plan detail. Opened by the session navigator's expand control.
    @State private var showSetPlanDetail: Bool = false
    @State private var showE1RMUpsell: Bool = false
    /// Raised by "Plan my whole session" on the Ready to Lift card for a free user.
    @State private var showSessionUpsell: Bool = false
    @State private var showReadyToLift: Bool = false
    // Auto-trigger for the "Ready to lift?" popup. Observes the tutorial coordinator
    // so we can fire it once the intro flow (tutorial + resources hint) completes.
    @ObservedObject private var tutorialPresenter = TutorialPresenter.shared
    @AppStorage("hasSeenResourcesHint") private var hasSeenResourcesHint = false
    @State private var safeAreaTopInset: CGFloat = 59

    /// Global y of the foot of the expanded "How this works" block, tracked while it is open.
    ///
    /// Compared against `scrollViewport.maxY`, NOT the window's. The first version measured the
    /// window less its bottom safe-area inset, which on a tab-bar screen is the wrong line by
    /// about 80pt: the tab bar sits over the scroll view, so content can be fully "inside the
    /// window" and still be behind the bar. `scrollViewport` is the frame the rows actually have to
    /// fit within, and it was already being tracked for the next-set nudge.
    @State private var setsExplainerBottomY: CGFloat = 0

    /// Safe-area inset at the foot of the scroll view — the tab bar plus the home indicator.
    @State private var scrollBottomInset: CGFloat = 0

    /// How far PAST the safe area the focused panel has to travel before the sticky banner takes
    /// over, in points.
    ///
    /// ZERO WOULD BE THE LITERAL ANSWER — swap the banner in the instant the panel's top edge
    /// crosses the inset — and it fires far too early, because the panel is 224pt tall and most of
    /// it is still on screen at that moment. You get a banner naming the lift while the card
    /// naming the lift is still right there under it.
    ///
    /// Half the card's height is the useful rule: the banner arrives once the panel is more gone
    /// than present, which is also when it stops being readable.
    private var focusedPanelBannerDelay: CGFloat { 112 }

    // MARK: - Computed

    private var userProperties: UserProperties {
        userPropertiesItems.first ?? UserProperties()
    }

    private var isPremium: Bool {
        if FreeOverride.isEnabled { return false }
        return PremiumOverride.isEnabled || EntitlementGrant.isPremium(entitlementRecords)
    }

    private var bodyweight: Double {
        userProperties.bodyweight ?? 200.0
    }

    private var biologicalSex: String {
        userProperties.biologicalSex ?? "male"
    }

    private var sex: BiologicalSex {
        BiologicalSex(rawValue: biologicalSex) ?? .male
    }

    private var fundamentals: [TrendsCalculator.FundamentalExercise] {
        TrendsCalculator.fundamentalExercises
    }

    /// LEGACY GROUPS — WHO STILL SEES THEM.
    ///
    /// 1.2.0 hid groups: the Lift tab is fixed to Your Lifts and nothing in the UI creates a custom
    /// group. That stranded the few accounts that had built their training around custom groups
    /// (8 in production at the time, one of them a daily, paying user). For exactly those
    /// accounts the tray grows a group menu and the full group manager, creation included.
    ///
    /// SELF-LIMITING BY DESIGN, AND KNOWINGLY NOT ONE-WAY. Nobody without a live custom group can
    /// reach group creation, so the set of users with groups cannot grow from outside it. Within
    /// it, creation is allowed on purpose (owner's decision), so these users can keep groups
    /// indefinitely. Deleting the last one makes this false and the menu disappears.
    private var hasLegacyCustomGroups: Bool {
        Self.legacyGroupsForEveryone || allGroups.contains { $0.isCustom }
    }

    /// Shows the legacy group menu to EVERY account when true; when false, only to accounts that
    /// have a custom group.
    ///
    /// FALSE SINCE 1.2.2 (2026-12-14). It was true in 1.2.1, so anyone who created a group then
    /// keeps the menu — `hasLegacyCustomGroups` also turns it on for any account with a custom
    /// group. Set it back to true to show the menu (and with it group creation) to everyone again;
    /// nothing else needs to change.
    private static let legacyGroupsForEveryone = false

    /// The tray's title: YOUR LIFTS, or the custom group on screen.
    private var trayTitle: String {
        guard activeGroupId != ExerciseGroup.yourLiftsId,
              let group = activeGroup, group.isCustom else { return "YOUR LIFTS" }
        return group.name.uppercased()
    }

    private var activeGroup: ExerciseGroup? {
        allGroups.first(where: { $0.groupId == activeGroupId })
            ?? allGroups.first(where: { $0.groupId == ExerciseGroup.tierExercisesId })
    }

    private var activeGroupExercises: [Exercise] {
        guard let group = activeGroup else { return [] }
        return group.exerciseIds.compactMap { id in
            exercises.first(where: { $0.id == id })
        }
    }

    /// The set-plan detail's two bodies: as they were when the session started, and as they will
    /// be when it finishes.
    ///
    /// COMPUTED ON PRESENTATION, NOT HELD IN STATE. A few passes over the set history, and the
    /// sheet is opened rarely, so paying for it on the tap beats keeping it current.
    ///
    /// SCOPED TO THE MAPPED SET, NOT `liftHeat`. The heat this screen already holds is deliberately
    /// narrowed to the active group (see the note at its assignment), which is right for tinting
    /// the tray and wrong for a whole body — anything outside the group would come back as never
    /// trained. `BodyMapWidget` uses `mappedExerciseIds` for the same figure, and this matches it.
    ///
    /// BEFORE IS A REAL HISTORICAL READING, not today's figure with something subtracted. The set
    /// list is filtered to what was logged before `startedAt` and `heatByExercise` is run over
    /// that — so the recency decay is applied to the same dates it would have been applied to at
    /// that moment, which subtracting a heat contribution afterwards could not reproduce.
    ///
    /// THE ONLY PLACE THAT READS A PAST BODY. The Body tab's figure is current by design and is
    /// untouched; this is scoped to one sheet.
    ///
    /// AFTER IS WHAT HAPPENED PLUS WHAT IS PLANNED, so it stays correct when a session deviates:
    /// everything actually logged is in the set list already, and only the sets still ahead are
    /// projected. `doseByExercise` accumulates `effort.weight * recency` (no clamp since 2026-12-14), and a set
    /// logged today has `recency = decay(daysAgo: 0) = 1` — so a remaining planned set contributes
    /// exactly its planned effort's weight, and the right-hand figure is the number the Body tab
    /// would show once the session is done.
    ///
    /// REMAINING MEANS BEYOND WHAT IS LOGGED, by count rather than by matching keys: the plan says
    /// what is left, and a set logged at a different effort than planned has still been done.
    /// `dropFirst` past the end yields empty, so an over-logged lift projects no further gain.
    private var setPlanDetailWeights: (before: [String: Float], after: [String: Float]) {
        let scope = MuscleActivation.mappedExerciseIds

        // Nil `startedAt` should be impossible while the sheet is reachable — it is what
        // `isActive` tests — but falling back to the whole history keeps the left figure a real
        // body rather than an empty one if that ever changes.
        let priorSets: [LiftSet]
        if let startedAt = sessionStore.startedAt {
            priorSets = allLiftSets.filter { $0.createdAt < startedAt }
        } else {
            priorSets = allLiftSets
        }

        // DOSES, NOT HEAT (2026-12-14). The figure scores muscles by summing un-saturated doses, so
        // the projection adds planned sets to the dose and lets `regionWeights(dose:)` saturate.
        let beforeDose = LiftMomentum.doseByExercise(
            sets: priorSets, estimated1RMs: allEstimated1RM, limitedTo: scope
        )

        var afterDose = LiftMomentum.doseByExercise(
            sets: allLiftSets, estimated1RMs: allEstimated1RM, limitedTo: scope
        )
        for item in sessionStore.items {
            let remaining = item.sequence.dropFirst(item.loggedEfforts.count)
            guard !remaining.isEmpty else { continue }
            let gain = remaining.reduce(0.0) {
                $0 + LiftMomentum.plannedEffort(forKey: $1).weight
            }
            afterDose[item.exerciseId, default: 0] += gain
        }

        return (
            MuscleActivation.regionWeights(dose: beforeDose),
            MuscleActivation.regionWeights(dose: afterDose)
        )
    }

    // MARK: - Lift detail inputs

    /// This lift's current e1RM, or nil when it has never been logged.
    ///
    /// NIL, NOT ZERO. `latestE1RMs` has no entry for an unlogged lift, and the tray renders that
    /// as 0 because it has a bar to draw. The detail view draws a NUMBER, and "0 lbs" there is a
    /// measurement of no strength rather than the absence of a measurement.
    private func liftDetailE1RM(for exercise: Exercise) -> Double? {
        guard let value = latestE1RMs[exercise.id], value > 0 else { return nil }
        return value
    }

    /// The tier for this lift, or nil if it is not one of the five.
    ///
    /// The nil is what makes the detail view adaptive — tier and milestones are absent for
    /// anything else, rather than shown empty.
    private func liftDetailTier(for exercise: Exercise) -> StrengthTier? {
        guard fundamentals.contains(where: { $0.id == exercise.id }) else { return nil }
        return strengthTierResult.exerciseTiers.first(where: { $0.exercise.id == exercise.id })?.tier
    }

    /// Whole days since the last set of the selected lift.
    ///
    /// Derived from `setsForExercise`, which is already loaded and already scoped to this lift,
    /// rather than from `LiftMomentum.daysSinceLastTrained` — that scans every set in the account
    /// to build a dictionary, and this needs one entry of it.
    ///
    /// Calendar days, not elapsed hours: a set logged last night was "yesterday", not "0 days".
    private var liftDetailDaysSince: Int? {
        guard let last = setsForExercise.first?.createdAt else { return nil }
        let calendar = Calendar.current
        return calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: last),
            to: calendar.startOfDay(for: Date())
        ).day
    }

    private var selectedGroupExercise: Exercise? {
        let groupExercises = activeGroupExercises
        guard selectedLiftIndex < groupExercises.count else { return groupExercises.first }
        return groupExercises[selectedLiftIndex]
    }

    @State private var strengthTierResult: TrendsCalculator.StrengthTierResult = TrendsCalculator.StrengthTierResult(
        overallTier: .none,
        exerciseTiers: TrendsCalculator.fundamentalExercises.map { (exercise: $0, e1rm: nil as Double?, tier: StrengthTier.none) },
        limitingExercise: TrendsCalculator.fundamentalExercises[0]
    )
    @State private var latestE1RMs: [UUID: Double] = [:]
    @State private var lastTrainedDates: [UUID: Date] = [:]
    @State private var recentSetCounts: [UUID: Int] = [:]

    private var nextFocus: TrendsCalculator.FundamentalExercise? {
        TrendsCalculator.nextFocusExercise(
            exerciseTiers: strengthTierResult.exerciseTiers,
            lastTrainedDates: lastTrainedDates,
            recentSetCounts: recentSetCounts,
            bodyweight: bodyweight,
            sex: sex
        )
    }

    private var actualToday: Date { Calendar.current.startOfDay(for: Date()) }
    private var isViewingToday: Bool { viewingDate == actualToday }

    private var current1RM: Double {
        if let exerciseId = selectedExercise?.id,
           let fromQuery = allEstimated1RM.filter({ $0.exercise?.id == exerciseId }).max(by: { $0.createdAt < $1.createdAt }) {
            return fromQuery.value
        }
        return selectedExercise?.currentE1RMLocalCache ?? 0
    }

    private var availablePlates: [Double] {
        userProperties.availableChangePlates.sorted { $0 > $1 }
    }

    private var availableWeightDeltas: [Double] {
        var deltas = Set<Double>()
        let multiplier = selectedExercise?.exerciseLoadType.plateMultiplier ?? 2.0
        for plateWeight in availablePlates {
            let increment = plateWeight * multiplier
            if increment <= 5.0 {
                deltas.insert(increment)
            }
        }
        if multiplier == 1.0 {
            deltas.insert(2.5)
        }
        deltas.insert(5.0)
        return Array(deltas).sorted()
    }

    private var minWeightDelta: Double {
        availableWeightDeltas.first ?? 5.0
    }

    private var maxWeightDelta: Double {
        5.0
    }

    private var hasWeightDeltaChanges: Bool {
        abs(weightDelta - initialWeightDelta) > 0.01
    }

    private var filteredSuggestions: [OneRMCalculator.Suggestion] {
        guard current1RM > 0 else { return [] }
        let suggestions = OneRMCalculator.minimizedSuggestions(current1RM: current1RM, increment: weightDelta)
        return suggestions.filter {
            $0.reps >= userProperties.progressMinReps && $0.reps <= userProperties.progressMaxReps
        }
    }

    private var selectedExercise: Exercise? {
        if isAccessoryMode, let accId = selectedAccessoryId {
            return exercises.first(where: { $0.id == accId })
        }
        return selectedGroupExercise
    }

    private var datesWithSets: [Date] {
        let calendar = Calendar.current
        var unique = Set<Date>()
        for set in setsForExercise {
            unique.insert(calendar.startOfDay(for: set.createdAt))
        }
        return unique.sorted()
    }

    private var previousSessionDate: Date? {
        datesWithSets.last(where: { $0 < viewingDate })
    }

    private var nextSessionDate: Date? {
        guard !isViewingToday else { return nil }
        return datesWithSets.first(where: { $0 > viewingDate }) ?? actualToday
    }

    private var todaysSets: [LiftSet] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: viewingDate)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)!
        return setsForExercise.filter { !$0.deleted && $0.createdAt >= dayStart && $0.createdAt < dayEnd }
    }


    private var nonGroupExercises: [Exercise] {
        let groupIds = Set(activeGroupExercises.map(\.id))
        return exercises.filter { !groupIds.contains($0.id) }
    }

    // PROGRAM SESSION (prototype): the live session, if any.
    private var sessionStore: ProgramSessionStore { ProgramSessionStore.shared }

    /// Content signature of the live plan. `Item` cannot be compared directly — its `id` is a
    /// fresh UUID per instance, so two Items describing the same lift never match — and
    /// `exerciseId` alone would miss a set-plan swap, which changes the chain the status card
    /// draws without changing which lifts are in it.
    private var sessionPlanSignature: [String] {
        sessionStore.items.map { "\($0.exerciseId)|\($0.setPlanId)|\($0.sequence.count)" }
    }

    /// The set plan owned by the session for the selected exercise, if the session
    /// covers it. Non-nil is what puts the plan selector into its locked state.
    /// Whether this tab should surface the session at all.
    ///
    /// `sessionStore.isActive` alone is not enough. The store persists across launches, so a
    /// lapsed subscription — or, before it was fixed, a logout — could leave a live session
    /// behind an account that cannot have one. The Session tab was always correct because it
    /// gates on premium; this tab was not.
    ///
    /// Read-only on purpose: it hides the session rather than ending it. Entitlement state can
    /// read false transiently while records sync, and tearing down a live session on a flicker
    /// would be far worse than briefly not drawing it.
    private var sessionVisible: Bool { isPremium && sessionStore.isActive }

    private var sessionPlanItem: ProgramSessionStore.Item? {
        guard sessionVisible, let id = selectedExercise?.id else { return nil }
        return sessionStore.item(for: id)
    }

    // Set plan
    private var activeSetPlan: SetPlan? {
        // A session overrides the plan for the exercises it covers — computed, never
        // stored. `userProperties.activeSetPlanId` is a single global value synced to
        // the backend, so writing it here would silently change the user's own default
        // and push it to the server. Because this is only an override, ending a session
        // restores the global plan with no revert step to get wrong.
        if let item = sessionPlanItem {
            return allPlans.first(where: { $0.id == item.setPlanId })
        }
        guard let planId = userProperties.activeSetPlanId else { return nil }
        return allPlans.first(where: { $0.id == planId })
    }

    // MARK: - Body

    var body: some View {
        checkInSheets
    }

    // Split into two computed properties to help the type checker:
    // - checkInZStack: the ZStack with all overlays
    // - checkInContent: the ZStack + all modifiers

    private var checkInZStack: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                .background(
                    GeometryReader { geo in
                        Color.clear.onAppear {
                            safeAreaTopInset = geo.safeAreaInsets.top
                        }
                    }
                )

            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    // EXPERIMENT — 2026-11-23. The strength-tier widget is hidden so the elements
                    // below it can be judged with the room it was using, and the exercise rail is
                    // replaced by `yourLiftsTray`. Both originals are UNTOUCHED and still compile:
                    // `strengthHeader`, `groupSelector` and `groupSelectorContent` are all still
                    // defined, just not rendered. Swift does not warn on an unreferenced private
                    // computed property, which is what makes this the cheap way back.
                    //
                    // TO REVERT: uncomment `strengthHeader` below, move `.id("checkInTop")` and the
                    // `sessionRailVisible` measurement off `yourLiftsTray` and back onto it, and
                    // swap `yourLiftsTray` for `groupSelector`. Nothing else changed.
                    //
                    // strengthHeader
                    //     .id("checkInTop")
                    //     .background( ...the measurement now attached to yourLiftsTray... )

                    // CARRIES THE ANCHOR AND THE MEASUREMENT, because it is now the first thing in
                    // the scroll view. `scrollTo("checkInTop")` and the session rail's
                    // show/hide both keyed off the tier widget; with that hidden they would have
                    // been silently dead — a scroll that goes nowhere and a banner that never
                    // appears, neither of which announces itself.

                    // ABOVE THE TRAY, BUT NOT THE ANCHOR. `.id("checkInTop")` and the
                    // `sessionRailVisible` measurement stay on `yourLiftsTray` below, which is
                    // always present — this is conditional, and hosting them here would break
                    // scroll-to-top and the sticky rail for anyone not in a session. Both fail
                    // silently, which is exactly why they are not moving.
                    //
                    // KEYED OFF THE SELECTED EXERCISE, NOT THE SESSION ITEM, so it stays on screen
                    // when you wander off plan — that greyed-out state is half of what it is for.
                    // `sessionPlanItem` is nil in exactly that case, which is what `isOnPlan` reads.
                    if sessionVisible, !sessionStore.items.isEmpty, let exercise = selectedExercise {
                        let item = sessionStore.item(for: exercise.id)
                        SessionNavigator(
                            items: sessionStore.items,
                            selectedExerciseId: exercise.id,
                            icon: exercise.icon,
                            name: exercise.name,
                            sequence: item?.sequence ?? [],
                            loggedEfforts: item?.loggedEfforts ?? [],
                            isOnPlan: item != nil,
                            completedCount: sessionStore.completedCount,
                            totalCount: sessionStore.items.count,
                            // PRESENT BUT INERT, on purpose. `ActiveSetPlanDetailView` is not
                            // written yet; the control is here so its placement can be judged.
                            // Replace the empty body and it works — nothing else needs touching.
                            onExpand: { showSetPlanDetail = true }
                        ) {
                            // THE OLD RAIL'S BUTTON, RENDERED AGAIN. `railAction` and `railButton`
                            // were built for `strengthHeader` and have been compiling-but-unseen
                            // since it was hidden: Next when a finished lift leaves work elsewhere,
                            // a quiet Next for looking ahead while on plan, Resume when you have
                            // wandered off it, Finish when everything is done. That priority order
                            // was reasoned out once already, so it is reused rather than restated.
                            if let action = railAction {
                                railButton(action)
                            }
                        }
                        .transition(.opacity)
                    }

                    // TIER GUIDE EXPERIMENT — the session rail's slot, while no session is live.
                    // Conditional, so like the rail it carries neither `.id("checkInTop")` nor  // TIER GUIDE EXPERIMENT
                    // the rail measurement; both stay on `yourLiftsTray`.  // TIER GUIDE EXPERIMENT
                    if tierGuideWidgetVisible {  // TIER GUIDE EXPERIMENT
                        TierGuideWidget(  // TIER GUIDE EXPERIMENT
                            loggedCount: tierGuideLoggedCount,  // TIER GUIDE EXPERIMENT
                            namespace: tierGuideNS,  // TIER GUIDE EXPERIMENT
                            cardShowing: tierGuideCardShowing,  // TIER GUIDE EXPERIMENT
                            onTap: openTierGuideFromWidget  // TIER GUIDE EXPERIMENT
                        )  // TIER GUIDE EXPERIMENT
                        .transition(.opacity)  // TIER GUIDE EXPERIMENT
                    }  // TIER GUIDE EXPERIMENT

                    yourLiftsTray
                        .id("checkInTop")
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .onChange(of: geo.frame(in: .global).maxY) { _, newMaxY in
                                        // maxY, not minY: this has been scrolled away once its
                                        // BOTTOM edge passes under the safe area, where the panel
                                        // below is judged by its top. minY would fire while it was
                                        // still fully readable.
                                        let visible = newMaxY > safeAreaTopInset
                                        if visible != sessionRailVisible {
                                            withAnimation(.easeInOut(duration: 0.2)) {
                                                sessionRailVisible = visible
                                            }
                                        }
                                    }
                            }
                        )
                    // EXPERIMENT — 2026-11-23, alongside the Your Lifts tray. `focusedLiftPanel`
                    // is UNTOUCHED and still compiles; swap this line back for it to revert.
                    focusedLiftPanelV2
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .onChange(of: geo.frame(in: .global).minY) { _, newMinY in
                                        // minY FALLS as the view scrolls up, so subtracting the
                                        // delay from the threshold is what holds "visible" true
                                        // for longer and delays the swap.
                                        let visible = newMinY > safeAreaTopInset - focusedPanelBannerDelay
                                        if visible != focusedPanelVisible {
                                            withAnimation(.easeInOut(duration: 0.2)) {
                                                focusedPanelVisible = visible
                                            }
                                        }
                                    }
                            }
                        )
                    setsWidget
                        .id("setsWidget")
                    progressOptionsWidget
                        .id("progressOptions")
                        // Zero-height anchor pinned to the TOP of the progress-options
                        // widget (== bottom of the sets widget). Scrolling to this
                        // lands the boundary at a predictable fraction of the screen,
                        // independent of the (tall) progress-options widget's height.
                        .overlay(alignment: .top) {
                            Color.clear
                                .frame(height: 1)
                                .id("progressTop")
                        }
                        // Opt out of the Sets widget's expansion animation so
                        // the ViewfinderPulse inside doesn't snapshot-ghost
                        // while SwiftUI animates this sibling's position
                        // shift.
                        .animation(nil, value: isSetsRangesExpanded)
                    // accessorySection // TODO: Re-enable when splits functionality is wired up

                    HStack(spacing: 8) {
                        Rectangle()
                            .fill(.white.opacity(0.08))
                            .frame(height: 1)
                        Image("LiftTheBullIcon")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 18, height: 18)
                            .foregroundStyle(.white.opacity(0.15))
                        Rectangle()
                            .fill(.white.opacity(0.08))
                            .frame(height: 1)
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, 16)

                    Text("Strength estimates are approximations based on your logged sets and standard formulas. Always train within your limits and consult a physician before beginning or modifying any exercise program.")
                        .font(.inter(size: 12))
                        .foregroundStyle(.white.opacity(0.4))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 120)
            }
            .onAppear { scrollProxy = proxy }
            // NEXT-SET NUDGE: the viewport is the frame the row has to be visible WITHIN.
            .background(
                GeometryReader { geo in
                    Color.clear
                        .preference(key: ScrollViewportKey.self,
                                    value: geo.frame(in: .global))
                        // THE TAB BAR'S OWN INSET. `scrollViewport` is the scroll view's FRAME,
                        // which in a `TabView` runs to the bottom of the screen — the bar is laid
                        // over it and accounted for as a safe-area inset on the content, not by
                        // shrinking the frame. So the frame's `maxY` is roughly 80pt below the last
                        // row anyone can actually see, which is why scrolling to it left the target
                        // behind the bar.
                        .onAppear { scrollBottomInset = geo.safeAreaInsets.bottom }
                }
            )
            }

            // Sticky exercise banner — session form while one is running.
            //
            // Two thresholds, because each banner is standing in for a different widget.
            // The session form takes over as soon as the RAIL leaves the top of the screen;
            // the default form waits for the focused lift panel, which is three widgets
            // further down. Sharing one threshold meant the session disappeared from view
            // for most of a screen of scrolling before its banner arrived.
            if sessionVisible ? !sessionRailVisible : !focusedPanelVisible {
                VStack {
                    if sessionVisible {
                        stickySessionBanner
                    } else {
                        stickyExerciseBanner
                    }
                    Spacer()
                }
                .transition(.opacity)
                .zIndex(10)
            }

            // Floating log bar
            VStack {
                Spacer()
                floatingLogBar
                    // NEXT-SET NUDGE: measured rather than assumed. The bar's height varies
                    // with safe-area inset and with its own contents, and a hardcoded
                    // constant would be wrong on exactly the devices hardest to test on.
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: LogBarMinYKey.self,
                                                   value: geo.frame(in: .global).minY)
                        }
                    )
            }

            // Overlays
            if showSubmitOverlay {
                // Milestone first: a tier-up outranks a first gain. `!isMilestone` is already
                // in the first-progress trigger so both can never be set, but the ordering
                // states the precedence rather than leaving it to that invariant.
                if overlayIsMilestone {
                    milestoneOverlay
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        .zIndex(20)
                } else if overlayIsFirstProgress {
                    firstProgressOverlay
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        .zIndex(20)
                } else {
                    submitOverlay
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        .zIndex(20)
                }
            }

            // TIER GUIDE EXPERIMENT — the video version of the intro / resume card.
            if showTierJourneyOverlay && tierGuideOwnsJourneyCard {  // TIER GUIDE EXPERIMENT
                TierGuideJourneyCard(  // TIER GUIDE EXPERIMENT
                    mode: tierJourneyMode,  // TIER GUIDE EXPERIMENT
                    exerciseTiers: strengthTierResult.exerciseTiers,  // TIER GUIDE EXPERIMENT
                    surface: tierGuideJourneySurface ?? (hasSeenTierIntro ? .resume : .intro),  // TIER GUIDE EXPERIMENT
                    namespace: tierGuideNS,  // TIER GUIDE EXPERIMENT
                    onDismiss: { tierGuideDismissJourney() },  // TIER GUIDE EXPERIMENT
                    onNotYet: { tierGuideDismissJourney(flashInputs: false) },  // TIER GUIDE EXPERIMENT
                    onNavigateToExercise: { navigateToTierExercise($0) }  // TIER GUIDE EXPERIMENT
                )  // TIER GUIDE EXPERIMENT
                .transition(.opacity)  // TIER GUIDE EXPERIMENT
                .zIndex(21)  // TIER GUIDE EXPERIMENT
            }  // TIER GUIDE EXPERIMENT

            if showTierJourneyOverlay && !tierGuideOwnsJourneyCard {  // TIER GUIDE EXPERIMENT (was: `if showTierJourneyOverlay {`)
                TierJourneyOverlay(
                    mode: tierJourneyMode,
                    exerciseTiers: strengthTierResult.exerciseTiers,
                    hideTierName: tierJourneyHideTierName,
                    onDismiss: {
                        let wasIntro = { if case .intro = tierJourneyMode { return true }; return false }()
                        if wasIntro {
                            hasSeenTierIntro = true
                        }
                        suppressTierDisplay = false
                        withAnimation(.easeOut(duration: 0.18)) {
                            showTierJourneyOverlay = false
                        }
                        // Highlight log set inputs after intro dismiss
                        if wasIntro {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                triggerLogSetFlash(markFieldsSet: false)
                            }
                        }
                    },
                    onNavigateToExercise: { exerciseId in
                        navigateToTierExercise(exerciseId)
                    },
                    onNavigateToStrength: {
                        selectedSetData.pendingScrollToStrengthTop = true
                        selectedTab = .strength
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                .zIndex(21)
            }

            // Asked once per fundamental, and the reveal below answers it in the same frame.
            if showCalibrationAlert, let pending = pendingCalibrationSet {
                CalibrationEffortPrompt(
                    exerciseName: pending.exercise?.name ?? "this lift",
                    weight: pending.weight,
                    reps: pending.reps,
                    unit: userProperties.preferredWeightUnit,
                    onSelect: { mode, fraction in
                        showCalibrationAlert = false
                        if let mode {
                            applyCalibration(effort: mode)
                        } else if let fraction {
                            applyCalibration(effortFraction: fraction)
                        }
                    },
                    onCancel: {
                        showCalibrationAlert = false
                        discardPendingCalibration()
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .zIndex(22)
            }

            // TIER GUIDE EXPERIMENT — the video version of the per-lift / unlock receipt.
            if showBaselineReveal, tierGuideEnabled, let revealExercise = baselineRevealExercise {  // TIER GUIDE EXPERIMENT
                TierGuideRevealCard(  // TIER GUIDE EXPERIMENT
                    mode: baselineRevealMode,  // TIER GUIDE EXPERIMENT
                    exercise: revealExercise,  // TIER GUIDE EXPERIMENT
                    e1rm: baselineRevealE1RM,  // TIER GUIDE EXPERIMENT
                    exerciseTiers: strengthTierResult.exerciseTiers,  // TIER GUIDE EXPERIMENT
                    unit: userProperties.preferredWeightUnit,  // TIER GUIDE EXPERIMENT
                    namespace: tierGuideNS,  // TIER GUIDE EXPERIMENT
                    onDismiss: { tierGuideDismissReveal() },  // TIER GUIDE EXPERIMENT
                    onNavigateToExercise: { exerciseId in  // TIER GUIDE EXPERIMENT
                        AmplitudeService.shared.track(.baselineRevealNextUpTapped(  // TIER GUIDE EXPERIMENT
                            exercise: revealExercise.name, liftsLogged: baselineRevealLoggedCount  // TIER GUIDE EXPERIMENT
                        ))  // TIER GUIDE EXPERIMENT
                        navigateToTierExercise(exerciseId)  // TIER GUIDE EXPERIMENT
                    },  // TIER GUIDE EXPERIMENT
                    onNavigateToStrength: {  // TIER GUIDE EXPERIMENT
                        selectedSetData.pendingScrollToStrengthTop = true  // TIER GUIDE EXPERIMENT
                        selectedTab = .strength  // TIER GUIDE EXPERIMENT
                    },  // TIER GUIDE EXPERIMENT
                    onReset: { undoBaselineReveal() }  // TIER GUIDE EXPERIMENT
                )  // TIER GUIDE EXPERIMENT
                .transition(.opacity)  // TIER GUIDE EXPERIMENT
                .zIndex(23)  // TIER GUIDE EXPERIMENT
            }  // TIER GUIDE EXPERIMENT

            if showBaselineReveal, !tierGuideEnabled, let revealExercise = baselineRevealExercise {  // TIER GUIDE EXPERIMENT (was: without `!tierGuideEnabled`)
                BaselineRevealOverlay(
                    mode: baselineRevealMode,
                    exercise: revealExercise,
                    e1rm: baselineRevealE1RM,
                    exerciseTiers: strengthTierResult.exerciseTiers,
                    unit: userProperties.preferredWeightUnit,
                    onDismiss: { dismissBaselineReveal() },
                    onNavigateToExercise: { exerciseId in
                        AmplitudeService.shared.track(.baselineRevealNextUpTapped(
                            exercise: revealExercise.name, liftsLogged: baselineRevealLoggedCount
                        ))
                        navigateToTierExercise(exerciseId)
                    },
                    onNavigateToStrength: {
                        selectedSetData.pendingScrollToStrengthTop = true
                        selectedTab = .strength
                    },
                    onReset: { undoBaselineReveal() }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .zIndex(23)
            }

            // e1RM progression popup
            // FEATURE FLAG: the e1RM progression popup, disabled 2026-12-07.
            //
            // It showed this lift's current e1RM and its 3-month chart in a small modal. Both
            // now live in `LiftDetailView`, alongside the tier, the milestone ladder and the
            // muscles the lift works — which is what the chart button opens instead.
            //
            // `OneRMProgressionChart` and `TrendsCalculator.oneRMProgression` are unchanged and
            // still used there, so the chart itself did not move, only its frame.
            //
            // TO REVIVE: uncomment, and point the chart button back at `showE1RMPopup`.
            //
            // if showE1RMPopup, let exercise = selectedExercise {
            // Color.black.opacity(0.55)
            // .ignoresSafeArea()
            // .onTapGesture {
            // withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            // showE1RMPopup = false
            // }
            // }
            // .zIndex(22)
            //
            // VStack(spacing: 0) {
            // HStack {
            // VStack(alignment: .leading, spacing: 2) {
            // Text("e1RM Progression")
            // .font(.interSemiBold(size: 13))
            // .foregroundStyle(.white.opacity(0.85))
            // Text("\(exercise.name) · Last 3 months")
            // .font(.inter(size: 11))
            // .foregroundStyle(.white.opacity(0.45))
            // }
            // Spacer()
            // Button {
            // withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            // showE1RMPopup = false
            // }
            // } label: {
            // Image(systemName: "xmark")
            // .font(.system(size: 13, weight: .semibold))
            // .foregroundStyle(.white.opacity(0.5))
            // .frame(width: 28, height: 28)
            // .background(Color.white.opacity(0.1), in: Circle())
            // }
            // .buttonStyle(.plain)
            // }
            // .padding(.horizontal, 16)
            // .padding(.top, 16)
            // .padding(.bottom, 12)
            //
            // Rectangle()
            // .fill(Color.white.opacity(0.06))
            // .frame(height: 1)
            // .padding(.horizontal, 16)
            //
            // OneRMProgressionChart(
            // dataPoints: TrendsCalculator.oneRMProgression(
            // from: estimated1RMsForExercise,
            // exerciseName: exercise.name
            // )
            // )
            // .padding(.horizontal, 16)
            // .padding(.top, 14)
            // .padding(.bottom, 14)
            //
            // Rectangle()
            // .fill(Color.white.opacity(0.06))
            // .frame(height: 1)
            // .padding(.horizontal, 16)
            //
            // // DISABLED WHILE ANALYTICS IS OUT OF THE TAB BAR — 2026-11-20. Setting
            // // `selectedTab` to a tag no tab carries does nothing, so this would have been a
            // // button that closes the popup and goes nowhere. TO RESTORE: change the `false`
            // // back to `isPremium` when the Analytics entry in `ContentView` is uncommented.
            // if false && isPremium {
            // Button {
            // withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            // showE1RMPopup = false
            // }
            // selectedTab = .analytics
            // } label: {
            // HStack(spacing: 6) {
            // Text("View Full Analytics")
            // .font(.interSemiBold(size: 13))
            // Image(systemName: "arrow.right")
            // .font(.system(size: 11, weight: .semibold))
            // }
            // .foregroundStyle(Color.appAccent)
            // .frame(maxWidth: .infinity)
            // .padding(.vertical, 12)
            // }
            // .buttonStyle(.plain)
            // } else {
            // Button {
            // withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            // showE1RMPopup = false
            // }
            // AmplitudeService.shared.track(.lockedWidgetTapped(feature: "e1rm_estimate"))
            // showE1RMUpsell = true
            // } label: {
            // HStack(spacing: 6) {
            // Image(systemName: "lock.fill")
            // .font(.system(size: 11, weight: .semibold))
            // Text("Unlock Full Analytics")
            // .font(.interSemiBold(size: 13))
            // }
            // .foregroundStyle(.black)
            // .padding(.horizontal, 20)
            // .padding(.vertical, 10)
            // .background(Color.appAccent)
            // .clipShape(Capsule())
            // }
            // .buttonStyle(.plain)
            // .frame(maxWidth: .infinity)
            // .padding(.vertical, 10)
            // }
            // }
            // .background(
            // LinearGradient(
            // colors: [Color(white: 0.13), Color(white: 0.10)],
            // startPoint: .top,
            // endPoint: .bottom
            // )
            // .clipShape(RoundedRectangle(cornerRadius: 16))
            // )
            // .overlay(
            // RoundedRectangle(cornerRadius: 16)
            // .stroke(Color.white.opacity(0.08), lineWidth: 1)
            // )
            // .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
            // .padding(.horizontal, 20)
            // .transition(.opacity.combined(with: .scale(scale: 0.95)))
            // .zIndex(23)
            // }
            // Sync in progress overlay
            if showSyncOverlay {
                syncInProgressOverlay
                    .transition(.opacity)
                    .zIndex(25)
            }
            // SESSION CELEBRATION. Above the other post-log overlays because it is raised
            // only after they have cleared — nothing it can stack on remains.
            if let celebration = sessionCelebration {
                Color.black.opacity(0.62)
                    .ignoresSafeArea()
                    .onTapGesture {
                        dismissSessionCelebration(kind: celebration.kind.analyticsKind)
                    }
                    .zIndex(28)

                SessionCelebrationCard(
                    kind: celebration.kind,
                    items: celebration.items,
                    onPrimary: { actOnSessionCelebration(celebration.kind) },
                    onDismiss: { dismissSessionCelebration(kind: celebration.kind.analyticsKind) }
                )
                // The status card holds a SNAPSHOT of the plan, and it is the only celebration
                // created during `.planning` — precisely the phase where the plan is still
                // negotiable. Generating ACTIVATES the session, so the card is built at
                // generation, usually while the user is still on the Session tab and cannot
                // see it. Revise then mutates `items` without touching `isActive`, so nothing
                // rebuilds it, and Start Lifting renders a plan that no longer exists. Later
                // cards are built after the edit, which is why only the FIRST is ever wrong.
                //
                // Watched here rather than on the outer chain for two reasons: that chain is
                // already at the type checker's ceiling, and this only needs to observe while
                // a card is actually on screen.
                .onChange(of: sessionPlanSignature) { _, _ in
                    resyncStatusCardToPlan()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .zIndex(29)
            }

            // "Ready to lift?" next-focus popup
            if showReadyToLift, canShowReadyToLift, let focus = nextFocus {
                Color.black.opacity(0.62)
                    .ignoresSafeArea()
                    .onTapGesture {
                        AmplitudeService.shared.track(.readyToLiftDismissed(focusExercise: focus.name))
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            showReadyToLift = false
                        }
                    }
                    .zIndex(26)

                readyToLiftCard(focus: focus)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .zIndex(27)
            }
        }
    }

    private var checkInContent: some View {
        checkInZStack
        // NEXT-SET NUDGE: the decision point.
        //
        // Driven by the row's own measurement rather than by a timer after `logSet()`,
        // because the row only reports its new position AFTER layout has settled — which
        // is precisely the moment the answer becomes knowable. A `DispatchQueue.asyncAfter`
        // guess would be racing the same layout pass.
        .onPreferenceChange(NextSetRowMaxYKey.self) { maxY in
            nextSetRowMaxY = maxY
            guard pendingNextSetNudge else { return }
            // One-shot: consumed whether or not a scroll turns out to be needed, so a
            // single log can never queue a nudge that fires later while the user scrolls.
            pendingNextSetNudge = false
            nudgeNextSetIntoViewIfHidden()
        }
        .onPreferenceChange(LogBarMinYKey.self) { logBarMinY = $0 }
        .onPreferenceChange(ScrollViewportKey.self) { scrollViewport = $0 }
        .onChange(of: syncService.initialSyncComplete) { _, complete in
            if complete {
                if showSyncOverlay {
                    withAnimation(.easeOut(duration: 0.4)) {
                        showSyncOverlay = false
                    }
                }
                // Reload exercise data after delay to let SwiftData process commits
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    loadDataForSelectedLift()
                }
                // Second reload as safety net
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if setsForExercise.isEmpty {
                        loadDataForSelectedLift()
                    }
                }
                // Now safe to evaluate tier journey (user properties are synced)
                evaluateTierJourney()
                evaluateLiftTutorialTrigger()
                // ...and now safe to nominate a next focus. The appear-time call is
                // deliberately ungated (a returning user already has local data and would
                // otherwise be skipped with nothing to recover it), so this covers the other
                // case: a fresh login, where the tab appeared before any history existed.
                //
                // Ordered after the two above on purpose — both can raise a popup, and
                // `maybeShowReadyToLift` bails when one is up rather than stacking on it.
                //
                // If SwiftData has not finished committing at this instant, `nextFocus` is
                // still nil and this bails; the nil → non-nil handler below then catches it,
                // and its sync gate is now satisfied. The two form the complete chain.
                maybeShowReadyToLift()
            }
        }
        .onChange(of: syncService.syncFailed) { _, failed in
            if failed { showSyncFailedAlert = true }
        }
        .onChange(of: showSubmitOverlay) { _, isShowing in
            // When the e1RM-increase dialog appears, snap to the top of the Lift tab.
            if isShowing, overlayDidIncrease {
                scrollProxy?.scrollTo("checkInTop", anchor: .top)
            }
            guard !isShowing else { return }

            // The celebration owns this slot. It no longer competes with the review request:
            // nothing is queued while a session is live (see `logSet()`), so by the time a
            // celebration can appear there is no pending review for it to displace. Session
            // users are asked on session completion instead.
            if consumeSessionCelebration() { return }

            // After the "Increased 1RM" dialog dismisses (auto-dismiss or tap), request an App Store
            // review — once ever — for the queued first post-unlock fundamental progress set.
            guard pendingReviewAfterProgress else { return }
            pendingReviewAfterProgress = false
            hasRequestedAppStoreReview = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                requestReview()
            }
        }
        // The tier overlays are the other thing a log can raise, and `logSet()` RETURNS
        // early on those paths — so `showSubmitOverlay` never fires and the handler above
        // never runs. Without this, completing a lift with a tier-unlocking set would lose
        // the celebration entirely.
        .onChange(of: showTierJourneyOverlay) { _, isShowing in
            guard !isShowing else { return }
            _ = consumeSessionCelebration()
        }
        // Same reasoning for the baseline reveal, which now takes the just-logged and
        // starting-unlock paths the tier overlay used to handle.
        .onChange(of: showBaselineReveal) { _, isShowing in
            guard !isShowing else { return }
            _ = consumeSessionCelebration()
        }
        // First-time trigger: the resources-hint alert (which follows the tutorial
        // popup) was just dismissed — mark the intro complete and show Ready to Lift.
        .onChange(of: tutorialPresenter.showResourcesHint) { wasShowing, isShowing in
            guard wasShowing, !isShowing else { return }
            hasSeenResourcesHint = true
            maybeShowReadyToLift()
            maybeShowSessionStatus()
        }
        // Late-data recovery ONLY: if next-focus wasn't computed yet when the tab
        // appeared (first launch, sync still landing), fire once it first becomes
        // available. Restricted to the nil → non-nil transition on purpose — when
        // logging sets shifts the recommendation from one exercise to another
        // mid-session, the popup must NOT reappear.
        // PROGRAM SESSION (prototype): covers the common case where this view already
        // exists when a session starts, so the selection lands before the tab switch
        // finishes rather than waiting on `onAppear`.
        .onChange(of: sessionStore.pendingSelection) { _, _ in
            consumeSessionSelection()
        }
        // Driven by the query rather than by `logSet`, so a set added or removed anywhere
        // — including a delete — reconciles the rail without a second code path.
        .onChange(of: allLiftSets.count) { _, _ in
            syncSessionProgress()
        }
        .onChange(of: sessionStore.isActive) { _, active in
            if active {
                syncSessionProgress()
                // Dismiss rather than merely hide: a session is the answer to "what
                // next", so a popup nominating a different lift has to go immediately.
                showReadyToLift = false
            }
        }
        .onChange(of: nextFocus?.id) { oldValue, newValue in
            guard oldValue == nil, newValue != nil else { return }
            // Only once the sync has actually finished. Sets arrive progressively, so during
            // an initial sync `nextFocus` goes nil → Squats → Deadlifts → Bench as more
            // history lands. Firing on the FIRST non-nil put the popup up on partial data and
            // the card — which reads `nextFocus` live — then churned through lifts before
            // settling or vanishing. The `initialSyncComplete` handler above re-attempts this
            // once the data is whole, so nothing is lost by waiting.
            guard syncService.initialSyncComplete else { return }
            maybeShowReadyToLift()
        }
        // The session equivalent of the late-data recovery above: a session restored from
        // disk is not live at the moment the tab first appears, so the launch-time call
        // below can fire before there is anything to report.
        .onChange(of: sessionStore.isActive) { wasActive, isActive in
            guard !wasActive, isActive else { return }
            maybeShowSessionStatus()
        }
        .alert("Sync Failed", isPresented: $showSyncFailedAlert) {
            Button("Retry") {
                Task { await SyncService.shared.performInitialSync(isNewUser: false) }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("We couldn't load your data. Check your connection and try again.")
        }
        .alert(presetHintTitle, isPresented: $showPresetHintAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(presetHintMessage)
        }
        .confirmationDialog("Sync in Progress", isPresented: $showSyncDismissConfirmation, titleVisibility: .visible) {
            Button("Continue Anyway") {
                syncOverlayDismissed = true
                withAnimation(.easeOut(duration: 0.3)) {
                    showSyncOverlay = false
                }
            }
            Button("Keep Waiting", role: .cancel) { }
        } message: {
            Text("Your data is still syncing. Logging sets before sync completes may cause duplicates or inconsistencies.")
        }
    }

    private var checkInLifecycle: some View {
        checkInContent
        .task(id: "\(exercises.compactMap(\.currentE1RMLocalCache).reduce(0, +))-\(activeGroupId)-\(allEstimated1RM.count)-\(allLiftSets.count)") {
            strengthTierResult = TrendsCalculator.strengthTierAssessment(
                from: allEstimated1RM,
                exercises: exercises,
                bodyweight: bodyweight,
                biologicalSex: biologicalSex
            )

            // SCOPED TO THE ACTIVE GROUP, not to the five fundamentals. `heatByExercise` defaults
            // to the fundamentals, which would leave every accessory in the tray permanently at
            // the Due end of the scale however hard it had been worked — the exact failure the
            // `limitedTo:` parameter exists for.
            liftHeat = LiftMomentum.heatByExercise(
                sets: allLiftSets,
                estimated1RMs: allEstimated1RM,
                limitedTo: Set(activeGroupExercises.map(\.id))
            )

            var e1rms: [UUID: Double] = [:]
            var trainedDates: [UUID: Date] = [:]
            // Scan the active group's exercises (for the carousel) PLUS every
            // fundamental, so the next-focus inputs (lastTrainedDates / latestE1RMs)
            // are complete regardless of which group is selected. Otherwise next-focus
            // flips depending on the active group, since the loop would only see the
            // fundamentals that happen to be in the current group.
            var exercisesToScan = activeGroupExercises
            let scannedIds = Set(activeGroupExercises.map(\.id))
            for fe in TrendsCalculator.fundamentalExercises where !scannedIds.contains(fe.id) {
                if let ex = exercises.first(where: { $0.id == fe.id }) {
                    exercisesToScan.append(ex)
                }
            }
            for ex in exercisesToScan {
                // Check allEstimated1RM for latest value for this exercise
                if let fromQuery = allEstimated1RM.filter({ $0.exercise?.id == ex.id }).max(by: { $0.createdAt < $1.createdAt }) {
                    e1rms[ex.id] = fromQuery.value
                } else if let e1rm = ex.currentE1RMLocalCache {
                    // Fall back to cache
                    e1rms[ex.id] = e1rm
                }
                if let date = ex.currentE1RMDateLocalCache {
                    trainedDates[ex.id] = date
                }
            }
            latestE1RMs = e1rms
            lastTrainedDates = trainedDates

            // Count sets logged inside the next-focus rate-limit window, per fundamental
            // exercise. The function-side gate skips any exercise at/over the cap.
            let cutoff = Date().addingTimeInterval(-TrendsCalculator.nextFocusRecentWindowSeconds)
            let fundamentalIds = Set(TrendsCalculator.fundamentalExercises.map(\.id))
            var counts: [UUID: Int] = [:]
            for set in allLiftSets {
                guard set.createdAt >= cutoff,
                      let exId = set.exercise?.id,
                      fundamentalIds.contains(exId) else { continue }
                counts[exId, default: 0] += 1
            }
            recentSetCounts = counts
        }
        .onAppear {
            // Your Lifts tray: the last height the user chose, `.default` if they never chose.
            liftsTrayHeight = LiftsTrayHeight.persisted ?? .default

            // PROGRAM SESSION (prototype): land on the session's first lift. Consumed
            // here as well as in the onChange below because a session can start while
            // this view does not yet exist — the user may open the app straight onto
            // the Session tab, in which case only this runs.
            sessionStore.finalizeIfIdle4h()
            sessionStore.dissolveIfSetlessAndRolledOver()
            syncSessionProgress()
            consumeSessionSelection()

            // Evaluate the tutorial-popup trigger on every tab appearance
            // (not just first-appearance) so returning to Lift after unlocking
            // the tier on this same launch still fires the popup. The
            // AppStorage flag guarantees one-shot semantics.
            if syncService.initialSyncComplete {
                evaluateLiftTutorialTrigger()
            }

            // Per-launch auto-show of "Ready to lift?", evaluated on every Lift-tab
            // appearance (including returning from another tab).
            // `readyToLiftShownThisLaunch` keeps it to once per launch. Deliberately
            // NOT gated on initialSyncComplete: a returning user already has local
            // next-focus data, and gating would skip the show without the nil →
            // non-nil onChange below ever firing to recover it.
            maybeShowReadyToLift()
            maybeShowSessionStatus()

            // A card left over from a session that has since ended. Reachable: finish a
            // lift, switch to the Session tab, End Session there, come back — the card is
            // still set and would offer to continue a session that no longer exists.
            //
            // Cleared HERE rather than guarded at the render or observed on `isActive`,
            // because both of those also fire during the card's own session CTA — which
            // calls `finish()` — and would cut its exit animation short.
            if sessionCelebration != nil, !sessionStore.isActive {
                sessionCelebration = nil
            }

            // Safety net. Every path through `logSet()` raises one of the overlays whose
            // false-edge consumes a pending celebration, so this is not the primary route —
            // but an app backgrounded mid-overlay can miss that edge, and a celebration
            // left in the store would then never be seen. Fires only when nothing else is
            // on screen, and is a no-op when there is nothing pending.
            if sessionCelebration == nil, !showSubmitOverlay, !showTierJourneyOverlay,
               !showBaselineReveal {
                consumeSessionCelebration()
            }

            if hasAppeared {
                // Re-fetch exercise data on tab return (e.g., after deleting from History)
                loadDataForSelectedLift()
                return
            }
            hasAppeared = true

            print("📋 LOCAL UserProperties on appear: bodyweight=\(String(describing: userProperties.bodyweight)), biologicalSex=\(String(describing: userProperties.biologicalSex)), weightUnit=\(userProperties.preferredWeightUnit.rawValue)")

            // Show sync overlay if sync hasn't completed and user hasn't dismissed it
            if !syncService.initialSyncComplete && !syncOverlayDismissed {
                showSyncOverlay = true
            }

            if syncService.syncFailed {
                showSyncFailedAlert = true
            }

            // Only evaluate tier journey if sync is already done (e.g., subsequent app opens)
            if syncService.initialSyncComplete {
                evaluateTierJourney()
            }

            // Load data for selected exercise — delayed to let @Query resolve
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                loadDataForSelectedLift()
            }
        }
        .onChange(of: exercises.count) { _, _ in
            // Exercises query resolved — reload selected exercise data
            if setsForExercise.isEmpty && selectedExercise != nil {
                loadDataForSelectedLift()
            }
        }
        .onChange(of: exercises.compactMap(\.currentE1RMLocalCache).count) { oldCount, newCount in
            // Reload exercise data whenever e1RM count increases and sets are empty.
            if newCount > oldCount && setsForExercise.isEmpty {
                loadDataForSelectedLift()
            }

            // Re-evaluate after sync populates data (only on first transition from 0)
            // Don't evaluate during calibration — the applyCalibration path handles tier journey
            if oldCount == 0 && newCount > 0 {
                if !showTierJourneyOverlay && pendingCalibrationSet == nil {
                    evaluateTierJourney()
                }
            }

            // In none state, default to first unlogged exercise — but NOT while the user is viewing
            // an accessory. A non-fundamental first set bumps this e1RM count too, and without this
            // guard it would yank the user onto a fundamental (selectedLiftIndex change → exits
            // accessory mode).
            if !isAccessoryMode,
               strengthTierResult.overallTier == .none,
               activeGroupId == ExerciseGroup.tierExercisesId {
                let unloggedExerciseIds = Set(
                    strengthTierResult.exerciseTiers
                        .filter { $0.e1rm == nil }
                        .map { $0.exercise.id }
                )
                if let firstUnloggedIndex = activeGroupExercises.firstIndex(where: { unloggedExerciseIds.contains($0.id) }) {
                    selectedLiftIndex = firstUnloggedIndex
                }
            }

            // Restore persisted exercise selection (overrides defaults above)
            if let restoredExerciseId = CheckInView.restoredActiveExerciseId(),
               let index = activeGroupExercises.firstIndex(where: { $0.id == restoredExerciseId }) {
                selectedLiftIndex = index
            }

            loadDataForSelectedLift()
        }
        .onChange(of: selectedLiftIndex) { _, _ in
            isAccessoryMode = false
            selectedAccessoryId = nil
            viewingDate = actualToday
            loadDataForSelectedLift()
            persistActiveExercise(selectedGroupExercise?.id)
        }
        // THE MUTE DIES WHEN THE SELECTION MOVES, which is what its own doc comment has always
        // claimed and what nothing actually did.
        //
        // `isLiftSelectionMuted` hides the tray's selected-cell treatment without changing the
        // selection — tapping the already-selected cell toggles it. It was only ever cleared by the
        // tray's own handler, so any PROGRAMMATIC move left it set: start a session, take the
        // "continue with Bench" prompt, and the panel and the Next button followed the session
        // correctly while the tray showed nothing selected. `@State` resets on relaunch, which is
        // why it appeared to fix itself and why it was hard to reproduce.
        //
        // Safe against the toggle it must not undo: tapping the active cell returns early without
        // moving the index, so this does not fire for the one gesture that sets the flag.
        .onChange(of: selectedLiftIndex) { _, _ in
            isLiftSelectionMuted = false
        }
        .onChange(of: activeGroupId) { _, newValue in
            selectedLiftIndex = 0
            isAccessoryMode = false
            selectedAccessoryId = nil
            loadDataForSelectedLift()
            persistActiveGroup(newValue)
            persistActiveExercise(activeGroupExercises.first?.id)
        }
    }

    private var checkInSheets: some View {
        checkInLifecycle
        .fullScreenCover(isPresented: $showSetPlanDetail) {
            ActiveSetPlanDetailView(
                items: sessionStore.items,
                beforeWeights: setPlanDetailWeights.before,
                afterWeights: setPlanDetailWeights.after
            )
        }
        .fullScreenCover(isPresented: $showLiftDetail) {
            if let exercise = selectedGroupExercise {
                // THE READINGS ARE HANDED OVER; ONLY THE CHART FETCHES. This screen already
                // holds the heat map, the tier result and this lift's sets, so every number the
                // two surfaces share is computed once, here. The exception is the progression
                // series: the detail view's 1M/3M/1Y picker can look back a year, which this
                // screen's 3-month window cannot answer, and its fetch is scoped to one exercise.
                LiftDetailView(
                    exerciseId: exercise.id,
                    exerciseName: exercise.name,
                    exerciseIcon: exercise.icon,
                    e1rm: liftDetailE1RM(for: exercise),
                    tier: liftDetailTier(for: exercise),
                    heat: liftHeat[exercise.id] ?? 0,
                    daysSinceTrained: liftDetailDaysSince,
                    // The DEFAULTED bodyweight, deliberately — `strengthTierResult` uses the same
                    // 200lb fallback, and passing the raw optional here would have the detail view
                    // say "set your bodyweight" while the tray beside it shows a tier.
                    bodyweight: bodyweight,
                    biologicalSex: sex,
                    weightUnit: userProperties.preferredWeightUnit
                )
            }
        }
        .sheet(isPresented: $showSetPlanCatalog) {
            // `sessionPlanItem` is non-nil only for a lift the live session covers, so the
            // same sheet edits the session there and the global default everywhere else.
            SetPlanCatalogSheet(
                sessionExerciseId: sessionPlanItem?.exerciseId,
                scopeName: sessionPlanItem?.exerciseName
            )
        }
        .sheet(isPresented: $showHub, onDismiss: {
            if let selectedId = hubSelectedExerciseId {
                if let index = activeGroupExercises.firstIndex(where: { $0.id == selectedId }) {
                    isAccessoryMode = false
                    selectedAccessoryId = nil
                    selectedLiftIndex = index
                } else {
                    isAccessoryMode = true
                    selectedAccessoryId = selectedId
                    loadDataForExercise(selectedId)
                }
                hubSelectedExerciseId = nil
            }
            hubDeepLinkExerciseId = nil
            hubSection = .exercises
        }) {
            HubView(
                exercises: exercises,
                selectedExercisesId: $hubSelectedExerciseId,
                selectedSection: $hubSection,
                activeGroupId: $activeGroupId,
                deepLinkExerciseId: hubDeepLinkExerciseId,
                onExerciseCreated: { name, loadType, movementType, icon in
                    createExercise(name: name, loadType: loadType, movementType: movementType, icon: icon)
                },
                onExerciseSaved: { exercise, name, movementType, icon, notes, barbellWeight in
                    saveExercise(exercise, name: name, movementType: movementType, icon: icon, notes: notes, barbellWeight: barbellWeight)
                },
                onExerciseDeleted: { exercise in
                    deleteExercise(exercise)
                    showHub = false
                }
            )
            .presentationDetents([.large])
            .presentationContentInteraction(.scrolls)
            .presentationDragIndicator(.visible)
        }
        // A FULL-SCREEN COVER, NOT A SHEET. The picker cannot be swiped away — both of its panes
        // scroll, and a flick at the top of either one kept closing it mid-edit — and a card with
        // a grabber promises exactly the gesture that is being withheld. A cover has no grabber and
        // no peek of the screen behind, so Done reads as the way out because it is the only one.
        .fullScreenCover(isPresented: $showYourLiftsEditor) {
            // The SAME form the Hub's Groups tab used to present, handed the Your Lifts group —
            // so the locked fundamentals, the save-time floor restore and the ordering all come
            // from one implementation rather than a second one written for this entry point.
            if let group = allGroups.first(where: { $0.groupId == ExerciseGroup.yourLiftsId && !$0.deleted }) {
                // THE NEW PICKER. `GroupFormSheet` is retained and still compiles; it is simply
                // no longer reached from here, so restoring it is swapping this call back.
                //
                // THIS IS THE REAL ENTRY POINT, and the comment that used to sit above said the
                // tray's plus opened the Hub. It does not — it opens this sheet directly, and the
                // Hub is reached from the group menu's "Open Catalog". Trusting that note cost a
                // round trip: the Hub's case was swapped first and the plus button kept showing
                // the old form.
                //
                // WRITES ON EVERY TAP, not on save. `GroupFormSheet` collected a set and called
                // `onSave` once when dismissed; the picker commits each change immediately, which
                // is why `updateYourLifts` is called from the binding rather than from a callback.
                ExercisePickerView(
                    exercises: exercises,   // the @Query already excludes deleted
                    selectedIds: Binding(
                        get: { Set(group.exerciseIds) },
                        set: { newValue in
                            // ORDER PRESERVED. `exerciseIds` is an array and the tray's long-press
                            // reorder owns it — rebuilding from an unordered Set would reshuffle a
                            // list arranged by hand. Removals filter in place, additions append.
                            var ids = group.exerciseIds.filter { newValue.contains($0) }
                            for id in newValue where !ids.contains(id) { ids.append(id) }
                            updateYourLifts(exerciseIds: ids)
                        }
                    ),
                    lockedIds: Set(TrendsCalculator.fundamentalExercises.map(\.id))
                )
            }
        }
        // LEGACY GROUPS. The tray's plus while a custom group is active: the group's own form,
        // with the same save path `GroupEditorView.updateGroup` uses.
        .sheet(item: $editingCustomGroup) { group in
            GroupFormSheet(exercises: exercises, existingGroup: group) { name, ids in
                group.name = name
                group.exerciseIds = ids
                group.lastModifiedDatetime = Date()
                try? modelContext.save()
                Task { await SyncService.shared.syncGroup(group) }
            }
        }
        // LEGACY GROUPS. The full manager, reachable only from `legacyGroupMenu`.
        .sheet(isPresented: $showGroupManager) {
            VStack(spacing: 0) {
                GroupEditorView(exercises: exercises, activeGroupId: $activeGroupId)
                Button {
                    showGroupManager = false
                } label: {
                    Text("Done")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.appAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(Color(white: 0.10).ignoresSafeArea())
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showWeightPicker) {
            weightPickerSheet
                .presentationDetents([.height(480)])
                .presentationDragIndicator(.visible)
                .presentationBackground(
                    LinearGradient(
                        colors: [Color(white: 0.18), Color(white: 0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
        .sheet(isPresented: $showRepsPicker) {
            repsPickerSheet
                .presentationDetents([.height(480)])
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $showSessionUpsell) {
            // Opens on Smart Sessions, which is what the button just offered.
            PremiumPaywall(source: .readyToLift) { _ in showSessionUpsell = false }
        }
        .fullScreenCover(isPresented: $showE1RMUpsell) {
            PremiumPaywall(source: .lockedE1RM) { _ in showE1RMUpsell = false }
        }
        .overlay {
            if showSetsInfoSheet {
                SetsInfoOverlay(isPresented: $showSetsInfoSheet)
                    .transition(.opacity)
                    .zIndex(50)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showSetsInfoSheet)
    }

    // MARK: - Phase 1: Strength Header

    private var strengthHeader: some View {
        // Blank the tier only for the genuine unlock-spoiler case (`suppressTierDisplay`, set on a
        // fundamental's first tier log). Previously this also keyed off `showCalibrationAlert`, which
        // forced the locked "Unlock Your Strength Tier" state for an already-unlocked user logging an
        // accessory's first set — flashing the checklist as the alert dismissed.
        let tier: StrengthTier = suppressTierDisplay ? .none : strengthTierResult.overallTier
        let isChecklistMode = tier == .none
        let loggedCount = strengthTierResult.exerciseTiers.filter { $0.e1rm != nil }.count
        let limitingTier = strengthTierResult.exerciseTiers
            .first(where: { $0.exercise.id == strengthTierResult.limitingExercise.id })?.tier ?? .novice

        return VStack(spacing: 4) {
            // PROGRAM SESSION (prototype): a third mode in this same container rather
            // than a separate widget, so the header keeps identical dimensions whether
            // you are browsing or mid-session. The swap itself is the state machine.
            if sessionVisible {
                sessionRailRows
            } else if isChecklistMode {
                let isTierGroup = activeGroupId == ExerciseGroup.tierExercisesId
                // Row 1: Title on left, dots on right
                HStack(alignment: .center) {
                    Text("Unlock Your Strength Tier")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)

                    Spacer()

                    HStack(spacing: 6) {
                        ForEach(Array(strengthTierResult.exerciseTiers.enumerated()), id: \.offset) { _, item in
                            Circle()
                                .fill(item.e1rm != nil ? Color.appAccent : .white.opacity(0.15))
                                .overlay(
                                    item.e1rm == nil
                                        ? Circle().stroke(.white.opacity(0.3), lineWidth: 1)
                                        : nil
                                )
                                .frame(width: 8, height: 8)
                        }
                    }
                }

                // Row 2: Subtitle on left, count on right
                HStack(alignment: .center) {
                    Text(isTierGroup ? "Log at least one set of each exercise" : "Log all 5 strength tier exercises")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.35))

                    Spacer()

                    Text("\(loggedCount) of 5 logged")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.35))
                }
            } else {
                // Normal tier header
                // Labels row
                HStack {
                    Text("STRENGTH TIER")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .tracking(1)
                        .padding(.leading, 30)
                    Spacer()
                    // PROGRAM SESSION (prototype): next-focus is the free path. Premium
                    // users get Sessions instead, and two recommenders in one corner is
                    // exactly the collision the rail exists to avoid. No eyebrow over the
                    // premium chip — it already says what it is.
                    if !isPremium, nextFocus != nil {
                        Text("NEXT FOCUS")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.3))
                            .tracking(1)
                    }
                }

                // Content row
                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    Image(tier.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 24, height: 24)
                        .foregroundStyle(StrengthTier.elite.color)
                        .alignmentGuide(.lastTextBaseline) { d in d[.bottom] - 4 }
                    Text(tier.title)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(tier.color)

                    Spacer()

                    if isPremium {
                        startSessionChip
                    } else if let focus = nextFocus {
                        // Chip treatment so the next-focus name reads as tappable
                        // (the tap itself is handled by the right-hand overlay
                        // below, which is sized to contain this chip). Same
                        // vocabulary as `verticalPlanSelector` — radius 7, faint
                        // fill + hairline border, accent-tinted leading icon.
                        // Kept at the original caption size, and the icon at 13pt,
                        // so the content row's height stays driven by the 22pt
                        // tier title rather than by this chip.
                        HStack(spacing: 5) {
                            Image(focus.icon)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 18, height: 18)
                                .foregroundStyle(Color.appAccent.opacity(0.8))
                            Text(shortDisplayName(for: focus.name))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        // Asymmetric padding: tight on the leading edge and top/bottom
                        // so the icon can fill more of the chip, but the original 9pt
                        // kept on the trailing edge so the text keeps its breathing
                        // room. 3pt vertical caps the chip at 18 + 6 = 24pt, which
                        // still fits the row's ~26pt baseline band (see guide below).
                        .padding(.leading, 5)
                        .padding(.trailing, 9)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.06)))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                        // Sit the chip inside the row's existing baseline band
                        // instead of hanging below it. Same guide the tier icon
                        // uses above: without it the chip's bottom padding extends
                        // past the 22pt title's descender and grows the row.
                        .alignmentGuide(.lastTextBaseline) { d in d[.bottom] - 4 }
                    } else if limitingTier == .legend {
                        Text("All lifts at Legend tier")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
        }
        .padding(12)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(headerBorderColor(tier: tier, isChecklistMode: isChecklistMode), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            // During a session the header belongs to the rail, which has its own
            // controls — tapping through to the Strength tab would fight it.
            guard !sessionVisible else { return }
            selectedSetData.pendingScrollToStrengthTop = true
            selectedTab = .strength
        }
        // Right-hand NEXT FOCUS area opens the "Ready to lift?" popup instead of
        // navigating to the Strength tab. Taps elsewhere fall through to the
        // navigation gesture above.
        //
        // Sized to contain the whole next-focus chip so the visible button and its
        // hit target agree. Worst case is "Deadlifts" (the longest fundamental
        // after `shortDisplayName` shortening) at ~94pt: 18pt padding + 13pt icon
        // + 5pt spacing + ~58pt of caption text. 0.35 clears that on the narrowest
        // supported phone (~343pt card → ~120pt) while still starting well right of
        // the tier title, which ends around 186pt even for "Intermediate".
        .overlay {
            // Suppressed whenever something else owns this corner: the rail's action
            // button mid-session, or the premium Session chip. Previously gated on the
            // session alone, which left this invisible region on top of the premium chip
            // and opened the next-focus popup on tap.
            if !sessionVisible && !isPremium {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Color.clear
                        .frame(width: geo.size.width * 0.35)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if let focus = nextFocus {
                                mediumHaptic.impactOccurred()
                                // Warm the engine for the popup's "LET'S GO" CTA,
                                // the likely next tap.
                                mediumHaptic.prepare()
                                // A manual open counts as this launch's showing, so the
                                // automatic one can't fire later in the same session.
                                // Manual taps themselves are never gated by this flag.
                                tutorialPresenter.readyToLiftShownThisLaunch = true
                                AmplitudeService.shared.track(
                                    .readyToLiftShown(focusExercise: focus.name, trigger: "manual")
                                )
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                                    showReadyToLift = true
                                }
                            } else {
                                selectedSetData.pendingScrollToStrengthTop = true
                                selectedTab = .strength
                            }
                        }
                }
            }
            }
        }
    }

    // MARK: - Program session rail (prototype)

    /// Premium's replacement for the next-focus chip. Same slot, same chip vocabulary and
    /// the same ~24pt height, so the header does not resize between the two audiences.
    ///
    /// Because it owns this corner, the invisible next-focus tap region below is gated off for
    /// premium — otherwise that region would sit on top of this chip and swallow the tap.
    ///
    /// Navigation only. The store still supports `pendingAutoStart`, so making this open
    /// straight into a draft is one line away — it is just not what this does for now.
    private var startSessionChip: some View {
        Button {
            mediumHaptic.impactOccurred()
            selectedTab = .session
        } label: {
            // Premium treatment, arrived at after trying flat black + white border. That
            // read as a system chip — correct, but inert. Everything here is doing one job:
            // make a small mark feel like it opens something worth opening.
            //
            // Geometry is deliberately unchanged from the flat version. This sits in a
            // dense header whose height is pinned so it does not resize when a session
            // starts, so the paddings, corner radius and baseline guide all stay put.
            HStack(spacing: 5) {
                // Glints every few seconds rather than pulsing. A pulse would read as a
                // loading indicator; a slow catch of light reads as something latent —
                // which is exactly what an unopened session is.
                GlintingSparkle(size: 13)
                    .foregroundStyle(Color.appAccent)

                Text("Session")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.leading, 7)
            .padding(.trailing, 9)
            .padding(.vertical, 3)
            // Diagonal rather than flat: a single fill is a swatch, a gradient reads as a
            // surface catching light from somewhere.
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(
                        LinearGradient(
                            colors: [Color.appAccent.opacity(0.30), Color.appAccent.opacity(0.11)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            // The border carries the same light direction as the fill, so the top-left
            // edge is lit and the bottom-right falls away. A uniform stroke flattens the
            // whole thing back into a swatch.
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.appAccent.opacity(0.85), Color.appAccent.opacity(0.30)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            // Just enough to lift it off the header card. Tinted, not black — a grey
            // shadow under an amber chip reads as dirt.
            .shadow(color: Color.appAccent.opacity(0.22), radius: 4, y: 1)
            .alignmentGuide(.lastTextBaseline) { d in d[.bottom] - 4 }
        }
        .buttonStyle(.plain)
    }

    /// Effort key for a set just logged, derived the same way `actualEffort(for:)` derives
    /// its label — compared against the e1RM standing BEFORE this set. Returns the key
    /// form the session tiles use rather than a display label.
    private func loggedEffortKey(weight: Double, reps: Int, priorE1RM: Double) -> String {
        guard weight > 0 else { return "moderate" }
        let estimated = OneRMCalculator.estimate1RM(weight: weight, reps: reps)

        if priorE1RM > 0 && (estimated - priorE1RM) > 0.0001 { return "pr" }

        let percent = priorE1RM > 0 ? estimated / priorE1RM : 0
        switch TrendsCalculator.IntensityBucket.from(percent1RM: percent) {
        case .pr, .nearMax: return "redline"
        case .hard: return "hard"
        case .moderate: return "moderate"
        case .easy: return "easy"
        }
    }

    /// Push the session's set counts in from the store of record.
    ///
    /// Lower bound is the start of the session's own day, so work done before you hit
    /// Start Lifting still counts — squat in the morning and a session including squats
    /// opens with them already done rather than asking twice.
    ///
    /// Deliberately NO upper bound. A session owns whatever is logged while it is active,
    /// so a set at 12:04am counts toward a session begun at 11:30pm. Clamping to the day
    /// would make a session forget itself at midnight, mid-workout.
    private func syncSessionProgress() {
        // A showcase session is authored, not lived, and reconciling it against real sets
        // defeats it twice over. The visible half is that today's work fills tiles the
        // screenshot wants empty. The subtler half is the phase: `recordSetCount` calls
        // `markUnderway()` as soon as any lift shows work beyond what was credited at
        // activation, and since the showcase credits nothing, a single set logged today
        // sent it straight past Planning — skipping the Start Lifting step the screenshots
        // are being taken of.
        guard !ShowcaseSessionOverride.isEnabled else { return }

        guard sessionStore.isActive,
              let sessionDay = sessionStore.startedOnDay else { return }
        let dayStart = Calendar.current.startOfDay(for: sessionDay)

        for item in sessionStore.items {
            let count = allLiftSets.filter {
                $0.exercise?.id == item.exerciseId
                    && !$0.deleted
                    && !$0.isBaselineSet
                    && $0.createdAt >= dayStart
            }.count

            if count == 0 {
                // Zero is ambiguous from here: it means either "every set was deleted" or
                // "the query has not seen the insert yet". Distinguished by asking whether
                // the query has ANY set for this lift today, baselines included — a lift
                // that was just logged has one, a lift genuinely emptied has none.
                //
                // Without this, `recordSetCount` refuses stale zeros (it cannot tell them
                // apart either) and a deleted-to-empty lift would keep its tiles.
                let hasAnySetToday = allLiftSets.contains {
                    $0.exercise?.id == item.exerciseId
                        && !$0.deleted
                        && $0.createdAt >= dayStart
                }
                if !hasAnySetToday {
                    sessionStore.clearLoggedSets(forExerciseId: item.exerciseId)
                }
                continue
            }

            sessionStore.recordSetCount(count, forExerciseId: item.exerciseId)
        }
    }

    /// Select whatever exercise the session is asking for, then clear the request so it
    /// cannot fire twice and fight a manual selection.
    private func consumeSessionSelection() {
        guard let exerciseId = sessionStore.pendingSelection else { return }
        sessionStore.pendingSelection = nil
        navigateToTierExercise(exerciseId)
    }

    /// Amber while a session is live, so the mode is readable before any text is.
    private func headerBorderColor(tier: StrengthTier, isChecklistMode: Bool) -> Color {
        if sessionVisible { return Color.appAccent.opacity(0.45) }
        return isChecklistMode ? .white.opacity(0.15) : tier.color.opacity(0.3)
    }

    /// What the rail's single right-hand button offers, if anything. Resolved in priority
    /// order — finishing outranks a stale prompt, which outranks getting back on plan.
    private enum RailAction {
        /// Advance to the next lift that still needs work. Prominent — you just finished
        /// something and the rail is telling you where to go.
        case advance
        /// Step to the next lift in program order, wrapping. De-emphasised: you are
        /// exactly where you should be, and this is only for looking ahead.
        case cycle
        case resume, finish
    }

    private var railAction: RailAction? {
        guard sessionVisible else { return nil }
        if sessionStore.allComplete { return .finish }

        guard let selectedId = selectedExercise?.id else { return nil }
        // Off-script: whatever you are doing is fine, but offer the way back.
        guard let item = sessionStore.item(for: selectedId) else { return .resume }
        // On a lift you have already finished, with work still left elsewhere.
        if item.isComplete && sessionStore.nextIncomplete != nil { return .advance }
        // Mid-lift and on plan — still let them move through the session's exercises.
        if sessionStore.items.count > 1 { return .cycle }
        return nil
    }

    /// Two rows, mirroring the other two header modes so the container's height is
    /// unchanged: labels row, then a content row holding the lift chain and the action.
    @ViewBuilder
    private var sessionRailRows: some View {
        // Row 1 — labels, same treatment as STRENGTH TIER / NEXT FOCUS.
        HStack {
            Text("TODAY'S SESSION")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white)
                .tracking(1)

            Spacer()

            Text("\(sessionStore.completedCount) OF \(sessionStore.items.count)")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white.opacity(0.3))
                .tracking(1)
        }

        // Row 2 — the chain, and the action. `minHeight: 26` pins this to the band the
        // normal mode's 22pt tier title produces, which is the whole reason the header
        // does not resize when a session starts.
        HStack(alignment: .center, spacing: 6) {
            liftChain

            Spacer(minLength: 4)

            if let action = railAction {
                railButton(action)
            }
        }
        .frame(minHeight: 26)
    }

    /// Font sizes the chain may use, largest first. `ViewThatFits` picks the first that fits.
    private static let chainFontSizes: [CGFloat] = [14, 13, 12, 11, 10, 9]

    /// The lift chain, at ONE font size for every name.
    ///
    /// This used to be a single HStack with `.minimumScaleFactor(0.6)`, which produced
    /// visibly mismatched text: `minimumScaleFactor` is applied per `Text`, and each one
    /// shrinks only as much as its own allotted width demands. So "Bench" and "Rows" stayed
    /// at full size, "Squats" shrank a little, and "Deadlifts" and "OH Press" shrank most —
    /// five different sizes in one row.
    ///
    /// `ViewThatFits` fixes it by changing what varies. Each candidate below renders the
    /// whole chain at a single uniform size, and the first one that fits the available width
    /// wins. Shrinking still happens on a crowded five-lift session, but it happens to the
    /// row as a whole rather than to individual names.
    private var liftChain: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Self.chainFontSizes, id: \.self) { size in
                chain(fontSize: size)
            }
        }
    }

    private func chain(fontSize: CGFloat) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(sessionStore.items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white.opacity(0.25))
                }

                HStack(spacing: 3) {
                    Text(item.shortName)
                        .font(.system(size: fontSize, weight: .semibold))
                        .foregroundStyle(chainColor(for: item))

                    if item.isComplete {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.appAccent)
                    }
                }
            }
        }
        .lineLimit(1)
        // Every candidate must report its true ideal width, or `ViewThatFits` would see the
        // first one "fit" by compressing and never try a smaller size.
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Amber once done, white for where you are, grey for what is ahead.
    private func chainColor(for item: ProgramSessionStore.Item) -> Color {
        if item.isComplete { return Color.appAccent }
        if item.exerciseId == selectedExercise?.id { return .white }
        return .white.opacity(0.4)
    }

    // Deliberately not `@ViewBuilder`: this returns exactly one `Button`, and the
    // attribute would try to read the `switch` below as view content rather than as
    // ordinary control flow.
    private func railButton(_ action: RailAction) -> some View {
        // Each state carries a glyph, and the directional ones sit on the side they point
        // toward: the forward arrow trails "Next", the u-turn leads "Resume". Reading
        // order then matches the direction of travel instead of fighting it.
        let title: String
        let symbol: String
        let symbolTrails: Bool

        switch action {
        case .advance, .cycle:
            title = "Next"; symbol = "arrow.forward"; symbolTrails = true
        case .resume:
            title = "Resume"; symbol = "arrow.uturn.backward"; symbolTrails = false
        case .finish:
            title = "Finish"; symbol = "checkmark"; symbolTrails = false
        }

        // Quiet while you are already exactly where you should be — `cycle` is for
        // looking ahead, and would read as nagging in full amber.
        let isQuiet = (action == .cycle)

        return Button {
            mediumHaptic.impactOccurred()
            switch action {
            case .advance, .resume:
                if let target = sessionStore.nextIncomplete {
                    navigateToTierExercise(target.exerciseId)
                }
            case .cycle:
                if let current = selectedExercise?.id,
                   let target = sessionStore.itemAfter(exerciseId: current) {
                    navigateToTierExercise(target.exerciseId)
                }
            case .finish:
                sessionStore.finish()
                selectedTab = .session
            }
        } label: {
            HStack(spacing: 4) {
                if !symbolTrails {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .bold))
                }

                Text(title)
                    .font(.system(size: 12, weight: .bold))

                if symbolTrails {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .bold))
                }
            }
            .foregroundStyle(isQuiet ? .white.opacity(0.6) : .black)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isQuiet ? Color.white.opacity(0.08) : Color.appAccent)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(isQuiet ? Color.white.opacity(0.14) : .clear, lineWidth: 1)
            )
            // The chain beside this can shrink; the button cannot, or the glyph and
            // label start colliding on a narrow screen.
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }

    // "Ready to lift?" popup — surfaces the same next-focus fundamental and, on
    // its CTA, selects that exercise on the Lift tab (navigateToTierExercise).
    /// Auto-show the "Ready to lift?" popup at most once per launch, only after the
    /// user has unlocked their starting tier AND been through the intro flow
    /// (tutorial popup + the resources-hint alert). First appearance fires right
    /// after the resources hint is dismissed; thereafter it fires on the first Lift
    /// tab view of each new launch.
    /// Whether next-focus is allowed to be on screen at all.
    ///
    /// Used by the RENDER as well as the triggers. `showReadyToLift` is state that
    /// outlives the conditions that set it: anything that raised the popup a moment
    /// before a session started — or during the window where `entitlementRecords` has
    /// not loaded yet and `isPremium` still reads false — would otherwise keep it on
    /// screen straight through the session. Gating the trigger only fixes the cause you
    /// happened to think of; gating the render makes the state unreachable.
    /// Whether the popup may appear at all.
    ///
    /// Free users only — premium's corner is the Session chip, and the invisible tap region
    /// behind it is gated off to match, so this and the chip's own visibility agree. That
    /// agreement is the point: if the chip is on screen, tapping it must produce the popup.
    private var canShowReadyToLift: Bool { !isPremium }

    /// Whether the AUTOMATIC nudge may fire.
    ///
    /// Adds the one condition that must NOT gate a manual tap. Someone who already has today's
    /// session or receipt does not need to be nudged toward a next focus — but if they tap the
    /// chip asking for it, they should get it.
    ///
    /// These were one property, used as both the render gate and this guard, which made the chip
    /// silently dead for anyone holding a session or a receipt: the tap fired and set the flag,
    /// and the render gate then refused to draw. Reachable in production for a lapsed
    /// subscriber, and reliably via the Free override with a session in the store.
    private var canAutoShowReadyToLift: Bool {
        canShowReadyToLift && !sessionStore.ownsTodaysRecommendation
    }

    /// The premium mirror of `maybeShowReadyToLift`.
    ///
    /// Same touchpoints, same once-per-launch budget, opposite audience: that popup answers
    /// "what should I do next" for free users from next-focus, and this answers it for a
    /// premium user who has a session already running. A user is never in both states —
    /// `canAutoShowReadyToLift` requires `!isPremium`, and this requires a live session — but
    /// the guards are written independently rather than relying on that, because the two
    /// conditions are set in different files and nothing enforces that they stay disjoint.
    ///
    /// No delay before showing, unlike its counterpart. The 0.45s there exists to let the
    /// Lift tab settle before a popup about a lift the user has not chosen; this one is about
    /// work already in progress, and the pause reads as a stutter rather than as composure.
    /// Rebuild a showing `.status` card against the current plan. See the `onChange` that
    /// calls this for why only this kind can go stale.
    private func resyncStatusCardToPlan() {
        guard let current = sessionCelebration, case .status = current.kind else { return }
        guard let next = sessionStore.nextIncomplete else {
            sessionCelebration = nil
            return
        }
        sessionCelebration = SessionCelebrationState(
            kind: .status(next: next),
            items: sessionStore.items
        )
    }

    private func maybeShowSessionStatus() {
        guard !tutorialPresenter.sessionStatusShownThisLaunch,
              sessionStore.isActive,
              // Nothing to continue to. A finished session is the `.session` card's job, and
              // it arrives through the pending-celebration path.
              let next = sessionStore.nextIncomplete,
              // Never stack. A pending celebration means a set was just logged and the real
              // card is a moment away; the intro flow and the tier journey both own the
              // screen outright when they are up.
              sessionCelebration == nil,
              sessionStore.pendingLiftCelebration == nil,
              !sessionStore.pendingSessionCelebration,
              !showReadyToLift,
              !showBaselineReveal,
              !showTierJourneyOverlay,
              !tutorialPresenter.showLiftTutorial,
              !tutorialPresenter.showResourcesHint
        else { return }

        tutorialPresenter.sessionStatusShownThisLaunch = true
        AmplitudeService.shared.track(.sessionCelebrationShown(kind: "status"))
        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
            sessionCelebration = SessionCelebrationState(kind: .status(next: next),
                                                         items: sessionStore.items)
        }
    }

    private func maybeShowReadyToLift() {
        guard !tutorialPresenter.readyToLiftShownThisLaunch,
              !showReadyToLift,
              // PROGRAM SESSION (prototype): next-focus is the free experience. For
              // premium users Sessions answers "what should I do next", and a popup
              // nominating a different lift on top of it is the same two-recommenders
              // collision the header swap exists to prevent. The receipt check covers
              // the free-user-who-just-upgraded case for the rest of the day.
              canAutoShowReadyToLift,
              userProperties.hasMetStrengthTierConditions,
              // Never stack on the intro flow while it is actually on screen.
              !tutorialPresenter.showLiftTutorial,
              !tutorialPresenter.showResourcesHint,
              // Intro settled. Two flags on purpose: `hasSeenResourcesHint` is new and
              // install-scoped, and its ONLY writer sits downstream of the older
              // `hasSeenLiftTutorialAfterTierUnlock` one-shot. On an install that
              // upgraded from a version that already spent that one-shot, the intro
              // can never replay, so `hasSeenResourcesHint` could never flip and this
              // guard blocked the popup forever. Accepting the older flag covers those
              // installs without a migration.
              // With the tutorial disabled there IS no intro to settle, and neither flag
              // can ever flip — its only writer sits downstream of the popup. Without this
              // first clause, switching the tutorial off would silently take "Ready to
              // lift?" down with it for every user who unlocks from here on.
              !Self.liftTutorialEnabled || hasSeenResourcesHint || hasSeenLiftTutorialAfterTierUnlock,
              nextFocus != nil else { return }
        tutorialPresenter.readyToLiftShownThisLaunch = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            // Re-read nextFocus after the delay rather than capturing it above: the
            // event should name what was actually put on screen. The intro-popup
            // checks are repeated because either can be raised during this window.
            guard let focus = nextFocus,
                  !showReadyToLift,
                  !tutorialPresenter.showLiftTutorial,
                  !tutorialPresenter.showResourcesHint else { return }
            AmplitudeService.shared.track(
                .readyToLiftShown(focusExercise: focus.name, trigger: "auto")
            )
            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                showReadyToLift = true
            }
        }
    }

    private func readyToLiftCard(focus: TrendsCalculator.FundamentalExercise) -> some View {
        let accent = Color.appAccent
        return VStack(spacing: 16) {
            Text("NEXT FOCUS")
                .font(.interSemiBold(size: 11))
                .tracking(3)
                .foregroundStyle(accent)

            Text("Ready to Lift?")
                .font(.bebasNeue(size: 46))
                .tracking(1)
                .foregroundStyle(.white)

            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [accent.opacity(0.35), accent.opacity(0.0)],
                                         center: .center, startRadius: 4, endRadius: 95))
                    .frame(width: 180, height: 180)
                Circle()
                    .fill(Color.white.opacity(0.04))
                    .frame(width: 120, height: 120)
                Circle()
                    .strokeBorder(accent.opacity(0.6), lineWidth: 2)
                    .frame(width: 120, height: 120)
                Image(focus.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 68, height: 68)
                    .foregroundStyle(accent)
            }
            .frame(height: 150)

            VStack(spacing: 3) {
                Text(focus.name.uppercased())
                    .font(.bebasNeue(size: 32))
                    .tracking(1.5)
                    .foregroundStyle(.white)
                Text("Your next recommended focus")
                    .font(.inter(size: 12))
                    .foregroundStyle(.white.opacity(0.45))
            }

            Button {
                mediumHaptic.impactOccurred()
                AmplitudeService.shared.track(.readyToLiftCTATapped(focusExercise: focus.name))
                withAnimation(.easeOut(duration: 0.18)) { showReadyToLift = false }
                navigateToTierExercise(focus.id)
            } label: {
                HStack(spacing: 8) {
                    Text("LET'S GO")
                        .font(.interSemiBold(size: 17))
                        .tracking(1)
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 15, weight: .bold))
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)

            // The second offer, and a real button rather than a text link — it was quiet
            // enough to read as a caption on the line above it.
            //
            // Same copy and same placement for everyone, so the popup's shape does not change
            // with entitlement; only the destination and the emphasis do. A premium user goes
            // to the Session tab they already own, and it is styled to look worth tapping. A
            // free user goes to the paywall opened on Smart Sessions, and it stays quieter —
            // this is a helpful nudge about the NEXT LIFT, and a loud upsell under it would
            // turn the popup into an ad.
            Button {
                AmplitudeService.shared.track(
                    .readyToLiftSessionTapped(focusExercise: focus.name, isPremium: isPremium)
                )
                withAnimation(.easeOut(duration: 0.18)) { showReadyToLift = false }
                if isPremium {
                    selectedTab = .session
                } else {
                    showSessionUpsell = true
                }
            } label: {
                if isPremium {
                    // Premium gets the capsule: this is a real destination they already own, and
                    // it should look worth tapping.
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Plan my whole session")
                            .font(.interSemiBold(size: 14))
                    }
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(accent.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(accent.opacity(0.45), lineWidth: 1))
                } else {
                    // Free stays plain text under the CTA, deliberately. This popup is a nudge
                    // about the NEXT LIFT; a second button under "LET'S GO" competes with it and
                    // turns a helpful moment into an ad. It still opens the paywall — the offer
                    // is unchanged, only its volume is.
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Plan my whole session")
                            .font(.inter(size: 13))
                    }
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.vertical, 6)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 26)
        .padding(.top, 30)
        .padding(.bottom, 22)
        .frame(maxWidth: 330)
        .background(
            LinearGradient(colors: [Color(white: 0.14), Color(white: 0.09)],
                           startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 22)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(accent.opacity(0.25), lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            Button {
                AmplitudeService.shared.track(.readyToLiftDismissed(focusExercise: focus.name))
                withAnimation(.easeOut(duration: 0.18)) { showReadyToLift = false }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(12)
        }
        .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
        .padding(.horizontal, 24)
    }

    // MARK: - Phase 1: Group Selector

    // MARK: - Your Lifts tray (experimental, 2026-11-23)

    /// The lift picker, as a tray instead of a horizontal rail.
    ///
    /// WHY IT REPLACED THE RAIL. The rail boxed every exercise in its own bordered card, carried a
    /// tier progress bar inside each one, and scrolled sideways — three things that made sense when
    /// the set was fixed at five fundamentals and the card was how selection was shown. None of
    /// them survives a variable-length basket: a sideways scroll hides most of your lifts behind a
    /// gesture, and ten bordered cards in a row is ten rectangles competing with the one that is
    /// selected.
    ///
    /// Here the lifts are unbounded icons on a shared surface, five per row, all visible at once.
    /// Only the SELECTED cell gets a shape, which is the one place a shape carries information.
    ///
    /// DRIVEN BY THE ACTIVE `ExerciseGroup`, not by a list of its own. The group already is "your
    /// lifts" — a named, ordered, synced set of exercise ids — so the tray needs no new storage and
    /// the picker that chooses between groups keeps working. That is also why the group dropdown
    /// survives in a quieter form rather than being removed.
    private var yourLiftsTray: some View {
        VStack(spacing: 0) {
            yourLiftsTrayContent
            yourLiftsHeightControl
        }
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
        // Keeps the grid inside the card's rounded corners while the height animates.
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    /// FIVE ACROSS, THE FULL WIDTH, NO FIGURE.
    ///
    /// The figure lived here through several versions and took two of five columns with it, which
    /// forced the grid to three columns, the three-wide grid to a wrap block for the overflow, and
    /// the wrap block to its own column arithmetic — plus a pair of reading pickers that only
    /// existed to control the figure. All of that was machinery serving the figure's presence in a
    /// widget whose job is picking a lift. It has moved to the exercise card below, where one lift
    /// is already the subject.
    ///
    /// What is left is the thing it always wanted to be: five columns, the tier lifts filling row
    /// one exactly, accessories from row two, the add button bottom-right, and a scroll with a
    /// chevron when there is more than two rows of it.
    private var yourLiftsTrayContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            // `.center`, not `.firstTextBaseline`. The control grows by two words when it is
            // switched on, and a baseline-aligned capsule against 20pt Bebas sits low; centred, the
            // two stay level in both states.
            HStack(alignment: .center, spacing: 8) {
                Text(trayTitle)
                    .font(.bebasNeue(size: 20))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    // Expanded, the control wants about 170pt of a 287pt row on the narrowest
                    // phone. The title yields rather than the key wrapping.
                    .minimumScaleFactor(0.8)

                if hasLegacyCustomGroups {
                    legacyGroupMenu
                }

                Spacer(minLength: 4)

                // FIXED SIZE, so the toggle always gets its natural width. Without it the row's
                // compression landed on "Worked" (truncated to an ellipsis) once the group chevron
                // joined the row, even with free space beside it. The title yields instead, via
                // its `minimumScaleFactor`.
                yourLiftsRecencyToggle
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }

            yourLiftsGrid
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        // The footer supplies its own room, and it is always there now — `.compact` has to be
        // reachable even when there is nothing beyond two rows.
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var yourLiftsGrid: some View {
        if effectiveLiftsTrayHeight == .compact {
            // One row showing; the add button only when there is a scroll to reach it in. For the
            // Your Lifts and Strength Tier groups that row is exactly the five fundamentals (see `yourLiftsTierRows`), so the caption above
            // it still tells the truth.
            if yourLiftsCells.count > yourLiftsColumns {
                // More than one row of lifts: the same scrolling window `.default` uses, one row
                // tall. The add button is IN the grid at the bottom-right — where the unscrolled
                // layout puts it — rather than pinned over the window as `.default` does: pinned,
                // it would sit on a tier lift in the only visible row. So it is reached by
                // scrolling, and no clearance padding is needed.
                ScrollView(.vertical) {
                    yourLiftsRows(
                        yourLiftsCells,
                        rows: yourLiftsRowsNeeded,
                        addButtonCell: yourLiftsRowsNeeded * yourLiftsColumns - 1
                    )
                }
                .frame(height: yourLiftsWindowHeight(rows: 1))
                .scrollIndicators(.hidden)
            } else {
                yourLiftsRows(
                    yourLiftsCells,
                    rows: 1,
                    addButtonCell: nil
                )
            }
        } else if yourLiftsCanExpand && effectiveLiftsTrayHeight == .default {
            // Collapsed with more than fits: scroll, and pin the add button to the bottom-right so
            // it stays reachable without scrolling to the end.
            ScrollView(.vertical) {
                yourLiftsRows(
                    yourLiftsCells,
                    rows: yourLiftsRowsNeeded,
                    addButtonCell: nil
                )
                // A row of clearance so the LAST row can come to rest clear of the pinned button
                // rather than permanently underneath it.
                .padding(.bottom, yourLiftsCellHeight + yourLiftsRowSpacing)
            }
            .frame(height: yourLiftsCollapsedHeight)
            .scrollIndicators(.hidden)
            .overlay(alignment: .bottomTrailing) {
                // Flexible spacers claim every column but the last, so the button inherits exactly
                // one column's width without measuring the container.
                HStack(spacing: 6) {
                    ForEach(Array(0..<(yourLiftsColumns - 1)), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity).frame(height: 0)
                    }
                    addLiftCell
                        // Opaque in the card's own colour: invisible against it, solid against a
                        // cell sliding underneath.
                        .background(Color(white: 0.12))
                }
            }
        } else {
            yourLiftsRows(
                yourLiftsCells,
                rows: yourLiftsRowsNeeded,
                addButtonCell: yourLiftsRowsNeeded * yourLiftsColumns - 1
            )
        }
    }

    // MARK: Your Lifts — geometry

    /// FIVE, which is what makes row one the strength-tier lifts exactly. Nothing else divides the
    /// five fundamentals into a whole row, and a tier block that ends mid-row needs padding cells
    /// to square it off — which is the complication this column count removes rather than solves.
    private var yourLiftsColumns: Int { 5 }

    /// Rows shown before expanding: the tier row and one row of accessories.
    private var yourLiftsVisibleRows: Int { 2 }

    /// The lifts as cells. No padding is needed at five columns, since the tier block fills its row
    /// exactly — the whole reason for choosing five.
    private var yourLiftsCells: [Exercise?] {
        yourLiftsOrdered.map { $0 }
    }

    /// Rows needed for every lift plus the add button's cell.
    private var yourLiftsRowsNeeded: Int {
        max(
            yourLiftsVisibleRows,
            Int(ceil(Double(yourLiftsCells.count + 1) / Double(yourLiftsColumns)))
        )
    }

    /// Whether anything is out of view at `.default` — i.e. whether the scroll is needed and
    /// whether `.expanded` means anything. With five columns and two visible rows that is more than
    /// four accessories.
    ///
    /// GATES `.expanded` ONLY, never the control. `.compact` must stay reachable for exactly the
    /// user this is false for: the one who keeps only the five fundamentals.
    private var yourLiftsCanExpand: Bool {
        yourLiftsRowsNeeded > yourLiftsVisibleRows
    }

    /// The height actually drawn. A remembered `.expanded` reads as `.default` while there is
    /// nothing beyond two rows — the two would render identically anyway, and treating them as
    /// one keeps the down chevron from offering a step that changes nothing.
    private var effectiveLiftsTrayHeight: LiftsTrayHeight {
        liftsTrayHeight == .expanded && !yourLiftsCanExpand ? .default : liftsTrayHeight
    }

    /// The next state down, or nil when down is at its limit. `.expanded` is only on offer when
    /// `yourLiftsCanExpand`; `.default` is always reachable from `.compact`.
    private var yourLiftsTallerHeight: LiftsTrayHeight? {
        switch effectiveLiftsTrayHeight {
        case .compact: return .default
        case .default: return yourLiftsCanExpand ? .expanded : nil
        case .expanded: return nil
        }
    }

    /// Rows the strength-tier lifts occupy, or nil when there is no honest tier section.
    ///
    /// NIL RATHER THAN A NUMBER, AND THIS IS THE POINT. The captions and rule claim the rows above
    /// the line are the strength-tier lifts, and the user can drag any lift anywhere — so the claim
    /// is checked, not assumed. Returns nil unless the leading cells are exactly the fundamentals
    /// present, which means dragging an accessory into row one quietly drops both captions rather
    /// than mislabelling the row.
    /// How many rows at the head of the tray are strength-tier lifts, or nil if the caption and
    /// that row should not appear at all.
    ///
    /// GATED ON WHICH GROUP IS ACTIVE, not only on what is in it. The content test below is still
    /// necessary but is not sufficient: a custom group whose first entries happen to be
    /// fundamentals would otherwise be captioned "STRENGTH TIER LIFTS", which the app cannot
    /// stand behind — nothing guarantees a custom group holds all five, keeps them at the head,
    /// or keeps them at all.
    ///
    /// Your Lifts can make that guarantee because the floor is enforced in three places
    /// (`GroupFormView`'s locked rows, its save path, and `SeedService.restoreFloor`). The
    /// Strength Tier preset is five fundamentals by definition. No other group qualifies, so for
    /// any other group the caption and the row go away entirely rather than showing an empty or
    /// partial version.
    private var yourLiftsTierRows: Int? {
        let guaranteesTierLifts = activeGroupId == ExerciseGroup.yourLiftsId
            || activeGroupId == ExerciseGroup.tierExercisesId
        guard guaranteesTierLifts else { return nil }

        let lifts = yourLiftsOrdered
        let fundamentalIds = Set(fundamentals.map(\.id))
        let tierCount = lifts.filter { fundamentalIds.contains($0.id) }.count

        guard tierCount > 0 else { return nil }
        guard lifts.prefix(tierCount).allSatisfy({ fundamentalIds.contains($0.id) }) else { return nil }

        return Int(ceil(Double(tierCount) / Double(yourLiftsColumns)))
    }

    /// Height of the collapsed scrolling window.
    ///
    /// EVERY PIECE INSIDE THE SCROLL VIEW HAS TO BE PAID FOR HERE. The window is a fixed height, so
    /// anything added to the content without being added to this number pushes the last row half
    /// out of view — which reads as a clipping bug rather than as a window.
    private var yourLiftsCollapsedHeight: CGFloat {
        yourLiftsWindowHeight(rows: yourLiftsVisibleRows)
    }

    /// Height of a scrolling window `rows` tall — two for `.default`, one for `.compact`. The same
    /// payment rule as `yourLiftsCollapsedHeight` applies.
    private func yourLiftsWindowHeight(rows visibleRows: Int) -> CGFloat {
        var height = yourLiftsCellHeight * CGFloat(visibleRows)
            + yourLiftsRowSpacing * CGFloat(visibleRows - 1)

        guard let tierRows = yourLiftsTierRows else { return height }

        // The tier caption, above the first row.
        height += yourLiftsCaptionHeight + yourLiftsRowSpacing

        // The rule, when it falls between two visible rows. Nothing else sits between them now
        // that the second caption is gone — which is the height the widget gets back.
        if tierRows < visibleRows {
            height += yourLiftsRowSpacing + 1
        }
        return height
    }

    // MARK: Your Lifts — rows

    private func yourLiftsRows(
        _ cells: [Exercise?],
        rows: Int,
        addButtonCell: Int?
    ) -> some View {
        let columns = yourLiftsColumns
        let tierRows = yourLiftsTierRows

        return VStack(spacing: yourLiftsRowSpacing) {
            if tierRows != nil {
                // THE COUNT RIDES ON THE CAPTION rather than taking a row of its own. This line's
                // whole job is describing those five lifts, and it is already the right width.
                //
                // Only while incomplete: at five of five the suffix is a fact about a finished
                // thing, which is the definition of noise.
                yourLiftsCaption(
                    "STRENGTH TIER LIFTS",
                    detail: tierBaselineCount < 5 ? "\(tierBaselineCount) OF 5" : nil
                )
            }

            ForEach(Array(0..<max(rows, 1)), id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(Array(0..<columns), id: \.self) { column in
                        let index = row * columns + column
                        if let addButtonCell, index == addButtonCell {
                            addLiftCell
                        } else if index < cells.count, let exercise = cells[index] {
                            liftCell(exercise)
                        } else {
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .frame(height: yourLiftsCellHeight)
                        }
                    }
                }

                // Closes the tier section, and that is all it needs to do.
                //
                // NO SECOND CAPTION, tried twice now and out again. The argument for it is real —
                // a labelled block above an unlabelled one reads as the labelled thing plus some
                // leftovers — but it loses to the geometry: a caption plus its row gap is 22pt of
                // a fixed-height window, and because the stack spaces every child equally the gap
                // lands above AND below the words, so the one line arrives with 20pt of air around
                // it. That reads as a seam in the grid rather than a heading over it.
                //
                // The rule under a block labelled STRENGTH TIER LIFTS already says everything
                // below it is not one.
                if let tierRows, row == tierRows - 1, row < rows - 1 {
                    Rectangle()
                        .fill(Color.white.opacity(0.07))
                        .frame(height: 1)
                }
            }
        }
    }

    private func yourLiftsCaption(_ text: String, detail: String? = nil) -> some View {
        HStack(spacing: 5) {
            Text(text)
                .font(.system(size: 9, weight: .bold))
                .tracking(0.9)
                .foregroundStyle(.white.opacity(0.32))

            if let detail {
                // Accent, where the caption itself is grey — it is a live number rather than a
                // label, and the two should not read as one phrase.
                Text("\u{00B7}")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.22))
                Text(detail)
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(Color.appAccent.opacity(0.75))
            }

            Spacer(minLength: 0)
        }
        .frame(height: yourLiftsCaptionHeight)
    }

    /// 84, up from 72.
    ///
    /// THE OLD HEIGHT HAD NO TOP MARGIN TO GIVE. A 40pt icon over a 24pt name with 3pt between
    /// them is 67 of content, so in a 72pt cell the `VStack` centred it with two and a half points
    /// above — the icon was effectively touching the cell's top edge, and the completion ring had
    /// nowhere to sit that was not on top of it.
    ///
    /// The extra twelve points go mostly upward: see the asymmetric padding in `liftCellBody`.
    private var yourLiftsCellHeight: CGFloat { 84 }
    private var yourLiftsIconSize: CGFloat { 40 }
    private var yourLiftsCaptionHeight: CGFloat { 12 }

    /// How many of the five strength-tier lifts have a baseline yet.
    ///
    /// `exerciseTiers` holds exactly the five fundamentals, so this needs no filtering by kind —
    /// and an entry with a nil `e1rm` is precisely "no set has ever been logged for this lift".
    private var tierBaselineCount: Int {
        strengthTierResult.exerciseTiers.filter { $0.e1rm != nil }.count
    }

    /// What a strength-tier cell's completion marker should show, or nil for no marker at all.
    private enum TierMarker { case done, pending }

    /// BOTH STATES WHILE THE TIER IS LOCKED, then neither.
    ///
    /// The first version marked only the lifts still missing, on the reasoning that ticking the
    /// finished ones would decorate the steady state. That reasoning does not apply here, because
    /// there is no steady state: every marker disappears the moment the fifth baseline lands. Until
    /// then the row is a checklist being filled in, and a checklist that erases each item as you
    /// complete it tells you nothing about how far you have come — the filled box IS the progress.
    ///
    /// NIL FOR ACCESSORIES, for free: `exerciseTiers` contains nothing but the fundamentals, so a
    /// lookup that finds nothing is an accessory.
    ///
    /// Gated on the same count as the caption's suffix, so the markers and "3 OF 5" can never
    /// disagree about whether the set is complete.
    private func tierMarker(for exercise: Exercise) -> TierMarker? {
        guard tierBaselineCount < 5,
              let entry = strengthTierResult.exerciseTiers.first(where: { $0.exercise.id == exercise.id })
        else { return nil }
        return entry.e1rm != nil ? .done : .pending
    }

    /// Progress through this lift's CURRENT tier, with the colour to draw it in — or nil when there
    /// is no bar to show.
    ///
    /// THE MARKER AND THE BAR ARE MUTUALLY EXCLUSIVE, deliberately, and both hang off the same
    /// count. Before the tier unlocks there is no tier to be partway through, so the cell shows a
    /// checklist; after, the checklist has nothing left to say and the bar takes the slot. Exactly
    /// one element there at any time, never two and never none.
    ///
    /// Nil at Legend too: `tierProgress` returns nil where there is no next tier to climb toward,
    /// and a full bar would read as "almost there" rather than "finished".
    private func tierBarState(for exercise: Exercise) -> (progress: Double, color: Color)? {
        guard tierBaselineCount == 5,
              let entry = strengthTierResult.exerciseTiers.first(where: { $0.exercise.id == exercise.id }),
              let fundamental = fundamentals.first(where: { $0.id == exercise.id }),
              let progress = tierProgress(for: fundamental)
        else { return nil }
        return (progress, entry.tier.color)
    }
    private var yourLiftsRowSpacing: CGFloat { 10 }

    /// THE SWITCH AND THE KEY ARE ONE CONTROL, which is what let the separate legend at the foot of
    /// the card go away entirely.
    ///
    /// Off, it is the swatch strip alone: six stops of the same ramp the icons use, flat grey,
    /// reading as a button that previews what pressing it does. On, the same strip goes live and
    /// the two words unfold around it — so the thing you pressed becomes the key explaining what it
    /// did, in the place you pressed it.
    ///
    /// THE SWATCHES NEVER MOVE between states. Only the labels appear, which is what makes it read
    /// as the control expanding rather than as one element being swapped for another. The strip is
    /// the part the eye recognises; changing its size or its count would break the link.
    ///
    /// Swatches are SAMPLED FROM `LiftMomentum.tint` rather than written out, so the key cannot
    /// drift from the icons it describes. Same construction as the Analytics tab's Training Status
    /// widget and the Body tab's — three surfaces, one ramp, one definition.
    private var yourLiftsRecencyToggle: some View {
        Button {
            hapticFeedback.impactOccurred()
            withAnimation(.easeOut(duration: 0.22)) { showsRecencyTint.toggle() }
        } label: {
            HStack(spacing: 4) {
                if showsRecencyTint {
                    Text("Due")
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                        .transition(.opacity)
                }

                ForEach([0.0, 0.2, 0.4, 0.6, 0.8, 1.0], id: \.self) { step in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(showsRecencyTint ? LiftMomentum.tint(step) : Color.white.opacity(0.20))
                        .frame(width: 10, height: 10)
                }

                if showsRecencyTint {
                    Text("Worked")
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            // UNFILLED WHEN ON. The fill existed to make a strip of flat grey swatches read as a
            // button; switched on, the swatches ARE the key, and a white wash behind them lifts
            // every step of the ramp toward the same pale value — the thing the key exists to
            // distinguish. Off it keeps the fill, because grey blocks with no ground behind them
            // are not obviously pressable.
            .background(Capsule().fill(showsRecencyTint ? Color.clear : Color.white.opacity(0.04)))
            // The border carries "active" instead, which costs the swatches nothing.
            .overlay(
                Capsule().strokeBorder(
                    // Follows its own key. The control used to ring itself in the accent while
                    // the swatches inside it ran to red, so the button disagreed with the scale
                    // it was showing.
                    showsRecencyTint
                        ? MuscleMapReading.training.tint.opacity(0.45)
                        : .white.opacity(0.14),
                    lineWidth: 1
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Colour lifts by how recently they were trained")
        .accessibilityValue(showsRecencyTint ? "on" : "off")
    }

    /// The height control: a pair of chevrons centred in a footer row, each stepping one state.
    ///
    /// AT THE FOOT, NOT IN THE HEADER. The header has no room to spare — the title already yields
    /// to the recency toggle on the narrowest phone — and the foot is where the single expand
    /// chevron always lived, so the control did not move, it gained a second arrow.
    ///
    /// ALWAYS SHOWN, unlike the old single chevron, which only appeared once there was more than
    /// two rows to reveal. `.compact` is for the user with the fewest lifts, so the control cannot
    /// wait for them to have more.
    ///
    /// ONE CHEVRON OR TWO, by how many states there are. With nothing beyond two rows there are
    /// only two states, and a pair with one arrow always dimmed is a control explaining that it
    /// mostly does not work — so it is a single chevron that toggles, rotated like the original.
    /// With a third state, a pair, each dimming at its limit rather than disappearing so the pair
    /// never shifts.
    ///
    /// Sits OUTSIDE the content's padding, like the row it replaced.
    @ViewBuilder
    private var yourLiftsHeightControl: some View {
        Group {
            if yourLiftsCanExpand {
                HStack(spacing: 8) {
                    yourLiftsHeightStep(
                        systemName: "chevron.up",
                        to: effectiveLiftsTrayHeight.shorter,
                        label: "Show fewer lifts"
                    )
                    yourLiftsHeightStep(
                        systemName: "chevron.down",
                        to: yourLiftsTallerHeight,
                        label: "Show more lifts"
                    )
                }
            } else {
                let isCompact = effectiveLiftsTrayHeight == .compact
                yourLiftsHeightStep(
                    systemName: "chevron.down",
                    to: isCompact ? .default : .compact,
                    label: isCompact ? "Show more lifts" : "Show fewer lifts",
                    // Points down to open, up to close. Rotated rather than swapped, so the
                    // glyph turns instead of cutting.
                    rotation: isCompact ? 0 : 180
                )
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityValue(effectiveLiftsTrayHeight.rawValue)
    }

    /// One chevron. `target` nil means this direction is at its limit.
    private func yourLiftsHeightStep(
        systemName: String,
        to target: LiftsTrayHeight?,
        label: String,
        rotation: Double = 0
    ) -> some View {
        Button {
            guard let target else { return }
            hapticFeedback.impactOccurred()
            withAnimation(.easeInOut(duration: 0.26)) {
                liftsTrayHeight = target
            }
            LiftsTrayHeight.persisted = target
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white.opacity(target == nil ? 0.15 : 0.45))
                .rotationEffect(.degrees(rotation))
                // 44 wide for the thumb. 18 for the glyph, then 4 of card beneath it — tighter
                // than the original single chevron's 20 + 6, with the content's bottom padding
                // trimmed to match, so the larger glyph costs less height than the old row did.
                .frame(width: 44, height: 18)
                .padding(.bottom, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .accessibilityLabel(label)
    }

    /// The tray's order: whatever the user last dragged it into, defaulting to the five
    /// fundamentals first and the rest alphabetically. See `YourLiftsOrder`.
    ///
    /// STILL A DISPLAY ORDER ONLY. `selectedLiftIndex` indexes `activeGroupExercises`, which this
    /// never touches, so every tap maps back through the exercise's id rather than its position
    /// here. Reordering without that mapping would select the wrong lift — which is also the
    /// reason the arrangement is not written into the group itself.
    private var yourLiftsOrdered: [Exercise] {
        let members = activeGroupExercises
        return liftOrder
            .resolvedIds(
                groupId: activeGroupId,
                members: members,
                fundamentalIds: fundamentals.map(\.id)
            )
            .compactMap { id in members.first(where: { $0.id == id }) }
    }

    /// Icon and name, no card and no progress bar.
    ///
    /// THE TIER PROGRESS BAR IS GONE from here on purpose. It only ever applied to five of the
    /// lifts, so in a variable basket it drew a bar under some cells and blank space under others,
    /// and it restated what the strength-tier widget above said at full size. The focused panel
    /// below still carries tier progress for whichever lift is selected.
    /// THE TIER LIFTS GET NO DRAG MODIFIERS AT ALL, rather than modifiers that refuse. They are
    /// row one by definition — the caption and the rule above them say so — so a gesture that could
    /// reorder them, or slide an accessory in among them, would turn that label into a lie.
    ///
    /// Applied conditionally rather than with an empty payload, because `.draggable` lifts the cell
    /// the moment the long press completes: an empty payload would still pick the cell up and then
    /// drop it nowhere, and a cell that visibly lifts and then refuses to land is worse than one
    /// that never lifts.
    ///
    /// `YourLiftsOrder.move` enforces the same rule from the other side, so neither layer depends
    /// on the other being correct.
    @ViewBuilder
    private func liftCell(_ exercise: Exercise) -> some View {
        let isFundamental = Set(fundamentals.map(\.id)).contains(exercise.id)

        if isFundamental {
            liftCellBody(exercise)
        } else {
            liftCellBody(exercise)
                // LONG PRESS REORDERS, which cost the long-press shortcut into the Hub that the old
                // rail had. One gesture, one meaning: `.draggable` already begins on a long press,
                // so keeping both would have made the same press mean two things depending on
                // whether the finger moved.
                .draggable(exercise.id.uuidString) {
                    // Icon only as the lift preview. The default preview is a snapshot of the whole
                    // cell, including the selection border and its transparent background, which
                    // renders as a grey slab under the finger.
                    Image(exercise.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 44)
                        .foregroundStyle(Color.appAccent)
                }
                .dropDestination(for: String.self) { items, _ in
                    guard let dragged = items.first.flatMap(UUID.init(uuidString:)) else { return false }
                    hapticFeedback.impactOccurred()
                    withAnimation(.easeInOut(duration: 0.22)) {
                        liftOrder.move(
                            dragged,
                            before: exercise.id,
                            within: yourLiftsOrdered.map(\.id),
                            groupId: activeGroupId,
                            lockedPrefix: yourLiftsLockedPrefix
                        )
                    }
                    return true
                } isTargeted: { targeted in
                    liftDropTarget = targeted ? exercise.id : nil
                }
        }
    }

    private func liftCellBody(_ exercise: Exercise) -> some View {
        // Compared by ID against the live selection rather than by position, because this view's
        // order is not the selection's order. See `yourLiftsOrdered`.
        //
        // TWO SEPARATE QUESTIONS. `isActive` is "is this the lift the panel below is showing";
        // `isSelected` is "should this cell look like it". They come apart when the user taps the
        // active cell to mute the treatment, and keeping them apart is what lets the tap be purely
        // cosmetic.
        let isActive = !isAccessoryMode
            && activeGroupExercises.indices.contains(selectedLiftIndex)
            && activeGroupExercises[selectedLiftIndex].id == exercise.id
        let isSelected = isActive && !isLiftSelectionMuted
        let bar = tierBarState(for: exercise)

        // SPACING 0 WITH NO BAR, 1 WITH ONE. The locked state closes the gap under the icon so the
        // glyph can sit lower and clear the marker in the corner; the unlocked state has no marker
        // to clear, so the icon starts high and the room goes to the bar at the foot instead.
        return VStack(spacing: bar == nil ? 0 : 1) {
            // TINTED BY TRAINING RECENCY, not by selection — `LiftMomentum.tint`, the same
            // function and the same ramp as the Analytics tab's Training Status widget and the
            // Body tab's figure. Cold grey through to accent amber, for every lift.
            //
            // THE FIVE FUNDAMENTALS BRIEFLY RAN TO THEIR OWN TIER COLOUR instead, via
            // `LiftMomentum.tint(_:toward:)`. Reverted: it split one scale into five, and the
            // legend underneath could then only describe four of the nine lifts. The tier lifts
            // are called out by the section header and rule above them instead, which says the
            // same thing without spending the colour channel on it.
            //
            // Which means SELECTION CANNOT ALSO BE THE ICON'S COLOUR. It used to be, and the two
            // signals collide: full amber is both "selected" and "worked hard this week", so a
            // selected cold lift and an unselected fresh one would have looked identical. The
            // border on the cell and the label beneath it carry selection instead, and the icon is
            // free to carry the data.
            // ACCENT UNLESS THE LENS IS ON. The heat ramp runs from `Color(white: 0.22)` — barely
            // above the card's own 0.12 — so an untrained lift was a glyph you could hardly find,
            // in a grid whose job is letting you find one. Recency is real information but it is
            // not what this control is for, so it waits to be asked for.
            Image(exercise.icon)
                .resizable()
                .scaledToFit()
                .frame(width: yourLiftsIconSize, height: yourLiftsIconSize)
                .foregroundStyle(
                    showsRecencyTint
                        ? LiftMomentum.tint(liftHeat[exercise.id] ?? 0)
                        : Color.appAccent
                )

            // Two lines allowed and a fixed height, so "Overhead Press" and "EZ-Bar Curls" wrap
            // instead of shrinking, and a wrapped name does not make its row taller than the rest.
            //
            // 10pt in a 24pt frame, up from 9 in 21 — the taller cell can carry it now that the
            // figure is not sharing the card.
            Text(shortDisplayName(for: exercise.name))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isSelected ? Color.appAccent.opacity(0.9) : .white.opacity(0.45))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.75)
                .frame(height: 24)

            // THE TIER BAR, UNDER THE NAME. It sat between the glyph and the name first, which put
            // a measurement between a lift and its own label — the two things that identify the
            // cell got separated by a third thing about it. Underneath, the cell reads top to
            // bottom as what it is, what it is called, how far along it is.
            //
            // Inset from the cell's edges so it belongs to this lift rather than reading as a
            // divider between cells.
            if let bar {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white.opacity(0.1))
                            .frame(height: 4)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(bar.color)
                            .frame(width: geo.size.width * bar.progress, height: 4)
                    }
                }
                .frame(height: 4)
                // UP AGAINST THE NAME, AWAY FROM THE EDGE. The bar belongs to the lift it is
                // under, so it should sit nearer its label than the cell's boundary — at an even
                // 3 and 4 it read as floating between the two, and closer to the selection border
                // than to the thing it measures.
                //
                // The stack's own 1pt gap is the whole distance to the name now; the 8 below comes
                // out of the bottom padding on the cell.
                .padding(.horizontal, 10)
            }
        }
        // TOP PADDING DEPENDS ON WHAT IS IN THE SLOT, and the pair is chosen so the NAME lands in
        // the same place either way — the one thing that must not jump when the tier unlocks.
        //
        //   checklist  13 above, no gap under the icon. The icon sits low enough to clear the
        //              marker in the corner, which was overlapping it on Squats and Bench Press,
        //              and the gap it gives up is what moves it down.
        //   bar          7 above. No marker to clear, so the glyph starts high and the foot of the
        //              cell carries the measurement.
        //
        // 13 + 40 + 0 + 24 + 4 = 81, and 4 + 40 + 1 + 24 + 1 + 4 + 10 = 84 — both within the 84pt
        // cell, the second exactly. 7 would have made it 87: three points over, which an unclipped
        // fixed frame renders by squeezing the name's own 24pt box rather than by complaining.
        //
        // The name sits about 8pt higher once the bar appears, which happens exactly once, at the
        // moment the tier unlocks.
        .padding(.top, bar == nil ? 13 : 4)
        // 10 UNDER THE BAR, 4 under a bare name. The bar needs the clearance from the selection
        // border; the name never did, since the row gap below already separates it from the next
        // row of cells.
        .padding(.bottom, bar == nil ? 4 : 10)
        .frame(maxWidth: .infinity)
        .frame(height: yourLiftsCellHeight)
        // A CHECKLIST THAT FILLS, then clears itself.
        //
        // `checkmark.circle.fill` / `circle` rather than a shape of my own: that pair is already
        // this app's word for "logged / not yet", used by the old exercise rail and still by the
        // focused card's own none-state. Accent for done and faint white for pending follows the
        // same precedent — the completed ones are an achievement, the empty ones are slots.
        //
        // Both vanish together once the fifth baseline lands, and both return if a set is later
        // deleted, because `tierMarker` derives from the count rather than from a flag.
        .overlay(alignment: .topTrailing) {
            if let marker = tierMarker(for: exercise) {
                Image(systemName: marker == .done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(marker == .done ? Color.appAccent : .white.opacity(0.28))
                    // Sits in the margin the taller cell created, above the icon rather than over
                    // its shoulder.
                    .padding(.top, 3)
                    .padding(.trailing, 5)
            }
        }
        // BORDER, NOT FILL. The fill was washing out the one thing the icon is now for: a Due
        // lift's glyph is `Color(white: 0.22)`, barely above the tray's own 0.12, and laying an
        // accent-tinted panel behind it erased it completely — so the cells that most needed
        // attention were the ones that disappeared when selected. A stroke sits beside the icon
        // instead of behind it and costs it nothing.
        //
        // The drop target borrows the same outline, dashed, so "where this will land" and "what is
        // selected" are the same shape saying two things rather than two competing treatments.
        .overlay {
            let isDropTarget = liftDropTarget == exercise.id
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    isDropTarget ? Color.appAccent.opacity(0.9)
                        : (isSelected ? Color.appAccent.opacity(0.75) : .clear),
                    style: StrokeStyle(
                        lineWidth: isDropTarget ? 1.5 : 1.25,
                        dash: isDropTarget ? [4, 3] : []
                    )
                )
        }
        .contentShape(Rectangle())
        .onTapGesture {
            hapticFeedback.impactOccurred()
            guard let originalIndex = activeGroupExercises.firstIndex(where: { $0.id == exercise.id })
            else { return }

            // Tapping the active cell only toggles the treatment. Nothing below it moves, and no
            // reload fires — the lift did not change.
            if isActive {
                withAnimation(.easeInOut(duration: 0.18)) { isLiftSelectionMuted.toggle() }
                return
            }

            let wasAccessoryMode = isAccessoryMode
            withAnimation(.easeInOut(duration: 0.2)) {
                selectedLiftIndex = originalIndex
                isAccessoryMode = false
                selectedAccessoryId = nil
                isLiftSelectionMuted = false
            }
            // Coming out of accessory mode without changing the index fires no `onChange`, so the
            // reload has to be made by hand. Same reason as the rail it replaced.
            if wasAccessoryMode {
                loadDataForSelectedLift()
            }
        }
    }

    /// How many leading cells are fixed — the strength-tier lifts, which own row one.
    ///
    /// Counted from the ORDER rather than assumed to be five, so a group missing a fundamental, or
    /// one whose leading run has been broken, locks exactly what is actually there.
    private var yourLiftsLockedPrefix: Int {
        // A custom group has no floor: any of the five may sit anywhere, so none is pinned.
        guard yourLiftsTierRows != nil else { return 0 }
        let fundamentalIds = Set(fundamentals.map(\.id))
        return yourLiftsOrdered.prefix { fundamentalIds.contains($0.id) }.count
    }

    /// Dashed outline, matching the app's existing add affordance rather than inventing one — it is
    /// the only cell in the grid that is an invitation rather than a thing, and the dash is what
    /// says so without a label in a 62pt box.
    private var addLiftCell: some View {
        Button {
            hapticFeedback.impactOccurred()
            // STRAIGHT INTO YOUR LIFTS' OWN MEMBERSHIP LIST, not the exercise catalogue.
            //
            // The catalogue answers "show me this exercise", which is a different question: it
            // selects a lift to look at and leaves the tray exactly as it was. This button sits
            // inside the tray, so what it means is "put something in here" — and the group form
            // is the only screen that actually does that, with the five fundamentals already
            // locked and the floor re-asserted when it saves.
            //
            // It was the catalogue because the group editor used to live one segment away in the
            // Hub. That segment is hidden now, which would have left adding a lift to Your Lifts
            // with no route at all.
            //
            // LEGACY GROUPS: with a custom group on screen, "put something in here" means that
            // group, so it opens the group's own form (name + membership) instead.
            if let group = activeGroup, group.isCustom, activeGroupId == group.groupId {
                editingCustomGroup = group
            } else {
                showYourLiftsEditor = true
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.appAccent.opacity(0.7))
                .frame(maxWidth: .infinity)
                .frame(height: yourLiftsCellHeight)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(
                            Color.appAccent.opacity(0.22),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add a lift")
        // ALSO THE "MOVE TO THE END" TARGET. Insert-before has no way to express "last", since
        // there is no cell after the final lift to drop in front of — and this button is already
        // pinned to the bottom-right corner, which is exactly where someone drags to mean "put it
        // at the end".
        .dropDestination(for: String.self) { items, _ in
            guard let dragged = items.first.flatMap(UUID.init(uuidString:)) else { return false }
            hapticFeedback.impactOccurred()
            withAnimation(.easeInOut(duration: 0.22)) {
                liftOrder.move(
                    dragged,
                    before: nil,
                    within: yourLiftsOrdered.map(\.id),
                    groupId: activeGroupId,
                    lockedPrefix: yourLiftsLockedPrefix
                )
            }
            return true
        }
    }

    /// LEGACY GROUPS. The small control beside the tray title, shown only when
    /// `hasLegacyCustomGroups`. Your Lifts first, then the user's groups, then the manager.
    ///
    /// Not `groupMenuContent`: that one lists the six presets and opens the Hub, and the presets
    /// stay hidden for everyone.
    private var legacyGroupMenu: some View {
        Menu {
            let yourLiftsActive = activeGroupId == ExerciseGroup.yourLiftsId
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                activeGroupId = ExerciseGroup.yourLiftsId
            } label: {
                if yourLiftsActive { Label("Your Lifts", systemImage: "checkmark") } else { Text("Your Lifts") }
            }

            Section("Your Groups") {
                ForEach(allGroups.filter(\.isCustom).sorted { $0.sortOrder < $1.sortOrder }, id: \.groupId) { group in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        activeGroupId = group.groupId
                    } label: {
                        if group.groupId == activeGroupId {
                            Label(group.name, systemImage: "checkmark")
                        } else {
                            Text(group.name)
                        }
                    }
                }
            }

            Divider()

            Button {
                showGroupManager = true
            } label: {
                Label("Manage Groups", systemImage: "square.stack.3d.up")
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Switch group")
    }

    /// The group picker's menu items, shared by the original `groupSelector` and by
    /// `yourLiftsTray`'s quiet version of the same control — so switching between them cannot
    /// leave one picker offering a different set of groups than the other.
    @ViewBuilder
    private var groupMenuContent: some View {
        Button {
            hubSection = .groups
            showHub = true
        } label: {
            Label("Open Catalog", systemImage: "list.bullet")
        }

        Divider()

        Section("Presets") {
            ForEach(allGroups.filter { !$0.isCustom }.sorted(by: { $0.sortOrder < $1.sortOrder }), id: \.groupId) { group in
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    activeGroupId = group.groupId
                } label: {
                    if group.groupId == activeGroupId {
                        Label(group.name, systemImage: "checkmark")
                    } else {
                        Text(group.name)
                    }
                }
            }
        }

        let customGroups = allGroups.filter { $0.isCustom }.sorted(by: { $0.sortOrder < $1.sortOrder })
        if !customGroups.isEmpty {
            Section("Custom") {
                ForEach(customGroups, id: \.groupId) { group in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        activeGroupId = group.groupId
                    } label: {
                        if group.groupId == activeGroupId {
                            Label(group.name, systemImage: "checkmark")
                        } else {
                            Text(group.name)
                        }
                    }
                }
            }
        }
    }

    private var groupSelector: some View {
        VStack(spacing: 8) {
            HStack {
                Menu {
                    groupMenuContent
                } label: {
                    HStack(spacing: 4) {
                        Text("\((activeGroup?.name ?? "STRENGTH TIER").uppercased()) EXERCISES")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.4))
                            .tracking(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.3))
                    }
                    .animation(.none, value: activeGroupId)
                }
                Spacer()
                Button {
                    hubSection = .groups
                    showHub = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 4)

            groupSelectorContent
        }
    }

    private var groupSelectorContent: some View {
        let groupExercises = activeGroupExercises
        let fundamentalIds = Set(fundamentals.map(\.id))

        return GeometryReader { outerGeo in
            // Use at least 5 slots for sizing so items don't stretch when group has fewer exercises
            let slotCount = max(CGFloat(groupExercises.count), 5)
            let totalSpacing = CGFloat(6) * (slotCount - 1)
            let itemWidth = (outerGeo.size.width - totalSpacing) / slotCount
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(groupExercises.enumerated()), id: \.element.id) { index, exercise in
                        let isSelected = index == selectedLiftIndex && !isAccessoryMode
                        let isFundamental = fundamentalIds.contains(exercise.id)
                        let fundamentalExercise = isFundamental ? fundamentals.first(where: { $0.id == exercise.id }) : nil
                        let tier = isFundamental
                            ? (strengthTierResult.exerciseTiers.first(where: { $0.exercise.id == exercise.id })?.tier ?? .novice)
                            : nil
                        let highlightColor = Color.appAccent
                        let (nameLine1, nameLine2): (String, String?) = {
                            let name = shortDisplayName(for: exercise.name)
                            guard !isFundamental, name.count > 11 else { return (name, nil) }
                            // Find the last space at or before index 11
                            let prefix = name.prefix(12)
                            if let splitIndex = prefix.lastIndex(of: " ") {
                                return (String(name[name.startIndex..<splitIndex]), String(name[name.index(after: splitIndex)...]))
                            }
                            // No space in first 11 chars — split at first space
                            if let firstSpace = name.firstIndex(of: " ") {
                                return (String(name[name.startIndex..<firstSpace]), String(name[name.index(after: firstSpace)...]))
                            }
                            return (name, nil)
                        }()

                        VStack(spacing: 4) {
                            Spacer()

                            Image(exercise.icon)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 40, height: 40)
                                .foregroundStyle(isSelected ? highlightColor : .white.opacity(0.5))

                            if isFundamental {
                                Text(nameLine1)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(isSelected ? highlightColor.opacity(0.9) : .white.opacity(0.45))
                                    .lineLimit(1)
                                    .multilineTextAlignment(.center)
                                    .minimumScaleFactor(0.7)
                            } else {
                                VStack(spacing: 0) {
                                    Text(nameLine1)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(isSelected ? highlightColor.opacity(0.9) : .white.opacity(0.45))
                                        .frame(width: itemWidth - 8)
                                        .lineLimit(1)
                                        .multilineTextAlignment(.center)
                                    Text(nameLine2 ?? "")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(isSelected ? highlightColor.opacity(0.9) : .white.opacity(0.45))
                                        .frame(width: itemWidth - 8)
                                        .lineLimit(1)
                                        .multilineTextAlignment(.center)
                                        .opacity(nameLine2 != nil ? 1 : 0)
                                }
                                .frame(width: itemWidth - 8, height: 30)
                            }

                            // Progress bar or checklist checkmark (only for fundamental exercises)
                            if let fundEx = fundamentalExercise, let tierVal = tier {
                                if strengthTierResult.overallTier == .none {
                                    // Checklist mode: checkmark for exercises with data
                                    let hasData = strengthTierResult.exerciseTiers.first(where: { $0.exercise.id == exercise.id })?.e1rm != nil
                                    Image(systemName: hasData ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 14))
                                        .foregroundStyle(hasData ? Color.appAccent : .white.opacity(0.2))
                                        .padding(.top, 2)
                                        .padding(.bottom, 12)
                                } else {
                                    let progress = tierProgress(for: fundEx)
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            RoundedRectangle(cornerRadius: 2)
                                                .fill(Color.white.opacity(0.1))
                                                .frame(height: 4)
                                            RoundedRectangle(cornerRadius: 2)
                                                .fill(tierVal.color)
                                                .frame(width: geo.size.width * (progress ?? 1.0), height: 4)
                                        }
                                    }
                                    .frame(height: 4)
                                    .padding(.horizontal, 8)
                                    .padding(.top, 4)
                                    .padding(.bottom, 10)
                                }
                            } else {
                                // Reserve less space since non-tier text uses 2-line frame
                                Spacer()
                                    .frame(height: 4)
                            }
                        }
                        .frame(width: itemWidth)
                        .padding(.vertical, 6)
                        .frame(minHeight: 84)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(isSelected ? highlightColor.opacity(0.1) : Color(white: 0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(
                                    isSelected ? highlightColor.opacity(0.6) : Color.white.opacity(0.08),
                                    lineWidth: isSelected ? 1.5 : 1
                                )
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            hapticFeedback.impactOccurred()
                            let wasAccessoryMode = isAccessoryMode
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selectedLiftIndex = index
                                isAccessoryMode = false
                                selectedAccessoryId = nil
                            }
                            // If we were in accessory mode and selectedLiftIndex didn't change,
                            // onChange won't fire, so reload manually
                            if wasAccessoryMode {
                                loadDataForSelectedLift()
                            }
                        }
                        .onLongPressGesture {
                            hapticFeedback.impactOccurred()
                            hubDeepLinkExerciseId = exercise.id
                            hubSection = .exercises
                            showHub = true
                        }
                        .id(index)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .frame(height: strengthTierResult.overallTier == .none ? 92 : 84)
    }

    // MARK: - Phase 2: Focused Lift Panel

    private var focusedLiftPanel: some View {
        let groupExercise = selectedGroupExercise
        let fundamentalIds = Set(fundamentals.map(\.id))
        let isFundamental = groupExercise != nil && fundamentalIds.contains(groupExercise!.id)
        let fundamentalExercise = isFundamental ? fundamentals.first(where: { $0.id == groupExercise!.id }) : nil

        let rawE1rm: Double = isAccessoryMode ? current1RM : (latestE1RMs[groupExercise?.id ?? UUID()] ?? 0)
        let e1rm: Double = pendingCalibrationSet != nil ? 0.0 : rawE1rm
        let tier = isAccessoryMode
            ? StrengthTier.novice
            : (isFundamental ? (strengthTierResult.exerciseTiers.first(where: { $0.exercise.id == groupExercise!.id })?.tier ?? .novice) : nil)
        let exerciseName = isAccessoryMode ? (selectedExercise?.name ?? "") : (groupExercise?.name ?? "")
        let exerciseIcon = isAccessoryMode ? (selectedExercise?.icon ?? "") : (groupExercise?.icon ?? "")

        let nextMin: Double? = (isAccessoryMode || !isFundamental) ? nil : StrengthTierData.nextTierMinimum(
            name: fundamentalExercise!.name,
            currentTier: tier!,
            bodyweight: bodyweight,
            sex: sex
        )
        let currentMin: Double = (isAccessoryMode || !isFundamental) ? 0 : StrengthTierData.currentTierMinimum(
            name: fundamentalExercise!.name,
            tier: tier!,
            bodyweight: bodyweight,
            sex: sex
        )

        let isNoneState = strengthTierResult.overallTier == .none && !isAccessoryMode && isFundamental

        return VStack(spacing: 8) {
            // Lift name + icon
            HStack(spacing: 8) {
                Image(exerciseIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .foregroundStyle(isAccessoryMode ? Color.appAccent : (isNoneState ? Color.appAccent : (e1rm > 0 ? (tier?.color ?? .white) : Color.appAccent)))

                Text(exerciseName)
                    .font(.bebasNeue(size: 24))
                    .foregroundStyle(.white)

                Spacer()

                if !isAccessoryMode, let tier {
                    if isNoneState {
                        Image(systemName: e1rm > 0 ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20))
                            .foregroundStyle(e1rm > 0 ? Color.appAccent : .white.opacity(0.25))
                    } else {
                        Text(e1rm > 0 ? tier.title : "–\u{2009}–")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(e1rm > 0 ? tier.color : .white.opacity(0.3))
                    }
                }

                // ALWAYS PRESENT, and no longer a chart icon.
                //
                // THE GATE IS GONE. It only appeared once the lift had an e1RM, which hid it from
                // exactly the reader who has not worked out what the card is yet — and the detail
                // view has an empty state written for precisely that case. A control that comes and
                // goes also teaches nobody where it lives.
                //
                // NOT A CHART GLYPH EITHER: the screen it opens is the whole widget expanded, of
                // which the chart is one panel. Mirrored on the x-axis so the diagonal runs from the
                // card's own corner outward.
                Button {
                    hapticFeedback.impactOccurred()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        showLiftDetail = true
                    }
                } label: {
                    Image(systemName: "rectangle.expand.diagonal")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.35))
                        .scaleEffect(x: -1, y: 1)
                }
                .buttonStyle(.plain)
            }

            // Hero e1RM
            HStack(alignment: .center, spacing: e1rm > 0 ? 6 : 12) {
                Text(e1rm > 0 ? "\(Int(userProperties.preferredWeightUnit.fromLbs(e1rm)))" : "–\u{200A}–")
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .foregroundStyle(e1rm > 0 ? .white : .white.opacity(0.3))
                VStack(alignment: .leading, spacing: 4) {
                    Text(userProperties.preferredWeightUnit.label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("e1RM")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(StrengthTier.elite.color)
                }
                Spacer()
            }

            // Tier progress bar (only for fundamentals)
            if !isAccessoryMode, let nextMinVal = nextMin {
                let range = nextMinVal - currentMin
                let progress = range > 0 ? min(max((e1rm - currentMin) / range, 0), 1) : 1
                let distance = max(0, nextMinVal - e1rm)

                VStack(spacing: 4) {
                    // 7-day e1RM gain indicator (fixed height to prevent layout shift)
                    HStack(spacing: 4) {
                        Spacer()
                        let exerciseId = isAccessoryMode ? selectedExercise?.id : groupExercise?.id
                        if let eid = exerciseId, let gain = e1rmGain30Day(for: eid) {
                            Text("+\(gain, specifier: "%.2f")")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.green)
                            Text("over 7D")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.35))
                        }
                    }
                    .frame(height: 12)

                    // Progress bar
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.white.opacity(0.1))
                                .frame(height: 8)

                            if e1rm > 0 && progress > 0 {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.appAccent)
                                    .frame(width: geo.size.width * progress, height: 8)
                            }
                        }
                    }
                    .frame(height: 8)

                    if e1rm > 0 {
                        HStack {
                            // Full-precision e1RM in user's preferred weight unit
                            let convertedE1rm = userProperties.preferredWeightUnit.fromLbs(e1rm)
                            Text(String(format: "%.2f \(userProperties.preferredWeightUnit.label)", convertedE1rm))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.5))
                            Spacer()
                            if !isNoneState, let nextTier = tier?.next {
                                HStack(spacing: 0) {
                                    Text("\(userProperties.preferredWeightUnit.formatWeight2dp(distance)) \(userProperties.preferredWeightUnit.label) to ")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.5))
                                    Text(nextTier.title)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(nextTier.color)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, e1rm > 0 ? 0 : 6)
            } else if !isAccessoryMode && tier == .legend {
                HStack {
                    Spacer()
                    Image(systemName: "crown.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(tier?.color ?? .white)
                }
            }

        }
        .padding(14)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Focused Lift Panel v2 (experimental, 2026-11-23)

    /// The focused lift, with the muscle map alongside its numbers.
    ///
    /// A CLONE, NOT AN EDIT. `focusedLiftPanel` above is untouched and still compiles; this is
    /// selected by one line in the body. Same data, every value of it.
    ///
    /// LAYOUT: figure on the left, four stacked blocks on the right, ordered by how often you look
    /// at them —
    ///
    ///   1  which lift            name, and the graph button in the corner
    ///   2  what it is worth      e1RM, its 7-day delta, and the tier badge
    ///   3  how far to the next   full e1RM, the tier bar, the distance
    ///   4  how recently worked   the Due-to-Worked spectrum with this lift's position on it
    ///
    /// Blocks 2 and 3 are deliberately close together: the bar is a statement ABOUT the number, and
    /// a gap between them made it read as a separate fact. Block 4 is held off by a larger gap for
    /// the opposite reason — it is a different question entirely, on a different scale.
    private var focusedLiftPanelV2: some View {
        let groupExercise = selectedGroupExercise
        let fundamentalIds = Set(fundamentals.map(\.id))
        let isFundamental = groupExercise != nil && fundamentalIds.contains(groupExercise!.id)
        let fundamentalExercise = isFundamental ? fundamentals.first(where: { $0.id == groupExercise!.id }) : nil

        let rawE1rm: Double = isAccessoryMode ? current1RM : (latestE1RMs[groupExercise?.id ?? UUID()] ?? 0)
        let e1rm: Double = pendingCalibrationSet != nil ? 0.0 : rawE1rm
        let tier = isAccessoryMode
            ? StrengthTier.novice
            : (isFundamental ? (strengthTierResult.exerciseTiers.first(where: { $0.exercise.id == groupExercise!.id })?.tier ?? .novice) : nil)
        let exerciseName = isAccessoryMode ? (selectedExercise?.name ?? "") : (groupExercise?.name ?? "")
        let exerciseIcon = isAccessoryMode ? (selectedExercise?.icon ?? "") : (groupExercise?.icon ?? "")
        let exerciseId = isAccessoryMode ? selectedExercise?.id : groupExercise?.id

        let nextMin: Double? = (isAccessoryMode || !isFundamental) ? nil : StrengthTierData.nextTierMinimum(
            name: fundamentalExercise!.name,
            currentTier: tier!,
            bodyweight: bodyweight,
            sex: sex
        )
        let currentMin: Double = (isAccessoryMode || !isFundamental) ? 0 : StrengthTierData.currentTierMinimum(
            name: fundamentalExercise!.name,
            tier: tier!,
            bodyweight: bodyweight,
            sex: sex
        )
        let isNoneState = strengthTierResult.overallTier == .none && !isAccessoryMode && isFundamental
        let unit = userProperties.preferredWeightUnit

        // FIGURE ON THE LEFT. It is on this card at all because it spent several versions in the
        // Your Lifts tray, where it cost that widget two of five columns and dragged a wrap block
        // and a pair of reading pickers along with it. Here it needs none of that: the card is
        // about one lift already, so the figure has exactly one thing to show and no control to
        // choose between readings.
        return HStack(alignment: .top, spacing: 12) {
            focusedFigure(exerciseId: exerciseId)

            VStack(alignment: .leading, spacing: 0) {
                // 1 — identity. The graph button is the card's only action, so it takes the corner.
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    // 26, up from 20. It is the card's only glyph for the lift itself — the figure
                    // beside it is anatomy, not identity — so it can carry more weight than the
                    // 20pt it had while the tier word was also on this row.
                    Image(exerciseIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 26, height: 26)
                        .foregroundStyle(
                            isAccessoryMode || isNoneState
                                ? Color.appAccent
                                : (e1rm > 0 ? (tier?.color ?? .white) : Color.appAccent)
                        )
                        // Bottom edge 4pt below the name's baseline, so a square glyph sits
                        // optically level with Bebas's cap height rather than on its baseline.
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }

                    Text(exerciseName)
                        .font(.bebasNeue(size: 20))
                        .tracking(1.2)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    Spacer(minLength: 4)

                    // Same control as the accessory card above — see the note there.
                    Button {
                        hapticFeedback.impactOccurred()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            showLiftDetail = true
                        }
                    } label: {
                        Image(systemName: "rectangle.expand.diagonal")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white.opacity(0.35))
                            .scaleEffect(x: -1, y: 1)
                            .frame(width: 22, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                // EVERY GAP ON THIS CARD IS FIXED, AND THE SLACK IS PARKED AT THE BOTTOM.
                //
                // They were all `Spacer(minLength:)`, which on a fixed-height card are floors
                // rather than gaps — the leftover height gets split between them, so a "4" renders
                // as whatever the arithmetic leaves over. Moving the slack to a single Spacer above
                // the tier bar fixed the gap BELOW it but not the one above, which still absorbed
                // everything. The only arrangement where each number means what it says is fixed
                // gaps throughout with one Spacer at the very end.
                Spacer().frame(height: 6)

                // 2 — the number, its unit stack, and the tier.
                //
                // THE TIER MOVED OFF THE NAME ROW. With the figure taking 110pt, the right column
                // is about 210 — and a name, a tier word and a button together wanted more than
                // that on a small screen. Beside the e1RM it also sits next to the number it is a
                // grade of, which is where it belonged anyway.
                HStack(alignment: .center, spacing: 6) {
                    Text(e1rm > 0 ? "\(Int(unit.fromLbs(e1rm)))" : "–\u{200A}–")
                        .font(.system(size: 42, weight: .bold, design: .rounded))
                        .foregroundStyle(e1rm > 0 ? .white : .white.opacity(0.3))
                        // THE HERO NUMBER MUST NOT WRAP, and before this it was the only thing in
                        // the row that could. The tier word carries `lineLimit(1)` plus a shrink
                        // factor, so it defends itself and wins the width negotiation; the number
                        // had neither and absorbed the whole overflow — on an iPhone 15 Pro it
                        // broke "456" into "45" over "6".
                        //
                        // MEASURED, not guessed. The right column is ~216pt and everything else in
                        // the row costs a fixed 135.8 (6 + unit 27.1 + 6 + spacer 4 +
                        // INTERMEDIATE 92.7), leaving the number ~80. At 42pt bold rounded "306" is
                        // 81.98pt and "456" is 81.55 — the only two of the five fundamentals that
                        // exceed it. "379" (78.66), "233" (79.32) and "176" (71.98) fit, which is
                        // why only two lifts showed the bug. Digit glyphs are NOT equal width, so
                        // this tracks rendered width and not digit count.
                        //
                        // `fixedSize` HORIZONTAL ONLY. Vertical must stay flexible or the row's
                        // height stops adapting to the text.
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    // CENTRED, not baseline-aligned. Aligned by baseline the second line falls
                    // below the digits and drags the row's height with it; centred, both lines sit
                    // inside the number's own height.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(unit.label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                        Text("e1RM")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(StrengthTier.elite.color)
                    }

                    Spacer(minLength: 4)

                    // NO CHECKLIST CIRCLE ANY MORE. It was a hollow ring meaning "this lift has
                    // no data", which the callout below now says in words — and a ring beside a
                    // dash beside an empty bar was three placeholders for one absence. The tier
                    // word simply waits until there is a tier to name.
                    if !isAccessoryMode, !isNoneState, let tier, e1rm > 0 {
                        Text(tier.title.uppercased())
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.7)
                            .foregroundStyle(tier.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }

                // Tight to the number it modifies.
                HStack(spacing: 4) {
                    if let eid = exerciseId, let gain = e1rmGain30Day(for: eid) {
                        Text("+\(gain, specifier: "%.2f")")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.green)
                        // "7 days", not "7D". The abbreviation was there for a column that no
                        // longer exists — this row has the whole card's width to itself.
                        Text("over 7 days")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }
                .frame(height: 12)

                // 8, and now actually 8 — this was the gap absorbing all the leftover height.
                Spacer().frame(height: 8)

                // 3 — tier progress, or the invitation that replaces it.
                //
                // AN EMPTY BAR IS NOT A ZERO, it is a missing measurement, and drawing it as a
                // flat grey track under a dashed e1RM told the user nothing except that something
                // was absent. For a strength-tier lift the absence has a specific cause and a
                // one-step fix, so the space says that instead. The Due-to-Worked spectrum goes
                // with it: a recency scale for a lift never performed has nothing to point at.
                if !isAccessoryMode, isFundamental, e1rm <= 0 {
                    tierUnlockCallout(exerciseName: exerciseName)
                } else if !isAccessoryMode, let nextMinVal = nextMin {
                    let range = nextMinVal - currentMin
                    let progress = range > 0 ? min(max((e1rm - currentMin) / range, 0), 1) : 1
                    let distance = max(0, nextMinVal - e1rm)

                    // NOTHING ABOVE THE BAR. Both numbers sit underneath it now, which is what
                    // lets the whole block ride higher: a label above a bar pushes the bar down by
                    // its own height plus a gap, for a reading that belongs with its partner
                    // anyway.
                    //
                    // WHERE YOU ARE ON THE LEFT, WHAT IS LEFT ON THE RIGHT — matching the bar's
                    // own direction. The fill grows from the left, so the precise value it has
                    // reached belongs under its leading edge and the distance still to cover
                    // belongs under the end it is heading for.
                    VStack(alignment: .leading, spacing: 3) {
                        // THE CURRENT TIER'S COLOUR, not accent.
                        //
                        // Amber said only "this is a progress bar". The tier colour makes the fill
                        // itself the answer to "what am I", which pairs with the label underneath:
                        // the bar is where you stand, in the colour of the grade you hold, and the
                        // distance beside it is already drawn in the colour of the grade you are
                        // climbing toward. Two colours, two states, one reading.
                        //
                        // It also puts the Lift tab in step with the tray above, where each tier
                        // cell's own bar is already drawn in that lift's tier colour.
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.1))
                                    .frame(height: 7)
                                if e1rm > 0, progress > 0 {
                                    Capsule()
                                        .fill(tier?.color ?? Color.appAccent)
                                        .frame(width: geo.size.width * progress, height: 7)
                                }
                            }
                        }
                        .frame(height: 7)

                        HStack(spacing: 6) {
                            if e1rm > 0 {
                                Text(String(format: "%.2f %@", unit.fromLbs(e1rm), unit.label))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.5))
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 0)

                            if e1rm > 0, !isNoneState, let nextTier = tier?.next {
                                HStack(spacing: 0) {
                                    Text("\(unit.formatWeight2dp(distance)) \(unit.label) to ")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.45))
                                    Text(nextTier.title)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(nextTier.color)
                                }
                                .lineLimit(1)
                            }
                        }
                        .frame(height: 12)
                    }
                } else if !isAccessoryMode, tier == .legend {
                    HStack(spacing: 4) {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 11))
                        Text("Nothing left to chase")
                            .font(.system(size: 11, weight: .medium))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(tier?.color ?? .white)
                }

                if !(isFundamental && e1rm <= 0) {
                    // 4 — where this lift sits on the Due-to-Worked scale.
                    //
                    // 12 on top of the caret's own 5pt clearance, so about 17pt between the bars.
                    // They are two different questions on two different scales, and at anything
                    // tighter they read as one control with a marker in the middle.
                    focusedRecencySpectrum(exerciseId: exerciseId)
                        .padding(.top, 12)
                }

            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A NEW SUBJECT GETS A NEW SPIN. Keyed on the exercise rather than on the tap, so every
        // route to a different lift behaves the same — the tray, the session rail, a notification.
        .onChange(of: selectedGroupExercise?.id) { _, _ in isFigureIdle = true }
        .onChange(of: selectedExercise?.id) { _, _ in isFigureIdle = true }
        .padding(14)
        // NO FIXED CARD HEIGHT ANY MORE. It had one so the figure — a `UIViewRepresentable` with
        // no intrinsic size — had something to fill, but that made the card's height a number to
        // guess at: too large and a void opened below the spectrum, too small and the content
        // spilled past the border.
        //
        // The figure carries an explicit height instead (see `focusedFigure`), so the card is as
        // tall as the taller of the two columns and there is no slack to place. Which also means
        // the bottom gap is just the padding, whatever the content above it does.
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    /// What stands in for the tier bar before a strength-tier lift has ever been logged.
    ///
    /// SAYS WHAT IT IS AND WHAT TO DO, in that order. The lift being one of the five is the reason
    /// it has a tier bar at all, so the badge comes first; the instruction is one line because
    /// there is exactly one step.
    ///
    /// Accent-bordered rather than dashed. A dashed edge means "empty slot, put something here",
    /// which is the add button's language across this tab — this is not a slot, it is a lift that
    /// exists and is waiting on data.
    private func tierUnlockCallout(exerciseName: String) -> some View {
        HStack(spacing: 10) {
            Image("LiftTheBullIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)
                .foregroundStyle(Color.appAccent)

            VStack(alignment: .leading, spacing: 2) {
                Text("STRENGTH TIER LIFT")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(Color.appAccent.opacity(0.9))

                // "SET YOUR BASELINE", not "unlock your tier". The overall tier is the lowest of
                // the five, so one lift's first set does not unlock anything by itself — promising
                // that would be wrong for four lifts out of five.
                //
                // It also matches the vocabulary the rest of the flow already uses: the sets widget
                // shows a BASELINE SET row, `isAwaitingBaseline` gates the guide, and logging it
                // fires `Baseline Set Logged`. One word for one concept.
                // "GET", not "set" — "Log one set to set" put the same word two ways in six
                // words, which is the kind of thing that reads fine and sounds clumsy.
                Text("Log one set to get your baseline")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.appAccent.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.appAccent.opacity(0.28), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Strength tier lift. Log one set of \(exerciseName) to get your baseline.")
    }

    /// The figure: the muscles the selected exercise works.
    ///
    /// `locksSelection: false` and a constant `nil` selection — a diagram of one lift, not a
    /// browser. Tapping a muscle here would have nothing to filter and nothing to say.
    ///
    /// Degree only, via `coverageWeights` for a single exercise, so it answers "what does this lift
    /// involve" with no heat and no recency in it. The Body tab produces a focused lift the same
    /// way, so the same lift cannot look different in the two places.
    ///
    /// EVERY BUILT-IN IS MAPPED — all 137, across muscle-map v3's 37 regions
    /// (`Resources/muscle_involvement.json`). This used to say seven, which was true when the
    /// mapping was hand-written for the fundamentals and has not been since the full set landed.
    @ViewBuilder
    private func focusedFigure(exerciseId: UUID?) -> some View {
        let weights = exerciseId.map { MuscleActivation.coverageWeights(exerciseIds: [$0]) } ?? [:]

        // TWO CORNERS, VIA OVERLAYS rather than a `ZStack` — a stack can only hold one alignment,
        // and these two want opposite ones. Both sit on the bottom edge, where the silhouette is
        // narrowest and a control is least likely to cover anatomy.
        MuscleMapPanel(
            reading: .coverage,
                weights: weights,
                selectedRegion: .constant(nil),
                // Matches the card so the figure sits IN it rather than in a window cut through it.
                background: Color(white: 0.12),
                restingAngle: focusedFigureAngle,
                locksSelection: false,
            autoRotate: isFigureIdle,
            // A hand on the figure ends the spin for this lift. Without telling the caller, the
            // next unrelated redraw would start it again underneath the drag.
            onUserTurn: { isFigureIdle = false },
            // THE FIGURE IS A DOORWAY. Tapping it opens the full detail for this lift — the same
            // place the chart button goes. Rotation is unaffected: the package runs pan and tap as
            // separate recognisers, so turning the figure is not a tap and does not open anything.
            onTap: {
                hapticFeedback.impactOccurred()
                showLiftDetail = true
            }
        )
        .overlay(alignment: .bottomLeading) {
            Button {
                hapticFeedback.impactOccurred()
                // Turning it by hand ends the idle spin — otherwise the flip would animate against
                // a rotation still running underneath it.
                isFigureIdle = false
                focusedFigureAngle = focusedFigureAngle == 0 ? 180 : 0
            } label: {
                Image(systemName: "rotate.3d")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.35))
                    .rotationEffect(.degrees(-12))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Turn the figure around")
        }
        .overlay(alignment: .bottomTrailing) {
            // STRAIGHT TO THE BODY TAB. The figure here answers one lift; the Body tab answers the
            // whole body, with the same mesh and the same muscle mapping — so a miniature of that
            // figure is the most direct label the destination could have, and it needs no word.
            //
            // `.renderingMode(.original)` OVERRIDES THE CATALOGUE, which marks this asset as a
            // template so the tab bar can tint it selected and unselected. A template collapses the
            // art's twenty-odd greys into one flat colour — right for a tab bar glyph, wrong here,
            // where the shading is the whole point of using the figure rather than an outline.
            //
            // `foregroundStyle` is therefore gone too: it does nothing to a non-template image, and
            // leaving it would read as a tint that simply had no effect.
            //
            // 16x24, down from 20x30. Still larger than the rotate control opposite (an 11pt
            // glyph) because the shading is the reason to use the figure at all, but it was
            // competing with the model above it for attention when it is only a doorway.
            //
            // NOT back to 13x19, which was tried and rejected: at that size the shading was
            // present and invisible, which is the worst of both — the file's full weight for a
            // silhouette's worth of information. 16x24 is the floor this stays above.
            Button {
                hapticFeedback.impactOccurred()
                selectedTab = .body
            } label: {
                Image("BullFigureIcon")
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    // 2:3, the source viewBox — squared off it would squash the figure.
                    .frame(width: 16, height: 24)
                    // Tap target deliberately NOT shrunk with the art. It is already near the
                    // 44pt floor, and a doorway that is hard to hit is worse than one that is
                    // slightly bigger than it looks.
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open the Body tab")
        }
        // EXPLICIT HEIGHT, because the card no longer has one to lend. 168 is a little under the
        // right column's own height, so the content sets the card and the figure fits inside it —
        // the reverse would leave the figure sticking past the numbers.
        //
        // It is also a size dial, not a crop: the package's camera is orthographic and fits
        // whichever dimension is limiting, so a shorter frame draws the whole body smaller rather
        // than clipping head or feet.
        .frame(width: 110, height: 168)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    /// Full e1RM above the bar, the bar, the distance to the next tier below it.
    ///
    /// THE TIER NAME IS NOT HERE ANY MORE — the badge carries it, and a card that names the tier
    /// twice spends its quietest line saying something already said in colour at twice the size.
    /// Its place above the bar went to the full-precision e1RM, which is the one number the rounded
    /// hero figure above actively hides.
    ///
    /// The distance moved BELOW the bar so that the two things flanking it are not a value and a
    /// target competing for the same line; above is where you are, below is what is left.
    @ViewBuilder
    private func focusedTierProgress(
        e1rm: Double,
        currentMin: Double,
        nextMin: Double,
        tier: StrengthTier?,
        isNoneState: Bool,
        unit: WeightUnit
    ) -> some View {
        let range = nextMin - currentMin
        let progress = range > 0 ? min(max((e1rm - currentMin) / range, 0), 1) : 1
        let distance = max(0, nextMin - e1rm)

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if isNoneState {
                    Image(systemName: e1rm > 0 ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(e1rm > 0 ? Color.appAccent : .white.opacity(0.25))
                }

                Spacer(minLength: 0)

                if e1rm > 0 {
                    Text(String(format: "%.2f %@", unit.fromLbs(e1rm), unit.label))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            .frame(height: 12)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.1))
                        .frame(height: 6)

                    if e1rm > 0, progress > 0 {
                        Capsule()
                            .fill(Color.appAccent)
                            .frame(width: geo.size.width * progress, height: 6)
                    }
                }
            }
            .frame(height: 6)

            HStack(spacing: 0) {
                if e1rm > 0, !isNoneState, let nextTier = tier?.next {
                    Text("\(unit.formatWeight2dp(distance)) \(unit.label) to ")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                    Text(nextTier.title)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(nextTier.color)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 12)
        }
    }

    /// The Due-to-Worked scale, with a caret marking where this lift sits on it.
    ///
    /// SAMPLED FROM `LiftMomentum.tint`, so the gradient cannot drift from the tray's icons or from
    /// the Analytics legend. Stops are evenly spaced and the caret is placed at the raw heat value,
    /// which means THE COLOUR UNDER THE CARET IS EXACTLY THE COLOUR OF THIS LIFT'S ICON in the tray
    /// above — the two readings are the same number drawn twice, and placing the caret linearly is
    /// what keeps that true.
    ///
    /// A caret rather than a dot: it has a point, and a scale with no tick marks needs the marker
    /// to say precisely where it is reading.
    @ViewBuilder
    private func focusedRecencySpectrum(exerciseId: UUID?) -> some View {
        let heat = exerciseId.flatMap { liftHeat[$0] } ?? 0

        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geo in
                let caretWidth: CGFloat = 9
                let x = (geo.size.width - caretWidth) * CGFloat(min(max(heat, 0), 1))

                ZStack(alignment: .topLeading) {
                    FocusedSpectrumCaret()
                        .fill(Color.white.opacity(0.75))
                        .frame(width: caretWidth, height: 5)
                        .offset(x: x)

                    // 10, for a 5pt gap under the caret's point. Touching the bar, the marker read
                    // as part of it; held well off, it reads as pointing at it.
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [0.0, 0.2, 0.4, 0.6, 0.8, 1.0].map { LiftMomentum.tint($0) },
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: 8)
                        .offset(y: 10)
                }
            }
            .frame(height: 18)

            HStack(spacing: 0) {
                Text("Due")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer(minLength: 0)
                Text("Worked")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Trained recently: \(Int(heat * 100)) percent")
    }

    // MARK: - Sticky Exercise Banner

    /// The scrolled-away header, in its session form.
    ///
    /// The default banner answers "which lift am I on, and where does it stand" — the right
    /// question when you are just logging. Mid-session it is the wrong one: what you have
    /// scrolled away from is the session rail, so this replaces the e1RM and tier with the
    /// two facts the rail was carrying (how far into THIS lift's plan, and how far through
    /// the session), and keeps the identity half unchanged so the swap is not disorienting.
    ///
    /// Falls back to the plain banner for an exercise the session does not cover — an
    /// accessory logged mid-session is not session work — but keeps the overall counter, so
    /// the session never silently disappears from the top of the screen.
    @ViewBuilder
    private var stickySessionBanner: some View {
        let item = sessionPlanItem
        let name = item?.exerciseName ?? (selectedExercise?.name ?? "")
        let icon = item?.icon ?? (selectedExercise?.icon ?? "")

        HStack(spacing: 10) {
            Image(icon)
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(Color.appAccent)

            Text(name)
                .font(.bebasNeue(size: 20))
                .foregroundStyle(.white)
                .lineLimit(1)

            Spacer(minLength: 8)

            if let item {
                // The same tiles as the rail and the Session tab, so the strip means the
                // same thing everywhere: filled is what happened, outlined is what is left.
                EffortSquares(
                    sequence: item.sequence,
                    loggedEfforts: item.loggedEfforts,
                    side: 9,
                    spacing: 2,
                    radius: 2
                )
            } else {
                // Off-plan work during a session. Named rather than left blank, so the
                // banner explains why it is not showing set progress.
                Text("OFF PLAN")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.35))
            }

            Text("\(sessionStore.completedCount)/\(sessionStore.items.count)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(Color.appAccent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(Color.appAccent.opacity(0.14))
                )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.ignoresSafeArea(.all, edges: .top))
        .overlay(alignment: .bottom) {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.6), location: 0.35),
                    .init(color: .black.opacity(0.2), location: 0.7),
                    .init(color: .black.opacity(0), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 40)
            .offset(y: 40)
            .allowsHitTesting(false)
        }
    }

    private var stickyExerciseBanner: some View {
        let groupExercise = selectedGroupExercise
        let fundamentalIds = Set(fundamentals.map(\.id))
        let isFundamental = groupExercise != nil && fundamentalIds.contains(groupExercise!.id)

        let rawE1rm: Double = isAccessoryMode ? current1RM : (latestE1RMs[groupExercise?.id ?? UUID()] ?? 0)
        let e1rm: Double = pendingCalibrationSet != nil ? 0.0 : rawE1rm
        let tier: StrengthTier? = isAccessoryMode
            ? .novice
            : (isFundamental ? (strengthTierResult.exerciseTiers.first(where: { $0.exercise.id == groupExercise!.id })?.tier ?? .novice) : nil)
        let exerciseName = isAccessoryMode ? (selectedExercise?.name ?? "") : (groupExercise?.name ?? "")
        let exerciseIcon = isAccessoryMode ? (selectedExercise?.icon ?? "") : (groupExercise?.icon ?? "")
        let isNoneState = strengthTierResult.overallTier == .none && !isAccessoryMode && isFundamental

        return HStack(spacing: 10) {
            Image(exerciseIcon)
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(isAccessoryMode ? Color.appAccent : (isNoneState ? Color.appAccent : (e1rm > 0 ? (tier?.color ?? .white) : Color.appAccent)))

            Text(exerciseName)
                .font(.bebasNeue(size: 20))
                .foregroundStyle(.white)
                .lineLimit(1)

            Spacer()

            if e1rm > 0 {
                Text("\(Int(userProperties.preferredWeightUnit.fromLbs(e1rm))) \(userProperties.preferredWeightUnit.label)")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }

            if !isAccessoryMode, let tier {
                if isNoneState {
                    Image(systemName: e1rm > 0 ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(e1rm > 0 ? Color.appAccent : .white.opacity(0.25))
                } else {
                    Text(e1rm > 0 ? tier.title : "–\u{2009}–")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(e1rm > 0 ? tier.color : .white.opacity(0.3))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.ignoresSafeArea(.all, edges: .top))
        .overlay(alignment: .bottom) {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.6), location: 0.35),
                    .init(color: .black.opacity(0.2), location: 0.7),
                    .init(color: .black.opacity(0), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 40)
            .offset(y: 40)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Sets Widget

    // MARK: - Tier Journey Evaluation

    /// FEATURE FLAG: the post-unlock lift tutorial popup is OFF.
    ///
    /// TO RE-ENABLE: set this to `true`. That is the whole change — the popup, its
    /// presentation at `WeightAppApp.swift:191`, the resources hint that follows it, and
    /// both call sites of `evaluateLiftTutorialTrigger()` are all still wired up.
    ///
    /// Note that turning it back on will NOT reach users who unlocked their tier while it
    /// was off: `hasSeenLiftTutorialAfterTierUnlock` is a one-shot and is deliberately left
    /// unspent below, but those users have already passed the moment it fires on.
    private static let liftTutorialEnabled = false

    // One-shot tutorial popup: fires the first time this tab is evaluated
    // with sync complete and the strength tier unlocked. Flag is flipped
    // before presentation so an app kill mid-video still counts as "seen".
    private func evaluateLiftTutorialTrigger() {
        // Returns BEFORE spending the one-shot. Setting the flag here would mark every
        // user as having seen a tutorial that never played, so re-enabling would show it
        // to nobody. See `maybeShowReadyToLift` for why leaving it unspent is safe.
        guard Self.liftTutorialEnabled else { return }
        guard !hasSeenLiftTutorialAfterTierUnlock,
              userProperties.hasMetStrengthTierConditions else { return }
        hasSeenLiftTutorialAfterTierUnlock = true
        TutorialPresenter.shared.showLiftTutorial = true
    }

    private func evaluateTierJourney() {
        if userProperties.hasMetStrengthTierConditions { return }
        // The baseline reveal owns the just-logged moment. Without this, writing the first
        // e1RM trips the `oldCount == 0 && newCount > 0` watcher on the next render pass and
        // raises the journey overlay UNDER the reveal — the old code was protected only
        // because it set `showTierJourneyOverlay` synchronously in the same function.
        // Guarded here rather than at the three call sites so a fourth cannot miss it.
        if showBaselineReveal { return }

        // Don't show journey if sync hasn't populated data yet for a returning user
        let syncComplete = syncService.initialSyncComplete
        let hasData = exercises.contains(where: { $0.currentE1RMLocalCache != nil })

        // Show tier journey intro for fresh users (no e1RM data at all)
        if !hasSeenTierIntro,
           strengthTierResult.overallTier == .none,
           strengthTierResult.exerciseTiers.allSatisfy({ $0.e1rm == nil }) {
            // Only show if sync is done OR user genuinely has no data
            if syncComplete || !hasData {
                tierJourneyMode = .intro
                showTierJourneyOverlay = true
            }
        }
        // Resume tier journey for users who haven't finished logging all 5 exercises
        else if hasSeenTierIntro,
                syncComplete,
                strengthTierResult.overallTier == .none,
                strengthTierResult.exerciseTiers.contains(where: { $0.e1rm == nil }) {
            if strengthTierResult.exerciseTiers.allSatisfy({ $0.e1rm == nil }) {
                tierJourneyMode = .intro
            } else {
                tierJourneyMode = .progress(justLoggedId: nil)
            }
            showTierJourneyOverlay = true
        }
    }

    private func intensityColor(for set: LiftSet) -> Color {
        // Use the e1RM that existed *before* this set was logged (same as LegacyCheckInView)
        let priorE1RM = estimated1RMsForExercise
            .filter { $0.createdAt < set.createdAt }
            .sorted { $0.createdAt > $1.createdAt }
            .first
        var currentMax = priorE1RM?.value ?? 0

        let estimated = OneRMCalculator.estimate1RM(weight: set.weight, reps: set.reps)

        if set.weight == 0 { return .white }

        // Fallback: if no prior e1RM, use the e1RM created for this set (captures calibration)
        if currentMax == 0 {
            if let thisSetE1RM = estimated1RMsForExercise.first(where: { $0.setId == set.id }) {
                currentMax = thisSetE1RM.value
            }
        }

        let isPR = (estimated - currentMax) > 0.0001 && currentMax > 0
        if isPR { return .appAccent }

        let percent = currentMax > 0 ? estimated / currentMax : 0
        let bucket = TrendsCalculator.IntensityBucket.from(percent1RM: percent)
        switch bucket {
        case .pr: return .setNearMax // not a true PR — downgrade to Near Max
        case .nearMax: return .setNearMax
        case .hard: return .setHard
        case .moderate: return .setModerate
        case .easy: return .setEasy
        }
    }

    /// The *actual* effort a logged set represents (label + color), mirroring
    /// `intensityColor(for:)` so a set logged harder/easier than planned reads
    /// accurately in the vertical-rows variant.
    private func actualEffort(for set: LiftSet) -> (label: String, color: Color) {
        let priorE1RM = estimated1RMsForExercise
            .filter { $0.createdAt < set.createdAt }
            .sorted { $0.createdAt > $1.createdAt }
            .first
        var currentMax = priorE1RM?.value ?? 0
        let estimated = OneRMCalculator.estimate1RM(weight: set.weight, reps: set.reps)

        if set.weight == 0 { return ("Logged", .white) }

        if currentMax == 0 {
            if let thisSetE1RM = estimated1RMsForExercise.first(where: { $0.setId == set.id }) {
                currentMax = thisSetE1RM.value
            }
        }

        let isPR = (estimated - currentMax) > 0.0001 && currentMax > 0
        if isPR { return ("Progress", .appAccent) }

        let percent = currentMax > 0 ? estimated / currentMax : 0
        switch TrendsCalculator.IntensityBucket.from(percent1RM: percent) {
        case .pr, .nearMax: return ("Near Max", .setNearMax)
        case .hard: return ("Hard", .setHard)
        case .moderate: return ("Moderate", .setModerate)
        case .easy: return ("Easy", .setEasy)
        }
    }

    // MARK: - Tall set-plan tiles variant (FEATURE FLAG: setsWidgetStyle == .tallTiles)
    // Isolated, reversible reimagining of the tile row: taller tiles that hold
    // the effort label inside a dotted outline when unpopulated, and a colored
    // weight×reps inside a filled tile when populated. Same behavior/handlers as
    // the original row — visuals only.

    private let tallTileHeight: CGFloat = 60
    private let tallTileCorner: CGFloat = 10

    private func tallPopulatedTileVisual(set: LiftSet, showText: Bool) -> some View {
        let color = intensityColor(for: set)
        return VStack(spacing: 1) {
            if showText {
                Text("\(Int(userProperties.preferredWeightUnit.fromLbs(set.weight)))")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(color)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                Text("× \(set.reps)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(color.opacity(0.75))
            }
        }
        .frame(maxWidth: .infinity, minHeight: tallTileHeight)
        .background(RoundedRectangle(cornerRadius: tallTileCorner).fill(color.opacity(0.16)))
        .overlay(
            RoundedRectangle(cornerRadius: tallTileCorner)
                .strokeBorder(color.opacity(0.55), lineWidth: 1)
        )
    }

    private func tallUnpopulatedTileVisual(effortKey: String, showText: Bool) -> some View {
        let color = effortColor(for: effortKey)
        return VStack(spacing: 1) {
            if showText {
                Text(effortLabel(for: effortKey))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color)
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: tallTileHeight)
        .background(RoundedRectangle(cornerRadius: tallTileCorner).fill(color.opacity(0.06)))
        .overlay(
            RoundedRectangle(cornerRadius: tallTileCorner)
                .strokeBorder(color.opacity(0.6),
                              style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
        )
    }

    @ViewBuilder
    private func tallSetTileRow(sortedSets: [LiftSet]) -> some View {
        if isViewingToday, let plan = activeSetPlan {
            let sequence = plan.effortSequence
            let totalSlots = max(sequence.count, sortedSets.count)

            HStack(spacing: 6) {
                ForEach(0..<totalSlots, id: \.self) { index in
                    if index < sortedSets.count {
                        let set = sortedSets[index]
                        tallPopulatedTileVisual(set: set, showText: totalSlots <= 8)
                            .scaleEffect(tappedTileIndex == index ? 0.9 : 1.0)
                            .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                weight = set.weight
                                reps = set.reps
                                triggerLogSetFlash()
                                tappedTileIndex = index
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    tappedTileIndex = nil
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    deleteSet(set)
                                } label: {
                                    Label("Delete Set", systemImage: "trash")
                                }
                            }
                    } else {
                        let effortKey = index < sequence.count ? sequence[index] : ""
                        tallUnpopulatedTileVisual(effortKey: effortKey,
                                                  showText: totalSlots <= 8 && index < sequence.count)
                            .scaleEffect(tappedTileIndex == index ? 0.9 : 1.0)
                            .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard index < sequence.count else { return }
                                let effort = sequence[index]
                                switch effort {
                                case "easy":
                                    if let s = effortShortcuts {
                                        applyPreset(s.easy, atIndex: index, effort: "easy")
                                    } else {
                                        showPresetUnavailableHint(forEffort: "Easy")
                                    }
                                case "moderate":
                                    if let s = effortShortcuts {
                                        applyPreset(s.moderate, atIndex: index, effort: "moderate")
                                    } else {
                                        showPresetUnavailableHint(forEffort: "Moderate")
                                    }
                                case "hard":
                                    if let s = effortShortcuts {
                                        applyPreset(s.hard, atIndex: index, effort: "hard")
                                    } else {
                                        showPresetUnavailableHint(forEffort: "Hard")
                                    }
                                case "redline":
                                    if let pick = nearMaxShortcut {
                                        applyPreset(pick, atIndex: index, effort: "redline")
                                    } else {
                                        showPresetUnavailableHint(forEffort: "Near Max")
                                    }
                                case "pr":
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    tappedTileIndex = index
                                    withAnimation {
                                        // Land the sets-widget bottom / progress-options top
                                        // at ~16% down the screen, i.e. just below the compact
                                        // top bar. y here maps directly to screen position
                                        // because the anchor view is zero-height.
                                        scrollProxy?.scrollTo("progressTop", anchor: UnitPoint(x: 0.5, y: 0.26))
                                    }
                                    withAnimation(.easeInOut(duration: 0.3)) {
                                        progressOptionsHighlighted = true
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                        withAnimation(.easeInOut(duration: 0.5)) {
                                            progressOptionsHighlighted = false
                                        }
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                        if tappedTileIndex == index {
                                            tappedTileIndex = nil
                                        }
                                    }
                                default:
                                    break
                                }
                            }
                    }
                }
            }
        } else if sortedSets.isEmpty {
            Text("No sets logged")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.3))
                .frame(maxWidth: .infinity)
        } else {
            HStack(spacing: 6) {
                ForEach(Array(sortedSets.enumerated()), id: \.element.id) { idx, set in
                    let tileId = idx + 1000
                    tallPopulatedTileVisual(set: set, showText: sortedSets.count <= 7)
                        .scaleEffect(tappedTileIndex == tileId ? 0.9 : 1.0)
                        .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            weight = set.weight
                            reps = set.reps
                            triggerLogSetFlash()
                            tappedTileIndex = tileId
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                tappedTileIndex = nil
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                deleteSet(set)
                            } label: {
                                Label("Delete Set", systemImage: "trash")
                            }
                        }
                }
            }
        }
    }

    // MARK: - Vertical set-plan rows variant (FEATURE FLAG: setsWidgetStyle == .verticalRows)
    // One row per set in the plan: "SET n · <effort>". Unpopulated rows invite a
    // tap (dotted outline + "Tap to load"); populated rows show the logged weight×
    // reps with a check. Same tap/preset/delete behavior as the original row.

    // Header: everything on ONE row — back chevron, title, gap, set-plan chip, forward chevron.
    //
    // IT WAS TWO ROWS: the title stacked over the plan chip, centred, with the chevrons flanking
    // the pair. That cost the widget about 30pt of height to say two things that fit side by side
    // — the title is short and the chip is self-sizing, so the row had spare width the whole time
    // and was spending height instead.
    //
    // The chevrons keep their horizontal positions at the extremes, so the date controls are
    // exactly where the hand already expects them; they simply moved up onto the one row that is
    // left. Reading order is now what the eye does anyway: where am I, what am I doing, how do I
    // get elsewhere.
    private var verticalDateAndPlanHeader: some View {
        HStack(spacing: 4) {
            Button {
                if let prev = previousSessionDate { viewingDate = prev }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(previousSessionDate != nil ? .white.opacity(0.6) : .white.opacity(0.2))
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
            }
            .disabled(previousSessionDate == nil)

            Button {
                if !isViewingToday { viewingDate = actualToday }
            } label: {
                HStack(spacing: 6) {
                    // BEBAS, matching YOUR LIFTS on the tray and the exercise name on the card
                    // above it. Those three are the same kind of thing — the name of the surface
                    // you are looking at.
                    Text(isViewingToday ? "Today's Sets" : viewingDate.formatted(.dateTime.month(.abbreviated).day()))
                        .font(.bebasNeue(size: 20))
                        .tracking(1.2)
                        .foregroundColor(isViewingToday ? .white : .white.opacity(0.6))
                        .lineLimit(1)
                        // THE TITLE YIELDS, NOT THE CHIP. Sharing a row means someone has to give
                        // when a plan name is long, and the chip is the one carrying information
                        // the user chose — "Today's Sets" stays legible at 80% and is guessable
                        // from two letters anyway.
                        //
                        // IT YIELDS FURTHER DURING A SESSION, because the chip grows a SESSION
                        // badge beside the plan name and the two together need more room than 80%
                        // of the title would leave. 80% was enough when the chip was one word; at
                        // two it was not, and the chip wrapped onto itself while a third of this
                        // row sat empty between the title and it.
                        .minimumScaleFactor(sessionPlanItem != nil ? 0.62 : 0.8)

                    if !isViewingToday {
                        Image(systemName: "arrow.uturn.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!isViewingToday)

            Spacer(minLength: 6)

            // PRIORITY, SO THE SPACER IS WHAT GIVES. Without it the `HStack` divides the shortfall
            // across both flexible children and the chip loses width it has no way to give back —
            // the empty gap in the middle of the row stayed empty while the chip folded.
            verticalPlanSelector
                .layoutPriority(1)

            Button {
                if let next = nextSessionDate { viewingDate = next }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(nextSessionDate != nil ? .white.opacity(0.6) : .white.opacity(0.2))
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
            }
            .disabled(nextSessionDate == nil)
        }
    }

    /// Scrolls the expanded explainer into view, but ONLY if it does not already fit.
    ///
    /// AFTER A DELAY, because the block does not exist yet at the moment the toggle flips — it is
    /// inserted by this very state change, and `scrollTo` on an id SwiftUI has not laid out does
    /// nothing. 260ms clears the 200ms disclosure animation with a frame to spare, by which point
    /// the anchor has reported where it landed.
    ///
    /// CONDITIONAL, because an unconditional `scrollTo(_:anchor: .bottom)` moves the view even when
    /// the content is already fully visible — pulling the widget up to the screen's foot for no
    /// reason. The test is the anchor's global y against `scrollViewport.maxY`, the foot of the
    /// frame the content actually has to fit inside, with a few points of tolerance so a block
    /// ending flush is left alone.
    ///
    /// Re-checks `isSetsRangesExpanded` on arrival: a quick tap-to-open-then-close would otherwise
    /// scroll to a block that has already gone.
    private func nudgeSetsExplainerIntoView() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            guard isSetsRangesExpanded, scrollViewport.height > 0 else { return }

            // The last row anyone can see: the frame's foot, less the bar laid over it, less a
            // margin so the block does not end flush against the chrome.
            let margin: CGFloat = 16
            let readableBottom = scrollViewport.maxY - scrollBottomInset - margin
            guard setsExplainerBottomY > readableBottom else { return }

            // ANCHORED BY FRACTION, NOT `.bottom`. `anchor` is a point in the VIEWPORT, and the
            // viewport's 1.0 is behind the tab bar — so `.bottom` parked the target exactly where
            // it could not be read. This is the same point expressed as a fraction of the frame,
            // which is also the idiom the progress-options scroll already uses.
            let y = max(0, min(1, (scrollViewport.height - scrollBottomInset - margin) / scrollViewport.height))

            withAnimation(.easeInOut(duration: 0.32)) {
                scrollProxy?.scrollTo("setsExplainerBottom", anchor: UnitPoint(x: 0.5, y: y))
            }
        }
    }

    /// Ceiling on the plan name inside the session chip — see the note at its `truncationMode`.
    ///
    /// 78pt fits "Compact Stand…" at 12pt semibold and leaves the row's 375pt budget able to show
    /// the title at its 62% floor with a few points to spare. Raising it starts eating the title.
    private static let planChipNameMaxWidth: CGFloat = 78

    // A small, self-sizing bordered chip (catalog icon + plan name + chevron) that
    // sits just under the Today row as a group — distinct from the full-width rows.
    @ViewBuilder
    private var verticalPlanSelector: some View {
        // Nothing to choose between yet. Until the baseline is logged the widget shows a
        // single pending row rather than a plan sequence, so a chip offering to swap plans
        // points at something that is not on screen — and picking one changes the user's
        // global default as a side effect of exploring.
        if isAwaitingBaseline {
            EmptyView()
        }
        // PROGRAM SESSION: for a lift the session covers, this now OPENS — it was locked
        // while the only outcome of tapping it was wrong (desync the rail, or quietly
        // rewrite the user's global default). The catalog is session-aware now, so a
        // selection lands on the session item and neither of those happens.
        //
        // The PLAN badge stays. It no longer means "you cannot change this"; it means this
        // lift belongs to today's session, which is still worth saying — and it is how the
        // user knows the change they are about to make is scoped to the session.
        else if let item = sessionPlanItem {
            Button {
                showSetPlanCatalog = true
            } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.clipboard.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.appAccent.opacity(0.8))
                Text(item.planName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
                    // `lineLimit(1)` IS THE ACTUAL FIX. A squeezed `Text` does not truncate by
                    // default, it goes multi-line — which is what turned this chip into a
                    // two-line block with "Standard" stacked above "SESSION". One line means it
                    // truncates instead, which is the right failure.
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // AND IT NEEDS A CEILING. `fixedSize` was tried here and over-corrected: the
                    // chip then refused to give any width at all, and a long plan name — the
                    // built-ins run to "Compact Standard" and "Grease the Groove" — pushed the
                    // title out entirely. At 375pt the row holds two chevrons, the title and this
                    // chip, and something has to be bounded. The plan name is the only part of the
                    // chip that varies, so it is the part that gets capped.
                    .frame(maxWidth: Self.planChipNameMaxWidth, alignment: .leading)

                // "SESSION", not "PLAN". This sits immediately beside the plan's own name
                // ("Standard"), where a badge reading PLAN says the same word twice and
                // explains nothing. What it actually means is that this lift belongs to
                // today's session — so it says that.
                Text("SESSION")
                    .font(.system(size: 8, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color.appAccent)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.appAccent.opacity(0.16)))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.appAccent.opacity(0.35), lineWidth: 1))
            }
            .buttonStyle(.plain)
        } else if isViewingToday {
            Button {
                showSetPlanCatalog = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "list.clipboard.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.appAccent.opacity(0.8))
                    Text(activeSetPlan?.name ?? "Freestyle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.appAccent)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "list.clipboard.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.appAccent.opacity(0.4))
                Text(activeSetPlan?.name ?? "Freestyle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.appAccent.opacity(0.5))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
        }
    }

    /// Suggested (weight, reps) for a planned effort — the same preset a tap would
    /// apply — used to preview "Suggested 95 lbs × 8" on unperformed rows.
    private func suggestedPreset(for effortKey: String) -> (weight: Double, reps: Int)? {
        switch effortKey {
        case "easy": return effortShortcuts?.easy
        case "moderate": return effortShortcuts?.moderate
        case "hard": return effortShortcuts?.hard
        case "redline": return nearMaxShortcut
        default: return nil
        }
    }

    /// `isBaseline` renders the calibration set — the first weighted set of an
    /// exercise (`LiftSet.isBaselineSet`). It sits OUTSIDE the set plan, so it is
    /// never numbered, offers no preset to load, and before it exists it is the
    /// only row in the section.
    private func verticalPlannedRow(setNumber: Int, effortKey: String, set: LiftSet?,
                                    isNext: Bool = false, isBaseline: Bool = false) -> some View {
        let unit = userProperties.preferredWeightUnit
        let plannedColor = effortColor(for: effortKey)
        // Populated rows reflect what was ACTUALLY logged; empty rows show the plan.
        let display: (label: String, color: Color) = set != nil
            ? actualEffort(for: set!)
            : (effortLabel(for: effortKey), plannedColor)
        // A pending baseline carries no effort key, so `display.color` would fall
        // through to the faint default. Use the accent instead — it's the one
        // actionable row on screen at that moment.
        let isPendingBaseline = (isBaseline && set == nil)
        let color = isPendingBaseline ? Color.appAccent : display.color
        let isProgress = (effortKey == "pr")
        let suggestion = set == nil ? suggestedPreset(for: effortKey) : nil
        // Only the NEXT, unperformed set gets the second (suggested) line; every
        // other row is a single, thinner line. A pending baseline always takes the
        // two-line form — its instructional subtext is the whole point of the row.
        let isTwoRow = (set == nil && (isNext || isBaseline))
        // Derived, not stored: true while the log-set widget holds exactly this
        // row's suggested preset. Tapping loads the preset (→ "Loaded"); nudging
        // weight or reps afterwards makes them diverge and flips it back to
        // "Tap to load" on the next render, with no state to keep in sync.
        // Weight is compared with a tolerance since it round-trips as a Double.
        // Scoped to the NEXT row: sibling slots often share an effort (two
        // "Moderate" sets suggest the same preset), so without this every matching
        // row would light up at once.
        let isLoaded: Bool = {
            // `weight`/`reps` carry real values even while the log-set widget is
            // showing its empty placeholder — it renders from weightIsSet/repsIsSet,
            // not from the numbers. Match what's on screen, or a blank widget would
            // claim "Loaded" on arrival just because the backing state happens to
            // equal the suggestion.
            guard weightIsSet, repsIsSet else { return false }
            guard isNext, let suggestion else { return false }
            return abs(weight - suggestion.weight) < 0.0001 && reps == suggestion.reps
        }()

        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 4, height: isTwoRow ? 30 : 20)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(isBaseline ? "BASELINE SET" : "SET \(setNumber)")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(.white.opacity(isBaseline ? 0.75 : 0.5))
                    // A pending baseline has no effort yet — the user picks it in
                    // the "How did that feel?" prompt after logging. Once logged it
                    // shows its effort like any other populated row.
                    if !isPendingBaseline {
                        Text("·")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.35))
                        Text(display.label)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(color)
                    }
                }

                if isTwoRow {
                    if isPendingBaseline {
                        Text("Log your first set below to get started.")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.4))
                    } else if let suggestion = suggestion {
                        Text("Suggested \(Int(unit.fromLbs(suggestion.weight))) \(unit.label) × \(suggestion.reps)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.4))
                    } else if isProgress {
                        Text("Pick a set to grow your e1RM")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
            }

            Spacer()

            // Right content, vertically centered — centers over both lines in the
            // two-row NEXT state, and over the single line otherwise.
            if let set = set {
                HStack(spacing: 7) {
                    Text("\(Int(unit.fromLbs(set.weight))) \(unit.label) × \(set.reps)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(color)
                }
            } else if isPendingBaseline {
                // "Tap", AND NOTHING ELSE. The other states pair their hint with a glyph —
                // `arrow.down.circle` for a loadable row, `chevron.down` for the progress options —
                // and both of those promise something this row cannot deliver: the baseline is
                // user-driven by definition, so with no e1RM there is no preset to suggest or load.
                //
                // The row IS tappable though — it flashes the inputs below — so it had the one
                // state on the widget that did something and advertised nothing. A word with no
                // icon says "this responds" without implying what it would load.
                //
                // Italic, which is the one typographic register not already in use here: every
                // other hint on the row is upright at this size, so it reads as an aside rather
                // than as another value.
                Text("Tap")
                    .font(.system(size: 11, weight: .medium).italic())
                    .foregroundStyle(.white.opacity(0.4))
                    // The other right-hand states end in a glyph whose own bounding box holds them
                    // off the row's edge; a bare word has no such margin and sat almost against
                    // it. 14 on top of the row's own 12 puts the word 26pt in, which is clear of
                    // the rounded corner rather than merely inside it.
                    .padding(.trailing, 14)
            } else if isProgress {
                HStack(spacing: 4) {
                    if isNext {
                        Text("See options")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(plannedColor.opacity(0.7))
                }
            } else {
                HStack(spacing: 4) {
                    if isNext {
                        Text(isLoaded ? "Loaded" : "Tap to load")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(isLoaded ? 0.55 : 0.4))
                    }
                    Image(systemName: isLoaded ? "checkmark.circle" : "arrow.down.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(plannedColor.opacity(isLoaded ? 0.9 : 0.6))
                }
            }
        }
        .padding(.vertical, isTwoRow ? 8 : 5)
        .padding(.horizontal, 12)
        // Non-NEXT rows are pinned to an EXACT height (min == max) so the populated
        // and unpopulated states always match. A bare minHeight isn't enough: the
        // populated row carries taller right-side content (weight×reps text + a 15pt
        // checkmark) than the unpopulated row's lone arrow glyph, so it would grow
        // past the floor and read as a taller row. NEXT keeps a floor, not a cap —
        // it's deliberately taller and its second line must be free to size itself.
        .frame(maxWidth: .infinity,
               minHeight: isTwoRow ? 44 : 32,
               maxHeight: isTwoRow ? nil : 32)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(set != nil ? color.opacity(0.12)
                      : (isNext ? Color.appAccent.opacity(0.08) : Color.white.opacity(0.03)))
        )
        .overlay(
            Group {
                if set != nil {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(color.opacity(0.4), lineWidth: 1)
                } else if isNext {
                    // The next set to perform — always amber, solid, to draw the eye.
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.appAccent.opacity(0.85), lineWidth: 1.6)
                } else {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(plannedColor.opacity(0.45),
                                      style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                }
            }
        )
        // NEXT tab — squared-off, sitting flush on the row's top border.
        .overlay(alignment: .topLeading) {
            if isNext {
                Text("NEXT")
                    .font(.system(size: 8, weight: .heavy))
                    .tracking(0.5)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.appAccent))
                    .offset(x: 12, y: -9)
            }
        }
    }

    /// Sentinel tap-animation id for the baseline row. Plan slots key on their
    /// index and past-day rows on `idx + 1000`, so a negative value can't collide
    /// with either and make two rows animate together.
    private var baselineTileIndex: Int { -1 }

    /// The un-performed calibration row — the only item shown for an exercise that
    /// has never been trained. It loads nothing (there is no e1RM yet, so no preset
    /// exists); tapping just points at the log-set bar, which is exactly what the
    /// superseded `setsWidgetEmptyState` button did.
    private var pendingBaselineRow: some View {
        verticalPlannedRow(setNumber: 0, effortKey: "", set: nil, isNext: true, isBaseline: true)
            .scaleEffect(tappedTileIndex == baselineTileIndex ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
            .contentShape(Rectangle())
            .onTapGesture {
                hapticFeedback.impactOccurred()
                triggerLogSetFlash(markFieldsSet: false)
                tappedTileIndex = baselineTileIndex
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    tappedTileIndex = nil
                }
            }
    }

    /// A performed calibration set. Identical tap-to-load and delete affordances to
    /// any other populated row — only the label and its exclusion from the plan's
    /// numbering differ.
    private func loggedBaselineRow(_ set: LiftSet) -> some View {
        verticalPlannedRow(setNumber: 0, effortKey: "", set: set, isBaseline: true)
            .scaleEffect(tappedTileIndex == baselineTileIndex ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
            .contentShape(Rectangle())
            .onTapGesture {
                hapticFeedback.impactOccurred()
                AmplitudeService.shared.track(.setPresetLoaded(
                    effort: effortToken(label: actualEffort(for: set).label), source: "logged_set"
                ))
                weight = set.weight
                reps = set.reps
                triggerLogSetFlash()
                tappedTileIndex = baselineTileIndex
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    tappedTileIndex = nil
                }
            }
            .contextMenu {
                Button(role: .destructive) {
                    deleteSet(set)
                } label: {
                    Label("Delete Set", systemImage: "trash")
                }
            }
    }

    /// The default "How this works" body: what the plan sequence is, what NEXT means, and
    /// the effort bands. Extracted so the awaiting-baseline branch beside it stays readable —
    /// this is ~40 lines and it was burying the one-line alternative.
    private var generalSetsExplainer: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("The set sequence above serves as a guide based on your selected set plan.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)

                // The badge is an image inside the Text run, so the sentence wraps
                // underneath it as a normal paragraph rather than hanging to its right.
                Group {
                    if let badge = nextBadgeRendered {
                        Text(badge).baselineOffset(-2) + Text(nextBadgeSentence)
                    } else {
                        Text("NEXT")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundColor(.appAccent)
                        + Text(nextBadgeSentence)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)

                Text("The categories below show what percent of your e1RM each effort level covers.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
            .onAppear {
                // Rasterize once, the first time the explainer is opened.
                if nextBadgeRendered == nil {
                    nextBadgeRendered = renderNextBadge()
                }
            }

            SetsEffortRangesCard()
        }
    }

    /// This lift is sitting on an unlogged baseline: nothing recorded today, and no e1RM
    /// ever established.
    ///
    /// Deliberately keyed on "has this lift ever been trained" rather than "has an e1RM":
    /// an exercise logged only at bodyweight never calibrates (`isFirstWeightedSet` requires
    /// weight > 0) and would otherwise show a pending baseline forever.
    ///
    /// Three surfaces read this and must agree — the pending-baseline row, the plan chip
    /// (hidden, since there is no plan running yet), and "How this works" (which shows only
    /// the baseline explainer). It was inline in `verticalSetRows`; hoisted so the other two
    /// cannot drift from it.
    private var isAwaitingBaseline: Bool {
        isViewingToday
            && setsForExercise.isEmpty
            && selectedExercise?.currentE1RMLocalCache == nil
    }

    @ViewBuilder
    private func verticalSetRows(sortedSets: [LiftSet]) -> some View {
        // The baseline is calibration, not a planned set, so it never occupies a
        // plan slot — the plan runs its full sequence alongside it. Everything
        // below iterates `planSets`, never `sortedSets`, or the baseline would
        // render twice: once as its own row and again as SET 1.
        let baselineSet = sortedSets.first(where: { $0.isBaselineSet })
        let planSets = sortedSets.filter { !$0.isBaselineSet }

        if isAwaitingBaseline {
            pendingBaselineRow
        } else if isViewingToday, let plan = activeSetPlan {
            let sequence = plan.effortSequence
            let totalSlots = max(sequence.count, planSets.count)

            VStack(spacing: 10) {
                if let baselineSet {
                    loggedBaselineRow(baselineSet)
                }
                ForEach(0..<totalSlots, id: \.self) { index in
                    if index < planSets.count {
                        let set = planSets[index]
                        let effortKey = index < sequence.count ? sequence[index] : ""
                        verticalPlannedRow(setNumber: index + 1, effortKey: effortKey, set: set)
                            .scaleEffect(tappedTileIndex == index ? 0.97 : 1.0)
                            .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                AmplitudeService.shared.track(.setPresetLoaded(
                                    effort: effortToken(label: actualEffort(for: set).label),
                                    source: "logged_set"
                                ))
                                weight = set.weight
                                reps = set.reps
                                triggerLogSetFlash()
                                tappedTileIndex = index
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    tappedTileIndex = nil
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    deleteSet(set)
                                } label: {
                                    Label("Delete Set", systemImage: "trash")
                                }
                            }
                    } else {
                        let effortKey = index < sequence.count ? sequence[index] : ""
                        verticalPlannedRow(setNumber: index + 1, effortKey: effortKey, set: nil,
                                           isNext: index == planSets.count)
                            // NEXT-SET NUDGE: only the highlighted row is tagged and
                            // measured. Reporting every row would mean a preference update
                            // per row on every scroll tick.
                            .modifier(NextSetRowTracker(isNext: index == planSets.count,
                                                        id: Self.nextSetRowId))
                            // Extra headroom for the NEXT tab, but only when it's not the
                            // topmost row — a baseline row above it counts as one.
                            .padding(.top, (index == planSets.count && (index > 0 || baselineSet != nil)) ? 5 : 0)
                            .scaleEffect(tappedTileIndex == index ? 0.97 : 1.0)
                            .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard index < sequence.count else { return }
                                let effort = sequence[index]
                                switch effort {
                                case "easy":
                                    if let s = effortShortcuts {
                                        applyPreset(s.easy, atIndex: index, effort: "easy")
                                    } else {
                                        showPresetUnavailableHint(forEffort: "Easy")
                                    }
                                case "moderate":
                                    if let s = effortShortcuts {
                                        applyPreset(s.moderate, atIndex: index, effort: "moderate")
                                    } else {
                                        showPresetUnavailableHint(forEffort: "Moderate")
                                    }
                                case "hard":
                                    if let s = effortShortcuts {
                                        applyPreset(s.hard, atIndex: index, effort: "hard")
                                    } else {
                                        showPresetUnavailableHint(forEffort: "Hard")
                                    }
                                case "redline":
                                    if let pick = nearMaxShortcut {
                                        applyPreset(pick, atIndex: index, effort: "redline")
                                    } else {
                                        showPresetUnavailableHint(forEffort: "Near Max")
                                    }
                                case "pr":
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    tappedTileIndex = index
                                    withAnimation {
                                        // Land the sets-widget bottom / progress-options top
                                        // at ~16% down the screen, i.e. just below the compact
                                        // top bar. y here maps directly to screen position
                                        // because the anchor view is zero-height.
                                        scrollProxy?.scrollTo("progressTop", anchor: UnitPoint(x: 0.5, y: 0.26))
                                    }
                                    withAnimation(.easeInOut(duration: 0.3)) {
                                        progressOptionsHighlighted = true
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                        withAnimation(.easeInOut(duration: 0.5)) {
                                            progressOptionsHighlighted = false
                                        }
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                        if tappedTileIndex == index {
                                            tappedTileIndex = nil
                                        }
                                    }
                                default:
                                    break
                                }
                            }
                    }
                }
            }
        } else if sortedSets.isEmpty {
            Text("No sets logged")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.3))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        } else {
            VStack(spacing: 10) {
                // Being the baseline is a permanent property of the set, so it keeps
                // its label on past days too — and stays out of the numbering, which
                // is why the remaining sets renumber from 1 rather than leaving a gap.
                if let baselineSet {
                    loggedBaselineRow(baselineSet)
                }
                ForEach(Array(planSets.enumerated()), id: \.element.id) { idx, set in
                    let tileId = idx + 1000
                    // Same row builder as today's populated rows, so past days (and
                    // Freestyle) match the plan view exactly — height, effort label,
                    // and white weight×reps text. `effortKey: ""` is the same
                    // convention used above for sets logged beyond the plan sequence:
                    // a populated row derives its label/color from `actualEffort`, so
                    // the planned key is unused once `set != nil`.
                    verticalPlannedRow(setNumber: idx + 1, effortKey: "", set: set)
                        .scaleEffect(tappedTileIndex == tileId ? 0.97 : 1.0)
                        .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            AmplitudeService.shared.track(.setPresetLoaded(
                                effort: effortToken(label: actualEffort(for: set).label),
                                source: "logged_set"
                            ))
                            weight = set.weight
                            reps = set.reps
                            triggerLogSetFlash()
                            tappedTileIndex = tileId
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                tappedTileIndex = nil
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                deleteSet(set)
                            } label: {
                                Label("Delete Set", systemImage: "trash")
                            }
                        }
                }
            }
        }
    }

    /// Replica of the NEXT badge from `verticalPlannedRow`, so the explainer points
    /// at something the reader can visually match on the row above. Same metrics as
    /// the real one.
    private var nextBadgeInline: some View {
        Text("NEXT")
            .font(.system(size: 8, weight: .heavy))
            .tracking(0.5)
            .foregroundStyle(.black)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.appAccent))
    }

    /// Rasterize the badge so it can be embedded in a `Text` run. Rendered at the
    /// display scale so it stays crisp; returns nil if rendering fails, in which
    /// case the explainer degrades to a plain amber "NEXT".
    @MainActor
    private func renderNextBadge() -> Image? {
        let renderer = ImageRenderer(content: nextBadgeInline)
        renderer.scale = displayScale
        guard let uiImage = renderer.uiImage else { return nil }
        return Image(uiImage: uiImage)
    }

    /// Shared so the rendered and fallback branches can't drift apart.
    private var nextBadgeSentence: String {
        " is the set to do now. Tap it to load its suggested weight and reps, then adjust as needed while staying within the desired effort level."
    }

    private var setsWidget: some View {
        VStack(spacing: 8) {
            // Header — outside the card background. The vertical-rows variant carries
            // its own "Sets Today" heading inside the card, so drop the redundant label.
            if setsWidgetStyle != .verticalRows {
                HStack {
                    Text("SETS")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.4))
                        .tracking(1)
                    Spacer()
                }
                .padding(.leading, 4)
            }

            setsWidgetCard
        }
    }

    @ViewBuilder
    private var setsWidgetCard: some View {
        // The untrained-exercise state is no longer a whole-widget takeover: it now
        // renders inside the rows section as a single pending BASELINE SET row (see
        // `verticalSetRows`), which keeps the date header and plan chip on screen.
        setsWidgetContent
    }

    /// SUPERSEDED by the pending baseline row in `verticalSetRows`, which replaced
    /// this whole-widget empty state. Retained deliberately in case we want to bring
    /// it back or reuse its copy; nothing references it. Its tap behaviour (flash the
    /// log-set bar without marking the fields set) now lives on `pendingBaselineRow`.
    private var setsWidgetEmptyState: some View {
        Button {
            triggerLogSetFlash(markFieldsSet: false)
        } label: {
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Color.appAccent.opacity(0.5))

                Text("Log your first set below")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))

                Text("Your set history and set plans will appear here")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.3))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, 14)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.appAccent.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
            )
        }
        .buttonStyle(.plain)
    }

    private var setsWidgetContent: some View {
        VStack(spacing: 8) {
            // Date navigation with "Next: effort" hint
            if setsWidgetStyle == .verticalRows {
                verticalDateAndPlanHeader
            } else {
            HStack {
                Button {
                    if let prev = previousSessionDate {
                        viewingDate = prev
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(previousSessionDate != nil ? .white.opacity(0.6) : .white.opacity(0.2))
                        .padding(.vertical, 10)
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                }
                .disabled(previousSessionDate == nil)

                Spacer()

                VStack(spacing: 2) {
                    // Date — tap to return to today
                    Button {
                        if !isViewingToday {
                            viewingDate = actualToday
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(isViewingToday ? "Today" : viewingDate.formatted(.dateTime.month(.abbreviated).day()))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(isViewingToday ? .white : .white.opacity(0.6))
                            if !isViewingToday {
                                Image(systemName: "arrow.uturn.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(!isViewingToday)

                    // Plan name — tap to open hub (only interactive on today)
                    if isViewingToday {
                        if setsWidgetStyle != .original {
                            // Variant: pill-styled selector so it's obviously tappable.
                            Button {
                                showSetPlanCatalog = true
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text(activeSetPlan?.name ?? "Freestyle")
                                        .font(.system(size: 11, weight: .semibold))
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 8, weight: .bold))
                                }
                                .foregroundStyle(Color.appAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.appAccent.opacity(0.12)))
                                .overlay(Capsule().strokeBorder(Color.appAccent.opacity(0.35), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        } else {
                        Button {
                            showSetPlanCatalog = true
                        } label: {
                            HStack(spacing: 3) {
                                Text(activeSetPlan?.name ?? "Freestyle")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Color.appAccent)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 7, weight: .semibold))
                                    .foregroundStyle(Color.appAccent.opacity(0.6))
                            }
                        }
                        .buttonStyle(.plain)
                        }
                    } else {
                        Text(activeSetPlan?.name ?? "Freestyle")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.appAccent.opacity(0.5))
                    }
                }
                .frame(minHeight: 30)

                Spacer()

                Button {
                    if let next = nextSessionDate {
                        viewingDate = next
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(nextSessionDate != nil ? .white.opacity(0.6) : .white.opacity(0.2))
                        .padding(.vertical, 10)
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                }
                .disabled(nextSessionDate == nil)
            }
            }

            // Set bars — fixed height region so widget doesn't shift across states
            let sortedSets = todaysSets.sorted(by: { $0.createdAt < $1.createdAt })

            switch setsWidgetStyle {
            case .verticalRows:
                verticalSetRows(sortedSets: sortedSets)
                    .padding(.top, 6)
            case .tallTiles:
                tallSetTileRow(sortedSets: sortedSets)
                    .frame(minHeight: 64, alignment: .center)
            case .original:
            Group {
                if isViewingToday, let plan = activeSetPlan {
                    // Today with active plan: slots match plan sequence width
                    let sequence = plan.effortSequence
                    let totalSlots = max(sequence.count, sortedSets.count)

                    HStack(spacing: 3) {
                        ForEach(0..<totalSlots, id: \.self) { index in
                            if index < sortedSets.count {
                                let set = sortedSets[index]
                                let color = intensityColor(for: set)
                                VStack(spacing: 3) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(color)
                                        .frame(height: 4)

                                    if totalSlots <= 8 {
                                        VStack(spacing: 0) {
                                            Text("\(Int(userProperties.preferredWeightUnit.fromLbs(set.weight)))")
                                                .font(.system(size: 8, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.7))
                                            Text("x\(set.reps)")
                                                .font(.system(size: 8, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.5))
                                        }
                                    }
                                }
                                .padding(.top, 12)
                                .padding(.bottom, 4)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
                                .scaleEffect(tappedTileIndex == index ? 0.85 : 1.0)
                                .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    weight = set.weight
                                    reps = set.reps
                                    triggerLogSetFlash()
                                    tappedTileIndex = index
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                        tappedTileIndex = nil
                                    }
                                }
                                .contextMenu {
                                    Button(role: .destructive) {
                                        deleteSet(set)
                                    } label: {
                                        Label("Delete Set", systemImage: "trash")
                                    }
                                }
                            } else {
                                VStack(spacing: 3) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(Color.white.opacity(0.1))
                                        .frame(height: 4)

                                    if totalSlots <= 8, index < sequence.count {
                                        Text(shortEffortLabel(for: sequence[index]))
                                            .font(.system(size: 8, weight: .medium))
                                            .foregroundStyle(effortColor(for: sequence[index]))
                                    }
                                }
                                .padding(.top, 12)
                                .padding(.bottom, 4)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
                                .scaleEffect(tappedTileIndex == index ? 0.85 : 1.0)
                                .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    guard index < sequence.count else { return }
                                    let effort = sequence[index]
                                    switch effort {
                                    case "easy":
                                        if let s = effortShortcuts {
                                            applyPreset(s.easy, atIndex: index, effort: "easy")
                                        } else {
                                            showPresetUnavailableHint(forEffort: "Easy")
                                        }
                                    case "moderate":
                                        if let s = effortShortcuts {
                                            applyPreset(s.moderate, atIndex: index, effort: "moderate")
                                        } else {
                                            showPresetUnavailableHint(forEffort: "Moderate")
                                        }
                                    case "hard":
                                        if let s = effortShortcuts {
                                            applyPreset(s.hard, atIndex: index, effort: "hard")
                                        } else {
                                            showPresetUnavailableHint(forEffort: "Hard")
                                        }
                                    case "redline":
                                        if let pick = nearMaxShortcut {
                                            applyPreset(pick, atIndex: index, effort: "redline")
                                        } else {
                                            showPresetUnavailableHint(forEffort: "Near Max")
                                        }
                                    case "pr":
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        tappedTileIndex = index
                                        withAnimation {
                                            scrollProxy?.scrollTo("setsWidget", anchor: .top)
                                        }
                                        withAnimation(.easeInOut(duration: 0.3)) {
                                            progressOptionsHighlighted = true
                                        }
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                            withAnimation(.easeInOut(duration: 0.5)) {
                                                progressOptionsHighlighted = false
                                            }
                                        }
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                            if tappedTileIndex == index {
                                                tappedTileIndex = nil
                                            }
                                        }
                                    default:
                                        break
                                    }
                                }
                            }
                        }
                    }
                } else if sortedSets.isEmpty {
                    Text("No sets logged")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.3))
                        .frame(maxWidth: .infinity)
                } else {
                    // Past days or no plan: just show logged sets
                    HStack(spacing: 3) {
                        ForEach(Array(sortedSets.enumerated()), id: \.element.id) { idx, set in
                            let color = intensityColor(for: set)
                            let tileId = idx + 1000
                            VStack(spacing: 3) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(color)
                                    .frame(height: 4)

                                if sortedSets.count <= 7 {
                                    VStack(spacing: 0) {
                                        Text("\(Int(userProperties.preferredWeightUnit.fromLbs(set.weight)))")
                                            .font(.system(size: 8, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.7))
                                        Text("x\(set.reps)")
                                            .font(.system(size: 8, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.5))
                                    }
                                }
                            }
                            .padding(.top, 12)
                            .padding(.bottom, 4)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
                            .scaleEffect(tappedTileIndex == tileId ? 0.85 : 1.0)
                            .animation(.easeOut(duration: 0.15), value: tappedTileIndex)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                weight = set.weight
                                reps = set.reps
                                triggerLogSetFlash()
                                tappedTileIndex = tileId
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    tappedTileIndex = nil
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    deleteSet(set)
                                } label: {
                                    Label("Delete Set", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 44, alignment: .center)
            }

            // Faint divider so the sets read as a finite list, distinct from the
            // ranges-expansion chevron below (vertical-rows variant only).
            if setsWidgetStyle == .verticalRows {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
            }

            // Disclosure toggle for the inline explainer + effort ranges.
            // Deliberately LABELLED: a bare chevron at the foot of a card reads as
            // "there's more to scroll", not "tap to learn what this widget is". The
            // chevron survives only as a small trailing rotation indicator, which is
            // the standard disclosure idiom — the label is what carries the meaning.
            Button {
                hapticFeedback.impactOccurred()
                AmplitudeService.shared.track(
                    .setsHowItWorksToggled(isExpanded: !isSetsRangesExpanded)
                )
                let willExpand = !isSetsRangesExpanded
                withAnimation(.easeInOut(duration: 0.2)) {
                    isSetsRangesExpanded.toggle()
                }
                if willExpand { nudgeSetsExplainerIntoView() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 11, weight: .semibold))
                    Text(isSetsRangesExpanded ? "Hide" : "How this works")
                        .font(.system(size: 12, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(isSetsRangesExpanded ? 180 : 0))
                        .offset(y: setsRangesChevronBob ? 2 : 0)
                }
                .foregroundStyle(Color.appAccent.opacity(0.9))
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
                .padding(.bottom, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isSetsRangesExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    if isAwaitingBaseline {
                        // Everything in the general explainer — the plan sequence, the NEXT
                        // badge, the effort bands — describes a widget the user is not looking
                        // at yet. The full Sets Guide below still has all of it, unchanged.
                        BaselineGuideSection()
                    } else {
                        generalSetsExplainer
                    }

                    // Gateway to the full Sets Guide — centered pill at the
                    // foot of the expansion. Replaces the top-right info icon
                    // we removed.
                    HStack {
                        Spacer(minLength: 0)
                        Button {
                            hapticFeedback.impactOccurred()
                            AmplitudeService.shared.track(.setsGuideOpened)
                            showSetsInfoSheet = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Open the full Sets Guide")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(Color.appAccent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.appAccent.opacity(0.12), in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.appAccent.opacity(0.32), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 12)

                    // Zero-height anchor at the very foot of the expansion, which is what
                    // `scrollTo(_:anchor: .bottom)` aims at — and which reports where it has
                    // landed so the nudge can be skipped when it is already on screen.
                    // `onGeometryChange`, NOT a `GeometryReader` with `onChange` — and this is why
                    // the nudge did nothing. `onChange` fires on a CHANGE, and this anchor is
                    // created by the very state change that opens the block, so there is no
                    // previous value to differ from: it never fired, `setsExplainerBottomY` stayed
                    // at 0, and the overflow test was comparing 0 against the viewport's foot.
                    //
                    // `onGeometryChange` reports on first layout as well as on every change, which
                    // is exactly what a view that has just been inserted needs.
                    Color.clear
                        .frame(height: 1)
                        .id("setsExplainerBottom")
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.frame(in: .global).maxY
                        } action: { newMaxY in
                            setsExplainerBottomY = newMaxY
                        }
                }
                .padding(.top, 6)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .onAppear {
            guard !hasBobbedChevron else { return }
            hasBobbedChevron = true
            // Five down-and-back bobs to draw initial attention, then settle
            // at rest (offset 0). Explicit toggle loop instead of
            // repeatCount(autoreverses:) so the final visual state is
            // guaranteed to match the underlying state value (no SwiftUI
            // snap-back when the animation completes).
            Task { @MainActor in
                for _ in 0..<5 {
                    withAnimation(.easeInOut(duration: 0.45)) {
                        setsRangesChevronBob = true
                    }
                    try? await Task.sleep(for: .milliseconds(450))
                    withAnimation(.easeInOut(duration: 0.45)) {
                        setsRangesChevronBob = false
                    }
                    try? await Task.sleep(for: .milliseconds(450))
                }
            }
        }
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Phase 3: e1RM Progress Options

    private var progressOptionsWidget: some View {
        VStack(spacing: 8) {
            // Header — outside the card. Hidden in the vertical-rows variant, matching
            // the hidden "SETS" label above the sets widget.
            if setsWidgetStyle != .verticalRows {
                HStack {
                    Text("PROGRESS OPTIONS")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.4))
                        .tracking(1)

                    Spacer()
                }
                .padding(.leading, 4)
            }

            VStack(spacing: 0) {
                // e1RM Progress Options header with expand button
                HStack {
                    Text("e1RM Progress Options")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(current1RM > 0 ? .white : .white.opacity(0.4))

                    Spacer()

                    if current1RM > 0, let ex = selectedExercise {
                        let inc = ex.effectiveWeightIncrement
                        let displayInc = userProperties.preferredWeightUnit.fromLbs(inc)
                        let incStr = displayInc.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(displayInc))" : String(format: "%.1f", displayInc)
                        Text("±\(incStr) \(userProperties.preferredWeightUnit.label) · \(userProperties.progressMinReps)-\(userProperties.progressMaxReps) reps")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.35))
                    }

                    Button {
                        hapticFeedback.impactOccurred()
                        showExpandedProgressOptions = true
                    } label: {
                        ViewfinderPulse(size: 14, color: .white.opacity(0.5))
                            .frame(width: 30, height: 30)
                            .background(Color(white: 0.16))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 10)

                progressOptionsContent

                quickPickCards
            }
            .padding(14)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(progressOptionsHighlighted ? Color.yellow : Color.white.opacity(0.08), lineWidth: progressOptionsHighlighted ? 2 : 1)
            )
        }
        .sheet(isPresented: $showExpandedProgressOptions) {
            ExpandedProgressOptionsSheet(
                suggestions: filteredSuggestions,
                sortColumn: $sortColumn,
                sortAscending: $sortAscending,
                weightDelta: $weightDelta,
                availableWeightDeltas: availableWeightDeltas,
                minWeightDelta: minWeightDelta,
                maxWeightDelta: maxWeightDelta,
                minReps: Binding(
                    get: { userProperties.progressMinReps },
                    set: { userProperties.progressMinReps = $0 }
                ),
                maxReps: Binding(
                    get: { userProperties.progressMaxReps },
                    set: { userProperties.progressMaxReps = $0 }
                ),
                onRepRangeChanged: { scheduleRepRangeSync() },
                onSelect: { suggestion in
                    weight = suggestion.weight
                    reps = suggestion.reps
                    triggerLogSetFlash()
                },
                hasWeightDeltaChanges: hasWeightDeltaChanges,
                onSaveWeightDelta: { saveWeightDelta() },
                isBarbell: selectedExercise?.exerciseLoadType.isBarbell == true,
                barbellWeight: Binding(
                    get: { selectedExercise?.barbellWeight },
                    set: { selectedExercise?.barbellWeight = $0 }
                ),
                onSaveBarbellWeight: { saveBarbellWeight() },
                weightUnit: userProperties.preferredWeightUnit
            )
        }
    }

    @ViewBuilder
    private var progressOptionsContent: some View {
        if current1RM <= 0 || selectedExercise == nil {
            VStack(spacing: 12) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Color.appAccent.opacity(0.5))

                Text(selectedExercise?.exerciseLoadType == .bodyweightPlusSingleLoad
                     ? "Log a weighted set to unlock suggestions"
                     : "Log a set to unlock suggestions")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))

                Text("Personalized weight and rep targets will appear here")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.3))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            let filtered = filteredSuggestions

            if filtered.isEmpty {
                HStack {
                    Text("No suggestions for current rep range")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.4))
                    Spacer()
                }
                .padding(.vertical, 8)
            } else {
                let sorted = sortedProgressSuggestions(filtered)

                VStack(spacing: 4) {
                    // Column headers
                    progressColumnHeaders
                        .padding(.bottom, 4)

                    // Option cards
                    ForEach(Array(sorted.enumerated()), id: \.element.id) { _, suggestion in
                        Button {
                            hapticFeedback.impactOccurred()
                            weight = suggestion.weight
                            reps = suggestion.reps
                            triggerLogSetFlash()
                        } label: {
                            ProgressOptionCard(
                                suggestion: suggestion,
                                isSelected: weight == suggestion.weight && reps == suggestion.reps,
                                sortColumn: sortColumn,
                                columnHighlighted: columnHighlighted,
                                weightUnit: userProperties.preferredWeightUnit
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var progressColumnHeaders: some View {
        HStack(spacing: 0) {
            progressColumnButton(title: "WEIGHT", column: .weight)
            progressColumnButton(title: "REPS", column: .reps)
            progressColumnButton(title: "e1RM", column: .est1RM)
            progressColumnButton(title: "GAIN", column: .gain)
        }
        .padding(.horizontal, 12)
    }

    private func progressColumnButton(title: String, column: SortColumn) -> some View {
        Button {
            handleProgressColumnTap(column)
        } label: {
            HStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(columnHighlighted && sortColumn == column ? Color.appAccent : Color.appLabel)
                    .animation(.easeInOut(duration: 0.15), value: columnHighlighted)
                if sortColumn == column || (column == .est1RM && sortColumn == .gain) || (column == .gain && sortColumn == .est1RM) {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.appLabel)
                }
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    private func sortedProgressSuggestions(_ suggestions: [OneRMCalculator.Suggestion]) -> [OneRMCalculator.Suggestion] {
        switch sortColumn {
        case .weight:
            return suggestions.sorted { sortAscending ? $0.weight < $1.weight : $0.weight > $1.weight }
        case .reps:
            return suggestions.sorted { sortAscending ? $0.reps < $1.reps : $0.reps > $1.reps }
        case .est1RM:
            return suggestions.sorted { sortAscending ? $0.projected1RM < $1.projected1RM : $0.projected1RM > $1.projected1RM }
        case .gain:
            return suggestions.sorted { sortAscending ? $0.delta < $1.delta : $0.delta > $1.delta }
        }
    }

    private func handleProgressColumnTap(_ column: SortColumn) {
        hapticFeedback.impactOccurred()

        if (sortColumn == column) ||
           (sortColumn == .est1RM && column == .gain) ||
           (sortColumn == .gain && column == .est1RM) {
            sortAscending.toggle()
        } else {
            sortColumn = column
            sortAscending = true
        }

        columnHighlighted = true
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await MainActor.run {
                columnHighlighted = false
            }
        }
    }

    private func saveWeightDelta() {
        guard let exercise = selectedExercise else { return }
        exercise.weightIncrement = weightDelta
        try? modelContext.save()
        initialWeightDelta = weightDelta
        Task {
            await SyncService.shared.syncExercise(exercise)
        }
    }

    private func saveBarbellWeight() {
        guard let exercise = selectedExercise else { return }
        try? modelContext.save()
        Task {
            await SyncService.shared.syncExercise(exercise)
        }
    }

    private func scheduleRepRangeSync() {
        repRangeDebounceTask?.cancel()
        let min = userProperties.progressMinReps
        let max = userProperties.progressMaxReps
        try? modelContext.save()
        repRangeDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await SyncService.shared.updateProgressRepRange(
                minReps: min, maxReps: max
            )
        }
    }

    // MARK: - Hub helpers

    private func createExercise(name: String, loadType: ExerciseLoadType, movementType: ExerciseMovementType, icon: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let ex = Exercise(name: trimmed, isCustom: true, loadType: loadType, movementType: movementType, icon: icon)
        modelContext.insert(ex)
        AmplitudeService.shared.track(.exerciseCreated(loadType: ex.loadType, movementType: ex.movementType, isCustom: ex.isCustom))
        hubSelectedExerciseId = ex.id
        Task { await SyncService.shared.syncExercise(ex) }
    }

    private func saveExercise(_ exercise: Exercise, name: String, movementType: ExerciseMovementType, icon: String, notes: String?, barbellWeight: Double?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if exercise.isBuiltIn {
            exercise.notes = notes
        } else {
            exercise.name = trimmed
            exercise.icon = icon
            exercise.exerciseMovementType = movementType
            exercise.notes = notes
        }
        exercise.barbellWeight = barbellWeight
        try? modelContext.save()
        Task { await SyncService.shared.syncExercise(exercise) }
    }

    private func deleteExercise(_ exercise: Exercise) {
        guard !exercise.isBuiltIn else { return }
        let exerciseId = exercise.id

        // IDS ARE CAPTURED BEFORE THE LOCAL DELETE, because the local delete here is a HARD one
        // — the rows are gone from the context afterwards and there is nothing left to read an
        // id from. The backend does not cascade (see `processEstimated1RMRetryQueue`), so every
        // child has to be named explicitly or it is orphaned up there forever.
        let setsDescriptor = FetchDescriptor<LiftSet>(
            predicate: #Predicate { $0.exercise?.id == exerciseId }
        )
        let setsToDelete = (try? modelContext.fetch(setsDescriptor)) ?? []
        let setIds = setsToDelete.map(\.id)
        for set in setsToDelete { modelContext.delete(set) }

        let e1rmDescriptor = FetchDescriptor<Estimated1RM>(
            predicate: #Predicate { $0.exercise?.id == exerciseId }
        )
        let estimatesToDelete = (try? modelContext.fetch(e1rmDescriptor)) ?? []
        let e1rmRefs = estimatesToDelete.map { (id: $0.id, setId: $0.setId) }
        for estimate in estimatesToDelete { modelContext.delete(estimate) }

        exercise.deleted = true
        try? modelContext.save()

        // `deleteExercise`, NOT `syncExercise`.
        //
        // This used to push the soft-deleted exercise through the UPSERT endpoint, which does
        // not look at `deleted` at all — the handler builds its UpdateExpression from name,
        // notes, icon, loadType and movementType and never reads the flag. So the delete landed
        // locally, looked like it had worked, and the exercise stayed alive on the backend
        // along with every set logged against it. A reinstall or a second device imported it
        // back with `deleted = false` and the whole history returned.
        //
        // `LegacyCheckInView.deleteExercise` has always called the right one; the live path is
        // what drifted. Only custom exercises can reach here (`isBuiltIn` is guarded above) and
        // production currently holds zero custom exercises, which is the only reason this has
        // never been reported.
        Task {
            for ref in e1rmRefs {
                await SyncService.shared.deleteEstimated1RM(estimated1RMId: ref.id, liftSetId: ref.setId)
            }
            await SyncService.shared.deleteLiftSet(setIds)
            await SyncService.shared.deleteExercise(exerciseId)
        }
    }

    // MARK: - Weight Picker

    private var weightPickerSheet: some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                Text(calculatorExpressionDisplay.isEmpty ? " " : calculatorExpressionDisplay)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white.opacity(calculatorExpressionDisplay.isEmpty ? 0 : 0.6))
                    .frame(height: 24)
                    .frame(maxWidth: .infinity)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)

                Text(calculatorResultDisplay)
                    .font(.system(size: 48, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(height: 56)
                    .frame(maxWidth: .infinity)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)

                Text(userProperties.preferredWeightUnit.label)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(height: 110)
            .padding(.horizontal, 16)
            .background(Color(white: 0.12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)

            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    ForEach(["1", "2", "3"], id: \.self) { number in calcButton(number) }
                    Button { handleCalcBackspace() } label: {
                        Image(systemName: "delete.left")
                            .font(.title2).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 56)
                            .background(Color(white: 0.25))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                HStack(spacing: 10) {
                    ForEach(["4", "5", "6"], id: \.self) { number in calcButton(number) }
                    calcOperatorButton("+")
                }
                HStack(spacing: 10) {
                    ForEach(["7", "8", "9"], id: \.self) { number in calcButton(number) }
                    calcOperatorButton("−")
                }
                HStack(spacing: 10) {
                    calcButton(".")
                    calcButton("0")
                    Button {
                        calculatorTokens = []
                        currentCalcInput = ""
                    } label: {
                        Text("C").font(.title2).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 56)
                            .background(Color(white: 0.25))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    Button { evaluateAndCommit() } label: {
                        Text("=").font(.title2).foregroundStyle(.black)
                            .frame(maxWidth: .infinity).frame(height: 56)
                            .background(Color.appAccent)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .padding(.horizontal)

            Button {
                let result = evaluateCalculator()
                let lbsResult = userProperties.preferredWeightUnit.toLbs(result)
                let loadType = selectedExercise?.exerciseLoadType
                let minWeight = (loadType?.allowsZeroWeight == true) ? 0.0 : 0.01
                if lbsResult >= minWeight && lbsResult <= 1000 {
                    weight = lbsResult
                    weightIsSet = true
                }
                showWeightPicker = false
            } label: {
                Text("Done")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 55)
                    .background(Color.appAccent)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        .padding(.top, 16)
        .onAppear {
            calculatorTokens = []
            let displayWeight = userProperties.preferredWeightUnit.fromLbs(weight).rounded1()
            currentCalcInput = displayWeight.formatted(.number.precision(.fractionLength(0...2)))
            weightInputIsFirstKeypress = true
        }
    }

    private func calcButton(_ value: String) -> some View {
        Button {
            handleCalcInput(value)
        } label: {
            Text(value).font(.title2).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 56)
                .background(Color(white: 0.18))
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func calcOperatorButton(_ op: String) -> some View {
        Button {
            handleCalcOperator(op)
        } label: {
            Text(op).font(.title2).foregroundStyle(.black)
                .frame(maxWidth: .infinity).frame(height: 56)
                .background(Color.appAccent.opacity(0.8))
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private var calculatorExpressionDisplay: String {
        var display = calculatorTokens.joined(separator: " ")
        if !currentCalcInput.isEmpty {
            if !display.isEmpty { display += " " }
            display += currentCalcInput
        }
        return display.isEmpty ? "" : display
    }

    private var calculatorResultDisplay: String {
        let result = evaluateCalculator()
        if result == 0 && calculatorTokens.isEmpty && currentCalcInput.isEmpty { return "---" }
        if result == floor(result) { return String(format: "%.0f", result) }
        return String(format: "%.2f", result).replacingOccurrences(of: "\\.?0+$", with: "", options: .regularExpression)
    }

    private func handleCalcInput(_ digit: String) {
        if weightInputIsFirstKeypress {
            weightInputIsFirstKeypress = false
            if digit == "." {
                currentCalcInput = "0."
            } else {
                currentCalcInput = digit
            }
            return
        }
        if digit == "." {
            if currentCalcInput.isEmpty { currentCalcInput = "0." }
            else if !currentCalcInput.contains(".") { currentCalcInput += "." }
            return
        }
        if currentCalcInput == "0" && digit != "." { currentCalcInput = digit; return }
        if currentCalcInput.contains(".") {
            let parts = currentCalcInput.split(separator: ".")
            if parts.count > 1 && parts[1].count >= 2 { currentCalcInput = digit; return }
        } else {
            if currentCalcInput.count >= 3 { currentCalcInput = digit; return }
        }
        currentCalcInput += digit
    }

    private func handleCalcOperator(_ op: String) {
        if !currentCalcInput.isEmpty {
            calculatorTokens.append(currentCalcInput)
            currentCalcInput = ""
        } else if calculatorTokens.isEmpty {
            calculatorTokens.append(weight.rounded1().formatted(.number.precision(.fractionLength(0...2))))
        }
        if let last = calculatorTokens.last, last == "+" || last == "−" { calculatorTokens.removeLast() }
        calculatorTokens.append(op)
    }

    private func handleCalcBackspace() {
        if !currentCalcInput.isEmpty { currentCalcInput.removeLast() }
        else if !calculatorTokens.isEmpty { calculatorTokens.removeLast() }
    }

    private func evaluateCalculator() -> Double {
        var tokens = calculatorTokens
        if !currentCalcInput.isEmpty { tokens.append(currentCalcInput) }
        if tokens.isEmpty { return 0 }
        var result: Double = 0
        var currentOp: String = "+"
        for token in tokens {
            if token == "+" || token == "−" { currentOp = token }
            else if let value = Double(token) {
                if currentOp == "+" { result += value }
                else if currentOp == "−" { result -= value }
            }
        }
        return max(0, result)
    }

    private func evaluateAndCommit() {
        let result = evaluateCalculator()
        calculatorTokens = []
        currentCalcInput = result > 0 ? result.rounded1().formatted(.number.precision(.fractionLength(0...2))) : ""
    }

    // MARK: - Reps Picker

    private var repsPickerSheet: some View {
        VStack(spacing: 20) {
            Spacer().frame(height: 20)
            VStack(spacing: 4) {
                Text(repsInput.isEmpty || repsInput == "---" ? "---" : repsInput)
                    .font(.system(size: 48, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(height: 60)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text("reps")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color(white: 0.12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)

            VStack(spacing: 12) {
                ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]], id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(row, id: \.self) { number in
                            Button { handleRepsInput(number) } label: {
                                Text(number).font(.title2).foregroundStyle(.white)
                                    .frame(maxWidth: .infinity).frame(height: 60)
                                    .background(Color(white: 0.18))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                }
                HStack(spacing: 12) {
                    Color.clear.frame(maxWidth: .infinity).frame(height: 60)
                    Button { handleRepsInput("0") } label: {
                        Text("0").font(.title2).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 60)
                            .background(Color(white: 0.18))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    Button {
                        if !repsInput.isEmpty && repsInput != "---" {
                            repsInput.removeLast()
                            if repsInput.isEmpty { repsInput = "---" }
                        }
                    } label: {
                        Image(systemName: "delete.left").font(.title2).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 60)
                            .background(Color(white: 0.18))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .padding(.horizontal)

            HStack(spacing: 12) {
                Button {
                    repsInput = "---"
                } label: {
                    Text("Clear").font(.title3.weight(.semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 55)
                        .background(Color(white: 0.25))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                Button {
                    if repsInput != "---", let value = Int(repsInput), value > 0, value <= 99 {
                        reps = value
                        repsIsSet = true
                    }
                    showRepsPicker = false
                } label: {
                    Text("Done").font(.title3.weight(.semibold)).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).frame(height: 55)
                        .background(Color.appAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        .background(
            LinearGradient(colors: [Color(white: 0.18), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
        )
        .onAppear {
            repsInput = "\(reps)"
            repsInputIsFirstKeypress = true
        }
    }

    private func handleRepsInput(_ digit: String) {
        if repsInputIsFirstKeypress {
            repsInputIsFirstKeypress = false
            if digit != "0" { repsInput = digit }
            return
        }
        if repsInput == "---" {
            if digit != "0" { repsInput = digit }
            return
        }
        if repsInput == "0" { repsInput = digit; return }
        if repsInput.count >= 2 { repsInput = digit; return }
        let testInput = repsInput + digit
        if let value = Int(testInput), value <= 99 { repsInput += digit }
    }

    // MARK: - Effort Shortcuts

    // Returns the most recent LiftSet (from the in-memory 3-month window) whose
    // current percent of e1RM falls inside `bounds`. Used to prefer a real past
    // set over a computed fresh suggestion when pre-filling Easy/Mod/Hard.
    private func mostRecentSet(inBounds bounds: ClosedRange<Double>, currentE1RM: Double) -> (weight: Double, reps: Int)? {
        guard currentE1RM > 0 else { return nil }
        // setsForExercise is fetched newest-first via the descriptor's SortDescriptor.
        for set in setsForExercise where !set.deleted {
            let estimated = OneRMCalculator.estimate1RM(weight: set.weight, reps: set.reps)
            let percent = estimated / currentE1RM * 100.0
            if bounds.contains(percent) {
                // Most recent set at this effort band. If it's high-rep (>12), skip the historical
                // override and let the caller use the calculated recommendation instead.
                if set.reps > UserProperties.repRangeMax { return nil }
                return (set.weight, set.reps)
            }
        }
        return nil
    }

    private var effortShortcuts: (easy: (weight: Double, reps: Int), moderate: (weight: Double, reps: Int), hard: (weight: Double, reps: Int))? {
        let e1rm = current1RM
        guard e1rm > 0, let ex = selectedExercise else { return nil }
        let loadType = ex.exerciseLoadType
        let barWt = ex.effectiveBarbellWeight
        let macroWeights = OneRMCalculator.efficientPlateWeights(loadType: loadType, barWeight: barWt)

        struct TierConfig {
            let targets: [Double]
            let bounds: ClosedRange<Double>
            let repRange: ClosedRange<Int>
        }

        let tiers: [TierConfig] = [
            TierConfig(targets: [0.55, 0.60, 0.65], bounds: 0...70, repRange: 8...12),
            TierConfig(targets: [0.73, 0.76, 0.79], bounds: 70...82, repRange: 6...10),
            TierConfig(targets: [0.84, 0.87, 0.90], bounds: 82...92, repRange: 3...6),
        ]

        var picks: [(weight: Double, reps: Int)] = []

        for tier in tiers {
            // 1. Prefer the most recent set whose current percent still classifies
            //    in this effort bucket — usually the user's last matching set.
            if let recent = mostRecentSet(inBounds: tier.bounds, currentE1RM: e1rm) {
                picks.append(recent)
                continue
            }

            // 2. Fallback: synthesize a fresh suggestion using the existing logic.
            var results = OneRMCalculator.effortSuggestions(
                current1RM: e1rm,
                targetPercent1RMs: tier.targets,
                loadType: loadType,
                repRange: tier.repRange,
                barWeight: barWt
            )
            results = results.filter { tier.bounds.contains($0.percent1RM) }

            // Sort by weight ascending, then promote macro-plate-friendly weights
            results.sort { $0.weight < $1.weight }
            let final = results.filter { macroWeights.contains($0.weight) } + results.filter { !macroWeights.contains($0.weight) }

            guard let first = final.first else { return nil }
            picks.append((first.weight, first.reps))
        }

        guard picks.count == 3 else { return nil }
        return (easy: picks[0], moderate: picks[1], hard: picks[2])
    }

    // Standalone Near Max shortcut. Kept separate from `effortShortcuts` so the
    // existing Easy/Moderate/Hard tuple shape is untouched, and so that Near Max
    // failing (e.g. no recent sets and no synthesizable suggestion) doesn't
    // nil-out the other shortcuts. Used only by the Sets widget tile-tap when
    // a plan's effortSequence includes "redline" — there's no Jump-to button
    // for Near Max in the log bar.
    private var nearMaxShortcut: (weight: Double, reps: Int)? {
        let e1rm = current1RM
        guard e1rm > 0, let ex = selectedExercise else { return nil }

        // 1. Prefer the most recent set whose current percent still classifies as Near Max.
        if let recent = mostRecentSet(inBounds: 92...100, currentE1RM: e1rm) {
            return recent
        }

        // 2. Fallback: synthesize a Near Max suggestion (heavy singles-to-triples).
        let loadType = ex.exerciseLoadType
        let barWt = ex.effectiveBarbellWeight
        let macroWeights = OneRMCalculator.efficientPlateWeights(loadType: loadType, barWeight: barWt)

        var results = OneRMCalculator.effortSuggestions(
            current1RM: e1rm,
            targetPercent1RMs: [0.93, 0.95, 0.97],
            loadType: loadType,
            repRange: 1...3,
            barWeight: barWt
        )
        results = results.filter { (92.0...100.0).contains($0.percent1RM) }
        results.sort { $0.weight < $1.weight }
        let final = results.filter { macroWeights.contains($0.weight) } + results.filter { !macroWeights.contains($0.weight) }

        guard let first = final.first else { return nil }
        return (first.weight, first.reps)
    }

    // Applies a preset (weight, reps) pick to the log bar with the same haptic,
    // flash, and tile-press animation as the inline tile-tap code used previously.
    /// Normalizes an effort to the snake_case token used in analytics, so a
    /// suggestion load and a logged-set copy report comparable values. Routing the
    /// key through `SetPlan.effortLabel` first is what keeps the legacy "redline"
    /// key out of the event stream: it reports as "near_max", matching the effort
    /// property on `baselineSetLogged`.
    private func effortToken(forKey key: String) -> String {
        effortToken(label: SetPlan.effortLabel(for: key))
    }

    private func effortToken(label: String) -> String {
        label.lowercased().replacingOccurrences(of: " ", with: "_")
    }

    private func applyPreset(_ pick: (weight: Double, reps: Int), atIndex index: Int, effort: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        AmplitudeService.shared.track(
            .setPresetLoaded(effort: effortToken(forKey: effort), source: "suggestion")
        )
        weight = pick.weight
        reps = pick.reps
        triggerLogSetFlash()
        tappedTileIndex = index
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if tappedTileIndex == index {
                tappedTileIndex = nil
            }
        }
    }

    // Shows the preset-unavailable informational alert. Distinguishes "no e1RM
    // baseline yet" (user hasn't logged a set for this exercise) from "synthesis
    // failed for this effort despite having a baseline" — the latter usually
    // means the user's available plates can't hit a clean weight in the bucket.
    private func showPresetUnavailableHint(forEffort effort: String) {
        // Tapping a set cell always confirms itself with haptics, even when no
        // preset could be synthesized. `applyPreset` fires its own on the success
        // path, so this is the only branch that would otherwise feel dead.
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if current1RM > 0 {
            presetHintTitle = "Preset Unavailable"
            presetHintMessage = "We couldn't generate a \(effort) preset for this exercise. Try entering the weight and reps manually for this set."
        } else {
            presetHintTitle = "No Baseline Yet"
            presetHintMessage = "Log a set for this exercise first. Once you have a baseline e1RM, the app can fill in matching weights for each effort level."
        }
        showPresetHintAlert = true
    }

    // MARK: - Phase 3: Recommendation Cards

    @ViewBuilder
    private var quickPickCards: some View {
        let e1rm = current1RM
        if e1rm > 0, let ex = selectedExercise {
            let increment = ex.effectiveWeightIncrement
            let suggestions = OneRMCalculator.minimizedSuggestions(current1RM: e1rm, increment: increment)
            let minReps = userProperties.progressMinReps
            let maxReps = userProperties.progressMaxReps
            let filtered = suggestions.filter { $0.reps >= minReps && $0.reps <= maxReps }

            if filtered.count >= 2 {
                let sorted = filtered.sorted(by: { $0.delta < $1.delta })
                let conservative = sorted.first!
                let stretch = sorted.last!
                let midIndex = sorted.count / 2
                let advancement = sorted[midIndex]

                let cards: [(label: String, subtitle: String, suggestion: OneRMCalculator.Suggestion, color: Color)] = {
                    var result: [(label: String, subtitle: String, suggestion: OneRMCalculator.Suggestion, color: Color)] = [
                        ("Conservative Win", "Solid volume, guaranteed gain", conservative, .setEasy),
                        ("Advancement", "Push into new territory", advancement, .setModerate),
                        ("Stretch Attempt", "Go for a major PR", stretch, .appAccent),
                    ]

                    // Tier Breaker card: only for core exercises with tier thresholds, not at Legend
                    if StrengthTierData.thresholds[ex.name] != nil {
                        let currentTier = StrengthTierData.tierForExercise(
                            name: ex.name, e1rm: e1rm, bodyweight: bodyweight, sex: sex
                        )
                        if let nextTierE1RM = StrengthTierData.nextTierMinimum(
                            name: ex.name, currentTier: currentTier, bodyweight: bodyweight, sex: sex
                        ),
                           nextTierE1RM - e1rm <= 20,
                           let nextTier = StrengthTier(rawValue: currentTier.rawValue + 1),
                           let tierBreaker = OneRMCalculator.tierBreakerSuggestion(
                               current1RM: e1rm, targetE1RM: nextTierE1RM, increment: increment
                           )
                        {
                            result.append(("Tier Breaker", "Reach \(nextTier.title)", tierBreaker, nextTier.color))
                        }
                    }

                    return result
                }()

                Divider()
                    .background(.white.opacity(0.1))
                    .padding(.vertical, 10)

                Text("Quick Picks")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 6)

                VStack(spacing: 6) {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                    Button {
                        hapticFeedback.impactOccurred()
                        weight = card.suggestion.weight
                        reps = card.suggestion.reps
                        triggerLogSetFlash()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(card.label)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(card.color)

                                Text("\(userProperties.preferredWeightUnit.formatWeightTrimmed(card.suggestion.weight)) × \(card.suggestion.reps)")
                                    .font(.system(size: 18, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 3) {
                                Text("e1RM +\(userProperties.preferredWeightUnit.formatWeight2dp(card.suggestion.delta)) \(userProperties.preferredWeightUnit.label)")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(card.color)

                                Text(card.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.4))
                            }
                        }
                        .padding(12)
                        .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(card.color.opacity(0.2), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                }
            }
        }
    }

    // MARK: - Phase 3: Log Set Controls

    private var floatingLogBar: some View {
        // +/- always steps by the unit's smallest plate pair (2.5 lbs / 1.25 kg)
        // and snaps off-multiple values (e.g. 47.3 lbs) to the nearest multiple
        // in the direction of the button rather than naively adding the step.
        let unit = userProperties.preferredWeightUnit
        let projected = OneRMCalculator.estimate1RM(weight: weight, reps: reps)
        return VStack(spacing: 6) {
            // Top row: intensity label (when inputs are set) + Jump-to shortcuts.
            // The left half is kept in the layout always so the Jump-to shortcuts
            // stay anchored in the same physical location regardless of whether
            // the intensity label is visible.
            if current1RM > 0 {
                let showIntensity = weightIsSet && repsIsSet
                let percent = projected / current1RM
                let isProgress = (projected - current1RM) > 0.0001
                let bucket = TrendsCalculator.IntensityBucket.from(percent1RM: percent)
                let bucketColor: Color = {
                    if isProgress { return .appAccent }
                    switch bucket {
                    case .easy: return .setEasy
                    case .moderate: return .setModerate
                    case .hard: return .setHard
                    case .nearMax: return .setNearMax
                    case .pr: return .appAccent
                    }
                }()
                let bucketLabel = isProgress ? "Progress" : bucket.rawValue

                HStack(spacing: 0) {
                    // Left half: intensity info — invisible (but layout-preserving)
                    // when inputs are still in their empty/placeholder state.
                    HStack(spacing: 6) {
                        Circle()
                            .fill(bucketColor)
                            .frame(width: 6, height: 6)
                        Text(bucketLabel)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(bucketColor)
                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.3))
                        if isProgress {
                            // Drop "e1RM" label to make room for the gain readout —
                            // the most informative number for a Progress set.
                            // Keep full precision normally, but shorten both percent
                            // and gain to tenths place when the gain reaches 100+
                            // to keep the row from wrapping.
                            let gain = userProperties.preferredWeightUnit.fromLbs(projected - current1RM)
                            let useShort = gain >= 100.0
                            let percentStr = useShort
                                ? String(format: "%.1f", percent * 100)
                                : String(format: "%.2f", percent * 100)
                            let gainStr = useShort
                                ? String(format: "+%.1f", gain)
                                : String(format: "+%.2f", gain)
                            Text("\(percentStr)%")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.5))
                            Text("·")
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.3))
                            Text(gainStr)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.appAccent)
                        } else {
                            Text("\(String(format: "%.2f", percent * 100))% e1RM")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(showIntensity ? 1 : 0)

                    Text("|")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.2))
                        .opacity(showIntensity ? 1 : 0)

                    // Right half: effort shortcuts, centered
                    if let shortcuts = effortShortcuts {
                        HStack(spacing: 10) {
                            Text("Jump to →")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.35))
                            Button {
                                weight = shortcuts.easy.weight
                                reps = shortcuts.easy.reps
                                triggerLogSetFlash()
                            } label: {
                                Text("Easy")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color.setEasy)
                            }
                            .buttonStyle(.plain)
                            Button {
                                weight = shortcuts.moderate.weight
                                reps = shortcuts.moderate.reps
                                triggerLogSetFlash()
                            } label: {
                                Text("Mod")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color.setModerate)
                            }
                            .buttonStyle(.plain)
                            Button {
                                weight = shortcuts.hard.weight
                                reps = shortcuts.hard.reps
                                triggerLogSetFlash()
                            } label: {
                                Text("Hard")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color.setHard)
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 4)
            }

            HStack(spacing: 6) {
                // Weight with increment/decrement
                HStack(spacing: 4) {
                    Button {
                        weightIsSet = true
                        weight = unit.toLbs(unit.snappedDown(unit.fromLbs(weight)))
                        hapticFeedback.impactOccurred()
                    } label: {
                        Image(systemName: "minus.circle.fill")
                              .font(.system(size: 18))
                            .foregroundStyle(Color.appAccent)
                    }

                    Button {
                        showWeightPicker = true
                    } label: {
                        VStack(spacing: 0) {
                            if weightIsSet {
                                let displayW = userProperties.preferredWeightUnit.fromLbs(weight)
                                let formatted: String = {
                                    if displayW == floor(displayW) { return "\(Int(displayW))" }
                                    let oneDP = String(format: "%.1f", displayW)
                                    let twoDP = String(format: "%.2f", displayW)
                                    // Use 2dp only if meaningful (e.g., 45.25 not 45.20)
                                    if abs(displayW - Double(oneDP)!) > 0.01 && !twoDP.hasSuffix("0") {
                                        return twoDP
                                    }
                                    return oneDP
                                }()
                                let needsSmaller = formatted.count > 5
                                Text(formatted)
                                    .font(.system(size: needsSmaller ? 13 : 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            } else {
                                ViewfinderPulse(size: 16)
                            }
                            Text(userProperties.preferredWeightUnit.label)
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        .frame(width: 56)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)

                    Button {
                        weightIsSet = true
                        weight = unit.toLbs(unit.snappedUp(unit.fromLbs(weight)))
                        hapticFeedback.impactOccurred()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.appAccent)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .background(Color(white: 0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(weightHighlight ? Color.appAccent : Color.yellow, lineWidth: 1.5)
                        .opacity(logSetFlashActive || weightHighlight ? 1 : 0)
                )

                // Reps
                HStack(spacing: 4) {
                    Button {
                        repsIsSet = true
                        reps = max(1, reps - 1)
                        hapticFeedback.impactOccurred()
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.appAccent)
                    }

                    Button {
                        showRepsPicker = true
                    } label: {
                        VStack(spacing: 0) {
                            if repsIsSet {
                                Text("\(reps)")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            } else {
                                ViewfinderPulse(size: 16)
                            }
                            Text("reps")
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        .frame(width: 36)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)

                    Button {
                        repsIsSet = true
                        reps = min(99, reps + 1)
                        hapticFeedback.impactOccurred()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.appAccent)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .background(Color(white: 0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(repsHighlight ? Color.appAccent : Color.yellow, lineWidth: 1.5)
                        .opacity(logSetFlashActive || repsHighlight ? 1 : 0)
                )

                // Log Set button
                Button {
                    if !weightIsSet || !repsIsSet {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        triggerFieldHighlights()
                    } else {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        logSet()
                    }
                } label: {
                    Text("Log Set")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.appAccent.opacity(weightIsSet && repsIsSet ? 1 : 0.4))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(
            Color(white: 0.10)
                .ignoresSafeArea(.container, edges: .bottom)
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.1))
                .frame(height: 1)
        }
    }

    // MARK: - Phase 4: Accessory Section

    @ViewBuilder
    private var accessorySection: some View {
        VStack(spacing: 10) {
            // Accessory toggle
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showAccessories.toggle()
                }
            } label: {
                HStack {
                    Text("ACCESSORIES")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.4))
                        .tracking(1)
                    Spacer()
                    Image(systemName: showAccessories ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .padding(12)
                .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            if showAccessories {
                let accessoryList = nonGroupExercises

                if accessoryList.isEmpty {
                    Text("No accessories configured")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.3))
                        .padding(.vertical, 8)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(accessoryList) { exercise in
                                let isSelected = isAccessoryMode && selectedAccessoryId == exercise.id

                                Button {
                                    hapticFeedback.impactOccurred()
                                    if isSelected {
                                        // Deselect → back to fundamental mode
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            isAccessoryMode = false
                                            selectedAccessoryId = nil
                                        }
                                        loadDataForSelectedLift()
                                    } else {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            isAccessoryMode = true
                                            selectedAccessoryId = exercise.id
                                        }
                                        loadDataForExercise(exercise.id)
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(exercise.icon)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(width: 18, height: 18)
                                            .foregroundStyle(isSelected ? .white : .white.opacity(0.6))

                                        Text(exercise.name)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(isSelected ? .white : .white.opacity(0.6))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(isSelected ? Color.white.opacity(0.15) : Color(white: 0.15))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .strokeBorder(isSelected ? Color.white.opacity(0.3) : .clear, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 4)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
    }

    // MARK: - Overlays

    // MARK: - Sync In Progress Overlay

    private var syncInProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.85)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                // X dismiss button
                HStack {
                    Spacer()
                    Button {
                        showSyncDismissConfirmation = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(.white.opacity(0.3))
                            .padding(10)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                // Animated icon
                ZStack {
                    Circle()
                        .stroke(Color.appAccent.opacity(syncPulsePhase ? 0.3 : 0.1), lineWidth: 2)
                        .frame(width: 80, height: 80)

                    Circle()
                        .stroke(Color.appAccent.opacity(syncPulsePhase ? 0.15 : 0.05), lineWidth: 1)
                        .frame(width: 100, height: 100)

                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 28))
                        .foregroundStyle(Color.appAccent)
                        .rotationEffect(.degrees(syncPulsePhase ? 360 : 0))
                }
                .frame(width: 100, height: 100)
                .drawingGroup()
                .onAppear {
                    withAnimation(.linear(duration: 3.0).repeatForever(autoreverses: false)) {
                        syncPulsePhase = true
                    }
                }

                Text("Syncing Your Data")
                    .font(.bebasNeue(size: 24))
                    .foregroundStyle(.white)

                Text(syncService.liftSetSyncProgress ?? "Preparing…")
                    .font(.inter(size: 13))
                    .foregroundStyle(.white.opacity(0.5))
                    .animation(.easeInOut(duration: 0.2), value: syncService.liftSetSyncProgress)

                Text("Hang tight — we're pulling in your training history.")
                    .font(.inter(size: 13))
                    .foregroundStyle(.white.opacity(0.4))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)

                Spacer()
            }
            .padding(.top, 10)
        }
    }

    private var submitOverlay: some View {
        ZStack {
            Color.black.opacity(0.15)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.18)) {
                        showSubmitOverlay = false
                    }
                }

            VStack(spacing: 10) {
                if overlayDidIncrease {
                    Image("LiftTheBullIcon")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 60, height: 60)
                        .foregroundStyle(Color.appLogoColor)

                    VStack(spacing: 4) {
                        Text("Increased 1RM by")
                            .font(.subheadline)
                            .foregroundStyle(.white)
                        Text("+\(userProperties.preferredWeightUnit.formatWeight2dp(overlayDelta)) \(userProperties.preferredWeightUnit.label)")
                            .font(.title.weight(.semibold))
                            .foregroundStyle(Color.appLogoColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(overlayIntensityColor.opacity(0.3))
                        .frame(width: 48, height: 48)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(overlayIntensityColor, lineWidth: 2)
                        )

                    VStack(spacing: 2) {
                        Text(overlayIntensityLabel)
                            .font(.bebasNeue(size: 32))
                            .foregroundStyle(.white)
                        Text("Set Logged")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
            .frame(width: 180, height: 180)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color.appLogoColor.opacity(0.5), lineWidth: 1.5)
            )
        }
    }

    private var milestoneOverlay: some View {
        ZStack {
            Color.black.opacity(0.15)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                Text("Milestone Achieved")
                    .font(.bebasNeue(size: 24))
                    .foregroundStyle(overlayMilestoneTier.color)

                ZStack {
                    Circle()
                        .fill(overlayMilestoneTier.color.opacity(0.2))
                        .frame(width: 72, height: 72)
                    Circle()
                        .stroke(overlayMilestoneTier.color.opacity(0.7), lineWidth: 3)
                        .frame(width: 72, height: 72)
                    if overlayMilestoneTier == .legend {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(overlayMilestoneTier.color)
                    } else {
                        Image(overlayMilestoneExerciseIcon)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 40, height: 40)
                            .foregroundStyle(overlayMilestoneTier.color)
                    }
                }

                Text(overlayMilestoneExerciseName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))

                Text(overlayMilestoneTargetLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))

                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        showSubmitOverlay = false
                    }
                    selectedTab = .strength
                } label: {
                    Text("See Milestones")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .background(overlayMilestoneTier.color, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .padding(.bottom, 4)
            }
            .padding(16)
            .frame(width: 220)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(overlayMilestoneTier.color.opacity(0.5), lineWidth: 1.5)
            )
        }
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.18)) {
                showSubmitOverlay = false
            }
        }
    }

    /// The first post-unlock progress set on a fundamental lift. Manually dismissed, like
    /// `milestoneOverlay` and unlike the 2s `submitOverlay`: it is read, not glanced at.
    ///
    /// It goes nowhere. This is a special state of the ordinary e1RM dialog, not a tier
    /// screen, so the button acknowledges and closes rather than navigating. Dismissing
    /// clears `showSubmitOverlay`, so the App Store review request hanging off that change
    /// (see the `onChange` handler above) still fires behind it.
    private var firstProgressOverlay: some View {
        FirstProgressCelebrationCard(
            exerciseName: overlayFirstProgressName,
            exerciseIcon: overlayFirstProgressIcon,
            deltaText: "+\(userProperties.preferredWeightUnit.formatWeight2dp(overlayDelta)) "
                + userProperties.preferredWeightUnit.label,
            onDismiss: {
                withAnimation(.easeOut(duration: 0.18)) { showSubmitOverlay = false }
            }
        )
    }

    private func deleteSet(_ set: LiftSet) {
        let setId = set.id
        let exercise = set.exercise

        set.deleted = true

        // Find and soft-delete the associated Estimated1RM via manual fetch
        var estimated1RMId: UUID? = nil
        let e1rmDescriptor = FetchDescriptor<Estimated1RM>(
            predicate: #Predicate { !$0.deleted && $0.setId == setId }
        )
        if let associated1RM = try? modelContext.fetch(e1rmDescriptor).first {
            associated1RM.deleted = true
            estimated1RMId = associated1RM.id
        }

        // Recompute exercise.currentE1RMLocalCache from remaining records
        if let ex = exercise {
            let exerciseId = ex.id
            let remainingDescriptor = FetchDescriptor<Estimated1RM>(
                predicate: #Predicate { !$0.deleted && $0.exercise?.id == exerciseId },
                sortBy: [SortDescriptor(\.value, order: .reverse)]
            )
            if let maxRecord = try? modelContext.fetch(remainingDescriptor).first {
                ex.currentE1RMLocalCache = maxRecord.value
                ex.currentE1RMDateLocalCache = maxRecord.createdAt
                latestE1RMs[exerciseId] = maxRecord.value
            } else {
                ex.currentE1RMLocalCache = nil
                ex.currentE1RMDateLocalCache = nil
                latestE1RMs.removeValue(forKey: exerciseId)
            }
        }

        // Immediately remove from in-memory arrays
        setsForExercise.removeAll { $0.id == setId }
        estimated1RMsForExercise.removeAll { $0.setId == setId || $0.id == estimated1RMId }

        try? modelContext.save()

        Task {
            await SyncService.shared.deleteLiftSet(setId)
            if let e1rmId = estimated1RMId {
                await SyncService.shared.deleteEstimated1RM(estimated1RMId: e1rmId, liftSetId: setId)
            }
        }
    }

    // MARK: - Actions

    private func loadDataForSelectedLift() {
        guard let exercise = selectedExercise else { return }
        loadDataForExercise(exercise.id)
    }

    private func loadDataForExercise(_ exerciseId: UUID, preserveInputs: Bool = false) {
        let cutoff = Calendar.current.date(byAdding: .month, value: Self.e1rmQueryMonths, to: Date())!
        let setDescriptor = FetchDescriptor<LiftSet>(
            predicate: #Predicate { !$0.deleted && $0.exercise?.id == exerciseId && $0.createdAt >= cutoff },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        setsForExercise = (try? modelContext.fetch(setDescriptor)) ?? []

        let e1rmDescriptor = FetchDescriptor<Estimated1RM>(
            predicate: #Predicate { !$0.deleted && $0.exercise?.id == exerciseId && $0.createdAt >= cutoff },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        estimated1RMsForExercise = (try? modelContext.fetch(e1rmDescriptor)) ?? []

        // Set initial values based on load type (used when user first taps +/-)
        // Skip reset when preserving inputs after logging a set
        if !preserveInputs {
            if let ex = selectedExercise {
                if ex.exerciseLoadType == .bodyweightPlusSingleLoad {
                    weight = 0
                    reps = 5
                } else if current1RM > 0 {
                    let loadType = ex.exerciseLoadType
                    let repRange = EffortMode.easy.repRange(from: userProperties)
                    let targets = EffortMode.easy.targetPercent1RMs ?? [0.55, 0.60, 0.65]
                    let bounds = EffortMode.easy.percent1RMBounds ?? (0...70)
                    var results = OneRMCalculator.effortSuggestions(
                        current1RM: current1RM,
                        targetPercent1RMs: targets,
                        loadType: loadType,
                        repRange: repRange,
                        barWeight: ex.effectiveBarbellWeight
                    )
                    results = results.filter { bounds.contains($0.percent1RM) }
                    if let first = results.first {
                        weight = first.weight
                        reps = first.reps
                    } else {
                        weight = 92.5
                        reps = 5
                    }
                } else {
                    weight = 92.5
                    reps = 5
                }
                // Snap to a whole number in the user's displayed unit so the
                // weight field doesn't open on a fractional value (e.g., 0.56 kg
                // from a tiny lbs-rounded suggestion).
                let unit = userProperties.preferredWeightUnit
                weight = unit.toLbs(unit.fromLbs(weight).rounded())
            }
            weightIsSet = false
            repsIsSet = false
        }

        // Initialize weightDelta from exercise
        if let ex = selectedExercise {
            let persisted = ex.effectiveWeightIncrement
            if availableWeightDeltas.contains(where: { abs($0 - persisted) < 0.01 }) {
                weightDelta = persisted
            } else {
                weightDelta = availableWeightDeltas.min(by: { abs($0 - persisted) < abs($1 - persisted) }) ?? 5.0
            }
            initialWeightDelta = weightDelta
        }
    }

    // MARK: - SESSION CELEBRATION

    /// Raise the celebration card if one is pending. Returns whether it did.
    ///
    /// Called on the false-edge of whichever overlay `logSet()` raised, and directly when it
    /// raised none. Consuming the store's pending flags here — rather than reading them at
    /// render time — is what keeps the card behind the overlays instead of on top of them.
    @discardableResult
    private func consumeSessionCelebration() -> Bool {
        // A session that ended in the meantime has nothing to celebrate. Cheaper to check
        // here than to reason about every path that could tear one down mid-animation.
        guard sessionStore.isActive else {
            sessionStore.pendingLiftCelebration = nil
            sessionStore.pendingSessionCelebration = false
            return false
        }

        if sessionStore.pendingSessionCelebration {
            sessionStore.pendingSessionCelebration = false
            sessionStore.pendingLiftCelebration = nil
            AmplitudeService.shared.track(.sessionCelebrationShown(kind: "session"))
            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                sessionCelebration = SessionCelebrationState(kind: .session, items: sessionStore.items)
            }
            return true
        }

        guard let exerciseId = sessionStore.pendingLiftCelebration else { return false }
        sessionStore.pendingLiftCelebration = nil

        // Both halves must resolve. `nextIncomplete` is nil once everything is done, which
        // is the session case and already handled above — reaching here without one means
        // the session changed underneath us, and a card with nowhere to send you is worse
        // than no card.
        guard let completed = sessionStore.item(for: exerciseId),
              let next = sessionStore.nextIncomplete else { return false }

        AmplitudeService.shared.track(.sessionCelebrationShown(kind: "lift"))
        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
            sessionCelebration = SessionCelebrationState(
                kind: .lift(completed: completed, next: next),
                items: sessionStore.items
            )
        }
        return true
    }

    private func dismissSessionCelebration(kind: String) {
        AmplitudeService.shared.track(.sessionCelebrationDismissed(kind: kind))
        withAnimation(.easeOut(duration: 0.2)) { sessionCelebration = nil }
    }

    private func actOnSessionCelebration(_ kind: SessionCelebrationCard.Kind) {
        withAnimation(.easeOut(duration: 0.2)) { sessionCelebration = nil }

        switch kind {
        case let .lift(_, next):
            AmplitudeService.shared.track(.sessionCelebrationCTATapped(kind: "lift"))
            mediumHaptic.impactOccurred()
            sessionStore.pendingSelection = next.exerciseId
            consumeSessionSelection()

        case let .status(next):
            AmplitudeService.shared.track(.sessionCelebrationCTATapped(kind: "status"))
            mediumHaptic.impactOccurred()
            sessionStore.pendingSelection = next.exerciseId
            consumeSessionSelection()

        case .session:
            AmplitudeService.shared.track(.sessionCelebrationCTATapped(kind: "session"))
            mediumHaptic.impactOccurred()
            // Same teardown the Session tab's End Session performs, rather than a second
            // path that could drift from it. The receipt is waiting when the tab appears.
            sessionStore.finish()
            selectedTab = .session
        }
    }

    // MARK: - NEXT-SET NUDGE

    /// Scroll the newly-highlighted set back into view, but only if it is actually hidden.
    ///
    /// The condition is the whole point. Logging a set advances the highlight to the row
    /// below, and on a long plan that row can already be under the floating log bar — so
    /// the app silently moves your attention somewhere you cannot see. But scrolling every
    /// time would yank the view on the majority of logs where the row was perfectly
    /// visible, which is worse than the problem.
    private func nudgeNextSetIntoViewIfHidden() {
        guard let rowBottom = nextSetRowMaxY,
              let barTop = logBarMinY,
              scrollViewport.height > 0,
              let proxy = scrollProxy else { return }

        // The last y the user can actually see: above the log bar, with clearance.
        let visibleBottom = barTop - Self.nextSetNudgeMargin
        guard rowBottom > visibleBottom else { return }

        // `scrollTo(anchor:)` aligns a fraction of the ROW with the same fraction of the
        // viewport, and the viewport runs to the bottom of the screen — behind the bar.
        // Anchoring `.bottom` would therefore park the row under the very thing hiding it.
        // Converting the visible bottom into a viewport fraction targets the usable area
        // instead.
        let fraction = (visibleBottom - scrollViewport.minY) / scrollViewport.height
        let anchorY = min(max(fraction, 0), 1)

        withAnimation(.easeOut(duration: 0.28)) {
            proxy.scrollTo(Self.nextSetRowId, anchor: UnitPoint(x: 0.5, y: anchorY))
        }
    }

    private func logSet() {
        guard let ex = selectedExercise else { return }
        // Snapshot BEFORE any mutation: the unlock flag is flipped mid-function on the
        // unlocking set, and this gates the post-start milestone/tier-achievement events.
        let startingTierWasUnlocked = userPropertiesItems.first?.hasMetStrengthTierConditions ?? false
        if !isViewingToday { viewingDate = actualToday }

        let isFirstWeightedSet = !allEstimated1RM.contains(where: { $0.exercise?.id == ex.id }) && ex.currentE1RMLocalCache == nil && weight > 0

        let before = current1RM
        let set = LiftSet(exercise: ex, reps: reps, weight: weight)
        if isFirstWeightedSet {
            set.isBaselineSet = true
        }
        modelContext.insert(set)

        // NEXT-SET NUDGE: arm the check. The highlight moves to the row below as a result
        // of this insert, and that row reports its new position once layout settles — the
        // flag is what tells that measurement it was caused by a log rather than by the
        // user scrolling.
        pendingNextSetNudge = true

        // PROGRAM SESSION (prototype): record what the set ACTUALLY was, so the session
        // tiles fill in the effort that happened rather than the one the plan asked for.
        // Done here because `before` — the e1RM prior to this set — is only in hand at
        // log time; the count-based sync cannot reconstruct it after the fact.
        // Baseline sets are excluded. A baseline is a calibration measurement taken to
        // establish an e1RM, not training against the plan — crediting it would fill a tile
        // the user has not actually worked for, and it classifies as `progress` almost by
        // construction (there is no prior e1RM to beat), so it would fill the tile in the
        // most flattering colour available. Matches the backend, which already discounts
        // baselines in `today_coverage`.
        if sessionStore.isActive, sessionStore.item(for: ex.id) != nil, !set.isBaselineSet {
            let key = loggedEffortKey(weight: set.weight, reps: set.reps, priorE1RM: before)
            sessionStore.recordEffort(key, forExerciseId: ex.id)
        }

        let newEstimate = OneRMCalculator.estimate1RM(weight: set.weight, reps: set.reps)
        let after = max(before, newEstimate)
        let d = after - before
        let increased = d > 0.0001

        // Milestone detection
        var isMilestone = false
        var isFirstTierLog = false
        var milestoneTier: StrengthTier = .novice
        var milestoneIcon: String = ""
        var milestoneName: String = ""
        var milestoneTargetLabel: String = ""

        if increased,
           let fundamental = TrendsCalculator.fundamentalExercises.first(where: { $0.id == ex.id }) {
            let oldTier = StrengthTierData.tierForExercise(name: fundamental.name, e1rm: before, bodyweight: bodyweight, sex: sex)
            let newTier = StrengthTierData.tierForExercise(name: fundamental.name, e1rm: after, bodyweight: bodyweight, sex: sex)
            if newTier > oldTier {
                isMilestone = true
                isFirstTierLog = oldTier == .none
                milestoneTier = newTier
                milestoneIcon = fundamental.icon
                milestoneName = fundamental.name
                if let threshold = StrengthTierData.thresholds[fundamental.name]?[sex]?[newTier] {
                    if newTier == .novice {
                        milestoneTargetLabel = "1 Set Logged"
                    } else if threshold.isAbsolute {
                        milestoneTargetLabel = "\(userProperties.preferredWeightUnit.formatWeightRounded(threshold.min)) \(userProperties.preferredWeightUnit.label)"
                    } else {
                        let m = threshold.min
                        milestoneTargetLabel = m == floor(m) ? "\(Int(m))× BW" : "\(String(format: "%g", m))× BW"
                    }
                }
            }
        }

        // Amplitude: fire "Set Logged" now for regular sets. Baseline (first-weighted)
        // sets are deferred to applyCalibration() so the event can include the effort
        // the user selects in the "How did that feel?" prompt — and so a cancelled
        // calibration doesn't leave a phantom Set Logged behind.
        if !isFirstWeightedSet {
            AmplitudeService.shared.track(.setLogged(SetLogProperties(
                exerciseName: ex.name,
                exerciseId: ex.id.uuidString,
                loadType: ex.loadType,
                reps: set.reps,
                weight: set.weight,
                isBaselineSet: set.isBaselineSet,
                estimated1RM: newEstimate,
                e1rmIncreased: increased,
                isMilestone: isMilestone,
                isFirstTierLog: isFirstTierLog
            )))
        }

        // Create Estimated1RM (running max)
        let estimated = Estimated1RM(exercise: ex, value: after, setId: set.id)

        // Capture overall tier before model write so we can detect tier-ups
        let previousOverallTier = strengthTierResult.overallTier

        // First weighted set: defer model save and data refresh until calibration is applied
        if isFirstWeightedSet {
            // Suppress tier display before model write to prevent spoiler during overlay
            if isFirstTierLog {
                suppressTierDisplay = true
            }
            if ex.exerciseLoadType == .bodyweightPlusSingleLoad && weight <= 10 && reps < 5 {
                pendingCalibrationSet = set
                pendingCalibrationEstimated = estimated
                let autoEffort: EffortMode
                if reps <= 2 { autoEffort = .easy }
                else if reps == 3 { autoEffort = .moderate }
                else { autoEffort = .hard }
                applyCalibration(effort: autoEffort)
                return
            }
            pendingCalibrationSet = set
            pendingCalibrationEstimated = estimated
            showCalibrationAlert = true
            return
        }

        // Post-start per-exercise milestone: fires for every fundamental tier crossing after
        // the starting tier is unlocked (never on the unlocking set or its constituent tiers).
        if isMilestone && startingTierWasUnlocked {
            AmplitudeService.shared.track(.strengthMilestoneAchieved(
                exercise: milestoneName, tier: milestoneTier.title, estimated1RM: after))
        }

        // Non-first-weighted-set: save model and sync now
        if isFirstTierLog {
            suppressTierDisplay = true
        }
        modelContext.insert(estimated)

        // Update exercise's cached currentE1RMLocalCache
        if after > (ex.currentE1RMLocalCache ?? 0) {
            ex.currentE1RMLocalCache = after
            ex.currentE1RMDateLocalCache = Date()
            latestE1RMs[ex.id] = after
        }

        // Capture current inputs before save (save triggers @Query onChange which may reset them)
        let savedWeight = weight
        let savedReps = reps

        try? modelContext.save()

        // Refresh data but preserve the current weight/reps inputs
        loadDataForExercise(ex.id, preserveInputs: true)

        // Re-assert inputs on next run loop in case an onChange cleared them
        DispatchQueue.main.async {
            weight = savedWeight
            reps = savedReps
            weightIsSet = true
            repsIsSet = true
        }

        let crumb = Breadcrumb(level: .info, category: "training")
        crumb.message = "Set logged: \(ex.name) \(set.weight)×\(set.reps)"
        SentrySDK.addBreadcrumb(crumb)

        // Determine tier unlock before sync so we can trigger it after sync completes
        var tierToUnlock: StrengthTier? = nil

        if isFirstTierLog {
            let tierResult = TrendsCalculator.strengthTierAssessment(
                from: allEstimated1RM,
                exercises: exercises,
                bodyweight: bodyweight,
                biologicalSex: biologicalSex
            )
            let loggedAfterThis = tierResult.exerciseTiers.filter { $0.e1rm != nil }.count
            if loggedAfterThis >= 5 {
                tierToUnlock = tierResult.overallTier
                markStartingTierUnlocked(tier: tierResult.overallTier)
            }
            // Reaches here for a first-ever tier crossing that is NOT a calibrated baseline —
            // `logSet` returns early on those, so this is the path where a set lands on a lift
            // that somehow had no e1RM yet. Still "this lift's first number", so it gets the
            // same reveal; Undo works the same way on an ordinary set.
            presentBaselineReveal(exerciseId: ex.id, set: set, e1rm: after, tierResult: tierResult)

            // Sync data, then trigger tier unlock after backend has the e1RM
            Task {
                await SyncService.shared.syncLiftSet(set, isPremiumOnClient: isPremium)
                await SyncService.shared.syncEstimated1RM(estimated)
                if let tier = tierToUnlock {
                    await NarrativeBadgeService.shared.triggerTierUnlock(tier: tier)
                }
            }
            return
        }

        // Overall tier-up detection (non-journey milestone that bumps overall tier).
        // `strengthTierResult` is @State and doesn't reflect the just-inserted
        // Estimated1RM inside this function call, so we substitute the logged
        // exercise's new tier into the existing list and recompute the overall
        // tier (= min across all five) ourselves.
        if isMilestone {
            let allTiersAfter: [StrengthTier] = strengthTierResult.exerciseTiers.map { item in
                item.exercise.id == ex.id ? milestoneTier : item.tier
            }
            let newOverallTier = allTiersAfter.min() ?? .none
            if newOverallTier > previousOverallTier && newOverallTier > .none {
                tierJourneyMode = .completion(tier: newOverallTier)
                tierJourneyHideTierName = !(userPropertiesItems.first?.hasMetStrengthTierConditions ?? false)
                tierToUnlock = newOverallTier
                if startingTierWasUnlocked {
                    AmplitudeService.shared.track(.strengthTierAchieved(
                        tier: newOverallTier.title, previousTier: previousOverallTier.title, drivingExercise: milestoneName))
                }
                markStartingTierUnlocked(tier: newOverallTier)
                suppressTierDisplay = true
                withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                    showTierJourneyOverlay = true
                }

                // Sync data, then trigger tier unlock after backend has the e1RM
                Task {
                    await SyncService.shared.syncLiftSet(set, isPremiumOnClient: isPremium)
                    await SyncService.shared.syncEstimated1RM(estimated)
                    if let tier = tierToUnlock {
                        await NarrativeBadgeService.shared.triggerTierUnlock(tier: tier)
                    }
                }
                return
            }
        }

        // No tier unlock — sync normally
        Task {
            await SyncService.shared.syncLiftSet(set, isPremiumOnClient: isPremium)
            await SyncService.shared.syncEstimated1RM(estimated)
        }

        // Not a tier journey redirect — clear suppress flag
        suppressTierDisplay = false

        // Set overlay state
        overlayDidIncrease = increased
        overlayDelta = d
        overlayNew1RM = after
        overlayIsMilestone = isMilestone
        overlayMilestoneTier = milestoneTier
        overlayMilestoneExerciseIcon = milestoneIcon
        overlayMilestoneExerciseName = milestoneName
        overlayMilestoneTargetLabel = milestoneTargetLabel

        if !increased {
            if set.weight == 0 {
                overlayIntensityColor = .white
                overlayIntensityLabel = "Bodyweight"
            } else {
                let rawPercent = before > 0 ? newEstimate / before : 0
                // Clamp below 1.0 since !increased means this isn't a true PR
                let percent1RM = min(rawPercent, 0.9999)
                let bucket = TrendsCalculator.IntensityBucket.from(percent1RM: percent1RM)
                overlayIntensityLabel = bucket == .pr ? "Progress" : bucket.rawValue
                switch bucket {
                case .pr, .nearMax: overlayIntensityColor = .setNearMax
                case .hard: overlayIntensityColor = .setHard
                case .moderate: overlayIntensityColor = .setModerate
                case .easy: overlayIntensityColor = .setEasy
                }
            }
        } else {
            overlayIntensityColor = .appAccent
            overlayIntensityLabel = "Progress"
        }

        withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
            showSubmitOverlay = true
        }

        // Queue a one-time App Store review request: fires after this increase dialog dismisses,
        // on the user's first e1RM progress on a fundamental lift once the starting tier is unlocked.
        //
        // NOT while a session is live. Session users get asked on completing a session instead
        // (`ProgramMockView.maybeRequestReviewAfterSession`), which is a better moment and the
        // only one they reliably reach — every set inside a session ends in a celebration, and
        // a celebration takes this slot. The two triggers share one once-ever flag, so leaving
        // both armed would just race for it.
        //
        // `sessionVisible`, not `sessionStore.isActive`: the store persists across launches, so
        // a lapsed subscription can leave a live session behind an account that cannot have one.
        // Gating on the raw flag would mute this prompt forever for a user who can never reach
        // the session trigger either.
        // `first`, not `contains`: the same lookup yields the icon and display name the
        // first-progress card needs.
        let fundamental = TrendsCalculator.fundamentalExercises.first { $0.id == ex.id }
        if startingTierWasUnlocked, increased, !isMilestone, fundamental != nil,
           !hasRequestedAppStoreReview, !sessionVisible {
            pendingReviewAfterProgress = true
        }

        // The first e1RM gain on a fundamental after the starting tier is unlocked gets its own
        // card instead of the generic dialog. Once ever, and deliberately WITHOUT the
        // `!sessionVisible` gate the review has: a session-first user's first post-unlock PR is
        // likely to happen inside a session, and they are exactly who this is for.
        //
        // Assigned unconditionally, like `overlayIsMilestone` above — a left-over `true` would
        // decorate the next set's dialog with a celebration that has already been spent.
        overlayIsFirstProgress = startingTierWasUnlocked && increased && !isMilestone
            && fundamental != nil && !hasSeenFirstProgressCelebration
        if overlayIsFirstProgress, let fundamental {
            overlayFirstProgressIcon = fundamental.icon
            overlayFirstProgressName = fundamental.name
            // Read before `strengthTierResult` reflects this set, which is safe only because
            // `!isMilestone` means the set did not move the tier. Relax that condition and this
            // value becomes wrong rather than merely stale.
            overlayFirstProgressTier = strengthTierResult.exerciseTiers
                .first { $0.exercise.id == ex.id }?.tier ?? .none
            hasSeenFirstProgressCelebration = true
            AmplitudeService.shared.track(.firstProgressCelebrationShown(
                exercise: fundamental.name, tier: overlayFirstProgressTier.title))
        }

        // Auto-dismiss after 2s — but not for the milestone or first-progress cards, which are
        // read rather than glanced at and carry a CTA. Dropping this condition would make the
        // once-ever celebration vanish before it could be acted on.
        if !isMilestone, !overlayIsFirstProgress {
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await MainActor.run {
                    withAnimation(.easeOut(duration: 0.18)) {
                        showSubmitOverlay = false
                    }
                }
            }
        }
    }

    /// Roll the pending first-set calibration back to the pre-submit state.
    /// `logSet` inserts the LiftSet before the alert appears, so we soft-delete
    /// it here (matching the codebase's `deleteSet` convention so `@Query` and
    /// the in-memory `setsForExercise`/`estimated1RMsForExercise` caches all
    /// drop it). The Estimated1RM is held in memory only (never inserted) so
    /// it just needs to be nil'd. No backend sync is needed: the set has not
    /// been pushed to the API yet (sync only fires from the post-alert path).
    private func discardPendingCalibration() {
        if let set = pendingCalibrationSet {
            let setId = set.id
            set.deleted = true
            setsForExercise.removeAll { $0.id == setId }
            estimated1RMsForExercise.removeAll { $0.setId == setId }
            try? modelContext.save()
            if let exId = set.exercise?.id {
                loadDataForExercise(exId, preserveInputs: true)
            }
        }
        pendingCalibrationSet = nil
        pendingCalibrationEstimated = nil
        suppressTierDisplay = false
    }

    private func applyCalibration(effort: EffortMode) {
        guard let fraction = effort.calibrationMidpoint else {
            pendingCalibrationSet = nil
            pendingCalibrationEstimated = nil
            return
        }
        applyCalibration(effortFraction: fraction, effort: effort)
    }

    private func applyCalibration(effortFraction fraction: Double, effort: EffortMode? = nil) {
        guard let set = pendingCalibrationSet,
              let estimated = pendingCalibrationEstimated else {
            pendingCalibrationSet = nil
            pendingCalibrationEstimated = nil
            return
        }

        let calibratedValue = OneRMCalculator.calibrated1RM(
            weight: set.weight, reps: set.reps, effortFraction: fraction
        )

        // Milestone detection before model write (to suppress tier display if needed)
        var isMilestone = false
        var milestoneTier: StrengthTier = .novice
        var milestoneIcon: String = ""
        var milestoneName: String = ""
        var milestoneTargetLabel: String = ""

        if let exercise = set.exercise,
           let fundamental = TrendsCalculator.fundamentalExercises.first(where: { $0.id == exercise.id }) {
            let newTier = StrengthTierData.tierForExercise(name: fundamental.name, e1rm: calibratedValue, bodyweight: bodyweight, sex: sex)
            if newTier > .none {
                isMilestone = true
                milestoneTier = newTier
                milestoneIcon = fundamental.icon
                milestoneName = fundamental.name
                if let threshold = StrengthTierData.thresholds[fundamental.name]?[sex]?[newTier] {
                    if newTier == .novice {
                        milestoneTargetLabel = "1 Set Logged"
                    } else if threshold.isAbsolute {
                        milestoneTargetLabel = "\(userProperties.preferredWeightUnit.formatWeightRounded(threshold.min)) \(userProperties.preferredWeightUnit.label)"
                    } else {
                        let m = threshold.min
                        milestoneTargetLabel = m == floor(m) ? "\(Int(m))× BW" : "\(String(format: "%g", m))× BW"
                    }
                }
            }
        }

        // Capture overall tier before model write so we can detect tier-ups
        let previousOverallTier = strengthTierResult.overallTier

        // Suppress tier display before model write to prevent spoiler during overlay
        // In calibration path, isMilestone with newTier > .none means first tier log
        if isMilestone {
            suppressTierDisplay = true
        }

        estimated.value = calibratedValue
        modelContext.insert(estimated)

        // Update exercise's cached currentE1RMLocalCache
        if let ex = set.exercise {
            ex.currentE1RMLocalCache = calibratedValue
            ex.currentE1RMDateLocalCache = Date()
            latestE1RMs[ex.id] = calibratedValue
        }

        try? modelContext.save()

        // Amplitude: the baseline (first-weighted) set is now committed with the user's
        // effort selection. Baseline sets fire ONLY "Baseline Set Logged" (named per-lift for
        // the five strength-tier exercises) — not "Set Logged", to avoid a duplicate event.
        let effortLabel: String
        if let effort {
            switch effort {
            case .easy: effortLabel = "easy"
            case .moderate: effortLabel = "moderate"
            case .hard: effortLabel = "hard"
            // Amplitude wire value. Deliberately NOT the same as the persisted
            // set-plan effort key, which is still the legacy string "redline" —
            // don't "unify" these two. Renamed at the Near Max release, so any
            // query spanning that boundary must union "redline" and "near_max".
            case .progress: effortLabel = "near_max"
            }
        } else {
            effortLabel = "max_effort"
        }
        let baselineProps = SetLogProperties(
            exerciseName: set.exercise?.name ?? "",
            exerciseId: set.exercise?.id.uuidString ?? "",
            loadType: set.exercise?.loadType ?? "",
            reps: set.reps,
            weight: set.weight,
            isBaselineSet: set.isBaselineSet,
            estimated1RM: calibratedValue,
            e1rmIncreased: true,
            isMilestone: isMilestone,
            isFirstTierLog: isMilestone,
            effort: effortLabel
        )
        let baselineFundamentalName = set.exercise.flatMap { exercise in
            TrendsCalculator.fundamentalExercises.first(where: { $0.id == exercise.id })?.name
        }
        AmplitudeService.shared.track(.baselineSetLogged(fundamentalName: baselineFundamentalName, properties: baselineProps))

        if let exId = set.exercise?.id {
            loadDataForExercise(exId)
        }

        // Determine tier unlock before sync
        var calibrationTierToUnlock: StrengthTier? = nil

        // Redirect tier journey milestones (first log of any tier exercise during journey)
        // Compute fresh tier result since @State may not have updated yet
        if isMilestone, let exerciseForJourney = set.exercise {
            let tierResult = TrendsCalculator.strengthTierAssessment(
                from: allEstimated1RM,
                exercises: exercises,
                bodyweight: bodyweight,
                biologicalSex: biologicalSex
            )
            let loggedAfterThis = tierResult.exerciseTiers.filter { $0.e1rm != nil }.count
            if loggedAfterThis >= 5 {
                calibrationTierToUnlock = tierResult.overallTier
                markStartingTierUnlocked(tier: tierResult.overallTier)
            }
            presentBaselineReveal(exerciseId: exerciseForJourney.id, set: set,
                                  e1rm: calibratedValue, tierResult: tierResult)

            Task {
                await SyncService.shared.syncLiftSet(set, isPremiumOnClient: isPremium)
                await SyncService.shared.syncEstimated1RM(estimated)
                if let tier = calibrationTierToUnlock {
                    await NarrativeBadgeService.shared.triggerTierUnlock(tier: tier)
                }
            }
            pendingCalibrationSet = nil
            pendingCalibrationEstimated = nil
            return
        }

        // Overall tier-up detection (non-journey milestone that bumps overall tier).
        // Same fix as the regular log path: `strengthTierResult` is @State and
        // won't reflect the just-inserted estimate yet, so we substitute the
        // logged exercise's new tier and take the min.
        if isMilestone {
            let allTiersAfter: [StrengthTier] = strengthTierResult.exerciseTiers.map { item in
                item.exercise.id == set.exercise?.id ? milestoneTier : item.tier
            }
            let newOverallTier = allTiersAfter.min() ?? .none
            if newOverallTier > previousOverallTier && newOverallTier > .none {
                tierJourneyMode = .completion(tier: newOverallTier)
                tierJourneyHideTierName = !(userPropertiesItems.first?.hasMetStrengthTierConditions ?? false)
                calibrationTierToUnlock = newOverallTier
                markStartingTierUnlocked(tier: newOverallTier)
                suppressTierDisplay = true
                withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                    showTierJourneyOverlay = true
                }

                Task {
                    await SyncService.shared.syncLiftSet(set, isPremiumOnClient: isPremium)
                    await SyncService.shared.syncEstimated1RM(estimated)
                    if let tier = calibrationTierToUnlock {
                        await NarrativeBadgeService.shared.triggerTierUnlock(tier: tier)
                    }
                }
                pendingCalibrationSet = nil
                pendingCalibrationEstimated = nil
                return
            }
        }

        // No tier unlock — sync normally
        Task {
            await SyncService.shared.syncLiftSet(set, isPremiumOnClient: isPremium)
            await SyncService.shared.syncEstimated1RM(estimated)
        }

        // Not a tier journey redirect — clear suppress flag
        suppressTierDisplay = false

        // Show milestone overlay if detected, otherwise calibration overlay
        overlayDidIncrease = isMilestone
        overlayDelta = 0
        overlayNew1RM = calibratedValue
        overlayIsMilestone = isMilestone
        overlayMilestoneTier = milestoneTier
        overlayMilestoneExerciseIcon = milestoneIcon
        overlayMilestoneExerciseName = milestoneName
        overlayMilestoneTargetLabel = milestoneTargetLabel
        if !isMilestone {
            // Max Effort path (effort == nil) sits above Near Max in intensity, so reuse the setNearMax color.
            if let effort {
                overlayIntensityColor = effort == .progress ? .setNearMax : effort.tileColor
            } else {
                overlayIntensityColor = .setNearMax
            }
            overlayIntensityLabel = "Calibrated"
        }

        withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
            showSubmitOverlay = true
        }

        // Auto-dismiss after 2s if not milestone
        if !isMilestone {
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await MainActor.run {
                    withAnimation(.easeOut(duration: 0.18)) { showSubmitOverlay = false }
                }
            }
        }

        pendingCalibrationSet = nil
        pendingCalibrationEstimated = nil
    }

    /// SELECTS WITHIN YOUR LIFTS; NEVER CHANGES GROUP.
    ///
    /// This used to set `activeGroupId = tierExercisesId`, which was the last live writer of that
    /// property — so a deep link from Progress silently moved the whole Lift tab onto Strength
    /// Tier and left it there, which is most of why Your Lifts did not look fixed.
    ///
    /// It does not need to switch. The five strength-tier lifts are Your Lifts' FLOOR — the group
    /// is guaranteed to contain all five and `restoreFloor` keeps them at the head of the list —
    /// so the exercise this is asked to reach is always already in the active group.
    /// Writes Your Lifts' membership and pushes it.
    ///
    /// Identical three steps to `GroupEditorView.updateGroup` — mutate, stamp, save, sync — and
    /// deliberately so. `BodyLiftBasket.toggle` is the third writer of this same group, and the
    /// moment they stop agreeing about `lastModifiedDatetime` or about calling `syncGroup`, one
    /// of them starts losing edits.
    private func updateYourLifts(exerciseIds: [UUID]) {
        guard let group = allGroups.first(where: {
            $0.groupId == ExerciseGroup.yourLiftsId && !$0.deleted
        }) else { return }

        group.exerciseIds = exerciseIds
        group.lastModifiedDatetime = Date()
        try? modelContext.save()
        Task { await SyncService.shared.syncGroup(group) }
    }

    private func navigateToTierExercise(_ exerciseId: UUID) {
        // BELT AND BRACES WITH THE `onChange` ABOVE. That one covers every path where the index
        // actually changes; this covers the one where it does not — a group change that lands the
        // new exercise on the same index the muted one occupied. Cheap, and the alternative is a
        // highlight that stays dark for no reason the user can see.
        isLiftSelectionMuted = false

        // Your Lifts holds the five tier lifts by default, so a Tier Lifts session always lands
        // there. An All Lifts session can name any lift: if Your Lifts does not hold it, stay in
        // the current group when that has it, otherwise use the first group (in tray order) that
        // does. With no group holding it there is nothing to select, so the target stays put.
        let targetGroupId = sessionGroupId(for: exerciseId)
        let needsGroupChange = activeGroupId != targetGroupId
        if needsGroupChange {
            activeGroupId = targetGroupId
            DispatchQueue.main.async {
                if let index = activeGroupExercises.firstIndex(where: { $0.id == exerciseId }) {
                    selectedLiftIndex = index
                }
                // Highlight log set inputs after navigation (beat then flash)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    triggerLogSetFlash(markFieldsSet: false)
                }
            }
        } else {
            if let index = activeGroupExercises.firstIndex(where: { $0.id == exerciseId }) {
                selectedLiftIndex = index
            }
            // Highlight log set inputs after navigation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                triggerLogSetFlash(markFieldsSet: false)
            }
        }
    }

    /// The group to show when a session sends the user to `exerciseId`. See
    /// `navigateToTierExercise`.
    private func sessionGroupId(for exerciseId: UUID) -> UUID {
        func holds(_ groupId: UUID) -> Bool {
            allGroups.contains { $0.groupId == groupId && $0.exerciseIds.contains(exerciseId) }
        }
        if holds(ExerciseGroup.yourLiftsId) { return ExerciseGroup.yourLiftsId }
        if holds(activeGroupId) { return activeGroupId }
        if let first = allGroups
            .filter({ $0.exerciseIds.contains(exerciseId) })
            .min(by: { $0.sortOrder < $1.sortOrder }) {
            return first.groupId
        }
        return ExerciseGroup.yourLiftsId
    }

    private func shortDisplayName(for name: String) -> String {
        switch name {
        case "Overhead Press": return "OH Press"
        case "Bench Press": return "Bench"
        case "Barbell Rows": return "Rows"
        default: return name
        }
    }

    private func tierProgress(for exercise: TrendsCalculator.FundamentalExercise) -> Double? {
        guard let item = strengthTierResult.exerciseTiers.first(where: { $0.exercise.id == exercise.id }) else { return nil }
        guard item.tier != .legend else { return nil }
        guard let e1rm = item.e1rm else { return 0 }

        let currentMin = StrengthTierData.currentTierMinimum(
            name: item.exercise.name,
            tier: item.tier,
            bodyweight: bodyweight,
            sex: sex
        )
        guard let nextMin = StrengthTierData.nextTierMinimum(
            name: item.exercise.name,
            currentTier: item.tier,
            bodyweight: bodyweight,
            sex: sex
        ) else { return nil }

        let range = nextMin - currentMin
        guard range > 0 else { return 1.0 }
        return min(max((e1rm - currentMin) / range, 0), 1.0)
    }

    /// Returns the e1RM gain over the last 7 days for a given exercise ID, or nil if no gain / no prior data.
    private func e1rmGain30Day(for exerciseId: UUID) -> Double? {
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
        let descriptor = FetchDescriptor<Estimated1RM>(
            predicate: #Predicate { !$0.deleted && $0.exercise?.id == exerciseId },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        let records = (try? modelContext.fetch(descriptor)) ?? []
        guard let latest = records.first, let earliest = records.last else { return nil }

        // Baseline = the e1RM entering the 7-day window (newest record at/older than the
        // cutoff). If the lift has no history older than the window, fall back to the
        // earliest record so a recent gain (incl. the set just logged) still shows
        // instead of nothing.
        let baseline = records.first(where: { $0.createdAt <= cutoff }) ?? earliest

        let gain = latest.value - baseline.value
        return gain > 0.1 ? gain : nil
    }

    // MARK: - Helpers

    /// Single owner of the starting-tier unlock.
    ///
    /// This block was copy-pasted at four call sites (two in `logSet`, two in
    /// `applyCalibration`) and **two of them omitted the analytics event**, so
    /// "Strength Tier Unlocked - Starting" under-reported. Consolidating fixes that;
    /// expect the event's volume to step up.
    ///
    /// Also the one place the pending session reminder is withdrawn. Unlocking
    /// requires logging sets in the app, so the app is guaranteed to be running at
    /// this moment — which is why a local notification can simply be cancelled rather
    /// than needing a condition evaluated at fire time.
    // MARK: - Baseline reveal

    private var baselineRevealLoggedCount: Int {
        strengthTierResult.exerciseTiers.filter { $0.e1rm != nil }.count
    }

    /// Raise the reveal for a lift that just got its first estimated 1RM.
    ///
    /// One entry point for both callers — `logSet`'s first-tier-log branch and
    /// `applyCalibration`'s baseline branch — because the overlay setup they replaced was
    /// copy-pasted between them and had already drifted once.
    private func presentBaselineReveal(exerciseId: UUID,
                                       set: LiftSet,
                                       e1rm: Double,
                                       tierResult: TrendsCalculator.StrengthTierResult) {
        guard let entry = tierResult.exerciseTiers.first(where: { $0.exercise.id == exerciseId })
        else { return }

        baselineRevealExercise = entry.exercise
        baselineRevealE1RM = e1rm
        // The exercise's OWN tier, recomputed from the value just written rather than taken
        // from `entry.tier`. On the calibration path the assessment above was built from
        // `allEstimated1RM`, which may still hold the pre-calibration estimate — the number on
        // the card and the tier beneath it must come from the same figure.
        baselineRevealTier = StrengthTierData.tierForExercise(
            name: entry.exercise.name, e1rm: e1rm, bodyweight: bodyweight, sex: sex
        )
        baselineRevealSet = set

        let logged = tierResult.exerciseTiers.filter { $0.e1rm != nil }.count
        if logged >= TrendsCalculator.fundamentalExercises.count {
            baselineRevealMode = .unlocked(tier: tierResult.overallTier)
        } else {
            baselineRevealMode = .progress(
                nextUp: tierResult.exerciseTiers.first(where: { $0.e1rm == nil })?.exercise
            )
        }

        AmplitudeService.shared.track(.baselineRevealShown(
            exercise: entry.exercise.name,
            tier: baselineRevealTier.title,
            liftsLogged: logged
        ))

        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
            showBaselineReveal = true
        }
    }

    /// Every exit routes through here.
    ///
    /// `suppressTierDisplay` blanks the Lift-tab header tier so the unlock is not spoiled
    /// behind the scrim. Leaving it set strands the header empty until the next launch, which
    /// is why `discardPendingCalibration` clears it too.
    private func dismissBaselineReveal() {
        suppressTierDisplay = false
        withAnimation(.easeOut(duration: 0.18)) {
            showBaselineReveal = false
        }
    }

    // MARK: - TIER GUIDE EXPERIMENT (see `TierGuideExperiment`; delete this whole block to revert)

    /// `TierJourneyOverlay`'s `onDismiss`, copied, with the Tier Guide spring in place of the
    /// 0.18s fade. The spring is what carries the poster's flight into the widget, and on the
    /// first dismissal the widget appears in this same transaction (it keys off
    /// `hasSeenTierIntro`), so the poster has somewhere to land.
    ///
    /// `flashInputs: false` is "Not yet": same dismissal (the intro still counts as seen, so the
    /// widget appears), minus the log-set flash, which would be nagging someone who just said no.
    private func tierGuideDismissJourney(flashInputs: Bool = true) {
        let wasIntro = { if case .intro = tierJourneyMode { return true }; return false }()
        suppressTierDisplay = false
        withAnimation(Self.tierGuideSpring) {
            if wasIntro {
                hasSeenTierIntro = true
            }
            showTierJourneyOverlay = false
        }
        tierGuideJourneySurface = nil
        // Highlight log set inputs after intro dismiss — as the shipped card does, a little
        // later so the flight has landed first.
        if wasIntro && flashInputs {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                triggerLogSetFlash(markFieldsSet: false)
            }
        }
    }

    /// `dismissBaselineReveal`, with the Tier Guide spring.
    private func tierGuideDismissReveal() {
        suppressTierDisplay = false
        withAnimation(Self.tierGuideSpring) {
            showBaselineReveal = false
        }
    }

    /// The widget's play button: reopen the card for wherever the journey stands, the same
    /// way `evaluateTierJourney`'s resume branch chooses its mode.
    private func openTierGuideFromWidget() {
        guard !showTierJourneyOverlay, !showBaselineReveal, !showCalibrationAlert else { return }
        let logged = tierGuideLoggedCount
        AmplitudeService.shared.track(.tierGuideWidgetTapped(
            clip: TierGuideClip.forLoggedCount(logged).rawValue, liftsLogged: logged
        ))
        tierGuideJourneySurface = .widget
        withAnimation(Self.tierGuideSpring) {
            tierJourneyMode = logged == 0 ? .intro : .progress(justLoggedId: nil)
            showTierJourneyOverlay = true
        }
    }

    // MARK: - end TIER GUIDE EXPERIMENT

    /// Delete the set that produced this reveal.
    ///
    /// `deleteSet` does the substantive work: soft-delete, the associated `Estimated1RM`,
    /// recomputing `currentE1RMLocalCache` back to nil when nothing remains, and both syncs.
    /// `strengthTierResult` re-derives on its own — the `.task(id:)` driving it keys on
    /// `allEstimated1RM.count`, and that `@Query` filters deleted rows.
    ///
    /// What it cannot do is un-fire what already happened. `Baseline Set Logged - <lift>` is
    /// in Amplitude and stays there, so the undo is recorded as its own event rather than
    /// pretending the log never occurred; the pair is the actual signal about people entering
    /// junk numbers to see what the app does.
    ///
    /// Only reachable from `.progress`. The overlay omits the button on `.unlocked`, where
    /// `hasMetStrengthTierConditions` has already been written to the backend and has no
    /// un-set path anywhere in the app.
    private func undoBaselineReveal() {
        guard let set = baselineRevealSet else {
            dismissBaselineReveal()
            return
        }
        let exerciseId = set.exercise?.id

        AmplitudeService.shared.track(.baselineRevealUndone(
            exercise: baselineRevealExercise?.name ?? "unknown",
            estimated1RM: baselineRevealE1RM
        ))

        deleteSet(set)
        baselineRevealSet = nil

        if let exerciseId {
            loadDataForExercise(exerciseId, preserveInputs: true)
        }
        dismissBaselineReveal()
    }

    /// Minimum elapsed seconds across the five baselines for an unlock to count as
    /// `qualified` — the stricter of the two conversion events sent to Firebase.
    ///
    /// 90s keeps 67 of 89 historical unlockers: 12.6% of all users, and twice the trial
    /// volume this proxy is meant to replace. The fastest observed unlock is 39s with 5-15s
    /// between five DIFFERENT lifts, which is not physically a workout; this excludes that
    /// group and little else. Return-to-train separates 18% vs 43%, p=0.043.
    ///
    /// Deliberately permissive. Raising it to 300s separates paid more cleanly (p=0.009) but
    /// leaves fewer events than there are trials, defeating the purpose. NOT significant
    /// against paid at this value (p=0.174), nor against trial start at ANY value — this is
    /// justified by engagement, not revenue, and is built for future optionality rather than
    /// present evidence.
    static let qualifiedUnlockMinSpanSeconds: TimeInterval = 90

    /// Elapsed seconds across the five fundamental baseline sets, and the tightest gap
    /// between any consecutive pair. Nil when fewer than five exist.
    ///
    /// Computed at the unlock moment because that is the only time the answer is both
    /// knowable and stable: baselines can later be deleted or re-logged, so reconstructing
    /// this from history afterwards would report a number the user did not actually earn.
    ///
    /// Nil is treated as "cannot qualify" rather than defaulted to zero, so a logic change
    /// upstream surfaces as missing events rather than as silently qualified ones.
    private func baselineTiming() -> (span: TimeInterval, minGap: TimeInterval)? {
        let fundamentalIds = Set(TrendsCalculator.fundamentalExercises.map(\.id))
        // First baseline PER LIFT. A re-logged baseline would otherwise contribute twice and
        // stretch the span — which would make a click-through look deliberate, the one
        // direction this must not fail in.
        var firstPerLift: [UUID: Date] = [:]
        for set in allLiftSets where set.isBaselineSet {
            guard let id = set.exercise?.id, fundamentalIds.contains(id) else { continue }
            if let existing = firstPerLift[id], existing <= set.createdAt { continue }
            firstPerLift[id] = set.createdAt
        }
        guard firstPerLift.count >= 5 else { return nil }
        let times = firstPerLift.values.sorted()
        let gaps = zip(times, times.dropFirst()).map { $1.timeIntervalSince($0) }
        return (times.last!.timeIntervalSince(times.first!), gaps.min() ?? 0)
    }

    private func markStartingTierUnlocked(tier: StrengthTier) {
        guard let props = userPropertiesItems.first, !props.hasMetStrengthTierConditions else { return }
        props.hasMetStrengthTierConditions = true
        try? modelContext.save()
        AmplitudeService.shared.track(.startingStrengthTierUnlocked(tier: tier.title))

        // Google Ads conversion proxy. Sits inside the guard above, which is what makes it
        // once-ever: `hasMetStrengthTierConditions` has no un-set path anywhere in the app.
        let timing = baselineTiming()
        let qualified = (timing?.span ?? 0) >= Self.qualifiedUnlockMinSpanSeconds
        AnalyticsService.logStartingTierUnlocked(
            tier: tier.title,
            spanSeconds: timing?.span,
            minGapSeconds: timing?.minGap,
            qualified: qualified
        )
        if qualified, let timing {
            AmplitudeService.shared.track(.startingTierUnlockedQualified(
                tier: tier.title,
                spanSeconds: timing.span,
                minGapSeconds: timing.minGap
            ))
        }
        PushNotificationService.shared.cancelSessionReminder(reason: "tier_unlocked")

        // Arms the paywall; it fires ten seconds after the user next sees the Strength tab (see
        // `TierUnlockUpsellPresenter`). Armed from HERE because this is the app's only once-ever
        // unlock choke point — the guard at the top of this method has no un-set path — so it
        // cannot be armed twice or missed.
        TierUnlockUpsellPresenter.shared.armAfterUnlock(isPremium: isPremium)
        Task {
            let request = UserPropertiesRequest(hasMetStrengthTierConditions: true)
            _ = try? await APIService.shared.updateUserProperties(request)
        }
    }

    private func triggerFieldHighlights() {
        withAnimation(.easeIn(duration: 0.15)) {
            if !weightIsSet { weightHighlight = true }
            if !repsIsSet { repsHighlight = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            withAnimation(.easeOut(duration: 0.4)) {
                weightHighlight = false
                repsHighlight = false
            }
        }
    }

    private func triggerLogSetFlash(markFieldsSet: Bool = true) {
        if markFieldsSet {
            weightIsSet = true
            repsIsSet = true
        }
        withAnimation(.easeIn(duration: 0.15)) {
            logSetFlashActive = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            withAnimation(.easeOut(duration: 0.4)) {
                logSetFlashActive = false
            }
        }
    }

    private func effortColor(for key: String) -> Color {
        switch key {
        case "easy": return .setEasy
        case "moderate": return .setModerate
        case "hard": return .setHard
        case "redline": return .setNearMax
        case "pr": return .appAccent
        default: return .white.opacity(0.3)
        }
    }

    /// Single source of truth lives on `SetPlan` so this and the set-plan catalog
    /// legend can't drift apart again.
    private func effortLabel(for key: String) -> String {
        SetPlan.effortLabel(for: key)
    }

    private func shortEffortLabel(for key: String) -> String {
        switch key {
        case "easy": return "easy"
        case "moderate": return "mod"
        case "hard": return "hard"
        case "redline": return "near max"
        case "pr": return "progress"
        default: return String(key.prefix(4))
        }
    }

    // MARK: - Active Group Persistence (UserDefaults, durable)

    /// NO LONGER EXPIRES — 2026-11-23. This carried a 6-hour window, after which the active group
    /// silently reverted to Strength Tier.
    ///
    /// That was right while the group picker was a transient "I'm doing a different split today"
    /// dropdown: a non-default group was a within-session choice and resetting it was a kindness.
    /// It is wrong now. The Your Lifts tray IS the active group, hand-ordered and drag-arranged, so
    /// the choice is a standing preference — and with the dropdown gone, a user who came back the
    /// next morning found themselves on Strength Tier with no visible way back.
    ///
    /// The timestamp is still written, so reinstating the window is restoring the one line below.
    /// Where a fresh install lands. `ExerciseGroup.yourLiftsId`, not Strength Tier.
    ///
    /// A PRODUCT DECISION, flagged as one: the tray is called Your Lifts and its whole design is a
    /// basket that grows, so opening on the five tier lifts alone showed the feature with nothing
    /// in it. Reverting is changing this one constant back to `tierExercisesId`.
    private static let defaultGroupId = ExerciseGroup.yourLiftsId

    /// ALWAYS YOUR LIFTS. A cold start never resumes a previously selected group.
    ///
    /// The stored value is deliberately ignored rather than deleted. Two reasons:
    ///
    /// 1. **It would otherwise strand people.** Every existing account has `tierExercisesId`
    ///    written here, because that was the default until this cycle — so honouring the stored
    ///    value would open the redesigned tab on Strength Tier for all 728 of them. A few have a
    ///    custom group stored and would land somewhere even further from the point. Ignoring the
    ///    key fixes that for everyone with no migration, no version flag, and nothing to run once.
    /// 2. **Group switching is a hidden capability now**, reachable only through the plus button.
    ///    A hidden control that silently changes what you see on every subsequent launch is how
    ///    someone ends up in a group they do not remember choosing and cannot find their way out
    ///    of.
    ///
    /// Switching still holds for the rest of the session — this is read once, at init.
    ///
    /// `persistActiveGroup` deliberately keeps writing the key. Nothing reads it today, but it
    /// costs nothing and restoring the old behaviour is deleting this function's body.
    private static func restoredActiveGroupId() -> UUID {
        defaultGroupId
    }

    /// EVERY GROUP IS WRITTEN, including the default.
    ///
    /// It used to clear the key for Strength Tier, on the theory that "no stored value" and "the
    /// default" were the same thing. They stopped being the same the moment the default changed:
    /// clearing on the default would have meant selecting Strength Tier, relaunching, and landing
    /// on Your Lifts instead — a choice that silently did not take.
    private func persistActiveGroup(_ id: UUID) {
        let defaults = UserDefaults.standard
        defaults.set(id.uuidString, forKey: "activeGroupId")
        defaults.set(Date(), forKey: "activeGroupIdTimestamp")
    }

    // MARK: - Active Exercise Persistence (UserDefaults, 6-hour expiry)

    private static func restoredActiveExerciseId() -> UUID? {
        let defaults = UserDefaults.standard
        guard let idString = defaults.string(forKey: "activeExerciseId"),
              let id = UUID(uuidString: idString),
              let timestamp = defaults.object(forKey: "activeExerciseIdTimestamp") as? Date,
              Date().timeIntervalSince(timestamp) < 6 * 3600
        else { return nil }
        return id
    }

    private func persistActiveExercise(_ id: UUID?) {
        let defaults = UserDefaults.standard
        if let id {
            defaults.set(id.uuidString, forKey: "activeExerciseId")
            defaults.set(Date(), forKey: "activeExerciseIdTimestamp")
        } else {
            defaults.removeObject(forKey: "activeExerciseId")
            defaults.removeObject(forKey: "activeExerciseIdTimestamp")
        }
    }
}

// MARK: - Animated Viewfinder Indicator

private struct ViewfinderPulse: View {
    var size: CGFloat = 16
    var color: Color = .white.opacity(0.35)
    @State private var isAnimating = false
    @State private var isActive = true

    var body: some View {
        Image(systemName: "viewfinder.rectangular")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(color)
            .scaleEffect(isAnimating ? 1.15 : 1.0)
            .opacity(isAnimating ? 0.8 : 0.5)
            .padding(.bottom, 2)
            .onAppear {
                isActive = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if isActive { animate() }
                }
            }
            .onDisappear {
                isActive = false
                isAnimating = false
            }
    }

    private func animate() {
        guard isActive else { return }
        withAnimation(.easeInOut(duration: 0.6)) {
            isAnimating = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard isActive else { return }
            withAnimation(.easeInOut(duration: 0.4)) {
                isAnimating = false
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                guard isActive else { return }
                animate()
            }
        }
    }
}

// MARK: - Sets Info Overlay

/// Centered modal-style explainer for the unlocked-state Sets widget. Built
/// as an `.overlay` on the parent view (not a `.sheet`/`.fullScreenCover`)
/// so it floats at a fixed size, no detent dragging, no slide-from-bottom
/// takeover. Covers e1RM, the five effort categories with left-aligned
/// percent-of-e1RM ranges, how to change the active plan, and what each
/// control on the widget does.
private struct SetsInfoOverlay: View {
    @Binding var isPresented: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }

            VStack(spacing: 0) {
                HStack {
                    Text("Sets Guide")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button { isPresented = false } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

                Divider().background(.white.opacity(0.08))

                ScrollView {
                    SetsGuideContent()
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                }
            }
            .frame(maxWidth: 340)
            .frame(maxHeight: 560)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 18))
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.55), radius: 22, x: 0, y: 10)
            .padding(.horizontal, 24)
        }
    }
}

/// Reusable guide body. Used both inside the modal `SetsInfoOverlay` and
/// inline when the Sets widget itself is expanded via its bottom chevron.
/// No header, no scroll wrapper — the caller provides whatever chrome it
/// wants.
private struct SetsGuideContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // e1RM
            VStack(alignment: .leading, spacing: 6) {
                sectionLabel("ESTIMATED 1RM (e1RM)")
                (
                    run("Your ") + term("e1RM")
                    + run(" is an estimate of the heaviest weight you could lift for a single rep. It increases each time you log a ")
                    + term("Progress Set") + run(".")
                )
                .fixedSize(horizontal: false, vertical: true)
            }

            // Baseline set
            BaselineGuideSection()

            // Effort categories
            VStack(alignment: .leading, spacing: 10) {
                sectionLabel("EFFORT CATEGORIES")
                (
                    run("Every set falls into one of five categories based on what percent of your ")
                    + term("e1RM")
                    + run(" you're lifting. Easier sets build volume; harder sets push your ceiling.")
                )
                .fixedSize(horizontal: false, vertical: true)

                SetsEffortRangesCard()
                    .padding(.top, 2)
            }

            // Logging a Progress Set
            VStack(alignment: .leading, spacing: 6) {
                sectionLabel("LOGGING A PROGRESS SET")
                (
                    run("A ") + term("Progress Set") + run(" raises your ") + term("e1RM")
                    + run(". The ") + term("e1RM Progress Options")
                    + run(" suggest weight and rep combinations that will do exactly that. Pick an option with a smaller gain to inch forward, or a larger one when you're ready to push.")
                )
                .fixedSize(horizontal: false, vertical: true)
            }

            // Set plan
            VStack(alignment: .leading, spacing: 6) {
                sectionLabel("YOUR SET PLAN")
                (
                    Text("The rows on the Sets widget come from your active plan, one row per set, in order. To switch plans, tap the plan chip under the date heading (the one with the ")
                    + Text(Image(systemName: "chevron.down"))
                    + Text("). That opens the plan hub where you can pick a different one.")
                )
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
            }

            // Widget controls
            VStack(alignment: .leading, spacing: 10) {
                sectionLabel("WIDGET CONTROLS")
                VStack(alignment: .leading, spacing: 8) {
                    controlRow(icon: "chevron.left.chevron.right", text: "Tap the left chevron to view a previous session. The right chevron only activates while you're already in the past, to step forward toward today.")
                    controlRow(icon: "list.bullet.rectangle", text: "Tap the plan chip to change your active plan.")
                    controlRow(icon: "arrow.down.circle", text: "Loaded means those suggested values are already in the inputs. Change either one and it goes back to Tap to load.")
                    controlRow(icon: "hand.tap", text: "Tap a set row to load values into the inputs. A logged row copies the weight and reps you actually lifted; an upcoming row loads the suggestion for its effort level.")
                    controlRow(icon: "trash", text: "Long-press a logged set row to delete it.")
                }
            }

            // Tip card
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.appAccent)
                    .padding(.top, 1)
                Text("Match the target effort for each set by choosing weights and reps that hit your target percent of e1RM.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.appAccent.opacity(0.22), lineWidth: 1)
            )
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .tracking(1.4)
            .foregroundStyle(Color.appAccent.opacity(0.85))
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.8))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Plain body run, for paragraphs assembled by concatenation. Colour is set on
    /// the run itself rather than via an outer `.foregroundStyle`, so a `term` run
    /// in the same paragraph can't be overridden by it.
    private func run(_ text: String) -> Text {
        Text(text)
            .font(.system(size: 13))
            .foregroundColor(.white.opacity(0.8))
    }

    /// Key app vocabulary — e1RM, Progress Set — tinted amber so it reads as a named
    /// concept rather than prose.
    private func term(_ text: String) -> Text {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.appAccent)
    }

    private func controlRow(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.appAccent.opacity(0.85))
                .frame(width: 22, alignment: .center)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The Sets Guide's "YOUR BASELINE SET" section, on its own.
///
/// Extracted because it is the WHOLE explainer in one state: on a lift with no baseline yet,
/// the Sets widget's "How this works" shows this and nothing else. The general explainer talks
/// about the plan sequence, the NEXT badge and effort bands — none of which has appeared on
/// screen yet, and all of which is answering a question the user has not reached. The one
/// thing they are about to do is log a first set, so that is the one thing explained.
///
/// Lives in one place so the two surfaces cannot drift: this text is also the section the
/// full guide shows.
private struct BaselineGuideSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("YOUR BASELINE SET")
                .font(.system(size: 10, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(Color.appAccent.opacity(0.85))

            (
                Text("The first set you log for an exercise is its baseline. Right after you log it we ask how hard it felt. That answer is what determines your starting ")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.8))
                // Spelled out, not just the initialism. In the full Sets Guide this section
                // follows one that defines e1RM, but the Sets widget shows it ALONE on a lift
                // awaiting its baseline — with no preceding context, "your starting e1RM"
                // names the output of the question using a term the user has not met.
                + Text("estimated 1-rep max (e1RM)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.appAccent)
                + Text(". The suggestions the app makes afterwards build from that starting point.")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.8))
            )
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Centered rounded-rect card listing the 5 effort categories with their
/// percent-of-e1RM ranges. Used by both the full `SetsGuideContent` and the
/// inline expansion on the Sets widget itself.
private struct SetsEffortRangesCard: View {
    var body: some View {
        HStack {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                SetsEffortRow(color: .setEasy, label: "Easy", range: "< 70% e1RM")
                SetsEffortRow(color: .setModerate, label: "Moderate", range: "70–82% e1RM")
                SetsEffortRow(color: .setHard, label: "Hard", range: "82–92% e1RM")
                SetsEffortRow(color: .setNearMax, label: "Near Max", range: "92–100% e1RM")
                SetsEffortRow(color: .appAccent, label: "Progress", range: "> 100% e1RM")
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 18)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
            Spacer(minLength: 0)
        }
    }
}

/// Effort row inside the info overlay. Label gets a fixed-width column so
/// every range starts at the same X. No trailing Spacer — the row stays
/// intrinsic-width so the parent can center the whole group.
private struct SetsEffortRow: View {
    let color: Color
    let label: String
    let range: String

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(color)
                .frame(width: 9, height: 9)
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 80, alignment: .leading)
            Text(range)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
        }
    }
}
