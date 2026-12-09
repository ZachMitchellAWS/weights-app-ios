//
//  PremiumPaywall.swift
//  WeightApp
//
//  One place that decides which paywall a premium CTA opens.
//
//  WHY IT EXISTS. Ten CTAs across eight files each named a paywall type directly — the Strength
//  tab's three locks, Smart Sessions in two places, the set-plan catalog, Analytics, the Progress
//  Card, the More tab header. Changing which design they open meant editing ten call sites and
//  hoping none were missed, and two of them had already drifted apart from the rest. A reader can
//  reach four of these in a minute and be shown two different paywalls.
//
//  WHAT IT DOES NOT DO. It does not change `source`, which every call site still passes — that is
//  the funnel row, and pooling "locked analytics" with "more tab" would make both unreadable. Only
//  the SCREEN is unified; the attribution stays as granular as it was.
//
//  THE PRODUCTION GATE IS DELIBERATE AND IT IS NOT MINE. `MoreView` and the post-onboarding slot
//  already carried this exact split, with the reason written at both: the body-map design has no
//  conversion history, and these are live revenue surfaces. Hard-switching production everywhere at
//  once would promote an unmeasured paywall across the whole app in one release. So staging gets
//  full unification — which is what makes it testable — and production keeps what it had until the
//  flip is made on purpose.
//
//  TO PROMOTE: delete `usesBodyMapDesign`'s environment check and let it return true. One line, one
//  file, every CTA at once. TO REVERT: return false.
//
//  THE CAROUSEL IS NOT GONE. `UpsellView` still exists, still compiles, and the More tab's
//  Developer section still opens it for inspection of its four pricing states — see
//  `showCarouselPreview`. `initialPage` was its one feature this cannot express: the carousel opened
//  on the page for the thing you tapped, and the body-map screen has no pages. Those arguments are
//  dropped at the call sites rather than threaded through here, because there is nothing to thread
//  them to.
//

import SwiftUI

struct PremiumPaywall: View {
    /// Funnel attribution. Unchanged per call site — see the note above.
    let source: SubscriptionConfig.UpsellSource
    /// True when a purchase completed.
    let onComplete: (Bool) -> Void

    /// Which design every premium CTA opens.
    ///
    /// PROMOTED TO PRODUCTION for 1.2.0 — every CTA in the app, both environments, opens the
    /// body-map paywall. This was `APIConfig.environment == "staging"`, inherited from the gate the
    /// More tab and the post-onboarding slot each carried while the design had no conversion
    /// history. It has one now, and shipping a new premium tab whose own lock opened the OLD
    /// paywall was the incoherence that gate was creating.
    ///
    /// TO REVERT: return `APIConfig.environment == "staging"`. `IntroOfferPaywallView` is untouched
    /// and remains what 1.1.8's conversion numbers were measured against, so the comparison
    /// survives the switch.
    static var usesBodyMapDesign: Bool { true }

    var body: some View {
        if Self.usesBodyMapDesign {
            BodyMapPaywallView(source: source, onComplete: onComplete)
        } else {
            IntroOfferPaywallView(source: source, onComplete: onComplete)
        }
    }
}
