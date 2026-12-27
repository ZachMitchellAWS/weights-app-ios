//
//  TierGuideClip.swift
//  WeightApp
//
//  TIER GUIDE EXPERIMENT — see `TierGuideExperiment` (APIConfig.swift) for what this is and
//  how to remove it. Everything in `Views/TierGuide/` is new and self-contained.
//
//  One clip per step of the starting-tier journey. The media files are placeholders rendered
//  by WeightApp-visualizations (`npm run render:tier-guide`) and bundled from
//  `Resources/TierGuide/tier-guide-<rawValue>.mp4`; replacing a file is all it takes to swap
//  in a finished video.
//

import Foundation

enum TierGuideClip: String, CaseIterable {
    case welcome, step1, step2, step3, step4, unlocked

    /// The clip for a journey that has `loggedCount` of the five lifts logged.
    static func forLoggedCount(_ loggedCount: Int, unlocked: Bool = false) -> TierGuideClip {
        if unlocked { return .unlocked }
        switch loggedCount {
        case ..<1: return .welcome
        case 1: return .step1
        case 2: return .step2
        case 3: return .step3
        case 4: return .step4
        default: return .unlocked
        }
    }

    var bundleURL: URL? {
        Bundle.main.url(forResource: "tier-guide-\(rawValue)", withExtension: "mp4")
    }

    /// When each lift is named in the clip, in video seconds, from the bundled
    /// `tier-guide-<rawValue>-cues.json` (written by the Remotion voice script alongside the
    /// video). Empty when the clip names no lifts or the file is absent, so a replacement
    /// video without cues simply highlights nothing.
    var liftCues: [TierGuideLiftCue] {
        guard let url = Bundle.main.url(forResource: "tier-guide-\(rawValue)-cues", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(TierGuideCueFile.self, from: data)
        else { return [] }
        return file.lifts
    }

    /// Shown on the Lift-tab widget beside the play button.
    var title: String {
        switch self {
        case .welcome: return "Start Here"
        case .step1: return "One Down"
        case .step2: return "Two Down"
        case .step3: return "Past Halfway"
        case .step4: return "One To Go"
        case .unlocked: return "Unlocked"
        }
    }
}

/// Which clips the user has started at least once. Drives the CTA emphasis: until a clip has
/// been played, the play button is the loud thing on the card and the CTA sits quietly.
///
/// A comma-joined string in UserDefaults so it can be read with `@AppStorage` and stays in
/// sync across the card and the widget. Cleared on logout and by More → Developer →
/// "Reset Tier Guide".
enum TierGuideWatchStore {
    static let key = "tierGuideWatched"

    static func contains(_ clip: TierGuideClip, in raw: String) -> Bool {
        raw.split(separator: ",").contains(Substring(clip.rawValue))
    }

    static func adding(_ clip: TierGuideClip, to raw: String) -> String {
        guard !contains(clip, in: raw) else { return raw }
        return raw.isEmpty ? clip.rawValue : raw + "," + clip.rawValue
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// Where a clip was played from, for analytics.
enum TierGuideSurface: String {
    case intro, resume, receipt, widget
}

// MARK: - Lift cues

struct TierGuideCueFile: Decodable {
    let lifts: [TierGuideLiftCue]
}

struct TierGuideLiftCue: Decodable {
    /// "deadlift", "squat", "bench", "row" or "overhead".
    let lift: String
    let start: Double
    let end: Double

    var exerciseId: UUID? {
        switch lift {
        case "deadlift": return Exercise.deadliftsId
        case "squat": return Exercise.squatsId
        case "bench": return Exercise.benchPressId
        case "row": return Exercise.barbellRowId
        case "overhead": return Exercise.overheadPressId
        default: return nil
        }
    }

    /// The lift being named at `time`, if any.
    static func active(in cues: [TierGuideLiftCue], at time: Double?) -> UUID? {
        guard let time else { return nil }
        return cues.first(where: { time >= $0.start && time < $0.end })?.exerciseId
    }
}
