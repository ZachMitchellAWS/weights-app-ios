//
//  MuscleMapPanel.swift
//  WeightApp
//
//  The 3D figure, its three readings, and the chrome overlaid on its viewport.
//
//  THREE QUESTIONS, ONE MESH, AND THE COLOURS ARE WHAT KEEP THEM APART:
//
//    Full     (the asset's own palette)  what is this body made of?
//    Trained  (amber)                    what have I worked? — decays with time
//    Coverage (teal)                     what can these lifts reach? — fixed until the selection moves
//
//  Trained is the default because it is the only one that changes day to day. Full sits on the
//  left as the reference the other two are read against, Coverage on the right as the furthest
//  from "today".
//
//  CALLED "BODY MAP", NOT "STATUS" AND NOT "YOUR BODY".
//
//  "STATUS" named the middle reading and then stayed put while the tabs underneath it changed the
//  subject — the wrong word over a reference diagram of all 34 muscle groups.
//
//  "YOUR BODY" passed that test but failed two others. It restated the tab bar label sitting
//  directly below it, in the loudest type on the screen. And the possessive overclaimed: this is
//  one generic muscular figure, while the app knows the user's bodyweight and biological sex and
//  the model reflects neither — so "your body" promises a likeness the asset does not deliver, most
//  obviously to the users it resembles least. "Map" is what the figure actually is, and the
//  possessive now lives on the caption, where `YOUR LIFTS` is literally true.
//
//  Without distinct colours a lit figure gives no clue which question is being answered, and the
//  two that matter disagree most exactly when it counts — after a layoff, coverage is unchanged
//  and trained has gone dark. Teal is `StrengthTier.intermediate`'s, already in the palette.
//

import SwiftUI
import BullMuscleMap

// MARK: - Reading

enum MuscleMapReading: String, CaseIterable, Identifiable {
    /// DECLARATION ORDER IS TAB ORDER — `allCases` is what `MuscleMapReadingTabs` draws, so
    /// moving a case here moves the pill. Raw values are the case names and nothing persists
    /// the selection, so reordering carries no migration.
    ///
    /// Coverage sits in the middle because it is the reading the tab opens the most questions
    /// about; Trained is on the right as the time-bounded one, furthest from the static
    /// reference view at the left.
    case anatomy, coverage, training
    var id: String { rawValue }

    var label: String {
        switch self {
        case .anatomy:  return "Full"
        case .training: return "Trained"
        case .coverage: return "Coverage"
        }
    }

    /// FIRST line of the eyebrow, where "BODY MAP" used to be fixed.
    ///
    /// TWO OF THE THREE SAY "YOUR", and the one that does not is the point of the distinction.
    /// Coverage and Trained are readings OF THIS READER — their colours come from lifts this
    /// account has chosen and sets it has logged — so naming them that way is accurate and it is
    /// the thing that makes the tab feel like a record rather than a diagram. Full is the reference
    /// view: the same 37 regions in the same hues for everybody, nothing of the reader in it. It
    /// would be the only false "your" on the tab, so it keeps the tab's own name.
    var title: String {
        switch self {
        case .anatomy:  return "Body Map"
        case .coverage: return "Your Coverage"
        case .training: return "Your Training"
        }
    }

    /// Second line of the eyebrow — names the SCOPE, which is the thing the tab label alone
    /// leaves ambiguous. "Coverage" without it reads as "coverage this week"; "Full" without it
    /// reads as a completeness claim rather than a reference view.
    ///
    /// "YOUR LIFTS" rather than "FIVE LIFTS": the selection is five today and the whole point of
    /// the coverage view is the day it becomes a basket the user picks, at which point a hard
    /// number would be wrong and nobody would notice.
    var caption: String {
        switch self {
        case .anatomy:  return "ALL GROUPS"
        case .training: return "LAST \(LiftMomentum.windowDays) DAYS"
        case .coverage: return "YOUR LIFTS"
        }
    }

    /// Top end of this reading's colour ramp, or nil for a reading that has no scale.
    ///
    /// `anatomy` is nil and that is the point: it lights every group in its own hue, so there is no
    /// one-dimensional scale to key. Its slot in the key carries instructions instead.
    var rampTarget: (red: Double, green: Double, blue: Double)? {
        switch self {
        case .anatomy:  return nil
        case .training: return Self.redOrangeRamp
        case .coverage: return LiftMomentum.accentRamp
        }
    }

    /// TRAINED'S COLOUR. Red-orange.
    ///
    /// Named for the colour rather than the reading on purpose: this slot has now changed hands
    /// twice — it was Coverage's, became Trained's, and has now changed hue — and a constant
    /// called `trainedRamp` would be renamed again the next time rather than just reassigned.
    ///
    /// THE TIGHTEST PAIRING THIS SLOT HAS HAD, and worth knowing. At hue 9° it sits only 32°
    /// from Coverage's amber (41°) — against 86° for the magenta it replaces. Red and amber are
    /// neighbours on the wheel, so the two scaled readings are no longer separated by hue alone.
    ///
    /// Pushed to the RED end of red-orange for exactly that reason: every degree back toward
    /// orange is a degree closer to Coverage. Saturation 0.83 against amber's 0.69 carries the
    /// rest of the distinction — a desaturated red is where this would start reading as a dim
    /// amber. Hue survives Lambert shading unchanged, since that multiplies brightness, so the
    /// 32° holds at every lighting level; it is saturation that must not be given away.
    ///
    /// Still clear of the tier palette: 133° from `advanced`, 202° from `beginner`.
    ///
    /// Written as raw components because the ramp needs them; pulling them back out of a
    /// `Color` round-trips through a colour space.
    /// Trained's alone. The Lift tab's Due→Worked spectrum briefly shared it and has gone back
    /// to amber, so there is nothing to keep this in sync with — a literal is honest again.
    static let redOrangeRamp = (red: 0.93, green: 0.28, blue: 0.16)

    /// A SINGLE FOCUSED LIFT, and deliberately the SAME colour as Coverage — so it followed
    /// Coverage through the swap and is now amber.
    ///
    /// It was a colour of its own on the argument that one lift is neither Full, Trained nor
    /// Coverage. That argument was wrong about which question it answers: the figure for one lift
    /// is produced by `coverageWeights(exerciseIds: [id])` — literally coverage, at a scope of one.
    /// Same question, narrower basket, so the same hue is honest, and the toggle showing no pill
    /// selected is what distinguishes the scope.
    ///
    /// Kept as its own name rather than folded into the reading so the two can diverge again
    /// without hunting call sites.
    static let liftFocus = Color.appAccent

    /// Words at the cold and hot ends of the scale, or nil where there is no scale.
    ///
    /// SINGLE WORDS, PARALLEL PARTS OF SPEECH. "Due / Worked" are both states the lift is in, so
    /// coverage's pair had to be too — "Missed / Covered" rather than "Gap / Covered", which mixes
    /// a noun with an adjective, or "Not covered / Covered", which is the same word twice and makes
    /// the reader parse a negation at a glance.
    var scaleLabels: (cold: String, hot: String)? {
        switch self {
        case .anatomy:  return nil
        case .training: return ("Due", "Worked")
        case .coverage: return ("Missed", "Covered")
        }
    }

    /// The selected-tab colour, and the figure's tint where the figure has one.
    ///
    /// Anatomy borrows white rather than a hue of its own: it is already the multicoloured
    /// reading, so giving its tab an accent would be claiming a colour the figure does not use.
    var tint: Color {
        switch self {
        // CORNFLOWER, NOT WHITE. The note below is still the reason it cannot have a hue the figure
        // uses — Full lights all 37 groups in their own colours, so borrowing one would claim a
        // meaning it does not have. White satisfied that and said nothing: the one tab with no
        // colour read as the disabled one.
        //
        // A COOL BLUE IS THE ONE SAFE DIRECTION. Coverage is amber and Trained is red-orange, both
        // warm and both scales; the anatomy palette itself is warm earth tones. A cold hue is
        // unclaimed by any of them, so it reads as a different KIND of view rather than a third
        // point on the same ramp — which is exactly what Full is.
        case .anatomy:  return Color(red: 0.55, green: 0.70, blue: 0.95)
        case .training: return Color(red: Self.redOrangeRamp.red,
                                     green: Self.redOrangeRamp.green,
                                     blue: Self.redOrangeRamp.blue)
        case .coverage: return .appAccent
        }
    }
}

// MARK: - Scale key

/// The swatch scale under the reading tabs — and, where a reading has no scale, the prompt that
/// tells you what to do instead.
///
/// MOVED HERE FROM THE LIFT LIST, which changes what it is a key TO. Under the list it labelled the
/// row icons; under the tabs it labels the FIGURE, which is where the colour actually carries most
/// of the meaning — 34 lit regions against five row icons.
///
/// The rows lose nothing by it: each one states its recency in words ("4d ago", "Never"), so a row
/// never depended on the key to be read.
///
/// THE ROW ICONS NOW FOLLOW THE READING. This used to note that they stayed heat-tinted in every
/// reading, the list being decoupled from the figure — which meant that on Coverage the key and the
/// row icons were deliberately different colours describing different things. That was the defence
/// of an accident: two scales were live in one viewport with nothing saying so. The icons are
/// heat-tinted on Trained and flat amber otherwise; see `LiftRow.iconColor`.
struct MuscleMapScaleKey: View {
    let reading: MuscleMapReading

    /// Set while a single lift is selected in the list. Takes over the slot, because what the
    /// figure is showing has stopped being a scale and started being one named thing.
    var selectedLift: MuscleActivation.MappedLift? = nil
    var onClearLift: () -> Void = {}

    /// Whether a muscle is selected. USED ONLY TO SWAP THE PROMPT — the chip that names it and
    /// clears it lives on the list's header row, beside the sort control.
    ///
    /// The chip was briefly in this slot. It worked, but it cost the Trained and Coverage ramps:
    /// a muscle selection would hide the very scale being used to read the muscle. The list header
    /// already had an empty left half and only one muscle can be selected at a time, so the chip
    /// fits there for free and the ramps stay up.
    var hasSelectedRegion: Bool = false

    var body: some View {
        // 20pt reserved in every state, so nothing in the viewport shifts as the slot changes job.
        //
        // ONE SLOT, THREE JOBS — a scale where there is a scale, a prompt where there is not, and
        // the name of a focused lift. Reusing the real estate rather than stacking rows is what
        // keeps the figure as tall as it is.
        ZStack {
            if let selectedLift {
                selection(selectedLift)
            } else if let target = reading.rampTarget, let labels = reading.scaleLabels {
                HStack(spacing: 5) {
                    Text(labels.cold)
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.4))

                    ForEach([0.0, 0.2, 0.4, 0.6, 0.8, 1.0], id: \.self) { step in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(LiftMomentum.tint(step, toward: target))
                            .frame(width: 11, height: 11)
                    }

                    Text(labels.hot)
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.4))
                }
            } else {
                // INSTRUCTION, NOT A KEY. Full has no scale to explain, and tapping a muscle is the
                // one thing this reading is for that nothing else on the tab hints at. Italic and
                // dim on purpose: it is a nudge in a slot the eye has learned carries a legend, so
                // it must not read as a label for something.
                // The prompt answers itself once obeyed. Full has no scale to key, so this slot
                // is only ever instruction or state, and leaving it asking for something already
                // done is the thing that reads as broken.
                Text(hasSelectedRegion ? "Selected" : "Select a muscle group")
                    .font(.system(size: 10).italic())
                    .foregroundStyle(.white.opacity(0.38))
            }
        }
        .frame(height: 20)
        .animation(.easeOut(duration: 0.18), value: reading)
        .animation(.easeOut(duration: 0.18), value: selectedLift)
        .animation(.easeOut(duration: 0.18), value: hasSelectedRegion)
    }

    /// The whole thing clears the selection, not just the X. The row that made the selection may
    /// have scrolled out of the window, so tapping it again is not always available — and a label
    /// that is the only way out of a state needs a target bigger than an 8pt glyph.
    private func selection(_ lift: MuscleActivation.MappedLift) -> some View {
        Button(action: onClearLift) {
            HStack(spacing: 6) {
                Text(lift.name)
                    .font(.bebasNeue(size: 15))
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)

                // "INVOLVED", NOT "WORKED". Worked means trained, which is what the Trained
                // reading measures and is exactly what this is not — the figure is showing the
                // lift's anatomy, with no heat and no recency in it. A lift you have never
                // performed still involves the same muscles.
                Text("MUSCLES INVOLVED")
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(1.0)
                    .foregroundStyle(MuscleMapReading.liftFocus.opacity(0.85))

                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 11)
            .frame(height: 20)
            .background(Capsule().fill(Color.black.opacity(0.45)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Showing muscles involved in \(lift.name). Tap to clear.")
    }
}

// MARK: - Panel

struct MuscleMapPanel: View {
    let reading: MuscleMapReading
    /// Region id → 0...1 for `training` and `coverage`. Ignored by `anatomy`, which lights
    /// everything.
    let weights: [String: Float]
    /// Tapped region, owned by the caller so the label and the figure cannot disagree.
    @Binding var selectedRegion: String?

    var softness: Float = 0.10
    var shade: Float = 0.60
    var background: Color = Color(white: 0.07)
    var restingAngle: Double = 0

    /// Region weights that outrank everything else, or nil. Set when a single LIFT is selected in
    /// the list, so the figure shows what that one lift works.
    var focus: [String: Float]? = nil

    /// Whether a tapped muscle STAYS isolated on the figure.
    ///
    /// TRUE ONLY ON FULL. Full is a reference diagram with nothing else to say, so isolating one
    /// group is the most useful thing a tap can do. Trained and Coverage are already showing a
    /// measurement, and replacing it with a single muscle at full strength throws away the reading
    /// the user came for — the brightness of the muscle they tapped IS the answer, and isolating it
    /// to a flat 1.0 destroys exactly that. There they get `flashRegion` instead: the tap is
    /// acknowledged, the list filters, and the measurement stays on screen.
    var locksSelection: Bool = true

    /// A region to light at full strength in white, briefly, regardless of the reading.
    ///
    /// The acknowledgement for a tap that does not lock. It has to override strength as well as
    /// colour: the package renders `base + (tint - base) * strength`, so a tint on an unworked
    /// muscle at strength 0 is invisible — the flash would silently do nothing on precisely the
    /// cold muscles a user is most likely to be prodding at.
    var flashRegion: String? = nil

    /// Idle turntable spin, stopped front-on when switched off. Off by default: the Body tab's
    /// figure is something you read and turn yourself, and a view that moves on its own while you
    /// are trying to tap a muscle on it is actively hostile.
    var autoRotate: Bool = false

    /// Called when a drag or pinch stops the idle spin. Pair it with setting `autoRotate` false,
    /// or the next state change will restart a rotation the user has taken hold of.
    var onUserTurn: (() -> Void)? = nil

    /// Fired on any tap on the figure, in ADDITION to the region selection below.
    ///
    /// For callers that treat the figure as a doorway rather than a control — the Lift tab, where
    /// `locksSelection` is false and `selectedRegion` is a constant, so the existing tap handling
    /// already runs and already does nothing visible.
    ///
    /// SAFE ALONGSIDE DRAG-TO-ROTATE. The package runs separate pan and tap recognisers, so this
    /// cannot fire at the end of a rotation — the gesture that turned the figure is not a tap.
    var onTap: (() -> Void)? = nil

    /// Fires once, when the figure's geometry has reached the scene.
    ///
    /// FOR REVEALING, NOT FOR TIMING. Every instance bakes vertex colours on appear, and
    /// `BullAsset.prewarm()` runs at launch only while signed out — so a signed-in user opening a
    /// figure pays a cold bake, and a hardcoded fade delay is a guess that is wrong on both a fast
    /// phone and a slow one. A host that wants to fade the figure in should hang the fade off this
    /// instead. Forwarded straight from the package's own callback.
    var onFirstDraw: (() -> Void)? = nil

    /// False while a gesture is driving `restingAngle`, so the figure tracks the finger instead of
    /// easing toward it — see `animatesAngle` on `BullMuscleMapView`.
    var animatesAngle: Bool = true

    /// SELECTION OVERRIDES THE READING, and there are two kinds of selection.
    ///
    /// A focused lift wins outright: the caller has computed that lift's involvement map and the
    /// figure should show exactly it.
    ///
    /// A tapped muscle switches to `.region`, which the package renders as that region alone at
    /// full strength and everything else at zero — the "dim out everything but this" behaviour,
    /// for free, with no second code path.
    ///
    /// LIFT ABOVE REGION because the caller clears the lift whenever a new region is tapped, so by
    /// the time both are set the lift is the more recent choice. The region survives as the list's
    /// filter; it has just stopped being what the figure is showing.
    private var highlight: BullHighlight {
        if let focus { return .weights(focus) }
        if locksSelection, let selectedRegion { return .region(selectedRegion) }
        return reading == .anatomy ? .all : .weights(flashed)
    }

    /// The reading's weights with the flashed region forced to full. `.all` needs no equivalent —
    /// every region is already at 1 in the anatomy reading, which is also the only reading that
    /// locks, so it never flashes.
    private var flashed: [String: Float] {
        guard let flashRegion else { return weights }
        var combined = weights
        combined[flashRegion] = 1
        return combined
    }

    /// Anatomy paints every group its own hue; the other two use one colour throughout. A
    /// selected region keeps the colour its reading would have given it, so tapping isolates
    /// without recolouring — the muscle you tapped is the one you were already looking at.
    ///
    /// BRIGHTENED. The asset's palette is mid-tone — pleasant on a white page, muddy against a
    /// near-black viewport under Lambert shading, which multiplies everything down again. Raised
    /// in HSB rather than by scaling RGB, so a colour gets brighter instead of washing toward
    /// white and losing the hue that distinguishes it from its neighbour.
    private var regionTints: [String: UIColor] {
        var tints: [String: UIColor] = [:]

        if reading == .anatomy {
            tints = BullAsset.colors.mapValues { color in
                var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
                guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
                else { return color }
                return UIColor(hue: hue,
                               saturation: min(1, saturation * 1.12),
                               brightness: min(1, brightness * 1.35),
                               alpha: alpha)
            }
        }

        // WHITE, which is not any reading's colour — so the flash reads as "this one, right here"
        // rather than as the figure having changed what it is showing. Written last so it wins over
        // the anatomy palette if the two ever overlap.
        if let flashRegion {
            tints[flashRegion] = .white
        }

        return tints
    }

    var body: some View {
        BullMuscleMapView(
            highlight: highlight,
            softness: softness,
            angle: restingAngle,
            // Turntable only. The figure stands and spins; it cannot be tipped onto its back.
            lockTilt: true,
            shade: shade,
            background: UIColor(background),
            // A focused lift takes the fourth colour, not the reading's — the reading is
            // suspended while one lift owns the figure.
            tint: UIColor(focus == nil ? reading.tint : MuscleMapReading.liftFocus),
            // Suppressed under a focused lift so one lift's involvement is not drawn in 34
            // hues — colour meaning "which muscle" while brightness means "how much" is two
            // scales on one figure. The flash still gets through, because it is the only thing in
            // `regionTints` that is an acknowledgement rather than a palette.
            regionTints: focus == nil ? regionTints : flashRegion.map { [$0: UIColor.white] } ?? [:],
            autoRotate: autoRotate,
            // Before `onUserTurn`, because the package's init declares it there and Swift takes
            // arguments in declaration order.
            onFirstDraw: onFirstDraw,
            onUserTurn: onUserTurn,
            onRegionTap: { tapped in
                onTap?()
                withAnimation(.easeOut(duration: 0.2)) {
                    // Tapping the same muscle again, or missing the figure, clears it. No close
                    // button — a selection you cannot dismiss by the gesture that made it is the
                    // kind of thing people poke at twice and then give up on.
                    selectedRegion = (tapped == selectedRegion) ? nil : tapped
                }
            },
            // LAST, because the package declares it last. Swift takes arguments in declaration
            // order, and `swiftc -parse` will not catch a misplaced one — the same trap
            // `onFirstDraw` above was caught in.
            animatesAngle: animatesAngle
        )
    }
}

// MARK: - Overlaid chrome

/// The eyebrow in the viewport's top-left.
///
/// Bebas, matching the wordmark — the only display type in the Trends tab, which is the point:
/// the viewport is a different kind of surface from the cards around it and the type says so.
struct MuscleMapTitle: View {
    let reading: MuscleMapReading

    /// True while one lift owns the figure. The caption has to change with it — the readings' own
    /// captions all describe a POPULATION ("all groups", "the last fortnight", "your lifts"), and
    /// every one of them is false of a figure showing a single exercise.
    var isLiftFocused: Bool = false

    /// "ONE LIFT", not the lift's name and not "muscles involved" — both of those are already on
    /// the capsule under the tabs, and the eyebrow's job is the SCOPE, which is what narrowed.
    /// Parallel in form to the three it replaces, so the line reads as the same slot answering the
    /// same question rather than as a different kind of message.
    private var caption: String {
        isLiftFocused ? "ONE LIFT" : reading.caption
    }

    /// `liftFocus` while focused, matching the figure, the capsule and the selected row — and NOT
    /// any reading's colour, because no reading is selected.
    ///
    /// (This said "violet", which it was. `MuscleMapReading.liftFocus` is `Color.appAccent` now.)
    private var captionTint: Color {
        isLiftFocused ? MuscleMapReading.liftFocus : reading.tint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: -2) {
            // NAMES THE READING, not the tab. "BODY MAP" sat here through all three readings while
            // the line under it did all the work of saying which one was on screen — so the largest
            // text in the viewport was the only text that never changed. Full still says it, because
            // Full is the only reading the tab's own name is true of; see `MuscleMapReading.title`.
            //
            // Lift focus keeps "Body Map" too: a focused lift is not a reading, so neither "your
            // coverage" nor "your training" describes what is on the figure.
            Text(isLiftFocused ? MuscleMapReading.anatomy.title : reading.title)
                .font(.bebasNeue(size: 26))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.92))

            Text(caption)
                .font(.inter(size: 9))
                .tracking(1.6)
                .foregroundStyle(captionTint.opacity(0.85))
        }
        .animation(.easeOut(duration: 0.18), value: isLiftFocused)
        .accessibilityElement(children: .combine)
    }
}

/// Rotation affordance, and now also a control.
///
/// It began as a hint, because a 3D view that turns looks identical to one that does not and
/// nothing else on this tab answers a horizontal drag. An icon that signals "this moves" and then
/// does nothing when pressed is worse than no icon — so it flips the figure front to back, which
/// is the rotation people actually want and the one that is tedious to reach by dragging.
///
/// `rotate.3d` rather than a flat circular arrow: it carries perspective, so it reads as turning
/// an object in space rather than as refresh. Nudged a few degrees further off-axis because the
/// symbol's own tilt is subtle at 15pt.
struct MuscleMapFlipButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "rotate.3d")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.38))
                .rotationEffect(.degrees(-12))
                // 44pt target around a 15pt glyph — it sits in the corner of a large render
                // where a tight hit box is easy to miss.
                .frame(width: 44, height: 44, alignment: .topTrailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Turn the figure around")
        .accessibilityHint("Drag left or right to rotate freely")
    }
}

/// The label that appears over the figure when a muscle is tapped.
///
/// Carries the family as well as the name because several regions are halves of one muscle —
/// "Long head" alone is ambiguous, "Arms · Triceps · long head" is not.
struct MuscleMapBlip: View {
    let regionId: String
    let tint: Color

    private var region: BullRegion? {
        BullAsset.regions.first { $0.id == regionId }
    }

    var body: some View {
        if let region {
            HStack(spacing: 7) {
                Circle()
                    .fill(tint)
                    .frame(width: 5, height: 5)

                VStack(alignment: .leading, spacing: 0) {
                    Text(region.name)
                        .font(.inter(size: 12))
                        .foregroundStyle(.white.opacity(0.95))
                    Text(region.family.uppercased())
                        .font(.inter(size: 8))
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.black.opacity(0.62)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.35), lineWidth: 1))
            // Scales from the centre as it arrives, which is what makes it read as a blip rather
            // than as a panel sliding in.
            .transition(.scale(scale: 0.88).combined(with: .opacity))
            .accessibilityElement(children: .combine)
        }
    }
}

/// Low-profile reading switch, overlaid on the viewport's lower edge.
///
/// Not a `Picker(.segmented)` — that carries UIKit's own fill and sizing and would read as a
/// system component dropped onto a 3D render. Two labels and a capsule, matched to the figure's
/// colour so the selected state and the thing it selects agree.
struct MuscleMapReadingTabs: View {
    @Binding var reading: MuscleMapReading

    /// When true NO tab appears selected, because the figure is showing something none of them
    /// describes. Leaving one lit would claim the focused lift was that reading.
    var isSuspended: Bool = false

    /// Fires on EVERY tap, including a tap on the already-active reading.
    ///
    /// Needed because the binding alone is not enough to get out of the suspended state: with no
    /// tab visibly selected, tapping "Trained" when `reading` is already `.training` would not
    /// change the binding, so an `onChange` observer would never fire and the tap would do
    /// nothing — the one tap most likely to be made, since no tab looks active.
    var onSelect: (MuscleMapReading) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MuscleMapReading.allCases) { option in
                let selected = option == reading && !isSuspended
                Button {
                    // Matches the app's existing idiom — `.light` impact, same as HubView,
                    // SetPlanCatalogView and the onboarding flow.
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.easeOut(duration: 0.18)) {
                        reading = option
                        onSelect(option)
                    }
                } label: {
                    Text(option.label)
                        .font(.inter(size: 11))
                        .tracking(0.6)
                        .foregroundStyle(selected ? Color.black : .white.opacity(0.55))
                        // EQUAL WIDTHS. Sized to content, "Full" was half the width of
                        // "Coverage" and the selected pill jumped size as well as position,
                        // which read as three unrelated buttons rather than one switch.
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(Capsule().fill(selected ? option.tint : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        // Fixed overall width so the three equal thirds have something to divide. Wide enough for
        // "Coverage" with air around it; the control is a switch, not a toolbar, and letting it
        // span the viewport would make it the loudest thing on screen.
        .frame(width: 272)
        // A dark trough so the control stays legible over whatever part of the figure is behind
        // it. `.ultraThinMaterial` reads as iOS chrome rather than as part of the viewport.
        .background(Capsule().fill(Color.black.opacity(0.45)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 1))
    }
}
