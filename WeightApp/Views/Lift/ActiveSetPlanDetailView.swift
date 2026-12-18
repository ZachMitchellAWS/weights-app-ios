//
//  ActiveSetPlanDetailView.swift
//  WeightApp
//
//  The active Smart Session, opened out. Read-only.
//
//  NOTHING HERE IS A CONTROL except Done and the figures' orientation toggle. No log button, no end
//  session, no tap-to-select a lift. The Lift tab does all of that and does it better, two taps
//  away; this is the view you open to see the whole session at once, and a read-only screen can
//  state things a working one has to leave room to change.
//
//  NO TIME ANYWHERE. No timer, no elapsed, no remaining. The store knows when the session started
//  and showing it would turn this into a clock you are racing — which is the one reading this app
//  deliberately does not offer.
//
//  TWO CARDS, EACH FULL WIDTH, in `LiftDetailView`'s card style — same surface, radius, inset and
//  gap, same gold Done. The two sheets open from adjacent cards on the same tab and would look like
//  different apps if they diverged.
//
//  ORDER IS BY PRIORITY, NOT BY POSITION. Progress-set lifts first, then by planned set count. The
//  session prescribes no order — lifts can be done in any sequence — so there is deliberately no
//  "now" marker, no highlighted row and no dimming. What a row says about itself is how far through
//  it is, and nothing else.
//
//  THE BODY MAP IS THE POINT OF THE SECOND CARD. Two figures, before and after, on one scale with
//  an arrow between them: the only place in the app that shows what a session is FOR rather than
//  what it contains.
//
//  BEFORE, NOT NOW, and that is the whole reason this card works. A "now" figure already includes
//  the sets logged in this session, so halfway through a workout the two bodies have converged and
//  the arrow points at almost no difference — the card is at its least informative exactly when it
//  is most likely to be open. Anchoring the left figure to the session's start makes the pair show
//  the session's entire effect at every moment of it, including the last.
//
//  This is the ONLY place that reads a historical body. The Body tab's figure is deliberately
//  current and stays that way. Both projections are real arithmetic on the real heat model — see
//  `CheckInView.setPlanDetailWeights`.
//

import SwiftUI
import BullMuscleMap

struct ActiveSetPlanDetailView: View {
    let items: [ProgramSessionStore.Item]
    /// Per-region 0...1 brightness as it was BEFORE this session started — see
    /// `CheckInView.setPlanDetailWeights` for how the session's own sets are excluded.
    let beforeWeights: [String: Float]
    /// The same body with the session finished: what has been logged plus what is still planned.
    let afterWeights: [String: Float]

    @Environment(\.dismiss) private var dismiss

    @State private var figureAngle: Double = 0
    /// Angle the current drag started from, and the flag that it has been claimed. Nil between
    /// drags — see `figureDrag`.
    @State private var dragAnchor: Double?
    /// True until a hand lands on the figures. Never returns to true for the life of the sheet.
    @State private var autoSpinning = true
    @State private var beforeReady = false
    @State private var afterReady = false

    private static let surface = Color(white: 0.12)
    private static let cardRadius: CGFloat = 20
    private static let cardPadding: CGFloat = 14
    private static let screenInset: CGFloat = 20

    private static let tileSide: CGFloat = 14
    private static let tileSpacing: CGFloat = 5
    /// 14, DOWN FROM 16 — 6pt across the three gaps between four lifts.
    ///
    /// TAKEN FROM HERE BECAUSE IT CARRIES NO INFORMATION. The rows are already separated by their
    /// ringed icons and the connector between them; the gap is only breathing room, and 2pt of it
    /// is invisible next to a 50pt icon. The alternatives all cost something that is being read —
    /// the tiles, the figure, or the rationale's second line.
    private static let rowGap: CGFloat = 14

    private static let figureWidth: CGFloat = 138
    /// 234, DOWN FROM 238. The remaining 4pt of the ~10 asked for, and the figure is the one place
    /// left where 4pt changes nothing: the mesh is fitted with headroom, so a 1.7% shorter well
    /// renders a figure about 2pt shorter inside it.
    private static let figureHeight: CGFloat = 234

    // MARK: Derived

    /// Progress-set lifts first, then most planned sets to least.
    ///
    /// THE NAME TIEBREAK IS NOT DECORATION. `sort` is not stable in Swift, so two lifts with the
    /// same planned count could swap places between redraws with nothing on screen to explain it.
    private var orderedItems: [ProgramSessionStore.Item] {
        items.sorted { lhs, rhs in
            let lhsProgress = LiftMomentum.sequenceHasProgressSet(lhs.sequence)
            let rhsProgress = LiftMomentum.sequenceHasProgressSet(rhs.sequence)
            if lhsProgress != rhsProgress { return lhsProgress }
            if lhs.sequence.count != rhs.sequence.count {
                return lhs.sequence.count > rhs.sequence.count
            }
            return lhs.exerciseName < rhs.exerciseName
        }
    }

    private var plannedSets: Int { items.reduce(0) { $0 + $1.sequence.count } }

    /// Sets logged, counted off the efforts rather than `loggedSets`.
    ///
    /// CLAMPED PER LIFT. `loggedEfforts` can exceed the plan — a seventh set on a six-set plan,
    /// which the store records honestly — and an unclamped total would print "19 of 18 sets" and
    /// overfill the bar.
    private var loggedSets: Int {
        items.reduce(0) { $0 + min($1.loggedEfforts.count, $1.sequence.count) }
    }

    private var progress: Double {
        plannedSets > 0 ? Double(loggedSets) / Double(plannedSets) : 0
    }

    // MARK: Body

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.10), .black],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    doneRow
                    sessionCard
                    bodyMapCard
                    legendCard
                }
                .padding(.horizontal, Self.screenInset)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
        }
        .preferredColorScheme(.dark)
        // Keyed on both figures being up, so the task starts once and only when there are two
        // bodies to turn.
        .task(id: bothFiguresReady) {
            guard bothFiguresReady else { return }
            await autoSpin()
        }
    }

    private var doneRow: some View {
        HStack {
            Spacer()
            Button { dismiss() } label: {
                Text("Done")
                    .font(.interSemiBold(size: 15))
                    .foregroundStyle(Color.appAccent)
                    .padding(.leading, 14)
                    .frame(height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(height: 13)
    }

    // MARK: Card 1 — the session

    private var sessionCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("SMART SESSION")
                .font(.system(size: 12.5, weight: .bold))
                .tracking(1.6)
                .foregroundStyle(Color.appAccent)

            Text("TODAY'S SESSION")
                .font(.bebasNeue(size: 38))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.top, 2)

            progressBar
                .padding(.top, 12)

            Text("\(loggedSets) of \(plannedSets) sets")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
                .padding(.top, 6)

            VStack(spacing: Self.rowGap) {
                ForEach(Array(orderedItems.enumerated()), id: \.element.id) { index, item in
                    liftRow(item, isLast: index == orderedItems.count - 1)
                }
            }
            .padding(.top, 18)
        }
        .padding(Self.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: Self.cardRadius)
                .fill(Self.surface)
        )
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.1))
                    .frame(height: 4)
                if progress > 0 {
                    Capsule()
                        .fill(Color.appAccent)
                        .frame(width: geo.size.width * min(progress, 1), height: 4)
                }
            }
        }
        .frame(height: 4)
    }

    /// Ringed icon and connector, name and reason, tiles.
    ///
    /// THE CONNECTOR IS DRAWN BY THE ROW ABOVE IT, as an overlay hanging off the icon's bottom edge
    /// into the gap below. A single line behind the whole stack would have to know where the first
    /// and last circles sit, which means restating the row's internal geometry outside the row;
    /// this way `rowGap` is the only number the two share.
    private func liftRow(_ item: ProgramSessionStore.Item, isLast: Bool) -> some View {
        let complete = item.loggedEfforts.count >= item.sequence.count

        return HStack(alignment: .top, spacing: 12) {
            LiftRingIcon(icon: item.icon)
                .overlay(alignment: .bottom) {
                    if !isLast {
                        Rectangle()
                            .fill(Color.appAccent.opacity(0.3))
                            .frame(width: 1, height: Self.rowGap)
                            .offset(y: Self.rowGap)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if complete {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .black))
                            .foregroundStyle(.black)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Color.appAccent))
                            // Punches the badge out of the ring rather than letting the two
                            // outlines touch and read as one shape.
                            .overlay(Circle().strokeBorder(Self.surface, lineWidth: 1.5))
                            .offset(x: 3, y: 2)
                    }
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.exerciseName)
                    .font(.bebasNeue(size: 20))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                // The generator's own line, verbatim, from the same field the Smart Session card
                // reads — so the two cannot give different reasons for the same lift. Two lines
                // allowed because "Back is due" and "Worked recently, keeping it ticking over" are
                // both plausible outputs and the long one must not truncate.
                Text(item.rationale)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            // ONE TILE PER PLANNED SET, filled where logged and outlined where not — the app's
            // established strip, at 14pt here against 11 on the lift sheet and 10 in the navigator.
            //
            // A FILLED TILE SHOWS THE EFFORT THAT HAPPENED, not the one planned. That is
            // `EffortSquares`' documented behaviour and deliberate: a session that deviated shows
            // it rather than pretending it complied, and the outlines ahead still carry the plan.
            EffortSquares(
                sequence: item.sequence,
                loggedEfforts: item.loggedEfforts,
                side: Self.tileSide,
                spacing: Self.tileSpacing,
                radius: 3
            )
            .fixedSize()
        }
    }

    // MARK: Card 2 — body map

    private var bodyMapCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Text("BODY MAP")
                    .font(.bebasNeue(size: 22))
                    .foregroundStyle(.white)

                Spacer(minLength: 8)

                scale
            }

            HStack(alignment: .center, spacing: 8) {
                figureColumn(
                    weights: beforeWeights,
                    label: "START OF SESSION",
                    labelColor: .white.opacity(0.6),
                    ready: $beforeReady
                )

                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.appAccent)

                figureColumn(
                    weights: afterWeights,
                    label: "AFTER THIS SESSION",
                    labelColor: Color.appAccent,
                    ready: $afterReady
                )
            }
            .frame(maxWidth: .infinity)
            // ONE GESTURE FOR BOTH FIGURES, on the row rather than on either of them. Each panel
            // has its own pan recogniser and they are both suppressed (`allowsHitTesting(false)`):
            // left on, a drag would turn whichever figure it landed on and leave the other facing
            // the old way, which is the one thing a side-by-side comparison must not do.
            //
            // `contentShape` IS WHAT MAKES THE DRAG REACHABLE, and without it the gesture silently
            // did nothing. A `HStack` has no hit area of its own — only its children do — and both
            // figures had hit testing switched off, so there was nothing left in the row for a
            // finger to land on. The row had to be given a shape before it could be dragged.
            .contentShape(Rectangle())
            .gesture(figureDrag)
            .accessibilityElement()
            .accessibilityLabel("Body map, before and after this session")
            .accessibilityHint("Drag left or right to turn both figures")
        }
        .padding(Self.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: Self.cardRadius)
                .fill(Self.surface)
        )
    }

    /// The Body tab's Due -> Worked key, five squares, as the paywall preview card draws it — same
    /// step count, radius and ramp, so a reader who learned the scale there reads it here.
    private var scale: some View {
        HStack(spacing: 5) {
            Text("Due")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.45))

            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { step in
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(LiftMomentum.tint(Double(step) / 4.0,
                                                toward: MuscleMapReading.redOrangeRamp))
                        .frame(width: 10, height: 10)
                }
            }

            Text("Worked")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.45))
        }
    }

    /// STATIC AND UNCROPPED. No auto-rotation and no clipping: these two bodies are being compared,
    /// and two figures turning independently cannot be. `restingAngle` is driven only by the
    /// orientation control, which moves both at once.
    private func figureColumn(
        weights: [String: Float],
        label: String,
        labelColor: Color,
        ready: Binding<Bool>
    ) -> some View {
        VStack(spacing: 7) {
            MuscleMapPanel(
                reading: .training,
                weights: weights,
                selectedRegion: .constant(nil),
                background: Self.surface,
                restingAngle: figureAngle,
                locksSelection: false,
                autoRotate: false,
                onFirstDraw: { ready.wrappedValue = true },
                // ALWAYS INSTANT. Both the idle spin and a drag set the angle every frame, and
                // the package's 0.45s ease would restart on each of them — the figure would trail
                // its own target continuously rather than sitting on it. Nothing on this screen
                // sets the angle in one jump any more, so there is nothing left to ease.
                animatesAngle: false
            )
            .frame(width: Self.figureWidth, height: Self.figureHeight)
            .opacity(ready.wrappedValue ? 1 : 0)
            .animation(.easeOut(duration: 0.25), value: ready.wrappedValue)
            // A stray tap must not select a muscle on one body and leave the other unmarked, and
            // a drag must not turn one figure away from the other.
            .allowsHitTesting(false)

            Text(label)
                .font(.system(size: 8.5, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(labelColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    /// Drag to turn both figures together.
    ///
    /// SAME SENSITIVITY AS THE PACKAGE'S OWN PAN, which applies `yaw += move.x * 0.009` radians —
    /// 0.516 degrees per point. Matching it means the figures here turn at exactly the rate they do
    /// on the Body tab and the Lift tab, so the gesture does not have to be relearned.
    ///
    /// HORIZONTAL ONLY, AND IT DECIDES ON THE FIRST FRAME IT SEES. The card lives in a vertical
    /// `ScrollView`, and a drag claimed on a downward swipe would eat the scroll. The package
    /// declines vertical pans for the same reason in `gestureRecognizerShouldBegin`; this is the
    /// SwiftUI equivalent — once `dragAnchor` is set the drag is ours, and if the first movement is
    /// vertical it never gets set and the scroll view keeps the gesture.
    ///
    /// NO ZOOM, deliberately: the two figures are being compared at a fixed size, and a pinch would
    /// let one be read at a scale the other is not.
    private var figureDrag: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                if dragAnchor == nil {
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    dragAnchor = figureAngle
                    // A HAND ON THE FIGURE ENDS THE SPIN, PERMANENTLY. The Lift tab's focused
                    // figure does the same and for the reason stated there: without it the next
                    // unrelated redraw restarts the rotation underneath the drag, and the figure
                    // creeps away from where it was left.
                    autoSpinning = false
                }
                guard let anchor = dragAnchor else { return }
                figureAngle = anchor + value.translation.width * Self.degreesPerPoint
            }
            .onEnded { _ in dragAnchor = nil }
    }

    /// 0.009 radians per point, in degrees — the package's `orbit` constant.
    private static let degreesPerPoint: Double = 0.009 * 180 / .pi

    /// Turns both figures slowly, in lockstep, until someone touches them.
    ///
    /// DRIVEN FROM THE SHARED ANGLE RATHER THAN THE PACKAGE'S `autoRotate`, which is the whole
    /// reason this exists. Setting `autoRotate` on both panels gives each its own `SCNAction`, and
    /// an action only advances while its scene's clock runs — each figure bakes its own geometry and
    /// unpauses when that finishes, so the one that decodes second starts its spin late and holds a
    /// permanent phase offset for as long as the sheet is open. Two bodies meant to be compared,
    /// facing different ways. Driving one `figureAngle` makes them identical by construction.
    ///
    /// STARTS ONLY WHEN BOTH HAVE DRAWN, for the same reason: beginning while one figure is still a
    /// blank panel would hand it a head start it could never give back.
    ///
    /// 360 DEGREES IN 22 SECONDS, which is the package's own `startSpin` duration — the figure turns
    /// at the rate it does on the Body tab and the welcome screen, not at a rate invented here.
    private static let spinSecondsPerTurn: Double = 22
    private static let frameSeconds: Double = 1.0 / 60
    private static var spinDegreesPerFrame: Double {
        360 / spinSecondsPerTurn * frameSeconds
    }

    private var bothFiguresReady: Bool { beforeReady && afterReady }

    private func autoSpin() async {
        while !Task.isCancelled, autoSpinning {
            try? await Task.sleep(nanoseconds: UInt64(Self.frameSeconds * 1_000_000_000))
            // A drag owns the angle while it lasts, and ends the spin on its first frame — so this
            // only has to avoid fighting it for the one tick in between.
            guard autoSpinning, dragAnchor == nil else { continue }
            figureAngle += Self.spinDegreesPerFrame
        }
    }


    // MARK: Card 3 — the set-tile legend

    /// What the colours on every strip above actually mean.
    ///
    /// THE ONE THING THIS SCREEN SHOWED WITHOUT EXPLAINING. Four hues appear on the session card's
    /// strips and nothing on the sheet said which was which — a reader who has not logged a set
    /// cannot know that purple is heavier than teal, and the order is not guessable from the
    /// colours themselves. Everything else here is self-describing; this was the gap.
    ///
    /// NO HEADING, which is what keeps it thin. A tile beside its own name is already a legend, and
    /// a title over four labelled swatches would be a third line explaining a line that explains
    /// itself. It is the only card on the sheet without one, deliberately — annotation rather than
    /// content.
    ///
    /// REDLINE OMITTED. `ProgramEffort.order` carries five, and "Near Max" sits between Hard and
    /// Progress — but no built-in plan in the catalogue uses it, so it cannot appear on any strip
    /// above. A legend entry for a colour that is not on screen is a key to nothing.
    private var legendCard: some View {
        HStack(spacing: 0) {
            ForEach(Self.legendKeys, id: \.self) { key in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(ProgramEffort.color(key))
                        .frame(width: Self.tileSide, height: Self.tileSide)

                    // NAMED FROM `plannedEffort`, not from a literal — the same function the
                    // projection weights these keys with. A legend whose words are typed by hand is
                    // the one that ends up disagreeing with the thing it describes.
                    Text(LiftMomentum.plannedEffort(forKey: key).label)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, Self.cardPadding)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: Self.cardRadius)
                .fill(Self.surface)
        )
    }

    /// FILLED, NOT OUTLINED. On the strips above, filled means logged and outlined means planned —
    /// so a legend of outlines would key "not done yet" rather than keying the colour. The solid
    /// tile is the colour at full strength, which is what the entry names.
    ///
    /// Order is `ProgramEffort.order`'s, minus redline: easiest to hardest, left to right, which is
    /// also the order a Standard plan's own strip runs in.
    private static let legendKeys = ["easy", "moderate", "hard", "pr"]
}


// MARK: - Developer preview

/// `ActiveSetPlanDetailView` on invented data, for the More tab's developer section.
///
/// FAKE EVERYTHING, READ NOTHING. No store, no query, no live session — so it looks the same on a
/// fresh install as mid-workout, which is what makes it a screenshot surface as well as a layout
/// check. The real screen only exists while a session is running, which is a terrible thing for a
/// screenshot to depend on.
///
/// A SNAPSHOT MID-WORKOUT. Two lifts finished, one part way, one untouched — so every state the
/// card draws is on screen at once: two gold check badges, a partly filled strip, a row of bare
/// outlines, and plan shapes of six, five, four and three tiles in four different colour mixes.
struct ActiveSetPlanDetailDevPreview: View {
    /// Row order on screen is NOT this order — `orderedItems` floats progress-set lifts to the top,
    /// then sorts by planned count. Written in the session's own order so the data reads as a plan.
    private static func mockItems() -> [ProgramSessionStore.Item] {
        [
            ProgramSessionStore.Item(
                exerciseId: Exercise.deadliftsId,
                exerciseName: "Deadlifts",
                shortName: "Deadlifts",
                icon: "DeadliftIcon",
                setPlanId: SetPlan.standardId,
                planName: "Standard",
                // The real Standard sequence from `SetPlan.builtInPlans`.
                sequence: ["easy", "easy", "moderate", "moderate", "hard", "pr"],
                rationale: "Ready for a new best.",
                loggedEfforts: ["easy", "easy", "moderate", "moderate", "hard", "pr"],
                loggedSets: 6,
                completedAt: Date(timeIntervalSinceNow: -2_700)
            ),
            ProgramSessionStore.Item(
                exerciseId: Exercise.benchPressId,
                exerciseName: "Bench Press",
                shortName: "Bench",
                icon: "BenchPressIcon",
                setPlanId: UUID(),
                planName: "Volume",
                sequence: ["easy", "moderate", "moderate", "moderate", "hard"],
                rationale: "Build volume.",
                loggedEfforts: ["easy", "moderate", "moderate", "moderate", "hard"],
                loggedSets: 5,
                completedAt: Date(timeIntervalSinceNow: -900)
            ),
            ProgramSessionStore.Item(
                exerciseId: Exercise.overheadPressId,
                exerciseName: "Overhead Press",
                shortName: "OH Press",
                icon: "OverheadPressIcon",
                setPlanId: SetPlan.deloadId,
                planName: "Deload",
                sequence: ["easy", "easy", "easy", "easy"],
                rationale: "Worked recently. Easy volume.",
                // Two of four: the lift being worked through right now.
                loggedEfforts: ["easy", "easy"],
                loggedSets: 2
            ),
            ProgramSessionStore.Item(
                exerciseId: Exercise.barbellRowId,
                exerciseName: "Barbell Rows",
                shortName: "Rows",
                icon: "BarbellRowIcon",
                setPlanId: SetPlan.maintenanceId,
                planName: "Maintenance",
                sequence: ["moderate", "moderate", "hard"],
                rationale: "Back is due.",
                // Untouched, and the reason the right-hand figure's back lights up.
                loggedEfforts: []
            ),
        ]
    }

    /// Heat per lift at the session's START, keyed by exercise id.
    ///
    /// ALIGNED WITH THE RATIONALES, so the left figure tells the same story the rows do: the press
    /// says "worked recently" and is the one bright area, the rows say "back is due" and are the
    /// coldest thing on the body, and the two the plan is pushing sit in between. A uniformly dim
    /// body would contradict four lines of copy sitting directly above it.
    ///
    /// WHAT THESE NUMBERS IMPLY, because it is not what I first assumed. Heat is a sum of
    /// `effort.weight * decay(daysAgo)` clamped to 1, and a Standard deadlift session is 2.65 raw —
    /// so it stays CLAMPED AT 1.0 for about a week and only falls off after day nine. A heat of
    /// ~0.2 therefore means roughly thirteen days since that lift, not "a few days". The earlier
    /// version of this comment claimed the latter and was simply wrong about the model.
    private static func startHeat() -> [UUID: Double] {
        [
            Exercise.overheadPressId: 0.55,   // ~6 days: "Worked recently"
            Exercise.benchPressId:    0.25,   // ~12 days
            Exercise.deadliftsId:     0.22,   // ~13 days
            Exercise.barbellRowId:    0.08,   // ~13+ days: "Back is due"
        ]
    }

    /// Heat per lift once the session is finished.
    ///
    /// THE WHOLE PLAN COUNTS, finished or not — that is what the right-hand figure means. Summed
    /// from the same sequences the rows draw, through the same `plannedEffort` weights
    /// `CheckInView` projects with, and saturated the same way `heatByExercise` saturates. A
    /// single session lands around 0.6-0.75 since the stricter scoring of 2026-12-14; it no longer
    /// maxes a lift out on its own. (This preview adds plan to nothing, unlike the live view.)
    private static func finishHeat() -> [UUID: Double] {
        var heat: [UUID: Double] = [:]
        for item in mockItems() {
            heat[item.exerciseId] = LiftMomentum.saturate(item.sequence.reduce(0.0) {
                $0 + LiftMomentum.plannedEffort(forKey: $1).weight
            })
        }
        return heat
    }

    /// BOTH MAPS GO THROUGH THE REAL FUNCTION, which is the only reason this preview can be trusted
    /// as a render of anything.
    ///
    /// They were hand-written per region first, and checking those numbers against
    /// `muscle_involvement.json` found two overstated by more than half a band — the deadlift was
    /// credited with working upper glutes and central quads about as hard as glute max, when the
    /// data has both near stabiliser — and EIGHT regions these four lifts genuinely work left
    /// entirely dark: brachialis, lower traps, inner quads, brachioradialis, adductors, rotator
    /// cuff, serratus, obliques. The real body is fuller than the one I invented, which is the
    /// failure mode of inventing it.
    ///
    /// `regionWeights` applies the eased curve, the involvement multiplier and the perceptual
    /// transform itself, so passing heat is all that is needed — and the preview now cannot drift
    /// from the asset when the involvement data changes.
    var body: some View {
        ActiveSetPlanDetailView(
            items: Self.mockItems(),
            beforeWeights: MuscleActivation.regionWeights(heat: Self.startHeat()),
            afterWeights: MuscleActivation.regionWeights(heat: Self.finishHeat())
        )
    }
}
