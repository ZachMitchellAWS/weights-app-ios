//
//  ShowcaseYearSeeder.swift
//  WeightApp
//
//  STAGING DEVELOPER TOOL. A year of believable training for a 180 lb man, written to the device
//  AND the staging backend, ending exactly one set short of two on-camera moments:
//
//    Set A  Overhead Press 125 × 5 (e1RM 145.8 ≥ 144)  → "Milestone Achieved", OHP reaches Advanced.
//    Set B  Bench Press    235 × 5 (e1RM 274.2 ≥ 270)  → "Strength Tier Unlocked: Advanced"; Bench
//                                                       was the last Intermediate lift.
//
//  Deadlifts, Squats and Rows are already Advanced (reached in months ~7–10); the overall tier
//  reached Intermediate in month ~2; Bench and OHP spend the last weeks stalled just short.
//  The last session is 16 days before the run, so the Body Map shows every muscle as due.
//
//  RUN ONCE, ON A FRESH STAGING ACCOUNT. There is no clearing step: deleting only on the device
//  leaves backend rows that the next full sync merges back in, which is why the caller refuses to
//  run when any set exists.
//
//  WHAT IT IMITATES, so the data is indistinguishable from real logging (`CheckInView.logSet`):
//    * One `Estimated1RM` row per set, stamped with the set's own `createdAt`, holding the running
//      max (rows never go down; `current1RM` reads the newest one).
//    * Epley, 1 rep = the weight; bodyweight + load lifts use the ADDED load only.
//    * Each lift's first set is the baseline, calibrated as "hard": value = estimate / 0.87.
//    * `createdUtcOffsetSeconds` for the set's own date, so a year across DST is right.
//  It deliberately does NOT call `markStartingTierUnlocked` (analytics, an ad conversion and the
//  paywall); it sets `hasMetStrengthTierConditions` directly instead.
//
//  The algorithm was simulated over 200 seeds before shipping; every one ended in the intended
//  state. `plan()` still asserts that state and refuses to write anything if it ever does not.
//

import Foundation
import SwiftData

@MainActor
enum ShowcaseYearSeeder {

    // MARK: Persona and the two recording sets

    static let bodyweight = 180.0
    static let biologicalSex = "male"

    struct RecordingSet {
        let exerciseId: UUID
        let name: String
        let weight: Double
        let reps: Int
        let threshold: Double
        let moment: String
        var e1rm: Double { OneRMCalculator.estimate1RM(weight: weight, reps: reps) }
    }

    static let recordingSets: [RecordingSet] = [
        RecordingSet(exerciseId: Exercise.overheadPressId, name: "Overhead Press", weight: 125, reps: 5,
                     threshold: 144, moment: "Advanced milestone"),
        RecordingSet(exerciseId: Exercise.benchPressId, name: "Bench Press", weight: 235, reps: 5,
                     threshold: 270, moment: "Advanced Strength Tier"),
    ]

    /// Your Lifts' second row, left to right, after the five strength-tier lifts.
    static let accessoryOrder: [UUID] = [Exercise.dipsId, Exercise.pullUpsId, Exercise.barbellShrugsId, Exercise.sitUpsId]

    // MARK: Results

    struct Summary {
        var sets = 0
        var estimates = 0
        var checkins = 0
        var failedChunks = 0
        var problems: [String] = []
        var latest: [(name: String, e1rm: Double)] = []
    }

    enum SeedError: LocalizedError {
        case missingExercise(String)
        case missingYourLifts
        case planCheckFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingExercise(let name): return "Exercise \"\(name)\" isn't on this device. Run Seed Missing Exercises first."
            case .missingYourLifts: return "The Your Lifts group isn't on this device. Run Seed Missing Groups first."
            case .planCheckFailed(let why): return "The generated year didn't end in the intended state (\(why)). Nothing was written."
            }
        }
    }

    // MARK: Lifts

    private struct LiftSpec {
        let id: UUID
        let name: String
        /// e1RM one year ago and at the end of the curve. For bodyweight + load lifts, of the ADDED load.
        let start: Double
        let end: Double
        /// Curve steepness: higher = more of the gain early (beginner gains), flatter later.
        let k: Double
        /// Every e1RM must stay strictly below this (the lift's Advanced threshold, less a margin).
        let cap: Double?
        let increment: Double
        let minWeight: Double
        let isMain: Bool

        func target(_ t: Double) -> Double {
            start + (end - start) * (1 - exp(-k * t)) / (1 - exp(-k))
        }
    }

    private static let specs: [UUID: LiftSpec] = {
        let list = [
            LiftSpec(id: Exercise.deadliftsId, name: "Deadlifts", start: 255, end: 425, k: 2.2, cap: nil, increment: 5, minWeight: 45, isMain: true),
            LiftSpec(id: Exercise.squatsId, name: "Squats", start: 205, end: 330, k: 1.6, cap: nil, increment: 5, minWeight: 45, isMain: true),
            LiftSpec(id: Exercise.benchPressId, name: "Bench Press", start: 165, end: 267, k: 2.0, cap: 269, increment: 5, minWeight: 45, isMain: true),
            LiftSpec(id: Exercise.overheadPressId, name: "Overhead Press", start: 85, end: 141.5, k: 1.8, cap: 143, increment: 5, minWeight: 45, isMain: true),
            LiftSpec(id: Exercise.barbellRowId, name: "Barbell Rows", start: 120, end: 192, k: 2.4, cap: nil, increment: 5, minWeight: 45, isMain: true),
            LiftSpec(id: Exercise.dipsId, name: "Weighted Dips", start: 20, end: 95, k: 2.0, cap: nil, increment: 2.5, minWeight: 0, isMain: false),
            LiftSpec(id: Exercise.pullUpsId, name: "Pull Ups", start: 10, end: 65, k: 1.8, cap: nil, increment: 2.5, minWeight: 0, isMain: false),
            LiftSpec(id: Exercise.barbellShrugsId, name: "Barbell Shrugs", start: 230, end: 345, k: 1.5, cap: nil, increment: 5, minWeight: 45, isMain: false),
            LiftSpec(id: Exercise.sitUpsId, name: "Sit-Ups", start: 25, end: 50, k: 1.2, cap: nil, increment: 2.5, minWeight: 0, isMain: false),
        ]
        return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }()

    // Weekday (1 = Sunday) → the day's lifts. Saturday runs every other week.
    private static let weeklyPlan: [Int: [UUID]] = [
        2: [Exercise.squatsId, Exercise.benchPressId, Exercise.pullUpsId, Exercise.sitUpsId],
        4: [Exercise.deadliftsId, Exercise.overheadPressId, Exercise.dipsId, Exercise.barbellShrugsId],
        6: [Exercise.squatsId, Exercise.benchPressId, Exercise.barbellRowId, Exercise.sitUpsId],
        7: [Exercise.overheadPressId, Exercise.barbellRowId, Exercise.pullUpsId, Exercise.dipsId],
    ]

    // TRAINING STOPS 16 DAYS BEFORE THE RUN, so every muscle reads as due on camera. Recency (the
    // Body Map's Due → Worked heat, `LiftMomentum`) counts only the last 9 days (14 before 2026-12-14); 16 leaves room
    // of margin for timezone and day-boundary rounding. The final three sessions are fixed rather
    // than weekday-driven so the year always ends on the same lifts. Still well inside the Lift
    // tab's 3-month e1RM window, so the recording sets are not treated as first sets.
    private static let lastTrainingDaysAgo = 16
    private static let finalSessions: [Int: [UUID]] = [
        20: [Exercise.benchPressId, Exercise.overheadPressId, Exercise.barbellRowId],
        18: [Exercise.deadliftsId, Exercise.barbellShrugsId, Exercise.dipsId],
        16: [Exercise.squatsId, Exercise.pullUpsId, Exercise.sitUpsId],
    ]

    private static let totalDays = 364
    private static let missedWeeks: Set<Int> = [30, 43]   // ~month 7 and ~month 10

    // MARK: Planning (pure)

    private struct PlannedSet {
        let exerciseId: UUID
        let date: Date
        let weight: Double
        let reps: Int
        let isBaseline: Bool
        let e1rm: Double   // the running max after this set
    }

    private static func plan(now: Date) throws -> [PlannedSet] {
        var rng = SeededRNG(seed: 2026_12_12)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        var runningMax: [UUID: Double] = [:]
        var out: [PlannedSet] = []

        func epley(_ w: Double, _ r: Int) -> Double { OneRMCalculator.estimate1RM(weight: w, reps: r) }
        func rounded(_ x: Double, _ spec: LiftSpec) -> Double {
            max(spec.minWeight, (x / spec.increment).rounded() * spec.increment)
        }
        /// Lower the weight until the set's estimate is under the lift's cap.
        func capped(_ w: Double, _ r: Int, _ spec: LiftSpec) -> Double {
            var w = w
            if let cap = spec.cap {
                while epley(w, r) >= cap && w > spec.minWeight { w -= spec.increment }
            }
            return w
        }

        for daysAgo in stride(from: totalDays, through: 1, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: today) else { continue }
            let week = (totalDays - daysAgo) / 7
            var t = Double(totalDays - daysAgo) / Double(totalDays)
            var lifts: [UUID]
            var deload = false

            if daysAgo <= lastTrainingDaysAgo + 5 {
                lifts = finalSessions[daysAgo] ?? []
                t = 1
            } else {
                let weekday = calendar.component(.weekday, from: day)
                lifts = weeklyPlan[weekday] ?? []
                if weekday == 7 && week % 2 == 0 { lifts = [] }
                if missedWeeks.contains(week) || Double.random(in: 0..<1, using: &rng) > 0.92 { lifts = [] }
                deload = week % 6 == 5
            }
            guard !lifts.isEmpty else { continue }

            // Habitual times: mostly early morning, sometimes after work.
            let early = Double.random(in: 0..<1, using: &rng) < 0.7
            let hour = early ? 6 : Int.random(in: 17...18, using: &rng)
            var clock = calendar.date(bySettingHour: hour, minute: Int.random(in: 0...45, using: &rng), second: 0, of: day) ?? day

            func add(_ spec: LiftSpec, weight: Double, reps: Int, baseline: Bool = false, value: Double? = nil) {
                let est = epley(weight, reps)
                let newMax = value ?? max(runningMax[spec.id] ?? 0, est)
                runningMax[spec.id] = newMax
                out.append(PlannedSet(exerciseId: spec.id, date: clock, weight: weight, reps: reps, isBaseline: baseline, e1rm: newMax))
                clock = calendar.date(byAdding: .second, value: Int.random(in: 120...240, using: &rng), to: clock) ?? clock
            }

            for id in lifts {
                guard let spec = specs[id] else { continue }
                let efforts: [(Double, Int)]

                if runningMax[id] == nil {
                    // Baseline: a hard set of 5 at 87% of the starting max, calibrated back up.
                    let w = rounded(spec.start * 0.87 / (1 + 5.0 / 30), spec)
                    add(spec, weight: w, reps: 5, baseline: true, value: epley(w, 5) / 0.87)
                    efforts = [(0.62, 10), (0.76, 8)]
                } else if deload {
                    efforts = [(0.58, 10), (0.60, 10), (0.72, 8)]
                } else if spec.isMain {
                    // The Standard set plan: easy, easy, moderate, moderate, hard (+ the pr slot below).
                    efforts = [(0.62, 10), (0.64, 10), (0.75, 8), (0.77, 8), (0.87, 5)]
                } else {
                    efforts = [(0.62, 10), (0.76, 8), (0.77, 8), (0.87, 5)]
                }

                for (fraction, reps) in efforts {
                    let current = runningMax[id] ?? spec.start
                    let w = capped(rounded(current * fraction / (1 + Double(reps) / 30), spec), reps, spec)
                    add(spec, weight: w, reps: reps)
                }

                guard !deload, let current = runningMax[id] else { clock = calendar.date(byAdding: .minute, value: Int.random(in: 4...7, using: &rng), to: clock) ?? clock; continue }
                let goal = spec.target(t)
                if goal >= current * 1.015 {
                    // A progress set: a few reps at the weight the curve says they're ready for.
                    let reps = Int.random(in: 3...6, using: &rng)
                    let w = capped(rounded(goal / (1 + Double(reps) / 30), spec), reps, spec)
                    add(spec, weight: w, reps: reps)
                } else if Double.random(in: 0..<1, using: &rng) < 0.35 || (spec.cap != nil && t > 0.88) {
                    // A near-max single-digit set. Always on Bench and OHP late in the year: they're
                    // chasing Advanced and stalling just short.
                    let reps = Int.random(in: 2...4, using: &rng)
                    let fraction = Double.random(in: 0.92...0.97, using: &rng)
                    let w = capped(rounded(current * fraction / (1 + Double(reps) / 30), spec), reps, spec)
                    add(spec, weight: w, reps: reps)
                }
                clock = calendar.date(byAdding: .minute, value: Int.random(in: 4...7, using: &rng), to: clock) ?? clock
            }
        }

        // The end state the recording depends on.
        let advanced: [UUID: Double] = [Exercise.deadliftsId: 405, Exercise.squatsId: 315, Exercise.barbellRowId: 180]
        let elite: [UUID: Double] = [Exercise.deadliftsId: 540, Exercise.squatsId: 450, Exercise.barbellRowId: 270]
        for (id, floor) in advanced {
            let value = runningMax[id] ?? 0
            guard value >= floor, value < (elite[id] ?? .infinity) else {
                throw SeedError.planCheckFailed("\(specs[id]?.name ?? "?") ended at \(Int(value)), expected Advanced")
            }
        }
        for rec in recordingSets {
            let value = runningMax[rec.exerciseId] ?? 0
            guard value < rec.threshold, rec.e1rm >= rec.threshold + 0.5, rec.e1rm > value else {
                throw SeedError.planCheckFailed("\(rec.name) ended at \(String(format: "%.1f", value))")
            }
        }
        return out
    }

    // MARK: Writing

    static func run(context: ModelContext, userProperties: UserProperties,
                    progress: @escaping (String) -> Void) async throws -> Summary {
        let now = Date()
        progress("Planning the year…")
        let planned = try plan(now: now)

        let allExercises = (try? context.fetch(FetchDescriptor<Exercise>())) ?? []
        var exercisesById: [UUID: Exercise] = [:]
        for exercise in allExercises where !exercise.deleted { exercisesById[exercise.id] = exercise }
        for spec in specs.values where exercisesById[spec.id] == nil {
            throw SeedError.missingExercise(spec.name)
        }
        let yourLiftsId = ExerciseGroup.yourLiftsId
        let groups = (try? context.fetch(FetchDescriptor<ExerciseGroup>(predicate: #Predicate { $0.groupId == yourLiftsId }))) ?? []
        guard let yourLifts = groups.first else { throw SeedError.missingYourLifts }

        var summary = Summary()

        // ---- Sets and their e1RM rows, oldest first.
        progress("Writing \(planned.count) sets…")
        var sets: [LiftSet] = []
        var estimates: [Estimated1RM] = []
        var latest: [UUID: (value: Double, date: Date)] = [:]
        sets.reserveCapacity(planned.count)
        estimates.reserveCapacity(planned.count)
        for p in planned {
            guard let exercise = exercisesById[p.exerciseId] else { continue }
            let offset = TimeZone.current.secondsFromGMT(for: p.date)

            let set = LiftSet(exercise: exercise, reps: p.reps, weight: p.weight)
            set.createdAt = p.date
            set.createdTimezone = TimeZone.current.identifier
            set.createdUtcOffsetSeconds = offset
            set.isBaselineSet = p.isBaseline
            context.insert(set)
            sets.append(set)

            let row = Estimated1RM(exercise: exercise, value: p.e1rm, setId: set.id)
            row.createdAt = p.date
            row.createdTimezone = TimeZone.current.identifier
            row.createdUtcOffsetSeconds = offset
            context.insert(row)
            estimates.append(row)

            latest[p.exerciseId] = (p.e1rm, p.date)
        }
        for (id, value) in latest {
            exercisesById[id]?.currentE1RMLocalCache = value.value
            exercisesById[id]?.currentE1RMDateLocalCache = value.date
        }
        summary.sets = sets.count
        summary.estimates = estimates.count

        // ---- Profile.
        userProperties.bodyweight = bodyweight
        userProperties.biologicalSex = biologicalSex
        userProperties.weightUnit = "lbs"
        userProperties.hasMetStrengthTierConditions = true
        userProperties.activeSetPlanId = SetPlan.standardId
        userProperties.stepsGoal = 8000
        userProperties.proteinGoal = 160
        userProperties.bodyweightTarget = 180

        // ---- Accessory goals: the last 30 days.
        var rng = SeededRNG(seed: 180)
        var checkins: [AccessoryGoalCheckin] = []
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        for daysAgo in stride(from: 30, through: 1, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: today) else { continue }
            func at(_ h: Int, _ m: Int) -> Date { calendar.date(bySettingHour: h, minute: m, second: 0, of: day) ?? day }
            checkins.append(AccessoryGoalCheckin(metricType: "steps", value: Double(Int.random(in: 6000...12000, using: &rng)), date: at(21, 10)))
            checkins.append(AccessoryGoalCheckin(metricType: "protein", value: Double(Int.random(in: 140...185, using: &rng)), date: at(20, 30)))
            if daysAgo % 2 == 0 {
                let drift = 182 - 2 * Double(30 - daysAgo) / 30 + Double.random(in: -0.4...0.4, using: &rng)
                checkins.append(AccessoryGoalCheckin(metricType: "bodyweight", value: (drift * 5).rounded() / 5, date: at(7, 5)))
            }
        }
        checkins.forEach { context.insert($0) }
        summary.checkins = checkins.count

        // ---- Your Lifts: the four accessories, in the owner's order on the second row.
        var members = yourLifts.exerciseIds
        for id in accessoryOrder where !members.contains(id) { members.append(id) }
        yourLifts.exerciseIds = members
        yourLifts.lastModifiedDatetime = Date()
        let fundamentals = TrendsCalculator.fundamentalExercises.map(\.id)
        let order = fundamentals + accessoryOrder
        let rest = members.filter { !order.contains($0) }
        YourLiftsOrder.shared.setOrder(groupId: yourLiftsId, ids: order + rest)

        // ---- Nothing should interrupt the take.
        let defaults = UserDefaults.standard
        for key in ["hasSeenTierIntro", "hasSeenOnboardingTutorial", "hasSeenResourcesHint",
                    "hasRequestedAppStoreReview", "hasSeenFirstProgressCelebration", "tierUnlockUpsellShown"] {
            defaults.set(true, forKey: key)
        }
        defaults.set(yourLiftsId.uuidString, forKey: "activeGroupId")
        defaults.set(Date(), forKey: "activeGroupIdTimestamp")

        try context.save()

        // ---- Backend. Sets before their e1RM rows; chunked, because the handler writes one item
        // at a time and one request of thousands risks a timeout. A failed chunk goes to the retry
        // queues, which drain at the next launch.
        let chunkSize = 250
        var index = 0
        while index < sets.count {
            let end = min(index + chunkSize, sets.count)
            progress("Syncing sets \(end) of \(sets.count)…")
            let setChunk = Array(sets[index..<end])
            let rowChunk = Array(estimates[index..<end])
            do {
                _ = try await APIService.shared.createLiftSet(setChunk.map { LiftSetDTO(from: $0) })
            } catch {
                summary.failedChunks += 1
                setChunk.forEach { SyncRetryQueue.shared.addPendingLiftSetCreate(liftSetId: $0.id) }
            }
            do {
                _ = try await APIService.shared.createEstimated1RM(rowChunk.map { Estimated1RMDTO(from: $0) })
            } catch {
                summary.failedChunks += 1
                rowChunk.forEach { SyncRetryQueue.shared.addPendingEstimated1RMCreate(estimated1RMId: $0.id, liftSetId: $0.setId) }
            }
            index = end
        }

        progress("Syncing profile, group and goals…")
        var request = UserPropertiesRequest()
        request.bodyweight = bodyweight
        request.biologicalSex = biologicalSex
        request.weightUnit = "lbs"
        request.activeSetPlanId = SetPlan.standardId.uuidString
        request.stepsGoal = 8000
        request.proteinGoal = 160
        request.bodyweightTarget = 180
        request.hasMetStrengthTierConditions = true
        do {
            _ = try await APIService.shared.updateUserProperties(request)
        } catch {
            summary.problems.append("Profile didn't sync (\(error.localizedDescription)). Use Update User Properties, or set bodyweight and sex in Settings.")
        }

        await SyncService.shared.syncGroup(yourLifts)   // queues its own retry on failure

        do {
            _ = try await APIService.shared.createAccessoryGoalCheckins(checkins.map { $0.toDTO() })
        } catch {
            for checkin in checkins { await SyncService.shared.syncAccessoryGoalCheckin(checkin) }
        }

        summary.latest = TrendsCalculator.fundamentalExercises.map { (name: $0.name, e1rm: latest[$0.id]?.value ?? 0) }
        if summary.failedChunks > 0 {
            summary.problems.append("\(summary.failedChunks) sync chunk(s) failed and were queued; relaunch the app to retry them before recording a Smart Session.")
        }
        return summary
    }
}

/// SplitMix64, so the same year comes out every run: two fresh accounts give identical takes.
private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
}
