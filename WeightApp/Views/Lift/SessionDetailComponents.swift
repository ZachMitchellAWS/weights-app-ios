//
//  SessionDetailComponents.swift
//  WeightApp
//
//  The pieces of `ActiveSetPlanDetailView`, lifted out so the Session tab's planning and underway
//  cards can be drawn in the same style (2026-12-19).
//
//  MOVED, NOT REDRAWN. Every value and every comment below came out of `ActiveSetPlanDetailView`
//  unchanged, and that view now builds itself from these, so the sheet looks exactly as it did.
//  The point of sharing them is that the sheet and the Session tab cannot drift apart: change a
//  radius or the spin rate here and both move together.
//

import SwiftUI
import BullMuscleMap

/// The sheet's card metrics. `LiftDetailView`'s card style — same surface, radius, inset and gap.
enum SessionDetailStyle {
    static let surface = Color(white: 0.12)
    static let cardRadius: CGFloat = 20
    static let cardPadding: CGFloat = 14
    static let screenInset: CGFloat = 20

    static let tileSide: CGFloat = 14
    static let tileSpacing: CGFloat = 5
    /// 14, DOWN FROM 16 — 6pt across the three gaps between four lifts.
    ///
    /// TAKEN FROM HERE BECAUSE IT CARRIES NO INFORMATION. The rows are already separated by their
    /// ringed icons and the connector between them; the gap is only breathing room, and 2pt of it
    /// is invisible next to a 50pt icon. The alternatives all cost something that is being read —
    /// the tiles, the figure, or the rationale's second line.
    static let rowGap: CGFloat = 14

    /// The card background every piece here sits on.
    static func card<S: View>(_ content: S) -> some View {
        content
            .padding(cardPadding)
            .background(
                RoundedRectangle(cornerRadius: cardRadius)
                    .fill(surface)
            )
    }
}

// MARK: - Kicker and title

/// "SMART SESSION" over "TODAY'S SESSION", the head of the sheet's session card.
struct SessionDetailTitle: View {
    /// All Lifts sessions say so in the kicker; Tier Lifts keeps the original wording, since
    /// that is what every session was before modes existed.
    var mode: SessionMode = .tier

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(mode == .all ? "SMART SESSION · ALL LIFTS" : "SMART SESSION")
                .font(.system(size: 12.5, weight: .bold))
                .tracking(1.6)
                .foregroundStyle(Color.appAccent)

            Text("TODAY'S SESSION")
                .font(.bebasNeue(size: 38))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.top, 2)
        }
    }
}

// MARK: - Progress

/// The sheet's 4pt gold bar.
struct SessionDetailProgressBar: View {
    let progress: Double

    var body: some View {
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
}

// MARK: - Row icon

/// The ringed lift icon with the connector down to the next row and, once the lift is done, the
/// gold check badge.
///
/// THE CONNECTOR IS DRAWN BY THE ROW ABOVE IT, as an overlay hanging off the icon's bottom edge
/// into the gap below. A single line behind the whole stack would have to know where the first
/// and last circles sit, which means restating the row's internal geometry outside the row;
/// this way `rowGap` is the only number the two share.
///
/// `connectorLength` is the gap to the next ring. The sheet's rows are exactly ring-high, so it
/// is `rowGap`; a row that grows below its ring (the Session tab's, while editing) passes more.
struct SessionRowIcon: View {
    let icon: String
    let complete: Bool
    let isLast: Bool
    var connectorLength: CGFloat = SessionDetailStyle.rowGap

    var body: some View {
        LiftRingIcon(icon: icon)
            .overlay(alignment: .bottom) {
                if !isLast {
                    Rectangle()
                        .fill(Color.appAccent.opacity(0.3))
                        .frame(width: 1, height: connectorLength)
                        .offset(y: connectorLength)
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
                        .overlay(Circle().strokeBorder(SessionDetailStyle.surface, lineWidth: 1.5))
                        .offset(x: 3, y: 2)
                }
            }
    }
}

// MARK: - Body map card

/// THE BODY MAP IS THE POINT OF THE SECOND CARD. Two figures, before and after, on one scale with
/// an arrow between them: the only place in the app that shows what a session is FOR rather than
/// what it contains.
///
/// THE SPIN STATE LIVES IN HERE, not in whoever hosts the card. It changes sixty times a second,
/// and held by the host it would re-evaluate the host's whole body — on the Session tab that
/// includes the before/after projection over every logged set — every frame.
struct SessionBodyMapCard: View {
    /// Per-region 0...1 brightness as it was BEFORE this session started — see
    /// `CheckInView.setPlanDetailWeights` for how the session's own sets are excluded.
    let beforeWeights: [String: Float]
    /// The same body with the session finished: what has been logged plus what is still planned.
    let afterWeights: [String: Float]

    @State private var figureAngle: Double = 0
    /// Angle the current drag started from, and the flag that it has been claimed. Nil between
    /// drags — see `figureDrag`.
    @State private var dragAnchor: Double?
    /// True until a hand lands on the figures. Never returns to true for the life of the card.
    @State private var autoSpinning = true
    @State private var beforeReady = false
    @State private var afterReady = false

    private static let figureWidth: CGFloat = 138
    /// 234, DOWN FROM 238. The remaining 4pt of the ~10 asked for, and the figure is the one place
    /// left where 4pt changes nothing: the mesh is fitted with headroom, so a 1.7% shorter well
    /// renders a figure about 2pt shorter inside it.
    private static let figureHeight: CGFloat = 234

    var body: some View {
        SessionDetailStyle.card(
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
        )
        // Keyed on both figures being up, so the task starts once and only when there are two
        // bodies to turn.
        .task(id: bothFiguresReady) {
            guard bothFiguresReady else { return }
            await autoSpin()
        }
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
                background: SessionDetailStyle.surface,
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
}

// MARK: - Set-tile legend card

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
struct SessionEffortLegendCard: View {
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.legendKeys, id: \.self) { key in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(ProgramEffort.color(key))
                        .frame(width: SessionDetailStyle.tileSide, height: SessionDetailStyle.tileSide)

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
        .padding(.horizontal, SessionDetailStyle.cardPadding)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: SessionDetailStyle.cardRadius)
                .fill(SessionDetailStyle.surface)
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
