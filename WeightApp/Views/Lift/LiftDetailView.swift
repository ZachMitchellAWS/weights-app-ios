//
//  LiftDetailView.swift
//  WeightApp
//
//  The Lift tab's exercise widget, expanded to a whole screen.
//
//  THE SAME READING, WITH ROOM. Nothing here is a new idea: the figure, the hero e1RM, the tier
//  bar with its two under-labels and the Due-to-Worked spectrum are all on the Lift tab already,
//  squeezed into a card. This is what they look like when the layout is not the constraint —
//  bigger figure, a muscle list that will not fit over there, and a progression chart that can
//  look back further than three months.
//
//  LAYOUT. Title row, then a two-column body — figure left, readings right — then the chart full
//  width underneath. The split is what lets the figure be tall without pushing everything else off
//  the screen.
//
//  THE TWO COLUMNS ARE ONE CARD. Figure and readings sit inside a single grey rounded rect, the
//  same container the Lift tab puts them in, so the expanded view reads as that widget opened up
//  rather than as a different screen that happens to show the same numbers.
//
//  THE RIGHT COLUMN IS SIZED TO THE FIGURE, with fixed gaps and the slack parked at the bottom —
//  see `readingsColumn` for why it is not three equal spacers.
//
//  VALUES ARE COPIED, NOT REINVENTED. The hero number's rounded face and "e1RM" in
//  `StrengthTier.elite.color` are lifted from `CheckInView.focusedLiftPanel`, so the expanded view
//  and the card cannot disagree about the same lift. Where a number comes from a function, that
//  function is called rather than copied.
//
//  WEIGHTS HERE CARRY NO TRAILING ZEROS — see `trimmedWeight`. The Lift tab's card does use two
//  fixed decimals, and that is the one place this view deliberately diverges from it: over there
//  the numbers sit in a column that has to align, and here each one stands alone.
//

import SwiftUI
import SwiftData
import BullMuscleMap

struct LiftDetailView: View {
    let exerciseId: UUID
    let exerciseName: String
    let exerciseIcon: String

    /// Current e1RM in lbs, or nil when the lift has never been logged. NOT zero — zero is a
    /// measurement of no strength, which is a different claim from no measurement.
    let e1rm: Double?
    /// Nil for anything that is not one of the five.
    let tier: StrengthTier?
    /// 0...1 on the Due -> Worked scale, the same value the Lift tab tints its tray icons with.
    let heat: Double
    let daysSinceTrained: Int?
    let bodyweight: Double
    let biologicalSex: BiologicalSex
    var weightUnit: WeightUnit = .lbs

    /// Which window the picker starts on. The year: the detail view is where a lift's whole
    /// trajectory is worth seeing, and it is the only screen that can show it (its fetch is scoped
    /// to one exercise, so a year costs little). 1M and 3M are a tap away.
    var initialWindow: HistoryWindow = .oneYear
    /// Injected history, for the developer preview — see `LiftDetailDevPreview`. Nil in the app,
    /// where the series is fetched from the store.
    ///
    /// STILL FILTERED BY THE WINDOW PICKER, so the preview's 1M/3M/1Y buttons do something. It is a
    /// substitute data source, not a substitute for the view's behaviour.
    var sampleSeries: [TrendsCalculator.OneRMDataPoint]? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    /// Tall and narrow: the mesh is roughly 1:2, so this fills with figure rather than with empty
    /// space either side of one.
    private static let figureWidth: CGFloat = 140
    /// THE WELL IS TALLER THAN THE FIGURE LOOKS. The mesh is fitted with headroom, so the visible
    /// bull reads shorter than its container — which is why a readings column pinned to the full
    /// well height appeared to overshoot the model even when it matched it exactly.
    ///
    /// NOW SIZED JUST OVER THE READINGS COLUMN (about 270pt of content), rather than 30pt above it.
    /// That slack was the gap under the figure: the column stopped, the figure stopped, and the
    /// card kept going. At 140pt wide the figure's natural height is around 280, so pulling the
    /// well in from 300 costs the bull almost nothing — it was mostly empty well, not figure.
    private static let figureHeight: CGFloat = 276
    private static let cardPadding: CGFloat = 14
    private static let columnGap: CGFloat = 14
    private static let cardRadius: CGFloat = 20
    /// Matches the card, so the content column and the chart below it share one left edge.
    private static let screenInset: CGFloat = 20

    /// ONE COLOUR FOR THE CARD AND THE FIGURE'S WELL, which is what the Lift tab does — it passes
    /// `Color(white: 0.12)` as both `MuscleMapPanel`'s `background:` and its container's fill, so
    /// the figure looks like it is standing in the widget rather than in a darker box inside it.
    /// Giving the well its own shade here showed a visible second background.
    private static let surface = Color(white: 0.12)

    /// Width of the recency caret's glyph, used to keep it and its label off each other.
    private static let caretWidth: CGFloat = 7
    private static let recencyGap: CGFloat = 4

    /// Layout height of the Done row — not the height of its button.
    ///
    /// THE TAP TARGET OVERHANGS IT DELIBERATELY. The button keeps a full 44pt height and this frame
    /// reports 13, so it renders centred and spills about 15pt above and below into the status bar
    /// and the top of the card. Nothing clips it, so the target stays 44 while the band it occupies
    /// costs 13 — which is what let the card come up 30pt without shrinking the control.
    /// Milestone circle diameter.
    ///
    /// NOT DIVIDED INTO THE CARD ANY MORE. Fitting six badges across 334pt capped them at 46 and
    /// left no width for a tier name under each; the row scrolls now, so the badge is sized for
    /// itself and the strip is as wide as six of them need to be.
    private static let badgeSize: CGFloat = 52
    /// Thinner than it looks like it should be.
    ///
    /// A RING'S WEIGHT IS READ AGAINST ITS DIAMETER, not in points. Going 34pt→46pt while taking
    /// the stroke 2.5→3 made the border thicker in absolute terms and visibly *thinner* on screen,
    /// because the circle grew 35% and the line only 20%. At 52pt across, 2.5 is about where 2 was
    /// on the old 34pt badge.
    private static let badgeStroke: CGFloat = 2.5
    /// Two thirds of the circle, so the ring stays a ring rather than a border on the glyph.
    private static let badgeIconSize: CGFloat = 34
    /// Uniform width per badge, wide enough for INTERMEDIATE at full size — 12 caps at 9pt bold
    /// with 0.4 tracking is about 72pt. Every cell is the same width, so the circles are evenly
    /// pitched rather than pushed around by the length of each tier's name.
    ///
    /// NOW ONLY THE FALLBACK before the strip is measured: the live width is a fifth of the strip
    /// (`milestoneCellWidth`), so five badges fit exactly on opening.
    private static let badgeCellWidth: CGFloat = 74
    /// Half the ring's stroke, rounded up — see the note in `milestonesCard`.
    private static let strokeOverhangSlack: CGFloat = 2
    /// The order `strengthMilestones(forExerciseNamed:)` returns its rungs in. Must match.
    private static let tierLadder: [StrengthTier] =
        [.novice, .beginner, .intermediate, .advanced, .elite, .legend]
    private static let doneBandHeight: CGFloat = 13
    private static let doneTapTarget: CGFloat = 44
    /// Equal to the stack's spacing BY DERIVATION, not by coincidence: with a gap of g below the row
    /// and a top inset of t, the row's centre sits at t + band/2 and the band's centre at
    /// (t + band + g)/2 — which are the same point only when t == g. So this must track
    /// `cardSpacing`, or Done stops being centred in the space above the card.
    private static let contentTopInset: CGFloat = 14
    private static let cardSpacing: CGFloat = 14

    @State private var isFigureIdle = true
    /// Flipped by the panel's `onFirstDraw`, not by `onAppear` — see `figureColumn`.
    @State private var figureReady = false

    /// OPTIONAL SO `initialWindow` CAN WIN. `@State` with a default is set once at init and would
    /// ignore the parameter; writing it in `onAppear` instead would fire `task(id:)` twice and
    /// load the wrong window first. Nil simply means "nobody has picked yet".
    @State private var pickedWindow: HistoryWindow?
    /// The milestones strip's measured width, so the first five badges can be sized to fit it
    /// exactly. Zero until measured, when `badgeCellWidth` is used.
    @State private var milestoneStripWidth: CGFloat = 0
    @State private var series: [TrendsCalculator.OneRMDataPoint] = []

    /// How far back the chart looks.
    ///
    /// THE DEFAULT MATCHES THE REST OF THE APP. `CheckInView` queries three months
    /// (`e1rmQueryMonths`), so opening on three months means the chart agrees with the card it was
    /// opened from. The other two re-query, which is cheap because the predicate is scoped to one
    /// exercise — a year of a single lift is a few hundred rows even for someone training daily.
    /// Widening the app-wide three-month query would not be; that one covers every exercise.
    enum HistoryWindow: String, CaseIterable, Identifiable {
        case oneMonth = "1M"
        case threeMonths = "3M"
        case oneYear = "1Y"

        var id: String { rawValue }

        var months: Int {
            switch self {
            case .oneMonth: return 1
            case .threeMonths: return 3
            case .oneYear: return 12
            }
        }

        /// Fewer labels on the narrow windows, where the dates are long ("Mar 4"), and the day
        /// dropped entirely on the year, where it is noise and four characters nobody can spare.
        var axisLabelCount: Int { self == .oneYear ? 6 : 4 }
        var monthOnlyLabels: Bool { self == .oneYear }

        /// One point per bucket, taking the value the lift stood at when the bucket closed.
        ///
        /// WHY THE LINE WAS A STAIRCASE. Every logged set writes a row, and the stored value is a
        /// running max — so a week of training that beat nothing produces five identical points and
        /// a flat run, and the one session that did beat it produces a vertical jump. Plotting rows
        /// draws that literally: tread, riser, tread. Sampling once per period and joining the
        /// samples gives the trend the rows are evidence of, which is what the chart is asked for.
        ///
        /// Daily on a month, where weekly would be four or five points.
        var sampleUnit: Calendar.Component { self == .oneMonth ? .day : .weekOfYear }
    }

    // MARK: Derived

    private var window: HistoryWindow { pickedWindow ?? initialWindow }

    /// A weight in the reader's unit, with no trailing zeros: 5, 7.5, 302.25.
    ///
    /// NOT `formatWeight2dp`. Two fixed decimals is right where a column of numbers has to line up,
    /// and wrong here: "5.00 lbs to Advanced" spends two characters insisting on a precision the
    /// threshold does not have, and reads as a measurement rather than as five pounds. Trailing
    /// zeros only ever carry meaning when something else in the layout has digits to align with.
    private func trimmedWeight(_ lbsValue: Double) -> String {
        let converted = (weightUnit.fromLbs(lbsValue) * 100).rounded() / 100
        if converted == converted.rounded() { return String(format: "%.0f", converted) }
        if (converted * 10).rounded() == converted * 10 { return String(format: "%.1f", converted) }
        return String(format: "%.2f", converted)
    }

    private var isTierLift: Bool { tier != nil }
    private var hasE1RM: Bool { (e1rm ?? 0) > 0 }

    private var involvement: [String: MuscleActivation.Involvement] {
        MuscleActivation.byExercise[exerciseId] ?? [:]
    }

    private var muscles: [String: Float] {
        MuscleActivation.coverageWeights(exerciseIds: [exerciseId])
    }

    /// Muscle families this lift trains, strongest first.
    ///
    /// FAMILIES, NOT REGIONS. The asset maps 37 regions with names like "Tibialis · front shin"
    /// and splits the chest in two — correct for a diagram, unreadable as a row of tags. Every
    /// region already carries a `family` ("Chest", "Shoulders", "Arms"), which is the word a
    /// person would use, so the pills collapse to those.
    ///
    /// A family takes the HIGHEST tier any of its regions reaches: a lift that drives one head of
    /// the triceps hard is a triceps lift, whatever it does to the other.
    ///
    /// STABILIZERS ARE EXCLUDED. Bench stabilises through the traps, lats and serratus, which drags
    /// Back and Core onto a list headed "muscles involved" — true, and useless. Everything braces
    /// in everything, so a list that admits stabilisers ends up naming most of the body and stops
    /// distinguishing the lift from any other. Primary, secondary and tertiary are the tiers that
    /// describe what the lift trains; the figure still shades stabilisers, which is where that
    /// detail belongs.
    private var muscleFamilies: [(name: String, tier: MuscleActivation.Tier)] {
        var best: [String: MuscleActivation.Tier] = [:]
        for (regionId, value) in involvement where value.tier != .stabilizer {
            guard let family = BullAsset.regions.first(where: { $0.id == regionId })?.family
            else { continue }
            if let existing = best[family] {
                // `.primary` is the lowest case, so `min` keeps the strongest.
                best[family] = min(existing, value.tier)
            } else {
                best[family] = value.tier
            }
        }
        return best
            .map { (name: $0.key, tier: $0.value) }
            .sorted { $0.tier == $1.tier ? $0.name < $1.name : $0.tier < $1.tier }
    }

    private var tierProgress: Double? {
        guard let tier else { return nil }
        return TrendsCalculator.withinTierProgress(
            exerciseName: exerciseName, e1rm: e1rm,
            tier: tier, bodyweight: bodyweight, sex: biologicalSex
        )
    }

    private var distanceToNext: Double? {
        guard let tier else { return nil }
        return TrendsCalculator.remainingToNextTier(
            exerciseName: exerciseName, e1rm: e1rm,
            tier: tier, bodyweight: bodyweight, sex: biologicalSex
        )
    }

    // MARK: Body

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.10), .black],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: Self.cardSpacing) {
                    doneRow
                    statCard
                    progressionCard
                    milestonesCard
                }
                .padding(.horizontal, Self.screenInset)
                .padding(.top, Self.contentTopInset)
                .padding(.bottom, 24)
            }
        }
        .preferredColorScheme(.dark)
        .task(id: window) { await loadSeries() }
    }

    /// TEXT, IN THE BAND ABOVE THE CARDS.
    ///
    /// IT WAS A FULL-WIDTH GOLD BAR PINNED TO THE BOTTOM, which gave the sheet's loudest element to
    /// its least important action — a filled accent button that wide reads as the thing to do next,
    /// and the thing to do next is read the card above it. Gold text carries "tappable" on its own.
    ///
    /// The leading padding widens the target without moving the text, so its right edge still lines
    /// up with the cards' right edge. The height is the tap target; see `doneBandHeight` for why the
    /// row lays out shorter than the button inside it.
    private var doneRow: some View {
        HStack {
            Spacer()
            Button { dismiss() } label: {
                Text("Done")
                    .font(.interSemiBold(size: 15))
                    .foregroundStyle(Color.appAccent)
                    .padding(.leading, 14)
                    .frame(height: Self.doneTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(height: Self.doneBandHeight)
    }

    // MARK: Title

    private var titleRow: some View {
        HStack(spacing: 12) {
            Image(exerciseIcon)
                .resizable()
                .scaledToFit()
                .frame(width: 40, height: 40)
                .foregroundStyle(Color.appAccent)

            Text(exerciseName.uppercased())
                .font(.bebasNeue(size: 42))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            Spacer(minLength: 0)
        }
    }

    // MARK: Two columns

    /// THE NAME IS INSIDE THE CARD. It read as a page heading floating above a widget when it sat
    /// outside; in here the card is the lift, and everything in it is about that lift.
    private var statCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            titleRow
            HStack(alignment: .top, spacing: Self.columnGap) {
                figureColumn
                readingsColumn
            }
        }
        .padding(Self.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: Self.cardRadius)
                .fill(Self.surface)
        )
    }

    private var figureColumn: some View {
        MuscleMapPanel(
            reading: .coverage,
            weights: muscles,
            selectedRegion: .constant(nil),
            background: Self.surface,
            // A diagram of one lift, not a browser — the same call the Lift tab's figure makes.
            locksSelection: false,
            autoRotate: isFigureIdle,
            onUserTurn: { isFigureIdle = false },
            // FADED IN ON THE BAKE, NOT ON APPEAR. `BullAsset.prewarm()` runs at launch only while
            // signed out, so the reader who opens this is the one paying a cold vertex bake. An
            // `onAppear` fade would run while the figure was still a grey slab and finish before it
            // arrived; a hardcoded delay is a guess that misses on a fast phone and on a slow one.
            onFirstDraw: { figureReady = true }
        )
        .frame(width: Self.figureWidth, height: Self.figureHeight)
        .opacity(figureReady ? 1 : 0)
        .animation(.easeOut(duration: 0.25), value: figureReady)
    }

    /// FIXED GAPS, SLACK AT THE BOTTOM. These were three equal `Spacer`s sharing whatever was left
    /// over, which distributed ~34pt into every gap and pushed the blocks apart until the column
    /// ran past the figure. Explicit gaps keep the readings grouped; one trailing spacer absorbs
    /// the remainder, and it lands beside the figure's legs, which is the emptiest part of the mesh
    /// anyway.
    private var readingsColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            heroE1RM
            Spacer().frame(height: 14)
            if isTierLift {
                tierBlock
                Spacer().frame(height: 26)
            }
            // THE SPECTRUM GETS THE MOST AIR OF THE THREE. It is the only block that is a scale
            // rather than a label on a number, so it needs to read as its own thing, and padding it
            // on both sides is also what takes up the slack the tightened gaps left over.
            spectrumBlock
            // TIGHTER THAN THE GAP ABOVE THE SPECTRUM, on purpose. The muscle pills are a list and
            // read as attached to their own heading; the spectrum is a scale that needs air on the
            // side facing the bar above it. Equal gaps here pushed the column past the figure.
            Spacer().frame(height: 14)
            musclesBlock
            Spacer(minLength: 0)
        }
        // MIN ONLY, NO MAX. A max would make the column fill the figure's height AND cap it there,
        // so a long muscle list or a large accessibility size would squash the pills instead of
        // wrapping them. Growing past the figure is harmless — it is top-aligned, and the card
        // simply gets taller.
        .frame(maxWidth: .infinity, minHeight: Self.figureHeight, alignment: .topLeading)
    }

    // MARK: Hero number

    /// Rounded face, unit over "e1RM" beside it — `CheckInView.focusedLiftPanel`'s treatment at a
    /// larger size. The elite-coloured "e1RM" caption is copied too: it is the one place in the
    /// app that label is drawn, and it should not look different here.
    private var heroE1RM: some View {
        HStack(alignment: .center, spacing: 7) {
            Text(hasE1RM ? "\(Int(weightUnit.fromLbs(e1rm ?? 0)))" : "—")
                .font(.system(size: 54, weight: .bold, design: .rounded))
                .foregroundStyle(hasE1RM ? .white : .white.opacity(0.3))
                // 54pt three digits plus the unit stack is 135 of the 180pt column, so this only
                // bites on a four-digit number or a large accessibility size — but it bites hard
                // there, and a truncated hero number is the one thing on this screen that must
                // never happen.
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            VStack(alignment: .leading, spacing: 2) {
                Text(weightUnit.label)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                Text("e1RM")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(StrengthTier.elite.color)
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: Tier

    @ViewBuilder
    private var tierBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let tier, hasE1RM {
                Text(tier.title.uppercased())
                    .font(.system(size: 12, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(tier.color)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.1))
                        .frame(height: 7)
                    if let progress = tierProgress, hasE1RM, progress > 0 {
                        Capsule()
                            .fill(tier?.color ?? Color.appAccent)
                            .frame(width: geo.size.width * progress, height: 7)
                    }
                }
            }
            .frame(height: 7)

            // ONE LABEL, UNDER THE LEFT END OF THE BAR.
            //
            // THE CURRENT E1RM IS GONE FROM HERE. It sat on the left in two decimals, four inches
            // below the same number rendered at 60pt — the hero states it, and restating it to the
            // hundredth made the bar's caption a duplicate rather than a reading. What is left is
            // the only thing the bar does not already show: the distance.
            HStack(spacing: 6) {
                if hasE1RM, let distance = distanceToNext, let next = tier?.next {
                    HStack(spacing: 0) {
                        Text("\(trimmedWeight(distance)) \(weightUnit.label) to ")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                        Text(next.title)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(next.color)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }

                Spacer(minLength: 0)
            }
            .frame(height: 12)
        }
    }

    // MARK: Due <-> Worked

    /// The Due-to-Worked scale with a caret where this lift sits.
    ///
    /// SAMPLED FROM `LiftMomentum.tint` at evenly spaced stops, with the caret placed at the raw
    /// heat — so the colour under the caret is exactly the colour of this lift's icon in the Lift
    /// tab's tray. The two are the same number drawn twice, and sampling rather than writing the
    /// stops out is what keeps that true when the ramp moves.
    private var spectrumBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text("DUE")
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.4))
                Spacer(minLength: 0)
                Text("WORKED")
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.4))
            }

            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Capsule()
                        .fill(LinearGradient(
                            colors: [0.0, 0.2, 0.4, 0.6, 0.8, 1.0].map { LiftMomentum.tint($0) },
                            startPoint: .leading, endPoint: .trailing
                        ))
                        .frame(height: 6)

                    // No caret for a lift that has never been trained — a recency scale with
                    // nothing to point at is worse than no marker.
                    if daysSinceTrained != nil {
                        let caretX = (geo.size.width - Self.caretWidth)
                            * CGFloat(min(max(heat, 0), 1))

                        Image(systemName: "arrowtriangle.up.fill")
                            .font(.system(size: 7))
                            .foregroundStyle(.white.opacity(0.85))
                            // The track is 6pt tall, so y: 6 put the caret's tip flush against it.
                            // 4pt of air reads as pointing at the bar rather than growing out of it.
                            .offset(x: caretX, y: 10)

                        // THE RECENCY SITS WITH THE MARKER, not centred in the label row above it.
                        // Up there it was a third heading between DUE and WORKED and read as the
                        // scale's midpoint; down here it is plainly what the marker is pointing at.
                        //
                        // IT SWAPS SIDES. Whichever half the marker is in, the label goes toward
                        // the middle — against the near edge it would otherwise run off the track.
                        if heat > 0.5 {
                            Text(recencyLabel)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                                .frame(width: max(0, caretX - Self.recencyGap),
                                       alignment: .trailing)
                                .offset(x: 0, y: 9)
                        } else {
                            Text(recencyLabel)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                                .fixedSize()
                                .offset(x: caretX + Self.caretWidth + Self.recencyGap, y: 9)
                        }
                    }
                }
            }
            .frame(height: 26)
        }
    }

    /// NIL MEANS TWO THINGS and saying the wrong one is a visible lie: the caller derives this
    /// from sets inside a three-month window, so a lift last trained four months ago arrives
    /// identical to one never trained. The e1RM separates them.
    private var recencyLabel: String {
        guard let days = daysSinceTrained else {
            return hasE1RM ? "Not in 3 months" : "Never trained"
        }
        switch days {
        case 0:  return "Today"
        case 1:  return "Yesterday"
        default: return "\(days) days ago"
        }
    }

    // MARK: Muscles

    @ViewBuilder
    private var musclesBlock: some View {
        if !muscleFamilies.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("MUSCLES INVOLVED")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.42))

                // WRAPS, because the number of families is not fixed and a row that scrolls
                // sideways hides exactly the tertiary muscles it is listing. `FlowLayout` is the
                // one `LegacyCheckInView` already defines at top level — app-wide, so a second
                // copy here would be a redeclaration, not just duplication.
                FlowLayout(spacing: 6) {
                    ForEach(muscleFamilies, id: \.name) { family in
                        musclePill(family.name, tier: family.tier)
                    }
                }
            }
        }
    }

    /// TWO STATES, NOT FOUR. Primary is solid amber; everything else is one outlined amber
    /// treatment on grey, whatever its tier.
    ///
    /// DELIBERATELY NOT `MuscleActivation.Tier.color`. That ramp — amber, orange, grey-violet,
    /// slate — is right on the Body tab, where the four tiers are the subject and the reader is
    /// comparing them. Here the subject is one lift, and the only question worth answering is
    /// "is this what the lift is for, or just along for the ride". Four hues answered a question
    /// nobody asked and spent the screen's only accent colour doing it, so the pills competed with
    /// the tier bar and the hero number. One accent, one distinction.
    private func musclePill(_ name: String, tier: MuscleActivation.Tier) -> some View {
        let isPrimary = tier == .primary
        return Text(name)
            .font(.system(size: 11, weight: isPrimary ? .bold : .medium))
            .foregroundStyle(isPrimary ? Color.black : Color.appAccent)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(isPrimary ? Color.appAccent : Color.white.opacity(0.07))
            )
            .overlay(
                Capsule().strokeBorder(
                    isPrimary ? Color.clear : Color.appAccent.opacity(0.55),
                    lineWidth: 1
                )
            )
    }

    // MARK: Progression

    /// ITS OWN CARD, on the same grey as the stat card. The bands are low-opacity tier colours,
    /// which on near-black had almost nothing to sit against — novice and beginner were all but
    /// invisible and the whole plot read as a dark smudge with a line in it. Grey gives every band
    /// something to be lighter than.
    private var progressionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                // A HEADING, NOT AN EYEBROW. At 9pt and 42% white this was quieter than the axis
                // labels underneath it, so the chart arrived unintroduced; the two blocks inside
                // the stat card are captions on numbers beside them, but this one has to name a
                // whole panel.
                Text("Estimated One-Rep Max")
                    .font(.bebasNeue(size: 22))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer()

                windowPicker
            }

            if series.count > 1, let tier {
                // The Analytics tab's banded chart, scoped to this lift — see
                // `TierProgressionChart`, which both surfaces now share.
                TierProgressionChart(
                    dataPoints: series,
                    exerciseName: exerciseName,
                    bodyweight: bodyweight,
                    sex: biologicalSex,
                    currentTier: tier,
                    // AMBER, NOT THE TIER COLOUR. The tier is already stated twice beside the
                    // figure, and tinting the line by it makes the line restate a fact instead of
                    // showing a shape — it also changes colour under the reader as they rank up.
                    lineColor: Color.appAccent,
                    height: 200,
                    // A line, not a scatter — see `showsPRMarks`.
                    showsPRMarks: false,
                    marksLatestPoint: true,
                    // The thresholds are named on the plot, so the numbers up the side were saying
                    // it twice and taking width to do it.
                    fitsDomainToData: true,
                    showsYAxisLabels: false,
                    // Enough clear plot for the end ring to sit inside, clear of the right edge and
                    // of whichever tier name is nearest it.
                    endPadding: 12,
                    axisLabelCount: window.axisLabelCount,
                    monthOnlyLabels: window.monthOnlyLabels
                )
            } else if series.count > 1 {
                // NO BANDS FOR A NON-TIER LIFT. There are no thresholds to draw, and an empty
                // banded chart is a line chart with wasted machinery behind it.
                OneRMProgressionChart(dataPoints: series)
                    .frame(height: 200)
            } else {
                emptyChartState
            }
        }
        .padding(Self.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: Self.cardRadius)
                .fill(Self.surface)
        )
    }

    /// ONE POINT IS NOT A TREND. A single sample renders as a dot on empty axes, which reads as a
    /// broken chart rather than as a short history.
    ///
    /// IT SAYS WHICH EMPTY IT IS. "Not enough history in this window" covered three different
    /// situations with one sentence that acted like a complaint: a lift never logged, a lift with
    /// real history that this window happens to miss, and a lift with exactly one entry. Only the
    /// middle one is fixed by touching the picker, so only the middle one says so — and the first
    /// is not a gap in the data at all, it is someone who has not started yet.
    private var emptyChartState: some View {
        VStack(spacing: 7) {
            Image(systemName: emptyChartCopy.icon)
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(Color.appAccent.opacity(0.55))

            Text(emptyChartCopy.title)
                .font(.interSemiBold(size: 14))
                .foregroundStyle(.white.opacity(0.78))

            Text(emptyChartCopy.detail)
                .font(.inter(size: 12))
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .frame(height: 200)
    }

    private var emptyChartCopy: (icon: String, title: String, detail: String) {
        if !hasE1RM {
            return ("figure.strengthtraining.traditional",
                    "No history yet",
                    "Log your first set of \(exerciseName.lowercased()) and your progression starts here.")
        }
        if series.isEmpty {
            // There IS history — it is outside the chosen range. Say which way to widen it, except
            // at a year, where there is nothing wider to offer.
            return window == .oneYear
                ? ("calendar", "Nothing in the past year",
                   "Your best still stands. Log a set to pick the trend back up.")
                : ("calendar", "No sets in this window",
                   "Try a longer range — your history goes back further than this.")
        }
        return ("chart.line.uptrend.xyaxis",
                "One entry so far",
                "A second gives us something to draw a line between.")
    }

    // MARK: Milestones

    /// The tier ladder for this lift, as a row of badges.
    ///
    /// TIER LIFTS ONLY. The ladder is made of strength-tier thresholds, and an accessory has none —
    /// there is no honest version of this strip for Pull Ups, so it is absent rather than empty.
    ///
    /// ONE EXERCISE ACROSS SIX TIERS, which is the transpose of what the Analytics tab shows (one
    /// tier across five lifts). Same badge vocabulary, same `TierMilestone`, same thresholds — see
    /// `TrendsCalculator.strengthMilestones(forExerciseNamed:...)`.
    @ViewBuilder
    private var milestonesCard: some View {
        if isTierLift, hasE1RM {
            let ladder = TrendsCalculator.strengthMilestones(
                forExerciseNamed: exerciseName,
                exerciseIcon: exerciseIcon,
                e1rm: e1rm ?? 0,
                bodyweight: bodyweight,
                sex: biologicalSex
            )

            // ZIPPED ONCE. The ladder is built in this fixed order and `TierMilestone` carries no
            // tier of its own — in its original home the tier lives on the enclosing
            // `TierMilestoneBatch`, and there is no batch here. Pairing by index up front beats
            // looking the tier up per badge, which would rebuild the whole ladder six times.
            let rungs = Array(zip(Self.tierLadder, ladder))

            if !rungs.isEmpty {
                // NO HEADING. "Milestones" cost a 22pt Bebas line plus its gap — about a third of
                // the strip — to name something the badges already read as. The other two cards
                // need their titles because a bare chart and a bare figure are ambiguous; a row of
                // ringed targets with weights under them is not.
                //
                // IT SCROLLS, WHICH IS WHAT BOUGHT BACK THE TIER NAMES. Six badges divided into the
                // card's 334pt interior got 56pt each — enough for a circle, not enough for the
                // word INTERMEDIATE under it, which is why the names came off when the badges grew.
                // Off the width budget the two stop competing: the badge is sized for itself, the
                // cell is as wide as its widest label, and the row simply runs past the card edge.
                //
                // The padding is INSIDE the scroll view so the first badge lines up with the other
                // cards' content while the last one can slide under the card's right edge — which
                // is also what signals there is more to see.
                ScrollView(.horizontal, showsIndicators: false) {
                    // SPACING 0, BECAUSE THE CELL IS THE SPACING. Each badge gets an identical
                    // `badgeCellWidth`, so circle centres are exactly that far apart whatever the
                    // tier is called. With natural-width cells plus a gap, NOVICE and BEGINNER sat
                    // visibly closer together than BEGINNER and INTERMEDIATE — the gaps were even
                    // but the cells were not, so the circles were not.
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(rungs, id: \.1.id) { tier, milestone in
                            milestoneBadge(milestone, tier: tier, cellWidth: milestoneCellWidth)
                        }
                    }
                    .padding(.horizontal, Self.cardPadding)
                    // A STROKED CIRCLE OVERHANGS ITS OWN FRAME. `Circle().stroke()` centres the
                    // line on the path, so half the 2.5pt width — 1.25pt — falls outside the 52pt
                    // box on every side. A `ScrollView` clips to its bounds, which shaved the top
                    // off all six rings the moment this row became scrollable. Two points of slack
                    // is enough to clear it.
                    .padding(.vertical, Self.strokeOverhangSlack)
                }
                .padding(.vertical, Self.cardPadding)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { milestoneStripWidth = $0 }
                .background(
                    RoundedRectangle(cornerRadius: Self.cardRadius)
                        .fill(Self.surface)
                )
            }
        }
    }

    /// FIVE ACROSS, EXACTLY, ON OPENING. A fixed 74pt cell put four and a half badges in view on
    /// most phones, so the strip opened looking mis-scrolled. Dividing the measured width (less the
    /// equal padding each side) by five makes Novice to Elite fill the card with even margins, and
    /// Legend waits one swipe to the right. On the widest phones this lands on 74pt anyway; on
    /// narrower ones the tier names shrink slightly (see `minimumScaleFactor` on the label).
    private var milestoneCellWidth: CGFloat {
        guard milestoneStripWidth > 0 else { return Self.badgeCellWidth }
        return max(Self.badgeSize + 6, (milestoneStripWidth - 2 * Self.cardPadding) / 5)
    }

    /// The lift's own icon where the tier is cleared, a progress ring where it is not.
    ///
    /// THE ICON MAKES IT AN AWARD RATHER THAN A CHECKLIST. A tick is the right mark for a list of
    /// chores and the wrong one here — six ticks in a row say "done, done, done" about something
    /// that took a year. The lift's own glyph in a tinted, tier-coloured ring reads as a badge
    /// earned for that lift, which is what it is. It repeats across the row, but the repetition is
    /// the collection; these are six awards for the same thing, not six different things.
    ///
    /// THE RING IS THE OTHER HALF. A row of earned and unearned badges says which tiers are passed;
    /// the arcs say how far into the unpassed ones this lift has got, which is what makes the strip
    /// worth looking at rather than counting.
    ///
    /// THE TIER NAME IS THE ONLY LABEL. The target used to sit under it — "1.5× BW", "≥1 set" —
    /// and at 9pt under a 52pt circle it was two lines of small type competing for the same glance.
    /// The name is the one that identifies the rung; the weight it costs is already on the chart
    /// above, as a named dashed line at that exact threshold. This card is the collection, not the
    /// arithmetic.
    private func milestoneBadge(
        _ milestone: TrendsCalculator.TierMilestone,
        tier: StrengthTier,
        cellWidth: CGFloat
    ) -> some View {
        // The only gap left in this stack is circle-to-name, now that the target label is gone —
        // so it carries the whole separation and 4pt had the word sitting on the ring.
        VStack(spacing: 8) {
            ZStack {
                if milestone.achieved {
                    Circle()
                        .fill(tier.color.opacity(0.2))
                        .frame(width: Self.badgeSize, height: Self.badgeSize)
                    Circle()
                        .stroke(tier.color.opacity(0.75), lineWidth: Self.badgeStroke)
                        .frame(width: Self.badgeSize, height: Self.badgeSize)
                    Image(exerciseIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: Self.badgeIconSize, height: Self.badgeIconSize)
                        .foregroundStyle(tier.color)
                } else {
                    Circle()
                        .stroke(tier.color.opacity(0.22), lineWidth: Self.badgeStroke)
                        .frame(width: Self.badgeSize, height: Self.badgeSize)
                    Circle()
                        .trim(from: 0, to: milestone.progress)
                        .stroke(tier.color.opacity(0.8),
                                style: StrokeStyle(lineWidth: Self.badgeStroke, lineCap: .round))
                        .frame(width: Self.badgeSize, height: Self.badgeSize)
                        // Arcs start at 3 o'clock untouched; this puts the start at the top.
                        .rotationEffect(.degrees(-90))
                    Text("\(Int(milestone.progress * 100))%")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }

            // COLOURED WHETHER OR NOT IT IS EARNED. Greying the unearned names was treating the
            // tier colour as a reward, which it is not — it is the tier's identity, and Elite is
            // the same colour before you get there as after. The ring already says earned or not,
            // twice over: filled with an icon, or open with a percentage in it.
            Text(tier.title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(tier.color)
                .lineLimit(1)
                // The cell is a fifth of the strip, which on a 390pt phone is ~66pt against
                // INTERMEDIATE's ~72 — so this shrinks the longest name a little there, and only
                // bites otherwise at large accessibility sizes.
                .minimumScaleFactor(0.8)
        }
        .frame(width: cellWidth)
    }

    private var windowPicker: some View {
        HStack(spacing: 2) {
            ForEach(HistoryWindow.allCases) { option in
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { pickedWindow = option }
                } label: {
                    Text(option.rawValue)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(window == option ? Color.black : .white.opacity(0.55))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(window == option ? Color.appAccent : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.06)))
    }

    // MARK: Loading

    /// Fetches this lift's e1RM history for the selected window.
    ///
    /// SCOPED TO ONE EXERCISE, which is what makes the longer windows affordable: the predicate
    /// filters by id as well as date, so a year is a few hundred rows rather than the account's
    /// whole history. The app-wide three-month query in `CheckInView` is the one that must not
    /// grow — that one covers every exercise at once.
    @MainActor
    private func loadSeries() async {
        let cutoff = Calendar.current.date(
            byAdding: .month, value: -window.months, to: Date()
        ) ?? Date()

        // The developer preview supplies its own history and must not touch the store — see
        // `LiftDetailDevPreview`. Windowed here rather than there so its picker behaves.
        if let sampleSeries {
            series = Self.resample(sampleSeries.filter { $0.date >= cutoff }, by: window.sampleUnit)
            return
        }

        let id = exerciseId

        let descriptor = FetchDescriptor<Estimated1RM>(
            predicate: #Predicate { !$0.deleted && $0.exercise?.id == id && $0.createdAt >= cutoff },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        let rows = (try? modelContext.fetch(descriptor)) ?? []
        let progression = TrendsCalculator.oneRMProgression(from: rows, exerciseName: exerciseName)
        series = Self.resample(progression, by: window.sampleUnit)
    }

    /// Keeps the last point in each calendar bucket — see `HistoryWindow.sampleUnit`.
    ///
    /// THE LAST BUCKET IS USUALLY PARTIAL and that is correct: its latest point is where the lift
    /// stands right now, which is the number the rest of the sheet is about. Rounding it away to
    /// the previous complete week would put a stale value on the end of the line and under the end
    /// marker, disagreeing with the hero number directly above it.
    private static func resample(
        _ points: [TrendsCalculator.OneRMDataPoint],
        by unit: Calendar.Component
    ) -> [TrendsCalculator.OneRMDataPoint] {
        let calendar = Calendar.current
        var latestPerBucket: [Date: TrendsCalculator.OneRMDataPoint] = [:]

        for point in points {
            guard let bucket = calendar.dateInterval(of: unit, for: point.date)?.start
            else { continue }
            if let existing = latestPerBucket[bucket], existing.date >= point.date { continue }
            latestPerBucket[bucket] = point
        }

        return latestPerBucket.values.sorted { $0.date < $1.date }
    }
}

// MARK: - Developer preview

/// `LiftDetailView` filled with invented data, for the More tab's developer section.
///
/// FAKE EVERYTHING, READ NOTHING. It takes no `modelContext`, runs no query and does not care
/// whether the signed-in account has ever benched — so it looks the same on a fresh install as on
/// a loaded one, which is what makes it usable for a screenshot and for checking the layout under
/// content the current account may not produce.
///
/// MAXIMALLY POPULATED ON PURPOSE. Every optional block is present: a tier, a progress bar nearly
/// through it, a distance to the next one, a recency caret off the Worked end, the full muscle list
/// and a year of progression. This is the densest the screen gets, which is the state worth looking
/// at — a sparse one hides exactly the crowding that would be a problem.
struct LiftDetailDevPreview: View {
    /// 205lb male benching 302.50.
    ///
    /// THE BODYWEIGHT IS WHAT MAKES THE NUMBER WORK. Bench bands are bodyweight multiples —
    /// intermediate is 1.0x to 1.5x — so at 205lb intermediate runs 205 to 307.50. A low-300s
    /// bench is therefore a *modest* intermediate lift in absolute terms and simultaneously right
    /// on the edge of advanced, which is the state worth showing. Picking the bodyweight backwards
    /// from the number is the only way to get both at once.
    ///
    /// 302.50 lands 95% through the band with 5.00 to go — and both under-bar labels carry two
    /// decimals, so the formatting is on display rather than hidden behind a round number.
    private static let mockBodyweight: Double = 205
    private static let mockE1RM: Double = 302.50

    /// A year of running-max e1RM, oldest first.
    ///
    /// A STAIRCASE, BECAUSE THAT IS THE ONLY SHAPE THIS DATA CAN HAVE. `CheckInView` stores
    /// `max(before, newEstimate)`, so a stored series never falls — it steps up on a new best and
    /// repeats the previous value every session that did not beat it. An earlier draft had dips
    /// and jitter, which is data the app cannot produce; it would have made the chart look wrong in
    /// a way that was the mock's fault rather than the view's.
    ///
    /// THE ARC IS THE POINT. It opens at 192.50 — late beginner — crosses into intermediate inside
    /// the first month, stalls hard around 258-262 through the middle of the year, then pushes to
    /// the edge of advanced. So the chart shows a band being crossed and a plateau being broken,
    /// not just a line going up. A smooth 52-week climb is the least representative version of
    /// this screen, and a flat one is the least interesting.
    ///
    /// About 110lb of bench in a year is a fast but believable first proper year of training.
    private static let e1rmStaircase: [Double] = [
        192.5, 192.5, 192.5, 192.5, 200.14, 202.98,
        202.98, 202.98, 211.63, 213.7, 213.7, 213.7,
        215.41, 215.41, 215.41, 215.41, 222.42, 225.31,
        225.31, 225.31, 231.92, 233.12, 233.12, 233.12,
        235.7, 235.7, 235.7, 235.7, 238.81, 238.81,
        238.81, 238.81, 243.7, 245.64, 245.64, 245.64,
        249.78, 249.78, 249.78, 249.78, 251.76, 251.76,
        251.76, 251.76, 252.95, 252.95, 252.95, 252.95,
        254.37, 254.37, 254.37, 254.37, 256.51, 256.51,
        256.51, 256.51, 257.8, 257.8, 257.8, 257.8,
        257.8, 257.8, 257.8, 257.8, 259.4, 259.4,
        259.4, 259.4, 260.54, 260.54, 260.54, 260.54,
        262.07, 262.07, 262.07, 262.07, 262.07, 264.88,
        264.88, 264.88, 270.96, 272.75, 272.75, 272.75,
        279.33, 281.61, 281.61, 281.61, 284.3, 284.3,
        284.3, 284.3, 285.6, 286.87, 286.87, 286.87,
        290.24, 290.24, 290.24, 290.24, 293.93, 293.93,
        293.93, 293.93, 296.13, 296.13, 296.13, 296.13,
        296.13, 297.5, 297.5, 297.5, 299.57, 299.57,
        299.57, 299.57, 301.9, 301.9, 301.9, 302.5,
    ]

    /// Spread evenly over the last year, which at 120 entries is roughly 3 days apart — about what
    /// benching twice a week produces.
    private static func mockSeries() -> [TrendsCalculator.OneRMDataPoint] {
        let now = Date()
        let spacing: TimeInterval = (364.0 / Double(e1rmStaircase.count - 1)) * 86_400

        var points: [TrendsCalculator.OneRMDataPoint] = []
        var previous: Double = 0
        for (index, value) in e1rmStaircase.enumerated() {
            let age = Double(e1rmStaircase.count - 1 - index) * spacing
            points.append(TrendsCalculator.OneRMDataPoint(
                date: now.addingTimeInterval(-age),
                value: value,
                // Matches `TrendsCalculator.oneRMProgression`: a PR is a step above the entry
                // before it, not above the running max — which for running-max data are the same
                // thing, and the reason that comparison is correct there.
                isPR: value > previous
            ))
            previous = value
        }
        return points
    }

    var body: some View {
        LiftDetailView(
            exerciseId: Exercise.benchPressId,
            exerciseName: "Bench Press",
            exerciseIcon: "BenchPressIcon",
            e1rm: Self.mockE1RM,
            tier: .intermediate,
            // Off the Worked end — a lift trained two days ago. Keeps the caret away from both
            // extremes, where it would sit half off the track.
            heat: 0.74,
            daysSinceTrained: 2,
            bodyweight: Self.mockBodyweight,
            biologicalSex: .male,
            weightUnit: .lbs,
            // The year, so the tier crossing and the plateau are both in frame. On 3M this is a
            // short climb with no band change in it.
            initialWindow: .oneYear,
            sampleSeries: Self.mockSeries()
        )
    }
}
