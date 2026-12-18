//
//  BodyMapWidget.swift
//  WeightApp
//
//  The 3D figure and the five-lift row beneath it — the whole content of the Body tab.
//
//  WHY THIS IS NOT `LiftMomentumWidget`. It started as that widget with a model bolted on top,
//  and the Analytics tab has been reverted to the original: five tinted icons in a `WidgetCard`,
//  as it shipped. The two now coexist on purpose. `LiftMomentumWidget` is one widget in a feed of
//  eleven and has to behave like one; this is a whole tab and does not.
//
//  The duplication is deliberate and temporary. The lower half of this file — `cell`, `legend`,
//  and the heat plumbing — is the same logic as `LiftMomentumWidget`'s, so a change to how heat
//  becomes colour must be made in both or the two tabs will disagree. That is the cost of being
//  able to iterate here without touching a tab the user depends on, and it is the cheaper of the
//  two costs while this is still moving.
//
//  THREE READINGS, ONE MESH — see `MuscleMapPanel.swift` for why they are coloured apart.
//

import SwiftUI

struct BodyMapWidget: View {
    let allSets: [LiftSet]
    let allEstimated1RM: [Estimated1RM]

    /// How far the card extends below the tab bar — the bottom safe-area inset measured by
    /// `BodyTabView`. Passed down rather than measured here, because measuring inside a view that
    /// ignores the safe area reports nothing useful.
    var bottomInset: CGFloat = 0

    // CACHED, not computed per body pass — and this stopped being optional once SceneKit was
    // downstream of it.
    //
    // `heat` and `daysSince` are plain computed properties in `LiftMomentumWidget`, each doing an
    // O(sets) scan on every `body` evaluation. That is survivable when the output is five tinted
    // glyphs. It is not survivable here: any `@State` change in the enclosing view re-evaluates
    // this body, which would rebuild the region-weight dictionary, produce a fresh `BullHighlight`
    // value, and make `updateUIView` re-apply the highlight to the scene for nothing.
    @State private var heat: [UUID: Double] = [:]

    /// Only used to tell "never trained" from "no data yet" for the empty state. The cells
    /// themselves show no day counts.
    @State private var daysSince: [UUID: Int] = [:]

    /// Region brightness for the figure, derived from `heat`. Held alongside rather than recomputed
    /// in `body` for the same reason as above: a new dictionary instance, even with identical
    /// contents, is a new `BullHighlight`.
    @State private var trainingWeights: [String: Float] = [:]

    /// What the basket can reach, regardless of whether it has been worked lately. NO LONGER
    /// CONSTANT: it is derived from the basket, so adding a lift visibly fills in the Coverage
    /// figure. That is the payoff for the add control in the list — the gap you were looking at
    /// closes in front of you.
    @State private var coverageWeights: [String: Float] = [:]

    /// The basket. Observed rather than read once, so toggling membership in a row updates the
    /// filter, the row's own icon, and the Coverage figure together.
    @ObservedObject private var basket = BodyLiftBasket.shared

    /// Membership AS OF THE LAST RE-SORT, used only for the display order.
    ///
    /// WHY THE ORDER IS FROZEN BUT THE CHECKMARK IS NOT. The list partitions on membership, so
    /// partitioning on LIVE membership meant the row you just tapped left the group and
    /// immediately flew to the other end of the list — the one place you were looking, and the
    /// one row you might want to tap again to undo. The tap was fine; the list moving out from
    /// under it was not.
    ///
    /// So the ORDER reads this snapshot and the ROW still reads `basket` directly. Toggling a
    /// lift changes its check instantly and moves nothing. The order catches up at the next
    /// deliberate moment: re-entering the tab, tapping the sort header, or selecting a muscle —
    /// each of which is already a visible change of view, so a reorder there reads as the list
    /// responding rather than as the list escaping.
    ///
    /// OPTIONAL, AND THAT MATTERS. `nil` means "never pinned", which falls through to live
    /// membership so the very first body pass is already correctly partitioned; an empty Set
    /// means "pinned, and nothing was in the group". Collapsing those two into one empty Set
    /// would render the first frame unsorted and then visibly snap.
    @State private var pinnedMembership: Set<UUID>?

    /// The "Your Lifts" column sort direction. Starts with the basket on top — the tab is about
    /// the user's own programme first, and the lifts outside it are the secondary question.
    @State private var basketFirst = true

    /// Which question the figure is answering. Not persisted — training is the one that changes day
    /// to day and is therefore the right thing to return to.
    /// COVERAGE on open, not Trained.
    ///
    /// Coverage answers "what do my lifts reach", which is true the moment the account exists.
    /// Trained answers "what have I worked lately", which on a new or returning account is a
    /// mostly dark figure — an empty state as the first impression of the tab.
    /// How much of its slot the figure renders into.
    ///
    /// 0.88 — ZOOMED OUT, which is what was asked for. An earlier pass had this at 1.18, rendering
    /// the figure TALLER than its slot so the clip took the shins; that put the head well clear of
    /// the title and made the body bigger, but it cropped the feet rather than showing them, and
    /// the whole figure is wanted in frame.
    ///
    /// The trade is real and worth knowing: below 1.0 the feet rise AWAY from the lift list rather
    /// than tucking behind it, so the figure now floats in its viewport with clearance at both
    /// ends. That is the arithmetic of zooming out, not a tuning problem — the two outcomes are
    /// mutually exclusive.
    private static let figureZoom: CGFloat = 0.88

    /// How far down the enlarged figure sits.
    ///
    /// 18 now rather than 30: zooming out already lowers the head by half the height it gave up,
    /// so the old drop would have pushed the figure down into the lift list. This is the remainder
    /// needed to clear `MuscleMapTitle`, which sits 26 off the top plus its own two lines.
    private static let figureDrop: CGFloat = 18

    /// Which reading to open on. Coverage in normal use; the locked state opens on Full.
    ///
    /// NOT A BINDING AND NOT FORCED. The locked state's overlay takes hit testing away from the
    /// content, so the tabs cannot be changed there anyway — an initial value is all that case
    /// needs, and leaving the state owned here keeps every other caller unchanged.
    var initialReading: MuscleMapReading = .coverage

    /// OPTIONAL SO `initialReading` CAN WIN. `@State` with a default is set once at init and would
    /// ignore the parameter.
    @State private var pickedReading: MuscleMapReading?

    /// Drives `tapCoachMark`. Seeded from the install-scoped flag so it is false on every launch
    /// after the first tap.
    @State private var showTapCoach = !BodyMapAccess.coachMarkShown

    private var reading: MuscleMapReading { pickedReading ?? initialReading }

    /// One-time hint that the figure is tappable.
    ///
    /// THE FIGURE IS THE ONE CONTROL ON THIS TAB THAT ANNOUNCES NOTHING. The readings are tabs, the
    /// lifts are a list, the orientation is a glyph — all of them look like controls. A body is a
    /// picture, and nothing about it says that touching a muscle filters the list below it. That is
    /// the single most useful thing the tab does and it was entirely undiscoverable.
    ///
    /// ABOVE THE TABS, NOT ON THE FIGURE. Over the body it would cover the thing it is pointing at,
    /// and anchored to a muscle it would have to pick one — which would read as "tap THIS muscle"
    /// rather than "muscles are tappable". In the gap above the tabs it is adjacent to the figure
    /// and obscures none of it.
    ///
    /// IT LEAVES AT THE FIRST TAP, AND NEVER COMES BACK. Dismissed by the gesture it teaches, so a
    /// reader who already knew is rid of it immediately, and marked once per install — see
    /// `BodyMapAccess.coachMarkShown`. No timeout: a hint that vanishes on a clock gets missed by
    /// exactly the reader who was still reading it.
    @ViewBuilder
    private var tapCoachMark: some View {
        if showTapCoach {
            HStack(spacing: 6) {
                Image(systemName: "hand.tap")
                    .font(.system(size: 11, weight: .medium))
                Text("Tap a muscle to see which lifts work it")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Color.appAccent)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.appAccent.opacity(0.12)))
            .overlay(Capsule().strokeBorder(Color.appAccent.opacity(0.4), lineWidth: 1))
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }

    /// The tabs write through this rather than to `@State` directly, so the first read before any
    /// selection still falls back to `initialReading`.
    private var readingBinding: Binding<MuscleMapReading> {
        Binding(get: { reading }, set: { pickedReading = $0 })
    }

    private var activeWeights: [String: Float] {
        reading == .coverage ? coverageWeights : trainingWeights
    }

    /// Tapped muscle, or nil. Lives here rather than in the panel so the caller and the figure
    /// cannot disagree about what is selected.
    @State private var selectedRegion: String?

    /// Lift selected in the list, or nil. When set, the figure shows what that one lift works
    /// instead of what the reading would show — see `liftFocus`.
    @State private var selectedLift: UUID?

    /// A muscle being briefly acknowledged rather than locked. Set on a tap in Trained or Coverage
    /// and cleared by the timer below.
    ///
    /// SEPARATE FROM `selectedRegion` ON PURPOSE. The two have different lifetimes, which is the
    /// whole behaviour: the selection persists as a list filter, the flash does not persist at all.
    /// One piece of state could not do both without the filter expiring with the animation.
    @State private var flashRegion: String?

    /// Only Full keeps a tapped muscle isolated. See `MuscleMapPanel.locksSelection`.
    private var locksSelection: Bool { reading == .anatomy }

    /// That lift's involvement map, degree-only with no heat in it, which is the honest answer to
    /// "what does this lift work".
    ///
    /// REUSES `coverageWeights` WITH A ONE-LIFT BASKET: the coverage of a single lift IS that
    /// lift's muscle map, so this needs no function of its own and cannot drift from the Coverage
    /// reading it is a slice of.
    private var liftFocus: [String: Float]? {
        guard let selectedLift else { return nil }
        return MuscleActivation.coverageWeights(exerciseIds: [selectedLift])
    }

    /// The selected lift as the key needs it — name and icon, not just an id.
    private var selectedLiftDetail: MuscleActivation.MappedLift? {
        guard let selectedLift else { return nil }
        return MuscleActivation.displayLifts.first { $0.id == selectedLift }
    }

    /// Front (0) or back (180). The viewport's corner button toggles it; the package animates the
    /// turn along the shortest path, so this stays a plain two-value toggle rather than tracking a
    /// continuous heading. Dragging the figure does not update it — drag is free rotation, and the
    /// button remains "show me the other side" regardless of where the drag left things.
    @State private var facingAngle: Double = 0

    /// Keyed on row counts, matching every widget on the Analytics tab. Coarse on purpose — editing
    /// a set's weight without changing the count will not refresh until the next count change,
    /// which is the same trade the siblings already make.
    /// Includes the basket, because Coverage is derived from it — without this, adding a lift
    /// would change the list and leave the figure stale.
    private var recomputeKey: String {
        "\(allSets.count)-\(allEstimated1RM.count)-\(basket.ids.map(\.uuidString).joined())"
    }

    /// Takes a fresh membership snapshot, which is the only thing that reorders the list.
    private func repin() {
        pinnedMembership = Set(basket.ids)
    }

    private func recompute() {
        // SCOPED TO THE MAPPED SET, not to the five fundamentals. Dips and Pull Ups are in the
        // list, so they need real heat; left at the default they would sit permanently grey and
        // read as "never trained" however hard they had been worked.
        let scope = MuscleActivation.mappedExerciseIds
        // One dose pass feeds both: saturated per lift for the list, shared out and saturated per
        // muscle for the figure. See `MuscleActivation.regionWeights(dose:)`.
        let dose = LiftMomentum.doseByExercise(
            sets: allSets, estimated1RMs: allEstimated1RM, limitedTo: scope
        )
        self.heat = dose.mapValues(LiftMomentum.saturate)
        self.daysSince = LiftMomentum.daysSinceLastTrained(sets: allSets, limitedTo: scope)
        self.trainingWeights = MuscleActivation.regionWeights(dose: dose)
        self.coverageWeights = MuscleActivation.coverageWeights(exerciseIds: basket.ids)
    }

    // MARK: - The list's contents

    /// THE TWO FILTERS COMPOSED WITH AND, which is the whole interaction: Your Lifts narrows to
    /// the basket, a tapped muscle narrows to the lifts that work it, and together they answer
    /// "what in my programme trains this".
    ///
    /// Cheap enough to compute per body pass — seven items — and deliberately NOT cached in
    /// `@State` unlike the region weights above, because nothing downstream of it is a SceneKit
    /// scene that would re-apply on a new-but-equal value.
    private var filteredLifts: [MuscleActivation.MappedLift] {
        var lifts = MuscleActivation.displayLifts

        if let selectedRegion {
            lifts = lifts.filter {
                MuscleActivation.degree(exerciseId: $0.id, regionId: selectedRegion) > 0
            }
            lifts = Self.rankedByInvolvement(lifts, in: selectedRegion, daysSince: daysSince)
        }

        // SORT LAST, AS A STABLE PARTITION over whatever order already exists. Applied before the
        // muscle ranking it would discard it; applied after, "mine first" composes with "what
        // trains this best" instead of replacing it.
        //
        // ALWAYS PARTITIONS, in one direction or the other. There is no pass-through branch: the
        // header's chevron always points somewhere, so a `basketFirst == false` that quietly left
        // the display order alone would have the arrow claiming an order the list was not in.
        // READS THE PIN, NOT THE BASKET. See `pinnedMembership`. A lift added since the last
        // re-sort stays exactly where it already was rather than jumping to the top.
        let membership = pinnedMembership ?? Set(basket.ids)
        let mine = lifts.filter { membership.contains($0.id) }
        let rest = lifts.filter { !membership.contains($0.id) }

        return basketFirst ? mine + rest : rest + mine
    }

    /// Strongest involvement first, most recently trained as the tie-break.
    ///
    /// Sorting by recency alone would put a lift that merely stabilises the muscle above its prime
    /// mover, which is the wrong answer to "what trains this"; sorting by involvement alone leaves
    /// every stabiliser in arbitrary order. Involvement is the question, recency is the detail.
    private static func rankedByInvolvement(
        _ lifts: [MuscleActivation.MappedLift],
        in regionId: String,
        daysSince: [UUID: Int]
    ) -> [MuscleActivation.MappedLift] {
        lifts.sorted { first, second in
            let firstDegree = MuscleActivation.degree(exerciseId: first.id, regionId: regionId)
            let secondDegree = MuscleActivation.degree(exerciseId: second.id, regionId: regionId)
            if firstDegree != secondDegree { return firstDegree > secondDegree }
            return (daysSince[first.id] ?? .max) < (daysSince[second.id] ?? .max)
        }
    }

    var body: some View {
        content
            // RE-READ YOUR LIFTS ON APPEAR. The group is editable from the Lift tab, and nothing
            // tells `BodyLiftBasket` when that happens — so without this, editing the group there
            // and coming back here would show the old membership and the old Coverage. `refresh()`
            // mutates `@Published ids`, which moves `recomputeKey`, which recomputes the figure.
            .onAppear {
                basket.refresh()
                repin()
            }
            // The user asked for a re-sort by tapping the column header, so stale membership
            // would be the wrong thing to sort by.
            //
            // ANIMATED TO MATCH THE HEADER'S OWN TOGGLE. `basketFirst.toggle()` is already inside
            // a 0.18 `easeOut`, but this fires after that transaction has closed — so an
            // unanimated repin would slide the partition flip and jump any row whose membership
            // had changed since the last pin, in the same gesture. Same curve, same duration,
            // one movement.
            .onChange(of: basketFirst) { _, _ in
                withAnimation(.easeOut(duration: 0.18)) { repin() }
            }
            // Selecting or clearing a muscle rebuilds and re-ranks the list anyway, so the
            // partition may as well be current — the view visibly changed either way.
            //
            // Deliberately NOT animated: the rows themselves change here, not just their order,
            // so animating would cross-fade one list into a different one rather than move
            // anything.
            .onChange(of: selectedRegion) { _, _ in repin() }
            .task(id: recomputeKey) { recompute() }
    }

    /// NO WHOLE-TAB EMPTY STATE, and this changed when the widget became a tab.
    ///
    /// It used to swap the entire card for "Log sets to see where your momentum is" when
    /// `daysSince` was empty, which is right for one widget in a feed of eleven and wrong for a
    /// tab: it would hide the figure, the readings and the whole lift list from a brand-new user,
    /// who is exactly the person most likely to want a look around.
    ///
    /// Nothing degrades without data. Trained renders fully graphite, which is the truth; Full and
    /// Coverage do not depend on history at all; every row reads "Never"; and the muscle filter
    /// still works, because it tests the mapping rather than the log.
    private var content: some View {
        // ONE SURFACE, NOT TWO. The lift row sat in its own `WidgetCard` below the viewport at
        // first, which gave it a second background, a second border and a 12pt gap — so it read
        // as a separate widget that happened to be underneath, and the colours in it looked
        // unrelated to the colours on the figure. They are the same numbers.
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                // THE FIGURE IS RENDERED TALLER THAN ITS SLOT AND SHIFTED DOWN.
                //
                // Fitted to the viewport it reached full height, which put the horns level with
                // "Your Coverage" in the corner — title and head competing for the same 30pt — and
                // left the feet floating in open space above the lift list.
                //
                // NOT A ZOOM OUT, and the distinction is the whole thing: zooming out brings the
                // feet UP and away from the list, which is the opposite of hiding them, and it
                // shrinks the one object this tab exists to show. A TALLER RENDER FRAME makes the
                // figure bigger, the offset drops the head clear of the title, and the card's own
                // clip takes the shins. Same device, same reason, as `WelcomeViewV2` and the
                // onboarding lift step.
                //
                // AND IT HAS TO BE A FRAME, NOT `scaleEffect`. The panel wraps an `SCNView`;
                // scaling the layer would resample a rasterised figure and soften it, where a
                // larger frame re-renders the mesh at that size.
                GeometryReader { geo in
                    MuscleMapPanel(
                    reading: reading,
                    weights: activeWeights,
                    selectedRegion: $selectedRegion,
                    restingAngle: facingAngle,
                    focus: liftFocus,
                    locksSelection: locksSelection,
                    flashRegion: flashRegion
                )
                // A MUSCLE TAP TAKES THE FIGURE BACK. Without this, tapping a muscle while a lift
                // was selected would move the pill and filter the list but leave the figure
                // showing the lift — a tap with no visible effect on the thing being tapped.
                //
                // Guarded on non-nil: clearing the muscle pill must not also clear the lift, or
                // dismissing a filter would silently undo an unrelated selection.
                .onChange(of: selectedRegion) { _, region in
                    if region != nil { selectedLift = nil }

                        // DISMISSED BY THE GESTURE IT TEACHES. Only on a real selection, not
                        // on the nil that clears one: a reader whose first tap misses the
                        // figure has learned nothing, and taking the hint away would leave
                        // them with neither the hint nor the knowledge.
                        if region != nil, showTapCoach {
                            BodyMapAccess.coachMarkShown = true
                            withAnimation(.easeOut(duration: 0.25)) { showTapCoach = false }
                        }

                    // Flash only where the tap does not lock. On Full the figure holds the
                    // isolated muscle, which is acknowledgement enough; flashing as well would be
                    // the same information twice in half a second.
                    guard !locksSelection, let region else {
                        flashRegion = nil
                        return
                    }
                    flashRegion = region
                }
                // Keyed on the region, so tapping a second muscle before the first has faded
                // cancels and restarts rather than letting the old timer clear the new flash.
                .task(id: flashRegion) {
                    guard flashRegion != nil else { return }
                    try? await Task.sleep(for: .milliseconds(520))
                    guard !Task.isCancelled else { return }
                    flashRegion = nil
                }
                // LEAVING FULL RELEASES THE LOCK. Without this the figure would keep rendering the
                // isolated muscle after switching to Trained, because `selectedRegion` is still
                // set and nothing else would have told the panel to let go. The filter survives,
                // which is the point — only the figure reverts.
                    .onChange(of: reading) { _, _ in
                        flashRegion = nil
                    }
                    .frame(width: geo.size.width, height: geo.size.height * Self.figureZoom)
                    .offset(y: Self.figureDrop)
                }
                .clipped()

                // BREATHING ROOM AT THE TOP. At 14 the eyebrow sat almost on the card's own
                // edge, which made the viewport read as a cropped image rather than as a frame
                // with something inside it.
                MuscleMapTitle(reading: reading, isLiftFocused: selectedLift != nil)
                    .padding(.leading, 16)
                    .padding(.top, 26)

                // PULLED IN OFF THE CORNER, and by constraining a box rather than by adding a
                // fixed inset. At 6pt from the card's edge the control read as card furniture —
                // far out in the corner with a gap of background between it and the anatomy it
                // turns. Capping the width at 300 and centring that box puts it just outside the
                // figure's shoulder instead, and keeps it there on a wider screen, where a fixed
                // trailing inset would drift back out to the edge.
                //
                // Same device as `OnboardingLiftSelectionStep`, which caps its own flip control
                // at 190 for a figure roughly half this size.
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    MuscleMapFlipButton {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        facingAngle = facingAngle == 0 ? 180 : 0
                    }
                }
                .frame(maxWidth: 300)
                .frame(maxWidth: .infinity)
                // The eyebrow's 26 MINUS the glyph's own inset inside its 44pt target, so the
                // icon and the first line of type sit on the same optical line instead of the
                // icon floating higher because its hit box is larger.
                .padding(.top, 16)

                // NO TAP BLIP ANY MORE. It floated the tapped muscle's name over the figure,
                // which was the only place to put it when the list could not react. The list
                // reacts now, and its muscle pill names the same thing in a place that is not
                // covering the model and that carries the control to clear it. Two labels for
                // one selection is worse than one.
                //
                // `MuscleMapBlip` is still defined in `MuscleMapPanel.swift` — reviving it is
                // restoring this block, nothing more. The one thing it said that the pill does
                // not is the muscle's FAMILY ("ARMS · TRICEPS"), which is the argument for
                // putting the family on the pill rather than for bringing the blip back.
                // TABS AND KEY TOGETHER, key underneath. The key belongs to the FIGURE, not to
                // the list — 34 lit regions carry far more of the colour's meaning than five row
                // icons do — and putting it directly under the control that changes the figure's
                // colour is what makes that legible.
                VStack(spacing: 7) {
                    tapCoachMark

                    MuscleMapReadingTabs(
                        reading: readingBinding,
                        // No tab is selected while a lift owns the figure.
                        isSuspended: selectedLift != nil,
                        // Any tab tap hands the figure back to the readings.
                        onSelect: { _ in selectedLift = nil }
                    )
                    MuscleMapScaleKey(
                        reading: reading,
                        selectedLift: selectedLiftDetail,
                        onClearLift: {
                            withAnimation(.easeOut(duration: 0.2)) { selectedLift = nil }
                        },
                        hasSelectedRegion: selectedRegion != nil
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 14)
            }
            // FLEXIBLE, NOT A FIXED 500. This owns the tab now, so the figure takes
            // whatever height is left once the lift row below has taken what it needs — which
            // means no magic number to re-tune per device, and the figure grows on a Pro Max
            // instead of leaving a gap.
            //
            // Safe because the frame is a pure size dial, not a crop: the package's camera is
            // orthographic with a fixed `orthographicScale`, which pins the world height mapped
            // to the viewport, so a shorter frame draws the whole body smaller and widens the
            // horizontal extent rather than clipping head and feet.
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // INSET, NOT FULL-BLEED. Edge to edge it read as a seam cutting one card into two
            // stacked cards — the exact impression the single background exists to avoid. Held
            // off both edges it reads as a rule inside one panel.
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 20)

            LiftListSection(
                lifts: filteredLifts,
                reading: reading,
                heat: heat,
                daysSince: daysSince,
                bottomInset: bottomInset,
                basketFirst: $basketFirst,
                selectedLift: $selectedLift,
                selectedRegion: selectedRegion,
                onClearRegion: {
                    withAnimation(.easeOut(duration: 0.2)) { selectedRegion = nil }
                }
            )
        }
        // One background and one clip for the whole thing, which is what fuses them.
        .background(Color(white: 0.07))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

}
