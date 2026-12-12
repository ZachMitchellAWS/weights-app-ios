//
//  LiftsTrayHeight.swift
//  WeightApp
//
//  How much of the Your Lifts tray is showing: one row, two, or all of them.
//
//  THREE STATES, NOT A BOOLEAN. The tray used to be collapsed-or-expanded, and the only reason to
//  touch the control was having more lifts than two rows hold. That left nothing for the user who
//  only ever trains the five fundamentals: their tray was always two rows, the second one an add
//  button and four empty cells. `.compact` is for them — the tier row and nothing else.
//
//  INSTALL-SCOPED, in `UserDefaults`, like `BodyMapAccess`. It is a layout preference about this
//  screen on this device, not something an account carries between phones.
//

import Foundation

enum LiftsTrayHeight: String, CaseIterable {
    /// One row — the five strength-tier lifts — with the add button hidden.
    case compact
    /// Two rows, scrolling when there is more than that. The tray's original shape.
    case `default`
    /// Every row, height ungated.
    case expanded

    /// The next state up, or nil at the top.
    var shorter: LiftsTrayHeight? {
        switch self {
        case .compact: return nil
        case .default: return .compact
        case .expanded: return .default
        }
    }

    /// Versioned, so the stored choice can be reset for every install by bumping the suffix rather
    /// than by writing a migration — the same reasoning as `BodyMapAccess.previewSpentKey`.
    private static let storageKey = "liftsTrayHeight_v1"

    /// The last height the user chose, or nil if they never chose one (callers fall back to
    /// `.default`). An unrecognised stored value also reads as nil rather than trapping.
    static var persisted: LiftsTrayHeight? {
        get {
            UserDefaults.standard.string(forKey: storageKey).flatMap(LiftsTrayHeight.init(rawValue:))
        }
        set {
            UserDefaults.standard.set(newValue?.rawValue, forKey: storageKey)
        }
    }
}
