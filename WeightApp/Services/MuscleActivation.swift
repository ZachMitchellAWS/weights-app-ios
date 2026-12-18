//
//  MuscleActivation.swift
//  WeightApp
//
//  Which muscles each lift works, and how much — the bridge between `LiftMomentum.heatByExercise`
//  and the `BullMuscleMap` figure on the Body tab.
//
//  WHY THIS IS THE ONLY NEW LOGIC. `heatByExercise` already produces a 0...1 score per lift and
//  `LiftMomentum.tint` already turns a score into a colour. The package already takes
//  `[String: Float]` region weights. The only thing missing was the anatomy.
//
//  ── The data lives in JSON, not here ──
//
//  `Resources/muscle_involvement.json`, read once at first use. It was a Swift literal, which was
//  fine for the ten exercises somebody typed by hand and hopeless for a hundred and thirty two:
//  the file is authored by round-tripping it through a model and back, and nobody should have to
//  edit Swift to do that.
//
//  It is NOT in the database, and should not be. It is identical for every user and versioned
//  with the release, so syncing it would mean carrying 132 rows per account that can never
//  differ. `BullMuscleMap` ships its own `groups.json` the same way, for the same reason.
//
//  ── Four categories, each owning a band ──
//
//  This began as five fixed levels — primary/major/secondary/assisting/stabiliser — where every
//  muscle in a level rendered identically. That is the limitation the bands remove: two muscles
//  can both be tertiary and still differ, which is usually true.
//
//      primary     0.80 – 1.00   the muscle the exercise is for
//      secondary   0.55 – 0.79   meaningfully trained, not the target
//      tertiary    0.30 – 0.54   contributes
//      stabilizer  0.01 – 0.29   holds position, does not move the load
//
//  A value MUST sit inside its own band, and `validate()` enforces it. That check is the point of
//  having bands at all: the likeliest error in a model-authored file is a muscle filed as tertiary
//  and then scored like a primary, and finding that by eye across 132 exercises is not realistic.
//
//  VALUES ARE PERCEPTUAL. 0.5 means "looks half as lit", not half the light — `linearLight`
//  converts before the figure sees them, because SceneKit renders in linear space.
//

import SwiftUI

enum MuscleActivation {

    // MARK: - Involvement

    /// How much a lift works one muscle: which band, and where inside it.
    struct Involvement: Hashable {
        let tier: Tier
        /// 0...1, perceptual. Guaranteed inside `tier.band` for any data that passed `validate()`.
        let value: Double

        /// The old `rawValue`, for callers that only need a number to sort or threshold by.
        var degree: Int { Int((value * 100).rounded()) }
    }

    enum Tier: String, CaseIterable, Comparable {
        case primary, secondary, tertiary, stabilizer

        var band: ClosedRange<Double> {
            switch self {
            case .primary:    return 0.80...1.00
            case .secondary:  return 0.55...0.79
            case .tertiary:   return 0.30...0.54
            case .stabilizer: return 0.01...0.29
            }
        }

        /// Shown on the Body tab's involvement pill.
        var label: String { rawValue.uppercased() }

        /// Warm at the top of the scale, cooling and greying toward the bottom, so the four read
        /// as one ramp rather than four unrelated tags. Primary is the app accent, which is
        /// already what "this is the thing" looks like everywhere else.
        ///
        /// LIVES HERE, not on a view. The Body tab's pill and the developer studio both need it,
        /// and the first version had production code reaching into
        /// `MuscleInvolvementStudio.tierColor` — a shipping screen depending on a debug tool,
        /// which breaks the moment anyone excludes the tool from a build.
        var color: Color {
            switch self {
            case .primary:    return Color(red: 1.00, green: 0.78, blue: 0.31)
            case .secondary:  return Color(red: 0.93, green: 0.55, blue: 0.26)
            case .tertiary:   return Color(red: 0.62, green: 0.60, blue: 0.70)
            case .stabilizer: return Color(red: 0.45, green: 0.47, blue: 0.55)
            }
        }

        /// Ordered strongest-first, which is the order a reader expects and the order the Body
        /// tab's lift list is ranked in.
        private var rank: Int {
            switch self {
            case .primary: return 0
            case .secondary: return 1
            case .tertiary: return 2
            case .stabilizer: return 3
            }
        }

        static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rank < rhs.rank }
    }

    // MARK: - Loading

    /// Decoded shape of one exercise in the file. `name` is deliberately ignored everywhere
    /// except diagnostics — the key is the id, which is reserved and stable, while the name is a
    /// label that has already been proposed for change once.
    private struct Entry: Decodable {
        let name: String?
        let primary: [String: Double]?
        let secondary: [String: Double]?
        let tertiary: [String: Double]?
        let stabilizer: [String: Double]?

        func byTier() -> [(Tier, [String: Double])] {
            [(.primary, primary ?? [:]), (.secondary, secondary ?? [:]),
             (.tertiary, tertiary ?? [:]), (.stabilizer, stabilizer ?? [:])]
        }
    }

    private struct Document: Decodable {
        let exercises: [String: Entry]
    }

    private static let resourceName = "muscle_involvement"

    /// Raw decode, kept separate so `validate()` can report a load failure as such rather than as
    /// "every exercise is empty", which is what the rest of the app would otherwise see.
    private static let loaded: Result<[UUID: [String: Involvement]], LoadError> = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "json") else {
            return .failure(.missingFromBundle)
        }
        do {
            let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
            var out: [UUID: [String: Involvement]] = [:]
            for (key, entry) in document.exercises {
                guard let id = UUID(uuidString: key) else { continue }
                var regions: [String: Involvement] = [:]
                for (tier, values) in entry.byTier() {
                    for (region, value) in values {
                        regions[region] = Involvement(tier: tier, value: value)
                    }
                }
                // An exercise with no muscles lights nothing. Dropped rather than stored empty,
                // so `mappedExerciseIds` and `displayLifts` keep meaning "lifts the figure can
                // actually draw" — which is what every caller assumes.
                if !regions.isEmpty { out[id] = regions }
            }
            return .success(out)
        } catch {
            return .failure(.undecodable(String(describing: error)))
        }
    }()

    enum LoadError: Error {
        /// THE FAILURE TO FEAR. This is the app's first bundled JSON, and the project uses a
        /// synchronized root group, so the file's membership in Copy Bundle Resources is
        /// inferred rather than declared. If that inference ever fails the figure simply never
        /// lights, which looks like a rendering bug and is not one.
        case missingFromBundle
        case undecodable(String)

        var message: String {
            switch self {
            case .missingFromBundle:
                return "muscle_involvement.json is not in the app bundle — check it is a member "
                     + "of the app target's Copy Bundle Resources phase"
            case .undecodable(let detail):
                return "muscle_involvement.json could not be decoded: \(detail)"
            }
        }
    }

    /// Exercise id -> muscle id -> involvement.
    ///
    /// Empty on a load failure, which is why `validate()` exists and is called at launch: every
    /// downstream symptom of an empty map is silent.
    static let byExercise: [UUID: [String: Involvement]] = {
        switch loaded {
        case .success(let map): return map
        case .failure: return [:]
        }
    }()

    // MARK: - Validation

    /// Problems with the data file. Empty is the only acceptable result.
    ///
    /// Called from the `#if DEBUG` block at launch. Modelled on `unknownRegionIDs` below, which
    /// has done the same job for region names since the first mapping was written.
    ///
    /// Returns rather than asserts so the caller decides how loud to be, and so the "still empty"
    /// count can be reported as progress rather than as a failure while the file is being filled.
    static func validate(knownRegionIDs: Set<String>) -> (problems: [String], unmapped: Int) {
        if case .failure(let error) = loaded {
            return ([error.message], Exercise.builtInTemplates.count)
        }

        var problems: [String] = []
        let knownExercises = Set(Exercise.builtInTemplates.map(\.id))
        let namesById = Dictionary(
            uniqueKeysWithValues: Exercise.builtInTemplates.map { ($0.id, $0.name) }
        )

        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(Document.self, from: data)
        else { return (["could not re-read the file for validation"], 0) }

        for (key, entry) in document.exercises {
            let label = entry.name ?? key
            guard let id = UUID(uuidString: key) else {
                problems.append("\(label): not a valid UUID")
                continue
            }
            if !knownExercises.contains(id) {
                problems.append("\(label): no exercise with this id in builtInTemplates")
            }

            // A muscle in two categories at once has no single answer for the pill, and
            // whichever is decoded last would silently win.
            var seen: [String: Tier] = [:]
            for (tier, values) in entry.byTier() {
                for (region, value) in values {
                    if !knownRegionIDs.contains(region) {
                        problems.append("\(label).\(tier.rawValue): unknown muscle '\(region)'")
                    }
                    if !tier.band.contains(value) {
                        problems.append(
                            "\(label).\(tier.rawValue): '\(region)' is \(value), outside "
                            + "\(tier.band.lowerBound)...\(tier.band.upperBound)"
                        )
                    }
                    if let other = seen[region] {
                        problems.append(
                            "\(label): '\(region)' appears in both \(other.rawValue) "
                            + "and \(tier.rawValue)"
                        )
                    }
                    seen[region] = tier
                }
            }
        }

        for id in knownExercises where document.exercises[id.uuidString] == nil {
            problems.append("\(namesById[id] ?? id.uuidString): missing from the file entirely")
        }

        let unmapped = knownExercises.count - byExercise.count
        return (problems, unmapped)
    }

    struct MappedLift: Identifiable, Hashable {
        let id: UUID
        let name: String
        let icon: String
    }

    /// Every lift that has a muscle mapping, in display order: the five fundamentals in strength-
    /// tier order, then everything else in `Exercise.builtInTemplates` order.
    ///
    /// DERIVED FROM `byExercise` RATHER THAN LISTED SEPARATELY, so "all lifts" cannot drift from
    /// "lifts the figure knows how to light". Adding a mapping above is the only step needed to
    /// make a lift appear in the list — there is no second place to remember.
    ///
    /// Name and icon come from `Exercise.builtInTemplates` for all of them, including the five, so
    /// one lookup serves every row. `TrendsCalculator.fundamentalExercises` carries the same name
    /// and icon for its five, but only for its five.
    static let displayLifts: [MappedLift] = {
        let mapped = Set(byExercise.keys)
        let fundamentalOrder = TrendsCalculator.fundamentalExercises.map(\.id)
        let byId = Dictionary(
            uniqueKeysWithValues: Exercise.builtInTemplates.map { ($0.id, $0) }
        )

        func lift(_ id: UUID) -> MappedLift? {
            guard let template = byId[id] else { return nil }
            return MappedLift(id: id, name: template.name, icon: template.icon)
        }

        let fundamentals = fundamentalOrder.filter(mapped.contains).compactMap(lift)
        let rest = Exercise.builtInTemplates
            .map(\.id)
            .filter { mapped.contains($0) && !fundamentalOrder.contains($0) }
            .compactMap(lift)

        return fundamentals + rest
    }()

    /// Ids of every mapped lift — the set `LiftMomentum` must be asked to score so that a basket
    /// lift outside the five fundamentals still gets real heat.
    static var mappedExerciseIds: Set<UUID> { Set(byExercise.keys) }

    /// How hard `exerciseId` works `regionId`, on the same 0-3 scale. Zero when the lift does not
    /// touch it at all — which is what the muscle filter tests.
    static func degree(exerciseId: UUID, regionId: String) -> Int {
        byExercise[exerciseId]?[regionId]?.degree ?? 0
    }

    /// The full involvement — category and value — or nil if this lift does not touch the muscle.
    ///
    /// `degree` above answers "how much" as a bare number, which is all the filtering and sorting
    /// ever needed. The Body tab's pill needs the CATEGORY, and deriving one from the other at
    /// the call site would put the band thresholds in two places.
    static func involvement(exerciseId: UUID, regionId: String) -> Involvement? {
        byExercise[exerciseId]?[regionId]
    }

    /// Highest degree any single lift assigns, i.e. the top of the 0-3 scale.
    /// Top of the scale — `.primary`, read off the type rather than restated, so widening or
    /// narrowing the levels cannot leave this behind.
    /// `maxDegree` IS GONE. Values arrive 0...1 already, so dividing by the top of a 0-100
    /// scale was the only thing it did and there is nothing left to normalise against. Its old
    /// job — "read the ceiling off the type so widening the scale cannot desync" — is now done
    /// by the bands, which the file is validated against.

    /// A PERCEPTUAL fraction (what the level means) to the LINEAR strength the package wants.
    ///
    /// REQUIRED, and its absence was a real bug rather than a matter of taste. The package blends
    /// `base + (tint - base) * strength` in LINEAR light, then the display re-encodes to sRGB — a
    /// curve that lifts low values hard. Handing 0.40 straight through therefore rendered at about
    /// 73% of the way to full amber, not 40%: `.secondary` came out at (184, 151, 93) where the
    /// legend swatch for the same level is (136, 114, 66), and `.stabiliser` at (128, 116, 99)
    /// against the legend's (76, 70, 58) — nearly double. Every level above the floor was
    /// over-lit, which is why a row looked like it hammered the entire back.
    ///
    /// With this applied each level lands within a couple of points of its own legend swatch, so
    /// the figure and the Due/Worked ramp beside it finally describe the same scale. It also means
    /// the levels can be read as what they claim to be — `.secondary` looks like 40%, because it
    /// now is.
    private static func linearLight(_ perceptual: Double) -> Float {
        let c = min(max(perceptual, 0), 1)
        return Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4))
    }

    // MARK: - Combining with training heat

    /// How much of a lift's dose reaches a muscle at each involvement tier.
    ///
    /// STABILISERS GET NOTHING. Holding position is not training the muscle, and counting it is
    /// how a week of presses and rows used to light the calves. Tertiary gets a fifth: it
    /// contributes, and a lot of it adds up, but one lift alone should barely show it.
    static func trainingShare(_ tier: Tier) -> Double {
        switch tier {
        case .primary:    return 1.0
        case .secondary:  return 0.5
        case .tertiary:   return 0.2
        case .stabilizer: return 0.0
        }
    }

    /// Per-region brightness for the Trained figure, from `LiftMomentum.doseByExercise`.
    ///
    /// SCORED PER MUSCLE, A SUM (2026-12-14). It used to take each lift's clamped heat and show a
    /// region at its brightest single contributor times involvement, which meant any lift at full
    /// heat lit everything it touched, down to its stabilisers, at a fixed fraction. Now each
    /// lift's dose is shared out by `trainingShare`, the shares are summed per muscle, and the sum
    /// is saturated the same way a lift's is. Summing is what the evidence counts — weekly hard
    /// sets per muscle, from whichever lift — and the soft ceiling in `LiftMomentum.saturate` is
    /// what keeps it from pinning the spinal erectors that most lifts touch, which is the reason
    /// the old version used `max`.
    ///
    /// THE INVOLVEMENT VALUE NO LONGER SCALES BRIGHTNESS; the tier does. A muscle's status is how
    /// trained it is, and "the deadlift works this at 0.86 rather than 0.83" is not a difference
    /// in training a figure should show.
    ///
    /// EASED LIKE THE KEY. `LiftMomentum.tint` applies `pow(x, 0.7)` before its ramp; doing the
    /// same here means a muscle at status 0.5 renders the colour the Due/Worked key shows at its
    /// midpoint. Then `linearLight`, for the reason on that function.
    static func regionWeights(dose: [UUID: Double]) -> [String: Float] {
        var muscleDose: [String: Double] = [:]

        for (exerciseId, liftDose) in dose where liftDose > 0 {
            guard let regions = byExercise[exerciseId] else { continue }
            for (region, involvement) in regions {
                let share = trainingShare(involvement.tier)
                guard share > 0 else { continue }
                muscleDose[region, default: 0] += liftDose * share
            }
        }

        var weights: [String: Float] = [:]
        for (region, value) in muscleDose {
            let status = LiftMomentum.saturate(value)
            guard status > 0 else { continue }
            weights[region] = linearLight(pow(status, 0.7))
        }
        return weights
    }

    /// The same, from 0...1 statuses per lift rather than doses.
    ///
    /// For the illustrative figures — the paywall and the session-detail preview — which are
    /// written as "this lift is about this worked". Converted back to doses through
    /// `LiftMomentum.dose(forStatus:)` so they render through exactly the real function.
    static func regionWeights(heat: [UUID: Double]) -> [String: Float] {
        regionWeights(dose: heat.mapValues(LiftMomentum.dose(forStatus:)))
    }

    // MARK: - Coverage

    /// What a set of exercises *can* work, ignoring whether it has been worked lately.
    ///
    /// THE OTHER QUESTION THE SAME MAP ANSWERS. `regionWeights` reads "what have I trained?" —
    /// recency and effort decide how bright a muscle is, so a perfectly chosen programme looks
    /// dark after a fortnight off. This reads "what does my selection of lifts even reach?", which
    /// is a property of the programme rather than of the week. A muscle nothing in the selection
    /// touches is a gap no amount of training will fill.
    ///
    /// Deliberately NOT heat-weighted, which is the whole distinction — and the reason the two
    /// readings are drawn in different colours. A teal figure means "this is reachable"; an amber
    /// one means "this was reached". Conflating them would be the easiest way to make the widget
    /// lie, since both are muscles lighting up on the same mesh.
    ///
    /// Today the selection is the five fundamentals, so this is a constant. It takes the ids as a
    /// parameter anyway, because the point of the view is the day the selection becomes a basket
    /// the user picks from — at which point the gaps start moving.
    static func coverageWeights(exerciseIds: [UUID]) -> [String: Float] {
        var weights: [String: Float] = [:]
        for id in exerciseIds {
            guard let regions = byExercise[id] else { continue }
            for (region, involvement) in regions {
                let value = linearLight(involvement.value)
                if value > (weights[region] ?? 0) { weights[region] = value }
            }
        }
        return weights
    }

    /// The five strength-tier lifts — the basket's starting contents.
    static var defaultCoverageSelection: [UUID] {
        TrendsCalculator.fundamentalExercises.map(\.id)
    }

    // MARK: - Validation

    /// Region ids used above that the loaded asset does not recognise.
    ///
    /// Empty is the only acceptable result. A non-empty return means a typo that would otherwise
    /// present as a muscle quietly never lighting — the failure mode that is hardest to notice by
    /// looking at the model, because an unlit muscle is a legitimate state.
    static func unknownRegionIDs(knownIDs: Set<String>) -> [String] {
        let used = Set(byExercise.values.flatMap(\.keys))
        return used.subtracting(knownIDs).sorted()
    }
}
