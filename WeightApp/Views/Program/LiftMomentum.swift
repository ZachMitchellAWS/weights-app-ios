//
//  LiftMomentum.swift
//  WeightApp
//
//  "How much momentum does this lift have right now" as a single 0...1 number, and the amber
//  it maps to.
//
//  MOMENTUM, NOT RECENCY. The score weights how HARD (effort per set), how MUCH (sets sum)
//  and how RECENTLY (linear decay) — all three. Recency named only the last, which made the
//  label a quiet lie: six easy sets and one progress set land in the same place, and neither
//  is "more recent" than the other. Momentum is the one ordinary word that carries all three,
//  because it builds with work and decays on its own when the work stops.
//
//  THE UI CALLS IT "TRAINING STATUS". That is deliberate and not drift. This type names the
//  METRIC, which is a decayed effort-weighted sum — momentum is what that is. The screens
//  name the SECTION, and "status" is the friendlier word for what the user is reading. Do not
//  rename this to match: the earlier `LiftRecency` rename happened because that name was
//  factually wrong about the arithmetic, which this one is not.
//
//  Used on the generating screen, in the section that recaps the last fourteen days while the
//  session is being drafted.
//
//  NOT on the context panel's lift selector, which was the first thing tried. Those cells
//  already say something with amber — whether the lift is eligible — and a second amber
//  meaning "recently trained" put two signals on one channel, so an eligible-but-cold lift
//  and an excluded one looked the same. One thing per control.
//
//  STRICTER SINCE 2026-12-14. The first version summed effort over a fourteen-day linear fade
//  and clamped at 1. One Standard plan was worth 2.65 against that cap, so a lift trained eight
//  days earlier still read fully Worked, and on the owner's own account every lift from the
//  previous fortnight sat at or near the top while the body map lit almost every muscle. Three
//  changes, made together:
//
//    1. EFFORT IS STEEPER. Warm-ups score nothing; hard and heavier sets carry the score. A
//       muscle is trained by sets taken near failure, not by sets that merely happened.
//    2. TWO-STAGE FADE. Full value on the day and the next, then linear to zero by day nine.
//       Recovery is two to three days, and the common prescription is each muscle about twice a
//       week, so a week and a bit is where "worked" should have run out.
//    3. A SOFT CEILING, NOT A CLAMP. `saturate` approaches 1 instead of cutting off at it, so a
//       bigger session still reads as more, and one session no longer pins a lift for a week.
//
//  WHAT THE NUMBERS COME TO (dose → status, on the day):
//
//    - one PROGRESS set                          1.00 → 0.44
//    - a Quick Attempt (easy/mod/hard/pr)        1.85 → 0.66
//    - a Standard plan                           2.10 → 0.70
//    - six warm-up sets                          0.00 → 0.00
//    - `fullDose` (four progress sets' worth)    4.00 → 0.90
//
//  and nothing logged in the last nine days is 0 exactly, because the fade is zero there. If a
//  weight or constant below is changed, re-check these.
//
//  THE BODY MAP SCORES MUSCLES, NOT LIFTS — see `MuscleActivation.regionWeights(dose:)`. It takes
//  `doseByExercise` rather than the saturated heat, so two lifts working one muscle add up.
//

import SwiftUI
import SwiftData

enum LiftMomentum {

    /// The window: a set this many days old counts for nothing. Nine, down from fourteen
    /// (2026-12-14) — see the header. Fourteen kept a lift looking worked long after it was due.
    static let windowDays = 9

    /// Days a set counts in full before it starts to fade: the day itself and the next one.
    static let fullDays = 1

    /// The dose that reads as 90% — four progress sets' worth, or about two Standard plans.
    static let fullDose = 4.0

    /// Dose to status, 0..<1. A soft ceiling: `fullDose` reaches 0.90 and more keeps adding a
    /// little, where the old clamp made one session and three sessions identical.
    static func saturate(_ dose: Double) -> Double {
        guard dose > 0 else { return 0 }
        return 1 - exp(-dose * 2.3 / fullDose)
    }

    /// The inverse of `saturate`, for callers that hold a 0...1 status rather than a dose — the
    /// paywall and preview figures, which are written as illustrative statuses. 1 maps to twice
    /// `fullDose` (0.99) rather than infinity.
    static func dose(forStatus status: Double) -> Double {
        let s = min(max(status, 0), 0.99)
        return -log(1 - s) * fullDose / 2.3
    }

    // MARK: - Scoring

    /// What a set turned out to be.
    ///
    /// Mirrors `CheckInView.actualEffort` exactly — same buckets, same labels, same colours,
    /// and a PR detected the same way (the set's Epley estimate exceeding the e1RM standing
    /// BEFORE it, rather than by reading the set plan, because what matters is what the set
    /// actually did). Shared so the heat gauge and the history feed can never disagree about
    /// what a given set was.
    enum Effort {
        case easy, moderate, hard, nearMax, progress
        /// Only reachable for a lift's first-ever set, where there is no e1RM to grade
        /// against. Named rather than folded into `.moderate` so the feed can label it
        /// honestly instead of asserting an intensity it cannot know.
        case baseline

        var label: String {
            switch self {
            case .easy: return "Easy"
            case .moderate: return "Moderate"
            case .hard: return "Hard"
            case .nearMax: return "Near Max"
            case .progress: return "Progress"
            case .baseline: return "Baseline"
            }
        }

        var color: Color {
            switch self {
            case .easy: return .setEasy
            case .moderate: return .setModerate
            case .hard: return .setHard
            case .nearMax: return .setNearMax
            case .progress: return .appAccent
            case .baseline: return .white.opacity(0.45)
            }
        }

        /// Contribution to the dose, before the fade. See the header's anchors.
        ///
        /// STEEP ON PURPOSE (2026-12-14; was 1.00 / 0.80 / 0.55 / 0.35 / 0.20). Under 70% of the
        /// e1RM is a warm-up and trains nothing worth showing. Baseline sits between moderate and
        /// hard: it is the first set of a lift, so its effort is unknown, and it is also every
        /// set of a bodyweight lift logged with no added load, which can never be graded.
        var weight: Double {
            switch self {
            case .progress: return 1.00
            case .nearMax:  return 0.85
            case .hard:     return 0.60
            case .baseline: return 0.40
            case .moderate: return 0.25
            case .easy:     return 0.00
            }
        }
    }

    /// Classify one set against the e1RM standing immediately before it.
    ///
    /// The effort a PLANNED set asks for, from its persisted key.
    ///
    /// BOTH SPELLINGS OF A PROGRESS SET ARE ACCEPTED, and that is not defensive clutter.
    /// `SetPlan.effortSequence` persists `"pr"`; the backend payload and the generator prompt use
    /// `"progress"`. `SessionDraftService.hasProgressSet` documents the split and warns that
    /// matching one spelling "would compile, read correctly, and silently never fire" — which for
    /// this function would mean a progress set quietly weighted as nothing.
    ///
    /// FOR PROJECTING, NOT FOR SCORING. `effort(weight:reps:priorE1RM:)` above measures what a set
    /// actually was; this reads what the plan intends, which is all that is knowable about a set
    /// nobody has done yet.
    static func plannedEffort(forKey key: String) -> Effort {
        switch key {
        case "easy":              return .easy
        case "moderate":          return .moderate
        case "hard":              return .hard
        case "redline":           return .nearMax
        case "pr", "progress":    return .progress
        default:                  return .moderate
        }
    }

    /// Whether a planned sequence contains a progress set — see `plannedEffort(forKey:)` on why
    /// both spellings are tested.
    static func sequenceHasProgressSet(_ sequence: [String]) -> Bool {
        sequence.contains { $0 == "pr" || $0 == "progress" }
    }

    /// `prior <= 0` is the baseline case and is GUARDED, not incidental: `estimate / 0` is
    /// +infinity in Swift, which falls straight through to the near-max band and would score
    /// a brand-new user's first deadlift at 0.80.
    static func effort(weight setWeight: Double, reps: Int, priorE1RM prior: Double) -> Effort {
        guard prior > 0 else { return .baseline }
        let estimate = OneRMCalculator.estimate1RM(weight: setWeight, reps: reps)
        if estimate - prior > 0.0001 { return .progress }
        switch TrendsCalculator.IntensityBucket.from(percent1RM: estimate / prior) {
        case .pr, .nearMax: return .nearMax
        case .hard:         return .hard
        case .moderate:     return .moderate
        case .easy:         return .easy
        }
    }

    /// Full for `fullDays`, then linear to zero at `windowDays`. Still not exponential: the point
    /// is a ramp the user could reconstruct, and an exponential tail makes anything past a few
    /// days look identical to nothing at all.
    private static func decay(daysAgo: Int) -> Double {
        guard daysAgo > fullDays else { return 1 }
        return max(0, 1 - Double(daysAgo - fullDays) / Double(windowDays - fullDays))
    }

    /// Heat per fundamental lift, 0...1, keyed by exercise id.
    ///
    /// Computed for all five in one pass because every caller wants the whole row, and doing
    /// it per lift would re-scan and re-sort the same set list five times.
    /// `limitedTo` widens the scan past the five fundamentals. DEFAULTED TO NIL so every
    /// existing caller keeps the exact behaviour it had — the Analytics widget and
    /// `ProgramMockView` both want the five and only the five. The Body tab passes a larger set
    /// because its basket can hold lifts the strength tiers do not cover, and a lift in the basket
    /// with permanently zero heat would read as "never trained" no matter how hard it was worked.
    static func heatByExercise(
        sets: [LiftSet],
        estimated1RMs: [Estimated1RM],
        limitedTo: Set<UUID>? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [UUID: Double] {
        doseByExercise(
            sets: sets, estimated1RMs: estimated1RMs, limitedTo: limitedTo,
            now: now, calendar: calendar
        ).mapValues(saturate)
    }

    /// The faded effort sum per lift, unbounded — what `heatByExercise` saturates.
    ///
    /// SEPARATE because the body map needs it un-saturated: it shares each lift's dose out among
    /// that lift's muscles and saturates per muscle, so two lifts that both work the chest add up.
    /// Saturating first would make that sum meaningless.
    static func doseByExercise(
        sets: [LiftSet],
        estimated1RMs: [Estimated1RM],
        limitedTo: Set<UUID>? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [UUID: Double] {
        let fundamentalIds = limitedTo ?? Set(TrendsCalculator.fundamentalExercises.map(\.id))
        let today = calendar.startOfDay(for: now)
        guard let windowStart = calendar.date(byAdding: .day, value: -(windowDays - 1), to: today)
        else { return [:] }

        // e1RM history per exercise, oldest first, so "the value standing before this set" is
        // a walk rather than a re-sort per set.
        var historyByExercise: [UUID: [(date: Date, value: Double)]] = [:]
        for row in estimated1RMs where !row.deleted {
            guard let exerciseId = row.exercise?.id, fundamentalIds.contains(exerciseId) else { continue }
            historyByExercise[exerciseId, default: []].append((row.createdAt, row.value))
        }
        for key in historyByExercise.keys {
            historyByExercise[key]?.sort { $0.date < $1.date }
        }

        var heat: [UUID: Double] = [:]

        for set in sets {
            guard !set.deleted,
                  let exerciseId = set.exercise?.id,
                  fundamentalIds.contains(exerciseId),
                  set.createdAt >= windowStart
            else { continue }

            let daysAgo = calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: set.createdAt), to: today
            ).day ?? 0
            let recency = decay(daysAgo: daysAgo)
            guard recency > 0 else { continue }

            let history = historyByExercise[exerciseId] ?? []
            let prior = history.last(where: { $0.date < set.createdAt })?.value ?? 0
            let effort = effort(weight: set.weight, reps: set.reps, priorE1RM: prior)

            heat[exerciseId, default: 0] += effort.weight * recency
        }

        return heat
    }

    /// Whole days since each fundamental last had a set. Absent from the map when the lift
    /// has never been trained at all, which the caller must distinguish from "0 days ago".
    ///
    /// Unbounded, unlike `heatByExercise`'s window: the heat gauge stops caring past
    /// fourteen days, but "47 days" is exactly the number someone wants to see when a lift
    /// has gone cold.
    /// `limitedTo` widens the scan past the five fundamentals — see `heatByExercise`.
    static func daysSinceLastTrained(
        sets: [LiftSet],
        limitedTo: Set<UUID>? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [UUID: Int] {
        let fundamentalIds = limitedTo ?? Set(TrendsCalculator.fundamentalExercises.map(\.id))
        let today = calendar.startOfDay(for: now)

        var newest: [UUID: Date] = [:]
        for set in sets where !set.deleted {
            guard let exerciseId = set.exercise?.id, fundamentalIds.contains(exerciseId) else { continue }
            if let existing = newest[exerciseId], existing >= set.createdAt { continue }
            newest[exerciseId] = set.createdAt
        }

        return newest.mapValues { date in
            max(0, calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: date), to: today
            ).day ?? 0)
        }
    }

    // MARK: - History feed

    /// One fundamental set, flattened for display. Everything the feed draws is resolved
    /// here so the view is a renderer with no lookups of its own.
    struct RecentSet: Identifiable {
        let id: UUID
        let icon: String
        let liftName: String
        let detail: String      // "245 lbs × 5"
        let effort: Effort
        let dayKey: String      // ISO day, for grouping
        let dayLabel: String    // "TODAY", "YESTERDAY", "TUE"
    }

    /// Named days rather than counts. "3D AGO" makes the reader do arithmetic to place a
    /// session in their week; "TUE" is where they already keep it.
    private static func dayLabel(daysAgo: Int, date: Date) -> String {
        switch daysAgo {
        case 0: return "TODAY"
        case 1: return "YESTERDAY"
        default:
            let f = DateFormatter()
            f.dateFormat = "EEE"
            return f.string(from: date).uppercased()
        }
    }

    /// A day of training, newest first, for the generating screen's timeline.
    struct RecentDay: Identifiable {
        let id: String          // ISO day key
        let label: String       // "TODAY", "YESTERDAY", "TUE"
        let sets: [RecentSet]
    }

    /// The feed's window. A week, not the fourteen days the heat gauge uses: the heat gauge
    /// is answering "is this lift cold", where two weeks is the honest span, and this is
    /// answering "what have I been doing lately", where a fortnight of rows is a wall of text
    /// nobody reads during a twenty-second wait.
    static let feedDays = 7

    /// Last week's fundamental sets, grouped by day, newest day first and newest set first
    /// within each day.
    ///
    /// Grouped rather than flat because the chronology has to be readable at a glance — a
    /// continuous list of sets with a relative-date column on each row makes the reader
    /// reconstruct the days themselves.
    static func recentDays(
        sets: [LiftSet],
        estimated1RMs: [Estimated1RM],
        unit: WeightUnit,
        maxSets: Int = 9,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [RecentDay] {
        let flat = recentSets(
            sets: sets, estimated1RMs: estimated1RMs, unit: unit,
            limit: maxSets, windowDays: feedDays, now: now, calendar: calendar
        )
        // `flat` is already newest-first, so first-seen order is newest-day-first and the
        // sets inside each day keep their order. No re-sorting needed.
        var order: [String] = []
        var byDay: [String: [RecentSet]] = [:]
        for item in flat {
            if byDay[item.dayKey] == nil { order.append(item.dayKey) }
            byDay[item.dayKey, default: []].append(item)
        }
        return order.map { key in
            RecentDay(id: key, label: byDay[key]?.first?.dayLabel ?? key, sets: byDay[key] ?? [])
        }
    }

    static func recentSets(
        sets: [LiftSet],
        estimated1RMs: [Estimated1RM],
        unit: WeightUnit,
        limit: Int = 40,
        windowDays feedWindow: Int = feedDays,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [RecentSet] {
        let fundamentalIds = Set(TrendsCalculator.fundamentalExercises.map(\.id))
        let iconByExercise = Dictionary(
            uniqueKeysWithValues: TrendsCalculator.fundamentalExercises.map { ($0.id, $0.icon) }
        )

        var historyByExercise: [UUID: [(date: Date, value: Double)]] = [:]
        for row in estimated1RMs where !row.deleted {
            guard let exerciseId = row.exercise?.id, fundamentalIds.contains(exerciseId) else { continue }
            historyByExercise[exerciseId, default: []].append((row.createdAt, row.value))
        }
        for key in historyByExercise.keys {
            historyByExercise[key]?.sort { $0.date < $1.date }
        }

        let today = calendar.startOfDay(for: now)
        let cutoff = calendar.date(byAdding: .day, value: -(feedWindow - 1), to: today) ?? today

        return sets
            .filter {
                !$0.deleted
                    && fundamentalIds.contains($0.exercise?.id ?? UUID())
                    && $0.createdAt >= cutoff
            }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(limit)
            .compactMap { set -> RecentSet? in
                guard let exerciseId = set.exercise?.id, let icon = iconByExercise[exerciseId]
                else { return nil }

                let prior = (historyByExercise[exerciseId] ?? [])
                    .last(where: { $0.date < set.createdAt })?.value ?? 0
                let daysAgo = calendar.dateComponents(
                    [.day], from: calendar.startOfDay(for: set.createdAt), to: today
                ).day ?? 0

                return RecentSet(
                    id: set.id,
                    icon: icon,
                    liftName: (set.exercise?.name ?? "").uppercased(),
                    detail: "\(unit.formatWeightTrimmed(set.weight)) \(unit.label) × \(set.reps)",
                    effort: effort(weight: set.weight, reps: set.reps, priorE1RM: prior),
                    dayKey: ISO8601DateFormatter.dayKey.string(from: calendar.startOfDay(for: set.createdAt)),
                    dayLabel: Self.dayLabel(daysAgo: daysAgo, date: set.createdAt)
                )
            }
    }

    // MARK: - Colour

    /// Cold grey through to full accent amber.
    ///
    /// `pow(t, 0.7)` rather than linear: a lift trained once four days ago has a genuinely
    /// low score, and on a straight ramp it renders as the same grey as one trained never.
    /// Easing lifts the bottom of the range into visible amber while leaving the top alone,
    /// so "some" and "none" are distinguishable at a glance — which is the only comparison
    /// this control has to support.
    ///
    /// TRIED IN RED-ORANGE and reverted, to match the Body tab's Trained reading — the two do
    /// ask the same question. Amber won on the LOW END: at 20-40% heat the red read as a muted
    /// brick, which is a weaker "barely trained" signal than the olive-gold it replaced, and
    /// that band is most of what this control has to communicate. Due→Worked and Trained
    /// therefore differ in colour on purpose; they are not being kept in sync.
    /// The Due -> Worked scale. RED-ORANGE, NOT THE APP ACCENT.
    ///
    /// Every surface that answers "how recently was this trained" now ends at the same colour —
    /// the Lift tab's recency lens and its key, the Analytics Training Status widget, the Body
    /// tab's lift rows, and the Body tab's TRAINED figure, which has always been red-orange
    /// because `MuscleMapReading.training` names it directly.
    ///
    /// THEY WERE NOT THE SAME, AND EVERY COMMENT SAID THEY WERE. This defaulted to `accentRamp`,
    /// so four of those five surfaces ran to amber while the figure they claim to match ran to
    /// red — the Body tab row says "same function as the Trained figure and key" directly above
    /// a call that did something else. Reading it off `MuscleMapReading` makes the claim true
    /// rather than aspirational.
    ///
    /// AMBER STILL MEANS COVERAGE, which is the reason this matters. `MuscleMapReading.coverage`
    /// points at `accentRamp` deliberately: coverage asks "do your lifts reach this muscle",
    /// recency asks "when did you last train it". Two questions, two colours — and while both
    /// ran to amber, the app was answering them in the same ink.
    static func tint(_ heat: Double) -> Color {
        tint(heat, toward: MuscleMapReading.redOrangeRamp)
    }

    /// `Color.appAccent`'s components, as the ramp's default top end. Also the Body tab's
    /// COVERAGE ramp, which points here rather than restating the colour.
    ///
    /// Written out rather than read back off `Color.appAccent` so the generalised function below
    /// returns bit-identical results to the version that had these inline — pulling components
    /// out of a `Color` round-trips through a colour space and is not guaranteed to.
    static let accentRamp = (red: 1.000, green: 0.784, blue: 0.314)

    /// The same curve toward a different colour, for scales that are not about training heat.
    ///
    /// ADDED FOR THE BODY TAB'S COVERAGE KEY, which needs the identical ramp in teal: coverage runs
    /// from "no lift in your basket touches this" to "primary mover", which is a different question
    /// from recency and has to look different, but is the same shape of answer. Generalising here
    /// rather than reproducing the curve at the call site is the only way the two keys cannot drift.
    static func tint(
        _ heat: Double,
        toward target: (red: Double, green: Double, blue: Double)
    ) -> Color {
        let t = pow(min(max(heat, 0), 1), 0.7)
        // Low end is white 0.22 — the app's standard inactive glyph — for every ramp.
        let base = 0.22
        return Color(
            red:   base + (target.red - base) * t,
            green: base + (target.green - base) * t,
            blue:  base + (target.blue - base) * t
        )
    }
}

/// The five fundamentals tinted by how recently and how hard they were trained.
///
/// Read-only. The selector in the context panel draws its own cells because those also carry
/// selection state and a tap target; this is the plain version, for the generating screen.
struct LiftMomentumRow: View {
    let heat: [UUID: Double]
    var iconSize: CGFloat = 34

    var body: some View {
        HStack(spacing: 10) {
            ForEach(TrendsCalculator.fundamentalExercises, id: \.id) { lift in
                VStack(spacing: 5) {
                    Image(lift.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: iconSize, height: iconSize)
                        .foregroundStyle(LiftMomentum.tint(heat[lift.id] ?? 0))

                    Text(ProgramSessionStore.shortName(for: lift.name))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.35))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private extension ISO8601DateFormatter {
    /// Day-only keys for grouping. A shared instance because `DateFormatter` construction is
    /// expensive and this runs once per set.
    static let dayKey: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        return f
    }()
}
