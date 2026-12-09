//
//  OnboardingLiftSelectionStep.swift
//  WeightApp
//
//  "Build on your foundation" — the onboarding step where a new user adds accessories to the
//  five they already have.
//
//  DEV-ONLY while it is being iterated on. It is reached only from `devScreens` in
//  `OnboardingView`, which only `Replay Onboarding (Dev)` runs. Promoting it means adding
//  `.liftSelection` to `realScreens`.
//
//  In its own file rather than appended to the 2,400-line `OnboardingView.swift`, because it
//  is work in progress that may be promoted whole or deleted whole, and that is much easier to
//  do when it is not interleaved with the shipping flow.
//
//  ── Why these five accessories ──
//
//  Chosen by MEASUREMENT, not popularity. The five fundamentals already touch all 31 regions
//  the muscle map knows, so nothing a user adds here can light a region that was dark. What it
//  can do is RAISE one: `MuscleActivation.coverageWeights` keeps the max involvement per
//  region, so a muscle the five only brush at `stabilizer` level jumps when something trains
//  it properly.
//
//  Measured lift against the five alone, in the order they appear on screen:
//
//      Pull Ups                +50   brachialis 40→70, brachioradialis 20→40
//      Weighted Dips           +50   tricepsLong 40→70, serratus 20→40
//      Sit-Ups                +120   upperAbs 40→100, lowerAbs 40→70, obliques 40→70
//      Barbell Shrugs          +60   upperTraps 40→100
//      Standing Calf Raises   +230   innerCalf 10→100, outerCalf 10→100, soleus 20→70
//
//  Every one of them visibly changes the figure, which is the entire premise of the screen. An
//  accessory with no mapping — and 122 of the 132 built-ins have none — would leave the model
//  completely inert when tapped, which reads as the screen being broken.
//

import SwiftUI
import SwiftData
import BullMuscleMap

struct OnboardingLiftSelectionStep: View {
    @Binding var currentPage: Int
    let totalPages: Int
    let onComplete: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Query private var groups: [ExerciseGroup]

    /// Accessories beyond the fixed five. The five are never in here — they cannot be
    /// deselected, so they are not state.
    @State private var selected: Set<UUID> = []
    /// Front or back. Flipped by the control at the figure's foot.
    /// STARTS A QUARTER TURN LEFT AND UNWINDS INTO FRONT-ON, like the app's opening screen. The
    /// package's default spin walks yaw UP, so a negative start is the one that settles toward
    /// zero rather than turning further away.
    ///
    /// Constant in practice — nothing writes it now the flip control is gone — which matters,
    /// because the package reads a CHANGE to `angle` as the user grabbing the figure and cancels
    /// the spin. The first apply is exempt, so this is placement and nothing more.
    @State private var figureAngle: Double = -90
    /// The figure turns itself until the user takes hold of it — by the flip control or by
    /// dragging. Showing the back without being asked is the point: half the muscle groups
    /// are round there, and a still figure gives no reason to believe otherwise.
    ///
    /// Starts FALSE and is switched on when the fade finishes. Spinning during the fade meant
    /// the body was moving and brightening at once, so neither read clearly — and it put the
    /// figure at a random point in its revolution by the time anyone looked at it. Still while
    /// it fills in, then it starts to turn.
    @State private var autoRotate = false
    /// When the current spin began, so the flip control can work out which way the figure is
    /// facing. The package owns the live yaw and does not publish it, but the spin is linear
    /// and starts from a known angle, so elapsed time gives it to within a degree or two —
    /// which is ample for choosing between front and back.
    @State private var spinStartedAt: Date?

    /// How far the intro has brought the five up, 0...1. Continuous, not a count.
    ///
    /// It WAS a count, lighting one lift every 260ms. Five discrete steps read as blinking —
    /// five separate events competing for attention rather than one thing arriving. A single
    /// value everything interpolates against gives the icons and the muscles one shared
    /// dissolve, which is what "these lifts are these muscles" should feel like.
    @State private var introProgress: Double = 0
    /// Accessory row, "More Lifts" and the CTA all arrive together once the five have landed.
    @State private var showPicker = false
    @State private var introTask: Task<Void, Never>?
    @State private var watchdog: Task<Void, Never>?
    @State private var showCatalog = false
    @State private var didAdvance = false

    /// The most recent tap's muscles, at THAT lift's own involvement levels, and how much green
    /// is left. See `flash(_:)`.
    @State private var flashWeights: [String: Float] = [:]
    @State private var flashAmount: Double = 0
    @State private var flashTask: Task<Void, Never>?

    /// The five strength-tier lifts, in tier order. Always on, never tappable.
    private var fundamentals: [TrendsCalculator.FundamentalExercise] {
        TrendsCalculator.fundamentalExercises
    }

    /// The five accessories, in display order, with the label shown on this screen.
    ///
    /// THE NAMES ARE OVERRIDDEN FOR THIS VIEW ONLY. `Exercise.builtInTemplates` still says
    /// "Weighted Dips", "Sit-Ups" and "Standing Calf Raises", and nothing here changes that —
    /// renaming a built-in for real is a separate, larger job (the stored name is a lookup key
    /// in the tier thresholds and in two backend lambdas). These are five cells on a crowded
    /// row during onboarding, where the shortest honest word wins; everywhere else in the app
    /// keeps the catalogue name.
    private static let suggested: [(id: UUID, label: String)] = [
        (Exercise.pullUpsId, "Pull Ups"),
        (Exercise.dipsId, "Dips"),
        (Exercise.sitUpsId, "Sit Ups"),
        (Exercise.barbellShrugsId, "Shrugs"),
        (Exercise.standingCalfRaisesId, "Calf Raises"),
    ]

    private static let suggestedIds: [UUID] = suggested.map(\.id)

    private static let templatesById: [UUID: (id: UUID, name: String, loadType: ExerciseLoadType,
                                              movementType: ExerciseMovementType, icon: String)] = {
        Dictionary(uniqueKeysWithValues: Exercise.builtInTemplates.map { ($0.id, $0) })
    }()

    /// Pairs each suggestion with its catalogue icon, keeping the overridden label.
    private var suggestedCells: [(id: UUID, label: String, icon: String)] {
        Self.suggested.compactMap { entry in
            guard let template = Self.templatesById[entry.id] else { return nil }
            return (id: entry.id, label: entry.label, icon: template.icon)
        }
    }

    /// What the figure is lit from: the five, plus whatever has been added.
    ///
    /// Recomputed on every selection change, which is the point — the coverage shown is
    /// literally the coverage of the user's lifts, not an illustration of it.
    /// The figure's weights, dimmed by the intro's progress.
    ///
    /// Scaling the finished weights rather than feeding the map a growing list of lifts: every
    /// muscle then rises toward its OWN correct brightness on the same curve, instead of
    /// regions popping to full one group at a time. The values are already in linear light, so
    /// a straight multiply is a true brightness fade rather than a gamma-skewed one.
    private var coverage: [String: Float] {
        let weights = MuscleActivation.coverageWeights(
            exerciseIds: MuscleActivation.defaultCoverageSelection + Array(selected)
        )
        guard introProgress < 1 else { return weights }
        let scale = Float(max(0, min(1, introProgress)))
        return weights.mapValues { $0 * scale }
    }

    private var hasExtras: Bool { !selected.isEmpty }

    // MARK: - Tap feedback

    /// The colour a just-tapped lift's muscles jump to before settling back into the coverage
    /// amber. Green because it has to read as "this happened", not as a second reading of the
    /// body — amber already means coverage here, so a brighter amber would be ambiguous.
    private static let flashGreen = UIColor(red: 0.30, green: 0.86, blue: 0.47, alpha: 1)

    /// Held at full green, then faded.
    ///
    /// LONG ENOUGH TO BE READ, which the first attempt was not — 140ms of hold and half a second
    /// of fade registered as a flicker rather than as the figure answering. The hold is what
    /// makes it an acknowledgement; the fade is what ties the green to the amber it becomes.
    /// 0.4 and 1.4 gives nearly two seconds, which is long enough to look at and still short
    /// enough that tapping three lifts in a row does not queue up a backlog.
    private static let flashHoldMilliseconds = 400
    private static let flashFadeSeconds: Double = 1.4
    /// 50ms apart, matching `introSteps` — below the point where stepping shows, and inside what
    /// the figure's geometry rebuild absorbs.
    private static let flashSteps = 28

    /// How much taller than its slot the figure is rendered. 1.0 is the whole body in frame.
    ///
    /// 1.08, down from 1.28 then 1.16 — each step showing more leg.
    ///
    /// LOWER CROP AND THE SAME APPARENT SIZE, which is why the gap above the figure was closed in
    /// the same change. Rendered height is `slot x zoom`, so dropping the zoom alone would have
    /// shrunk the figure; handing the slot the 20pt from that gap roughly cancels it. The figure
    /// is about the size it was and now shows 93% of the body rather than 86% — the difference
    /// is the calves.
    private static let figureZoom: CGFloat = 1.08

    /// Where the bottom fade begins, in the tall frame's own space. Moves with the zoom so the
    /// dissolve still occupies roughly the last tenth of what is visible.
    private static let figureFadeStart: CGFloat = 0.84

    /// Per-region tint overrides for the flash. Empty when nothing is flashing, which is exactly
    /// the "no override" case, so the figure falls back to `tint` with no special-casing.
    ///
    /// ONE GREEN, EVERY MUSCLE THE LIFT TRAINS. This was graded by involvement — each region's
    /// green scaled by how much the lift used it — which is more faithful and was far too quiet
    /// to read: a tap mostly produced muscles that had barely shifted off amber, and the two or
    /// three that went green did not look like a group.
    ///
    /// Flat is louder and says the thing that actually matters here: THESE are the muscles. The
    /// grading is not lost, it is just deferred — when the green decays, each region lands on
    /// its own amber level, which is the involvement reading, correct and permanent.
    ///
    /// Only `flashAmount` varies, so every region crosses from green to amber together.
    private var flashTints: [String: UIColor] {
        guard flashAmount > 0 else { return [:] }
        let amber = UIColor(Color.appAccent)
        let t = CGFloat(flashAmount)
        var out: [String: UIColor] = [:]
        for (region, involvement) in flashWeights where involvement > 0.01 {
            out[region] = Self.blend(amber, Self.flashGreen, t)
        }
        return out
    }

    private static func blend(_ from: UIColor, _ to: UIColor, _ t: CGFloat) -> UIColor {
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, ta: CGFloat = 0
        from.getRed(&fr, green: &fg, blue: &fb, alpha: &fa)
        to.getRed(&tr, green: &tg, blue: &tb, alpha: &ta)
        let k = max(0, min(1, t))
        return UIColor(red: fr + (tr - fr) * k, green: fg + (tg - fg) * k,
                       blue: fb + (tb - fb) * k, alpha: 1)
    }

    /// Lights the muscles a lift trains, green, then walks them back to amber.
    ///
    /// STEPPED BY HAND, for the same reason `runIntro` is: `withAnimation` cannot fade this
    /// figure. `BullMuscleMapView` is a `UIViewRepresentable`, SwiftUI calls `updateUIView` once
    /// with the final value, and the package swaps baked geometry in whole. A declarative
    /// animation here would hard-cut from green to amber with nothing in between.
    ///
    /// Used by both rows, for different reasons. On an accessory it confirms a selection that
    /// also changes the coverage underneath it. On the five fundamentals nothing changes at all —
    /// they cannot be deselected and are already lit — so this is the only answer a tap gets, and
    /// without it those five read as dead.
    /// Sets the green. MUST run in the same state change as any selection it accompanies.
    ///
    /// THIS IS WHY IT SNAPPED. Selecting a lift and starting its flash were two separate
    /// mutations — the selection inside a `withAnimation`, the flash outside it — so they landed
    /// in two transactions and produced two renders. The first already had the new coverage but
    /// no tint, which is a frame of the muscles in AMBER, and the green only arrived on the
    /// second. Read at speed that is a flicker to amber and then a jump to green: exactly the
    /// glitch it looked like.
    private func beginFlash(_ exerciseId: UUID) {
        flashTask?.cancel()
        flashWeights = MuscleActivation.coverageWeights(exerciseIds: [exerciseId])
        flashAmount = 1
    }

    /// Walks the green back to amber. Safe to call after the transaction that set it.
    private func decayFlash() {
        flashTask?.cancel()
        flashTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Self.flashHoldMilliseconds))
            guard !Task.isCancelled else { return }

            let steps = Self.flashSteps
            let nanos = UInt64(Self.flashFadeSeconds / Double(steps) * 1_000_000_000)
            for step in 1...steps {
                guard !Task.isCancelled else { return }
                flashAmount = 1 - Double(step) / Double(steps)
                try? await Task.sleep(for: .nanoseconds(nanos))
            }
            guard !Task.isCancelled else { return }
            flashAmount = 0
            flashWeights = [:]
        }
    }

    /// Deselecting gets no flash — "it just goes away". Cancelling matters though: a decay still
    /// running would keep tinting regions the figure no longer lights.
    ///
    /// Call inside the selection's own transaction, for the same reason `beginFlash` is.
    private func clearFlash() {
        flashTask?.cancel()
        flashAmount = 0
        flashWeights = [:]
    }

    var body: some View {
        // Structure copied from `OnboardingBodyProfileStep`, which is the shape every step in
        // this flow uses: title block, 32pt gap, the visual, Spacer, dots, 20pt gap, button.
        // Matching it is the point — a step that invents its own rhythm reads as a different
        // app for one screen.
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                Text("Add to Your Lifts")
                    .font(.bebasNeue(size: 34))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                (Text("Your base is covered. ").foregroundColor(.white.opacity(0.7))
                    + Text("Build on it anytime.").foregroundColor(.appAccent))
                    .font(.inter(size: 17))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }

            // 12, WHERE IT WAS 32. The copied-from-`OnboardingBodyProfileStep` rhythm gives this
            // slot a 32pt gap, which on a step whose whole content is one tall figure read as
            // dead space between the subtitle and the horns. The 20pt goes straight into the
            // figure's slot, which is what pays for the lower crop below.
            Spacer()
                .frame(height: 12)

            // The visualization, in the slot the other steps give theirs. It takes the room
            // left over rather than a fixed height, so the lift rows below it keep their size
            // on a small phone and the figure absorbs the difference.
            // ZOOMED, AND CROPPED AT THE SHINS. The figure is rendered into a frame TALLER than
            // the slot it occupies, so the part that survives is larger — the same trick the
            // welcome screen uses, for the same reason: everything this screen is about is above
            // the knee, and the ankles were costing scale that the chest and arms needed.
            //
            // The package fits the mesh to its frame, so a taller frame is a bigger figure; the
            // excess falls below the slot and the gradient takes it out before it gets there.
            // A hard `.clipped()` alone would cut the legs off mid-shin with a visible edge.
            VStack(spacing: 0) {
            GeometryReader { geo in
                BullMuscleMapView(
                    highlight: .weights(coverage),
                softness: 0.5,
                angle: figureAngle,
                lockTilt: true,
                shade: 0.60,
                // THE CARD'S COLOUR, NOT BLACK. The step's content sits in a grey card now, and
                // this is an opaque `SCNView` background — left black it draws a black rectangle
                // inside the card wherever the figure's mask has not faded out. The Lift tab's
                // focused figure passes its container's fill here for the same reason.
                background: UIColor(white: 0.12, alpha: 1),
                tint: UIColor(Color.appAccent),
                regionTints: flashTints,
                autoRotate: autoRotate,
                // A drag is also taking hold of it. Without this the spin would resume
                // underneath the gesture.
                    // DEAD WHILE THE FIGURE IS NOT INTERACTIVE — nothing can fire it, because
                    // no touch reaches the view. Kept so re-enabling hit testing restores the
                    // correct behaviour in one edit rather than two.
                    onUserTurn: { autoRotate = false }
                )
                .frame(width: geo.size.width, height: geo.size.height * Self.figureZoom)
                // NOT INTERACTIVE ON THIS SCREEN. The package attaches pan, pinch and tap
                // recognisers to its view unconditionally — there is no flag to turn them off —
                // so refusing touches at the SwiftUI layer is the lever, and it is all or
                // nothing: disabling the pinch necessarily disables the drag with it.
                //
                // That is the right trade here. The figure is a readout, not a control: it has
                // one correct scale, chosen to crop at the shins, and a pinch could only leave
                // it somewhere worse with no way back — there is no reset, and the zoom survives
                // every selection for the rest of the step. Rotation is no loss either, since it
                // turns continuously on its own.
                .allowsHitTesting(false)
                // Locations are in the TALL frame's space. The slot ends at `1 / figureZoom` of
                // it, so the fade is placed to finish exactly there — reaching zero as the
                // figure leaves the visible area rather than before or after it.
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: Self.figureFadeStart),
                            .init(color: .clear, location: 1 / Self.figureZoom)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                .clipped()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.45), value: selected)
            // Both overlays sit at the FOOT of the figure, in one row.
            //
            // Pinned to a centred box rather than to the frame's own edges. The figure is
            // orthographic and height-limited here, so it renders narrow and centred with a
            // lot of empty space either side — anchoring to the frame put the flip control
            // out by the screen edge, nowhere near the body it turns. A centred box tracks
            // the figure instead, and widens correctly on a larger device where the gap to
            // the edge grows but the figure does not.
            .overlay(alignment: .bottom) {
                // No "COVERAGE" caption any more — the intro animation says it. Lighting the
                // five in sequence and watching the body fill in behind them states the
                // relationship between the lifts and the shading without a word, which is
                // both quicker to read and harder to misread than a label naming it.
                //
                // Still inside a centred 190pt box rather than pinned to the frame's edge: the
                // figure is orthographic and height-limited, so it renders narrow and centred
                // with a lot of empty space either side, and the frame's own corner is nowhere
                // near the body this control turns. The box is on the OVERLAY, never on the
                // figure — constraining the figure would shrink the render itself.
                // FLIP CONTROL REMOVED 2026-12-04 — `figureFlipButton` is retained below and
                // still compiles, so restoring it is putting it back in this row. The figure
                // auto-rotates and a drag still turns it, so neither view of the body became
                // unreachable; the control was the only furniture at the figure's feet and the
                // label now has that row to itself.
                HStack {
                    coverageMapLabel
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: 190)
                .padding(.bottom, 2)
                .opacity(showPicker ? 1 : 0)
            }

            liftRows
                .padding(.top, 22)
            }
            // THE STEP'S CONTENT IN THE FLOW'S CARD. Screens one, three, four and five all put their
        // visual in `Color(white: 0.12)` at radius 16, inset 24; this was the only one sitting
        // loose on the page background, which is what made it read as a different screen.
        //
        // The figure and the lift rows go in TOGETHER, not separately: the rows are the control and
        // the body is its readout — tapping a lift lights a muscle — and two cards would separate
        // the cause from the effect. One card says they are one instrument.
        //
        // `liftRows` drops from 30 to 22 above, because the card's own bottom padding now supplies
        // part of that separation and 30 inside an edge read as a gap within a gap.
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(Color(white: 0.12))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 24)

            // `minLength` so the dots keep clear of the caption even where the figure has taken
            // all the slack — a bare `Spacer()` collapses to nothing under pressure, which is
            // exactly when the two end up touching.
            Spacer(minLength: 8)

            pageDots

            // 20, MATCHING EVERY OTHER STEP. It was 24, which put this step's dots 4pt further
            // from its button than the five screens either side of it — invisible on its own and
            // visible as a twitch when you tap straight through the flow. The button itself was
            // always right; only the gap above it drifted.
            Spacer()
                .frame(height: OnboardingLayout.dotsToCtaGap)

            continueButton
                .padding(.horizontal, 32)
                .padding(.bottom, OnboardingLayout.ctaBottomInset)
                // Same treatment the shared Continue gets on the concept pages: invisible AND
                // untappable until the sequence lands, because opacity alone leaves a live
                // button under your thumb.
                .opacity(showPicker ? 1 : 0)
                .allowsHitTesting(showPicker)
        }
        .onAppear { runIntro() }
        .onDisappear {
            introTask?.cancel()
            watchdog?.cancel()
            // A decay still stepping would go on writing state after the step is gone.
            flashTask?.cancel()
        }
        .sheet(isPresented: $showCatalog) {
            OnboardingLiftCatalogSheet(selected: $selected, lockedIds: Set(fundamentals.map(\.id)))
        }
        .onAppear {
            AmplitudeService.shared.track(
                .onboardingStepViewed(index: currentPage, name: "lift_selection")
            )
        }
    }

    // MARK: - Figure overlays

    /// Smaller than the Body tab's `MuscleMapFlipButton`, which is sized for a figure that
    /// owns a whole screen. Matches the Lift tab's focused-figure control instead — an 11pt
    /// glyph in a 28pt target — because that is the closer analogue: a compact figure where
    /// the control is an affordance, not furniture.
    /// Names what the figure IS, at its feet, opposite the control that turns it.
    ///
    /// WHY IT CAME BACK, AND WHY IT IS NOT THE CAPTION THAT WAS REMOVED. The old one was a
    /// "COVERAGE" heading sitting above the body before anything had been selected — it labelled
    /// an empty figure, which is the one moment the word means nothing. This sits at the foot,
    /// appears only once the intro has filled the body in, and names a thing the reader has by
    /// then already watched happen. A label after the demonstration is a name; the same label
    /// before it is an instruction.
    ///
    /// AT THE FEET, LEADING-ALIGNED, rather than centred under them. It shared this row with the
    /// flip control until that was removed (2026-12-04) and kept its side; centring it now would
    /// put it under the figure's midline, where it reads as a caption for the whole step rather
    /// than as a key to the shading.
    ///
    /// TWO LINES, "YOUR" OVER "COVERAGE", AND NOT BECAUSE ONE LINE OVERFLOWS. It does not: the row
    /// is capped at 190 and the phrase is about 87 at this size. It is a shape choice. Set on one
    /// line it runs from the figure's left edge to past the gap between its legs — nearly half the
    /// row — and a horizontal bar of type under a standing body reads as a caption for the step.
    /// Stacked it is 54 wide, sits under the left leg alone, and stays a mark beside the figure.
    ///
    /// ACCENT, NOT WHITE. It is naming the amber shading specifically, so it is drawn in the
    /// colour it describes — the flip glyph stays neutral white because it names nothing.
    private var coverageMapLabel: some View {
        VStack(alignment: .leading, spacing: -1) {
            Text("YOUR")
            Text("COVERAGE")
        }
            .font(.system(size: 9, weight: .semibold))
            .tracking(1.1)
            // NEUTRAL AND BRIGHTER, where it was amber at 55%.
            //
            // Two different things were making it loud. The amber gave it the accent colour, so
            // it competed with the shading it was supposed to be NAMING — a key printed in the
            // same ink as the thing it keys. White takes that emphasis away without touching
            // legibility.
            //
            // Having done that, 55% was too faint: the colour had been carrying the visibility,
            // and removing it left the word underlit. 68% white reads more clearly than the
            // amber did while drawing less attention, which is the combination asked for.
            .foregroundStyle(.white.opacity(0.68))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            // One element, so VoiceOver reads it as the label it is rather than as two words in
            // sequence.
            .accessibilityElement()
            .accessibilityLabel("Your coverage. The figure shows which muscles your lifts train.")
    }

    private var figureFlipButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if autoRotate {
                // STOPS AND SQUARES UP. Stopping alone left the figure frozen at whatever
                // arbitrary angle the spin had reached — a three-quarter view that is neither
                // of the two the anatomy is drawn for, and which no later tap could undo,
                // because flipping only ever moves between 0 and 180.
                //
                // Snaps to whichever of those it is already closer to, so the correction is
                // the short way round and reads as settling rather than as being moved.
                autoRotate = false
                figureAngle = nearestFace()
            } else {
                figureAngle = figureAngle == 0 ? 180 : 0
            }
        } label: {
            Image(systemName: "rotate.3d")
                .font(.system(size: 11, weight: .medium))
                // 0.26, down from 0.35. It shares a row with the COVERAGE label now, and an
                // affordance should not be as loud as the label naming what the figure IS —
                // this one says "you can turn it", which is the smaller of the two messages.
                .foregroundStyle(.white.opacity(0.26))
                .rotationEffect(.degrees(-12))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Turn the figure around")
        .accessibilityHint("Drag left or right to rotate freely")
    }

    // MARK: - Lift rows

    /// Two rows of ten cells: the five fundamentals, then five accessories.
    ///
    /// No cards, no borders, no checkmarks. Selection is carried by COLOUR alone — accent when
    /// in, `.white.opacity(0.35)` when out — which is already how `OnboardingFiveLiftsConcept`
    /// shows a lift lighting up, so it needs no explaining. Boxing each one cost most of the
    /// screen and said nothing the colour was not already saying.
    private var liftRows: some View {
        VStack(spacing: 16) {
            HStack(spacing: 4) {
                ForEach(fundamentals, id: \.id) { lift in
                    // TAPPABLE, BUT NOT SELECTABLE. These five cannot be turned off and are
                    // already lit, so a tap changes no state — it only flashes what the lift
                    // trains. Without that they were the only things on the screen that looked
                    // like controls and answered to nothing.
                    //
                    // `isTappable: false` still, which governs the well and the badge: there is
                    // nothing to add here, so neither affordance belongs.
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        beginFlash(lift.id)
                        decayFlash()
                    } label: {
                        // All five rise together on the intro's single curve. Once it lands they
                        // are fully on and stay on — they cannot be deselected.
                        liftCell(icon: lift.icon,
                                 label: ProgramSessionStore.shortName(for: lift.name),
                                 onAmount: introProgress)
                    }
                    .buttonStyle(.plain)
                    .disabled(!showPicker)
                }
            }

            // The accessories and "More Lifts" arrive together once the five have landed.
            // Holding them back keeps the sequence legible: five things lighting up reads as
            // one statement, ten things with half of them inert reads as a grid that is
            // partly broken.
            HStack(spacing: 4) {
                ForEach(suggestedCells, id: \.id) { lift in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        let adding = !selected.contains(lift.id)
                        // ONE TRANSACTION. The colour and the selection have to land in the same
                        // render or the figure shows a frame of amber before the green — see
                        // `beginFlash`. Only the decay happens afterwards.
                        withAnimation(.easeInOut(duration: 0.25)) {
                            if adding {
                                selected.insert(lift.id)
                                beginFlash(lift.id)
                            } else {
                                selected.remove(lift.id)
                                clearFlash()
                            }
                        }
                        if adding { decayFlash() }
                    } label: {
                        liftCell(icon: lift.icon, label: lift.label,
                                 onAmount: selected.contains(lift.id) ? 1 : 0,
                                 isTappable: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .opacity(showPicker ? 1 : 0)
            .allowsHitTesting(showPicker)

            // Where "See more" was, at its size and in its place. Deliberately not a control:
            // the catalog it used to open is gone from onboarding, so this says the library
            // exists without implying it is reachable from here.
            Text("100+ more lifts in the app")
                .font(.inter(size: 14))
                .foregroundStyle(.white.opacity(0.40))
                // Nothing on top — the stack's own 16pt is already the gap to the tiles, and the
                // extra 6 on top of it was what made the caption look stranded. A little
                // underneath instead, so it sits off the page dots rather than against them.
                .padding(.bottom, 6)
                .opacity(showPicker ? 1 : 0)

            // FEATURE FLAG: "See more", disabled 2026-12-04. It opened the full exercise
            // catalog as a sheet, so onboarding could add anything in the app rather than only
            // the six suggestions.
            //
            // THIS WAS THE CATALOG'S ONLY ENTRY POINT. Nothing else presents
            // `OnboardingLiftCatalogSheet`, so with this gone the sheet, `showCatalog` and
            // `catalogExtras` are all unreachable from the flow. They are left in place and
            // still compile — reviving the feature is uncommenting this block.
            //
            // WHAT IT COSTS: a new account can now only start with the five fundamentals plus
            // whichever of the six suggestions they tap. Everything else is added later from the
            // Lift tab, which is where `Your Lifts` is edited anyway.
            //
            // Button {
            //     showCatalog = true
            // } label: {
            //     Text(catalogExtras == 0 ? "See more" : "See more · \(catalogExtras) added")
            //         .font(.inter(size: 14))
            //         .foregroundStyle(Color.appAccent)
            // }
            // .buttonStyle(.plain)
            // .padding(.top, 2)
            // .opacity(showPicker ? 1 : 0)
            // .allowsHitTesting(showPicker)
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Intro

    /// Brings the five up together, then hands the screen over.
    ///
    /// This is the screen's explanation of itself. The body starts dark; the five icons and the
    /// muscles they train brighten together until both sit at their correct level. By the time
    /// it settles, the user has been shown that the shading IS the lifts — which no caption on
    /// the figure managed to say.
    ///
    /// Structured like `OnboardingFiveLiftsConcept` — a `Task` of `withAnimation` steps — but
    /// with one animation instead of a chain, because here the five are one statement rather
    /// than five.
    private func runIntro() {
        guard introProgress == 0 else { return }   // returning from the catalog sheet
        armWatchdog()

        // TURNING FROM THE FIRST FRAME. The spin used to start at the END of the walk below, so
        // the figure sat still for its whole introduction and only began moving once the reader
        // had finished looking at it. Starting here means the quarter turn above is unwinding
        // while the shading comes up — one movement instead of two in sequence.
        startSpin()

        introTask = Task { @MainActor in
            // THE PICKER COMES FIRST NOW, AND THE FIGURE CATCHES UP.
            //
            // It used to be last: a 320ms beat, then the 1.8s shading walk below, then another
            // 160ms, and only then did the controls fade in — about 2.3s during which the screen
            // could not be used. That made this the slowest step in onboarding by a wide margin,
            // and the only one where the wait bought the reader nothing, because the thing they
            // were waiting for was still playing when it ended.
            //
            // Same split as `OnboardingStartingTierStep`: controls on `OnboardingReveal`'s
            // budget, demonstration on its own clock. The walk still runs at full length behind
            // an interactive picker, so it is there for whoever watches it and in nobody's way.
            try? await Task.sleep(for: .milliseconds(OnboardingReveal.totalMilliseconds))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: OnboardingReveal.fade)) { showPicker = true }

            // STEPPED BY HAND, NOT `withAnimation`. This looked like an oversight and is not.
            //
            // `withAnimation` cannot fade the figure. `BullMuscleMapView` is a
            // `UIViewRepresentable`, and SwiftUI does not interpolate state into one — it calls
            // `updateUIView` ONCE with the final value. Worse, the package bakes brightness into
            // vertex colours and swaps the result in whole (`nodes[index].geometry = geo`, no
            // `SCNTransaction`), so whatever arrives is what you see, instantly. That is why the
            // body flashed to full while the code read like a 1.2s fade.
            //
            // Walking the value in steps gives the figure a genuinely new set of weights each
            // time, so every muscle climbs toward ITS OWN level — the abdominals settle partway
            // and stop there, the quads go further — instead of everything snapping to final.
            // The icons read the same value, so the row and the body stay locked together by
            // construction rather than by two animations that happen to share a duration.
            //
            // The package coalesces redraws (`busy` / `pending`), so a step arriving mid-rebuild
            // is dropped rather than queued. Oversupplying frames costs nothing and degrades to
            // a coarser fade on a slower device instead of falling behind.
            let stepCount = Self.introSteps
            let stepNanos = UInt64(Self.introDuration / Double(stepCount) * 1_000_000_000)
            for step in 1...stepCount {
                guard !Task.isCancelled else { return }
                let t = Double(step) / Double(stepCount)
                // easeOut: moves immediately, settles gently. Most of the brightness lands in
                // the first half, which keeps 1.2s from feeling like a wait.
                introProgress = 1 - pow(1 - t, 2)
                try? await Task.sleep(for: .nanoseconds(stepNanos))
            }

            guard !Task.isCancelled else { return }
            introProgress = 1
            watchdog?.cancel()
        }
    }

    private func startSpin() {
        spinStartedAt = Date()
        autoRotate = true
    }

    /// Front (0) or back (180), whichever the spin is nearer to right now.
    ///
    /// Derived from elapsed time rather than read from the scene: `startSpin` sets the figure
    /// turning from `figureAngle` at a known, linear rate, so the current heading is just the
    /// start plus however far it has got. Only ever used to pick between two faces 180 apart,
    /// so even a sizeable error lands on the right one.
    ///
    /// NOT used when a drag stops the spin — there the user put the figure where they wanted
    /// it, and squaring it up would undo that.
    private func nearestFace() -> Double {
        guard let started = spinStartedAt else { return figureAngle }
        let elapsed = Date().timeIntervalSince(started)
        let heading = (figureAngle + 360 * elapsed / Self.spinSecondsPerTurn)
            .truncatingRemainder(dividingBy: 360)
        return (heading > 90 && heading < 270) ? 180 : 0
    }

    /// Mirrors `startSpin` in the muscle-map package: one revolution every 22 seconds.
    /// Hard-coded because the package does not expose it; if that changes, this drifts.
    private static let spinSecondsPerTurn: Double = 22

    /// How long the five take to come up. The dial for this screen's pace.
    private static let introDuration: Double = 1.8

    /// Frames in that fade. 36 over 1.8s is 50ms apart — below the point where stepping is
    /// visible, and well inside what the figure's geometry rebuild can absorb.
    private static let introSteps = 36

    /// Guarantees a way forward even if the sequence above never finishes.
    ///
    /// `OnboardingView.armControlsWatchdog` does this for the concept pages, but it skips
    /// self-managing steps — "pages past the shared button own their own" — so this screen gets
    /// no cover from the parent and has to carry its own. Without it a cancelled or stalled
    /// `introTask` leaves the CTA invisible and untappable, on a flow with no back button and
    /// no skip: a dead end with nothing to discover.
    ///
    /// LESS LOAD-BEARING SINCE THE PICKER MOVED TO THE FRONT — a stall now costs the shading
    /// walk, not the controls. Kept anyway: it is the only thing that finishes `introProgress`,
    /// so without it a stalled task leaves the figure permanently half-lit.
    private func armWatchdog() {
        watchdog?.cancel()
        watchdog = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.4)) {
                introProgress = 1
                showPicker = true
            }
            startSpin()
        }
    }

    private var catalogExtras: Int {
        selected.subtracting(Self.suggestedIds).count
    }

    /// Icon over label. Nothing else.
    ///
    /// Takes the FINAL string. It used to run `ProgramSessionStore.shortName` itself, which
    /// would have quietly re-expanded the hand-picked labels above — the whole point of
    /// "Dips" is that it is already the short form.
    /// `onAmount` is 0...1, not a Bool, so the same cell serves the intro's dissolve and a tap.
    ///
    /// Drawn as the unlit glyph with the lit one cross-faded over it, rather than interpolating
    /// one colour into another. Grey here is `.white.opacity(0.35)` and lit is an opaque accent,
    /// so a colour interpolation would have to blend alpha and hue together and goes muddy in
    /// the middle. Two layers cross-fading stay clean the whole way across — and it means a
    /// tapped accessory warms up instead of snapping.
    /// `isTappable` draws the affordance. The five locked lifts get nothing behind them; the
    /// accessories get a faint rounded well that fills as they come on.
    ///
    /// Without it the row was ten identical flat glyphs, five of which did something when
    /// pressed and five of which did not, with no way to tell which from looking. The well is
    /// also what separates "these are already yours" from "these are available" — a distinction
    /// the screen depends on and was previously making only through brightness, which the intro
    /// fade was simultaneously using to mean something else.
    private func liftCell(
        icon: String,
        label: String,
        onAmount: Double,
        isTappable: Bool = false
    ) -> some View {
        let amount = max(0, min(1, onAmount))
        // BRIGHTER WHEN IT IS TAPPABLE AND OFF, which is the one state that has to read as an
        // invitation. 0.35 is right for the five locked lifts — they are context, already yours,
        // and nothing about them is pressable. The accessories shared that value and inherited
        // its meaning with it: ten flat glyphs at the same brightness, five inert, and the dim
        // ones looked disabled rather than available.
        //
        // The lit state is unchanged, so the gap a tap closes is smaller than it was. That is the
        // intended trade — an off tile that looks switched-off is a worse failure than an on tile
        // that is less dramatic.
        let restingGlyph = isTappable ? 0.62 : 0.35
        let restingLabel = isTappable ? 0.70 : 0.35
        return VStack(spacing: 6) {
            Image(icon)
                .resizable()
                .scaledToFit()
                .frame(width: 38, height: 38)
                .foregroundStyle(.white.opacity(restingGlyph))
                .overlay {
                    Image(icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 38, height: 38)
                        .foregroundStyle(Color.appAccent)
                        .opacity(amount)
                }

            Text(label)
                // 12, AND THE SAME 12 IN BOTH ROWS. At 10 with a 0.65 floor the long accessory
                // labels — "Calf Raises", "Pull Ups" — were scaling down while "Bench" and
                // "Rows" rendered full size, so the two rows looked like different type sizes.
                // 12 fits every label in a 67pt cell without shrinking, so they match by not
                // needing to scale rather than by being told to.
                .font(.inter(size: 12))
                .foregroundStyle(.white.opacity(restingLabel + (0.80 - restingLabel) * amount))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
        // 13, WHERE IT WAS 7. The well has to be tall enough that the badge clears the glyph
        // instead of sitting on it — the badge is pinned to the well's corner, so the well's
        // height is what separates them.
        .padding(.vertical, isTappable ? 13 : 0)
        // BADGE GOES ON AFTER THE PADDING, AND THE ORDER IS THE WHOLE FIX.
        //
        // It was attached above, before `.padding`, which meant `.topTrailing` resolved against
        // the GLYPH STACK rather than against the well — so making the well taller moved the well
        // and left the badge exactly where it had been, sitting on the icon. A SwiftUI overlay
        // aligns to the bounds of whatever it is attached to, and before the padding that is the
        // content; after it, it is the padded well whose corner this is supposed to occupy.
        //
        // Two states, cross-faded rather than swapped: "+" while the lift is out, a check once it
        // is in. The check is the same statement the Lift tab makes when a lift is done for the
        // day, which is where the reader will next see this gesture's result.
        .overlay(alignment: .topTrailing) {
            if isTappable {
                ZStack {
                    badge(systemName: "plus").opacity(1 - amount)
                    badge(systemName: "checkmark").opacity(amount)
                }
                .padding(.top, 6)
                .padding(.trailing, 6)
            }
        }
        .background {
            if isTappable {
                RoundedRectangle(cornerRadius: 10)
                    // Fills toward the accent as the lift comes on, so pressing one is
                    // visibly the same gesture the intro just performed on the five.
                    .fill(Color.appAccent.opacity(0.10 * amount))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(
                                Color.white.opacity(0.14 + 0.26 * amount),
                                lineWidth: 1
                            )
                    }
            }
        }
    }

    private func badge(systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: 14, height: 14)
            .background(Circle().fill(Color.appAccent))
    }

    // MARK: - Chrome

    private var pageDots: some View {
        HStack(spacing: 8) {
            ForEach(0..<totalPages, id: \.self) { index in
                Circle()
                    .fill(index == currentPage ? Color.appAccent : Color.white.opacity(0.3))
                    .frame(width: 8, height: 8)
            }
        }
    }

    /// Label and styling both track whether anything was added, the same way the body-profile
    /// step distinguishes "Continue" from "Use Defaults". Skipping is a legitimate answer here,
    /// so the default state names it rather than looking like a disabled button.
    private var continueButton: some View {
        Button {
            guard !didAdvance else { return }
            didAdvance = true
            commitSelection()
            if currentPage < totalPages - 1 {
                withAnimation(.easeInOut(duration: 0.3)) { currentPage += 1 }
            } else {
                onComplete()
            }
        } label: {
            Text(hasExtras ? "Continue" : "Just the five for now")
                .font(.interSemiBold(size: 16))
                .foregroundStyle(hasExtras ? .black : .white.opacity(0.7))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(hasExtras ? Color.appAccent : Color(white: 0.2))
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Persistence

    /// Appends the chosen accessories to the "Your Lifts" group.
    ///
    /// Append rather than replace, and de-duplicated: the group is seeded with the five, and
    /// overwriting it here would drop them. Nothing is removed, because nothing on this screen
    /// can deselect a fundamental.
    private func commitSelection() {
        AmplitudeService.shared.track(
            .onboardingStepViewed(index: currentPage, name: "lift_selection_committed")
        )
        guard !selected.isEmpty else { return }
        guard let yourLifts = groups.first(where: { $0.groupId == ExerciseGroup.yourLiftsId })
        else { return }

        var ids = yourLifts.exerciseIds
        for id in Self.suggestedIds where selected.contains(id) {
            if !ids.contains(id) { ids.append(id) }
        }
        for id in selected.subtracting(Self.suggestedIds) {
            if !ids.contains(id) { ids.append(id) }
        }
        yourLifts.exerciseIds = ids
        try? modelContext.save()

        // SAVING IS NOT ENOUGH. Without this the entire step wrote to a device-only record:
        // the user picks five accessories, finishes onboarding, and the backend never hears
        // about any of it — so a reinstall or a second device silently gives them the bare five.
        //
        // Matching `GroupEditorView`'s own edit path, which has always synced. `syncGroup`
        // enqueues on failure, so a flaky first-run network is retried rather than dropped.
        Task { await SyncService.shared.syncGroup(yourLifts) }
    }
}

// MARK: - Catalog

/// The full built-in list, for "More exercises".
///
/// Grouped by movement type because 132 flat rows is not a thing anyone reads. The five
/// fundamentals appear but are locked on, so the sheet never contradicts the screen behind it.
private struct OnboardingLiftCatalogSheet: View {
    @Binding var selected: Set<UUID>
    let lockedIds: Set<UUID>

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var sections: [(title: String, rows: [(id: UUID, name: String, icon: String)])] {
        let order: [(ExerciseMovementType, String)] = [
            (.push, "Push"), (.pull, "Pull"), (.squat, "Legs — Squat"),
            (.hinge, "Legs — Hinge"), (.core, "Core"), (.other, "Other"),
        ]
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return order.compactMap { type, title in
            let rows = Exercise.builtInTemplates
                .filter { $0.movementType == type }
                .filter { query.isEmpty || $0.name.lowercased().contains(query) }
                .map { (id: $0.id, name: $0.name, icon: $0.icon) }
            return rows.isEmpty ? nil : (title: title, rows: rows)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.rows, id: \.id) { row in
                            let locked = lockedIds.contains(row.id)
                            let on = locked || selected.contains(row.id)
                            Button {
                                guard !locked else { return }
                                if selected.contains(row.id) { selected.remove(row.id) }
                                else { selected.insert(row.id) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(row.icon)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 24, height: 24)
                                        .foregroundStyle(on ? Color.appAccent : Color.white.opacity(0.4))
                                    Text(row.name)
                                        .foregroundStyle(on ? .white : .white.opacity(0.75))
                                    Spacer()
                                    if on {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(locked ? Color.appAccent.opacity(0.4) : Color.appAccent)
                                    }
                                }
                            }
                            .disabled(locked)
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Search exercises")
            .navigationTitle("Add exercises")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
