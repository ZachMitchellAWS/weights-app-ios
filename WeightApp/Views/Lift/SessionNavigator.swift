//
//  SessionNavigator.swift
//  WeightApp
//
//  The session's grip on the lift you are looking at, pinned to the top of the Lift tab.
//
//  WHAT IT REPLACES. Session state used to be legible from the strength-tier widget that sat here;
//  that widget is hidden (see the experiment note in `CheckInView.body`) and nothing took over its
//  job. The periodic status cards, the sticky banner that appears on scroll and the SESSION badge
//  on the plan chip all appear LATER or ELSEWHERE — nothing was at the top saying "a session is
//  running and this is your place in it", and nothing offered a way onward.
//
//  ONE LIFT AT A TIME, NOT A ROW OF THEM. Two earlier versions put a chip per exercise here. Both
//  were worse, for the same underlying reason — six lifts' worth of detail does not fit in a strip:
//
//    1. Chips with set tiles. Built-in plans run 3 sets (Deload) to 8 (Ladders, Speed / Dynamic),
//       so the strip alone was 20pt on one chip and 70pt on another. A three-lift session ran about
//       150pt past the screen, so the third lift — the thing you most wanted to see — was the thing
//       scrolled away.
//    2. Chips with names only. Better, but still 248pt against 205 available on a 375pt screen, so
//       a three-lift session STILL scrolled, and the tiles had been given up to get there.
//
//  Showing only the selected lift fits everything at a readable size with room left for the action
//  button: the icon, the full name, and the real set plan. The cost is that this no longer doubles
//  as a jump-to-any-lift control — moving through the session is the button's job, which is what it
//  was written for.
//
//  GREY MEANS OFF-PLAN. When the selected lift is not part of today's session the whole row dims
//  and says so. That is the state the old strength-tier widget made legible and the one most worth
//  having back: it is entirely reasonable to wander off a session to add some curls, and without
//  this the Lift tab looked identical whether you were on plan or not. The button turns into
//  Resume at the same moment — see `RailAction`, which already resolves that case.
//
//  THE ACTION BUTTON IS INJECTED, NOT REBUILT. `CheckInView.railButton` and its `RailAction` state
//  machine — advance / cycle / resume / finish, resolved in priority order, amber for all of them
//  except the deliberately quiet `cycle` — were written for the hidden strength-tier widget and
//  have been live-but-unrendered ever since. They stay where they are, because every branch acts on
//  `CheckInView`'s own state (`navigateToTierExercise`, `selectedTab`, the session store). This
//  view just leaves a slot for one.
//
//  IT IS NOT THE SCROLL ANCHOR. `CheckInView` keeps `.id("checkInTop")` and the `sessionRailVisible`
//  measurement on `yourLiftsTray` even though this sits above it. Both have to live on a view that
//  is ALWAYS present, and this one is conditional — move them here and scroll-to-top plus the
//  sticky rail would quietly stop working for everyone not in a session. That failure is invisible:
//  a scroll that goes nowhere and a banner that never appears.
//

import SwiftUI

struct SessionNavigator<Action: View>: View {
    /// Today's lifts in order. Only their completion and identity are read — enough for the pips.
    let items: [ProgramSessionStore.Item]
    /// Which of them is on screen, or nil when the selected lift is outside the session.
    let selectedExerciseId: UUID?
    /// The lift currently on the panel below — not necessarily one the session covers.
    let icon: String
    let name: String
    /// Planned effort keys for this lift, empty when the session does not cover it.
    let sequence: [String]
    let loggedEfforts: [String]
    /// False when the lift on screen is outside today's session. Dims everything.
    let isOnPlan: Bool
    let completedCount: Int
    let totalCount: Int
    /// Opens the full set-plan detail. Nil leaves the control out entirely.
    var onExpand: (() -> Void)?
    /// The session action — `CheckInView.railButton`. Empty is fine; `railAction` is nil whenever
    /// there is nothing worth offering.
    @ViewBuilder var action: () -> Action

    /// Bigger than the chip version's 18, because one lift's icon can afford the room and this is
    /// now the only thing identifying what you are looking at.
    private static var iconSize: CGFloat { 26 }
    /// Also up from 7. The tiles came off the chips for being unreadable at a size six of them
    /// could share; there is one set of them now, so they get a size that can actually be read.
    private static var tileSide: CGFloat { 10 }
    /// Small enough that five of them cost less than the word they sit beside.
    private static var pipSize: CGFloat { 5 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            contentRow
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(white: 0.12))
        )
        // AMBER WHILE ON PLAN, matching `headerBorderColor`'s rule for a live session — the mode is
        // readable before any of the text is. Off plan it drops back with everything else, so the
        // border is part of the same signal rather than contradicting it.
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    isOnPlan ? Color.appAccent.opacity(0.45) : Color.white.opacity(0.1),
                    lineWidth: 1
                )
        )
    }

    // MARK: Header

    /// Label, pips, counter, expand.
    ///
    /// THE PIPS ARE THE POSITION; THE COUNTER IS THE TALLY. With one lift on the row below, "2 OF 3"
    /// says how many are finished but not which one you are standing at — a session where you have
    /// done the first two and one where you skipped ahead to the third read identically. The pips
    /// answer that, and they are the cheapest thing on the widget that can: three facts (done,
    /// here, still to come) in about 30pt.
    ///
    /// They overlap the counter on purpose. Completion is visible in both, which is the redundancy
    /// that makes the pips legible without a legend — you can see two filled dots beside the words
    /// "2 OF 3" and never have to be told what a filled dot means.
    private var header: some View {
        HStack(spacing: 6) {
            Text("SESSION")
                .font(.system(size: 8, weight: .bold))
                .tracking(1)
                .foregroundStyle(isOnPlan ? Color.appAccent : .white.opacity(0.35))

            pips

            Text("\(completedCount) OF \(totalCount)")
                .font(.system(size: 8, weight: .bold))
                .tracking(1)
                .foregroundStyle(.white.opacity(0.35))

            Spacer(minLength: 0)

            if let onExpand {
                // IN THE HEADER, SO IT COSTS NO WIDTH BELOW. Sitting beside the action button it
                // took ~34pt out of the row that holds the name and the tiles — the two things this
                // widget is for. Up here it shares a line that was otherwise empty on the right.
                Button(action: onExpand) {
                    Image(systemName: "rectangle.expand.diagonal")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.4))
                        // Mirrored to match the control in the focused lift card's corner, so the
                        // two read as the same gesture on two different cards.
                        .scaleEffect(x: -1, y: 1)
                        .frame(width: 30, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
    }

    /// One dot per lift, in session order.
    ///
    /// THREE STATES, AND CURRENT OUTRANKS DONE — the same rule the chip version used, for the same
    /// reason: you can finish bench and still be standing at the bench, and the pip has to agree
    /// with the row underneath it about where you are.
    ///
    /// The current pip is a RING rather than a bigger dot. Scaling it up shifted the row's height
    /// and made the pips jostle as the session advanced; an outline is the same size as a fill.
    ///
    /// NOT TAPPABLE, deliberately. At 5pt they would need a 20pt hit area each, which is 80pt of
    /// invisible target across a header that also holds the expand control — too easy to catch by
    /// accident. If jumping between lifts is wanted back, this is where it should go, but it needs
    /// visible targets to be worth it.
    private var pips: some View {
        HStack(spacing: 3) {
            ForEach(items) { item in
                let isCurrent = item.exerciseId == selectedExerciseId
                Group {
                    if isCurrent {
                        Circle()
                            .strokeBorder(Color.appAccent, lineWidth: 1.5)
                    } else if item.isComplete {
                        Circle().fill(Color.appAccent.opacity(0.75))
                    } else {
                        Circle().fill(Color.white.opacity(0.2))
                    }
                }
                .frame(width: Self.pipSize, height: Self.pipSize)
            }
        }
    }

    // MARK: Content

    private var contentRow: some View {
        HStack(spacing: 9) {
            Image(icon)
                .resizable()
                .scaledToFit()
                .frame(width: Self.iconSize, height: Self.iconSize)
                .foregroundStyle(isOnPlan ? Color.appAccent : .white.opacity(0.3))

            Text(name)
                .font(.bebasNeue(size: 19))
                .foregroundStyle(isOnPlan ? .white : .white.opacity(0.4))
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            if isOnPlan, !sequence.isEmpty {
                EffortSquares(
                    sequence: sequence,
                    loggedEfforts: loggedEfforts,
                    side: Self.tileSide,
                    spacing: 3,
                    radius: 2
                )
                // THE NAME IS WHAT GIVES, NOT THE STRIP — and it has to be that way round whether
                // we like it or not. `EffortSquares` is fixed `frame(width:height:)` per tile, so
                // it is rigid: it cannot compress, it can only be clipped. A `layoutPriority(-1)`
                // was tried here and did nothing for exactly that reason.
                //
                // It fits regardless. Worst case on a 375pt screen is an 8-set plan (101pt) under
                // "Overhead Press", and the name's `minimumScaleFactor` takes it from 110 to 77 —
                // 306pt of the 319 available, button included.
            } else if !isOnPlan {
                // SAYS WHY IT IS GREY. Dimming alone is a signal with no explanation, and "this
                // lift is not in your session" is a sentence the user can act on — the Resume
                // button beside it is the action.
                Text("NOT IN SESSION")
                    .font(.system(size: 8, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.3))
                    .lineLimit(1)
                    .fixedSize()
            }

            Spacer(minLength: 6)

            action()
        }
        .frame(minHeight: Self.iconSize)
    }
}
