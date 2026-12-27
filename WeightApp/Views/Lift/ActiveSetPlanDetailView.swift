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

    // The card metrics, the body-map card (figures, drag, spin) and the legend live in
    // `SessionDetailComponents.swift` since 2026-12-19, moved there unchanged so the Session tab's
    // cards can share them. This screen is drawn exactly as before.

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
                    SessionBodyMapCard(beforeWeights: beforeWeights, afterWeights: afterWeights)
                    SessionEffortLegendCard()
                }
                .padding(.horizontal, SessionDetailStyle.screenInset)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
        }
        .preferredColorScheme(.dark)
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
        SessionDetailStyle.card(
            VStack(alignment: .leading, spacing: 0) {
                SessionDetailTitle(mode: ProgramSessionStore.shared.mode)

                SessionDetailProgressBar(progress: progress)
                    .padding(.top, 12)

                Text("\(loggedSets) of \(plannedSets) sets")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.top, 6)

                VStack(spacing: SessionDetailStyle.rowGap) {
                    ForEach(Array(orderedItems.enumerated()), id: \.element.id) { index, item in
                        liftRow(item, isLast: index == orderedItems.count - 1)
                    }
                }
                .padding(.top, 18)
            }
        )
    }

    /// Ringed icon and connector, name and reason, tiles.
    private func liftRow(_ item: ProgramSessionStore.Item, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            SessionRowIcon(
                icon: item.icon,
                complete: item.loggedEfforts.count >= item.sequence.count,
                isLast: isLast
            )

            // NAME AND TILES SHARE THE TOP LINE; the reason runs the full width beneath them
            // (2026-12-19). In its own column between icon and tiles it truncated at two lines
            // while the space under the tiles sat empty.
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 6) {
                    Text(item.exerciseName)
                        .font(.bebasNeue(size: 20))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Spacer(minLength: 6)

                    // ONE TILE PER PLANNED SET, filled where logged and outlined where not — the
                    // app's established strip, at 14pt here against 11 on the lift sheet and 10 in
                    // the navigator.
                    //
                    // A FILLED TILE SHOWS THE EFFORT THAT HAPPENED, not the one planned. That is
                    // `EffortSquares`' documented behaviour and deliberate: a session that deviated
                    // shows it rather than pretending it complied, and the outlines ahead still
                    // carry the plan.
                    EffortSquares(
                        sequence: item.sequence,
                        loggedEfforts: item.loggedEfforts,
                        side: SessionDetailStyle.tileSide,
                        spacing: SessionDetailStyle.tileSpacing,
                        radius: 3
                    )
                    .fixedSize()
                }

                // The generator's own line, verbatim, from the same field the Smart Session card
                // reads — so the two cannot give different reasons for the same lift. No line
                // limit now that it has the card's width.
                Text(item.rationale)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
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
