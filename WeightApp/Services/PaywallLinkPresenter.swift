//
//  PaywallLinkPresenter.swift
//  WeightApp
//
//  Opens the paywall from a universal link that asks for it — and only from one that asks.
//
//  THE LINK. `https://liftthebull.io/app?open=paywall&src=welcome_email`. The site's
//  apple-app-site-association claims `/app` and `/app/*`, and iOS matches universal links on the
//  PATH alone, so the query rides along untouched: the app opens exactly as it does for a bare
//  `/app`, and the full URL — query included — arrives in `NSUserActivity.webpageURL`. On a
//  computer, or a phone without the app, the same URL hits the website's `/app` route, which
//  redirects to the App Store; the query changes nothing there either.
//
//  BARE `/app` IS UNTOUCHED. Without `open=paywall` this does nothing at all, so every existing
//  `/app` link keeps meaning "open the app".
//
//  THREE CONDITIONS, CHECKED ONCE. The paywall shows only to someone signed in, past onboarding
//  and not premium. Checked when the app is ready to show anything (after the splash), and then the
//  request is spent either way. A request that arrives while signed out or mid-onboarding is
//  DROPPED rather than held: a paywall that appears twenty minutes later, after sign-in, from a tap
//  the user has forgotten, would read as the app ambushing them.
//
//  EXCEPT THE POST-ONBOARDING PAYWALL, which counts as past onboarding. The link's own paywall
//  opens (it always has an X) and that screen is cleared from underneath, so the reader lands in
//  the app either way. Kept even while the post-onboarding paywall has its fading X, so the
//  behaviour holds if that X is ever removed again. See `WeightAppApp.resolvePaywallLinkIfReady`.
//
//  NO TOKEN IN THE LINK. Nothing here is privileged — the worst a hand-made URL can do is show a
//  free user a paywall they could open from the More tab anyway.
//
//  Same shape as `TierUnlockUpsellPresenter`: a tiny observable the app root watches, so the cover
//  sits above every tab.
//

import Foundation
import Combine

@MainActor
final class PaywallLinkPresenter: ObservableObject {
    static let shared = PaywallLinkPresenter()

    /// Watched by `WeightAppApp`, which owns the cover.
    @Published var isPresented = false

    /// Which funnel row the paywall reports under. Set from the link's `src`.
    private(set) var source: SubscriptionConfig.UpsellSource = .paywallLink

    /// A link asked for the paywall and nobody has decided yet whether to honour it.
    private var pending = false

    private init() {}

    /// The last URL accepted, and when. SwiftUI may deliver one universal link through BOTH
    /// `onOpenURL` and `onContinueUserActivity` — both are wired, because which one fires has
    /// varied — so a repeat of the same URL within a couple of seconds is the same tap.
    private var lastHandled: (url: URL, at: Date)?

    /// Called with every universal link. Ignores anything that is not `/app…?open=paywall`.
    func handle(_ url: URL) {
        guard url.path == "/app" || url.path.hasPrefix("/app/") else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "open" })?.value == "paywall" else { return }
        if let last = lastHandled, last.url == url, Date().timeIntervalSince(last.at) < 3 { return }
        lastHandled = (url, Date())

        let src = items.first(where: { $0.name == "src" })?.value
        source = src == "welcome_email" ? .welcomeEmail : .paywallLink
        pending = true
    }

    /// Decides a pending request, once. The request is consumed whatever the answer. Returns
    /// whether the paywall was raised, so the caller can clear the post-onboarding paywall from
    /// underneath it (see `WeightAppApp.resolvePaywallLinkIfReady`).
    @discardableResult
    func resolve(signedIn: Bool, pastOnboarding: Bool, premium: Bool) -> Bool {
        guard pending else { return false }
        pending = false
        guard signedIn && pastOnboarding && !premium else { return false }
        isPresented = true
        return true
    }

    func dismiss() {
        isPresented = false
    }
}
