//
//  BodyMapAccess.swift
//  WeightApp
//
//  Who gets to see the Body Map tab, and for how long.
//
//  ONE FREE LOOK, THEN LOCKED. A free reader opens the tab and it works — figure, readings, lift
//  list, all of it. Ten seconds after they first TOUCH it the paywall arrives, and once they have
//  dismissed that the tab is locked for good.
//
//  WHY A TIMER AND NOT A LOCK FROM THE START. A locked tab is a screenshot of a feature; ten seconds
//  of the real thing, drawn from the reader's own lifts, is the feature. The figure is also the one
//  surface in the app that cannot be explained in a caption — it has to be turned and looked at — so
//  a reader who has never seen it move has not been shown anything worth deciding about. The cost is
//  that the tab is genuinely, briefly free, which is the point.
//
//  WHY THE TIMER STARTS ON TOUCH AND NOT ON APPEAR. Landing on the wrong tab and leaving is the most
//  common thing that happens to a tab bar. A countdown that began on appearance would spend the one
//  free look on readers who never looked, and would fire the paywall at someone already two tabs
//  away. Touch is the cheapest available proof that somebody is actually reading it.
//
//  ONCE PER INSTALL, AND DELIBERATELY NOT PER ACCOUNT. `UserDefaults`, not the backend and not the
//  keychain — so signing out and back in does NOT return the free look, while a reinstall does. That
//  is the asymmetry the product wants: a sign-out is a thing real users do between devices and
//  sessions, and making it refill a paywall-adjacent allowance turns it into a trivially repeatable
//  bypass. A reinstall is a high enough cost to be self-limiting, and `WeightAppApp` already clears
//  the keychain on fresh install, so install-scoped state is an established boundary here rather than
//  a new concept.
//
//  THE GRANT ITSELF IS NOT STORED HERE. Premium is read from `EntitlementGrant` as everywhere else;
//  this file only tracks whether the free look has been spent. A reader who buys is unlocked by the
//  entitlement arriving, not by anything written below — which is what makes a purchase mid-preview
//  work without a special case.
//

import Foundation

enum BodyMapAccess {
    /// How long the free look lasts once the reader touches the tab.
    ///
    /// TEN SECONDS IS SHORT, AND IT IS SUPPOSED TO FEEL IT. Long enough to turn the figure and read
    /// a row or two; too short to study it. The paywall is more convincing arriving while the reader
    /// still wants more than it is after they have run out of things to look at.
    static let previewSeconds: Double = 10

    /// Versioned, so the allowance can be re-granted to existing installs by bumping the suffix
    /// rather than by writing a migration — the only sane way to reopen a decision like this.
    private static let previewSpentKey = "bodyMapPreviewSpent_v1"

    /// Whether the one free look has already been used up on this install.
    static var previewSpent: Bool {
        get { UserDefaults.standard.bool(forKey: previewSpentKey) }
        set { UserDefaults.standard.set(newValue, forKey: previewSpentKey) }
    }

    /// Versioned like `previewSpentKey`, for the same reason.
    private static let coachMarkShownKey = "bodyMapTapCoachShown_v1"

    /// Whether the "tap a muscle" hint has had its one showing on this install.
    ///
    /// INSTALL-SCOPED, NOT PER-ACCOUNT, and for a different reason than the free look: this is a
    /// thing the reader has LEARNED. Teaching a gesture again because somebody signed out is
    /// condescending in a way a repeated paywall is not, and nothing about a new account makes the
    /// figure less tappable.
    static var coachMarkShown: Bool {
        get { UserDefaults.standard.bool(forKey: coachMarkShownKey) }
        set { UserDefaults.standard.set(newValue, forKey: coachMarkShownKey) }
    }

    /// Debug-menu affordance. Staging only, like the other overrides.
    static func resetPreview() {
        UserDefaults.standard.removeObject(forKey: previewSpentKey)
        // The hint goes back with it. They are two halves of "what a new install sees", and
        // resetting one without the other makes the dev menu's reset a half-truth.
        UserDefaults.standard.removeObject(forKey: coachMarkShownKey)
    }
}

/// What the tab should be doing right now.
enum BodyMapGate: Equatable {
    /// Premium. No overlay, no timer.
    case open
    /// Free, free look not yet spent. Content is live and a touch starts the countdown.
    case preview
    /// Free, free look spent. Blurred, with the lock over it.
    case locked

    /// RESOLVED FROM TWO FACTS, in this order. Premium outranks everything — including a spent
    /// preview, so a subscriber who used their free look months before buying is not left looking
    /// at a locked tab.
    static func resolve(isPremium: Bool, previewSpent: Bool) -> BodyMapGate {
        if isPremium { return .open }
        return previewSpent ? .locked : .preview
    }
}
