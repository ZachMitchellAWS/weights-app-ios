//
//  IntroOfferService.swift
//  WeightApp
//
//  The single answer to "what price and what trial copy should this user see right now".
//
//  WHY A SERVICE AND NOT A COMPUTED PROPERTY ON EACH PAYWALL. Two paywalls show pricing —
//  `IntroOfferPaywallView` (post-onboarding and the More tab) and `UpsellView` (every locked
//  feature) — and they must never disagree. A user who taps a locked widget and a user who opens
//  the More tab are the same user on the same clock; if the two screens computed the window
//  separately they would eventually drift, and the failure mode is showing one person two prices.
//
//  WHAT THE OFFER ACTUALLY IS. $59.99/year inside a 72-hour window, $89.99/year after it, and the
//  $59.99 is a rate the subscriber KEEPS — these are two distinct StoreKit products, not one
//  product with an introductory price, so whichever one they buy is what renews forever. The
//  struck-through $89.99 on the paywall is therefore "what a later arrival pays", not "what you
//  pay next year". Getting that backwards would be a refund request.
//
//  APPLE DOES NOT ENFORCE THE WINDOW. There is no StoreKit mechanism for a time-limited price:
//  introductory offers are evaluated purely on "has this customer had one in this subscription
//  group", and promotional offers are for existing or lapsed subscribers. The 72 hours exist only
//  because this service decides which product the paywall displays. That is why `.5999` must be
//  marked not-promoted in App Store Connect — a promoted IAP is a path around this file.
//

import Foundation
import StoreKit
import Sentry

/// Whether the introductory window is still open.
enum OfferState: Equatable {
    case active(deadline: Date)
    case expired

    var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    var deadline: Date? {
        if case .active(let deadline) = self { return deadline }
        return nil
    }

    /// For the `offer_state` analytics property. Deliberately a short stable string rather than
    /// the enum name, so a rename in Swift cannot silently re-label historical rows.
    var analyticsValue: String { isActive ? "active" : "expired" }
}

/// Whether this customer can still take the 7-day free trial.
///
/// Per SUBSCRIPTION GROUP, not per product — Apple allows one introductory offer per customer per
/// group, so a trial taken on the legacy $39.99 product blocks it on both new yearly SKUs. That
/// is the desired behaviour and the reason this exists: until now "7 days free" was unconditional
/// hardcoded copy, so anyone who had already used their trial was promised it a second time.
enum TrialState: Equatable {
    case available
    case consumed

    var isAvailable: Bool { self == .available }
}

/// Everything a paywall needs to render its pricing block. Resolved once per presentation and
/// passed down, so no child view reaches for a global and no two children can disagree.
struct PricingContext: Equatable {
    let offer: OfferState
    let trial: TrialState

    /// The product the CTA will actually purchase. `.5999` while the window is open, `.8999`
    /// after it, or the legacy `.3999` if neither new SKU resolved — see `isLegacyFallback`.
    let yearly: Product?
    let monthly: Product?

    /// Which offer is running, for the `offer_cohort` analytics property — `"new_user"` for the
    /// 72-hour window, `"returning_2027_01"` for the pre-1.2.0 promotion, nil when no offer is.
    /// Without it, returning-user conversions pool with new-user ones and neither reads cleanly.
    let offerCohort: String?

    /// The struck-through comparison price: `.8999`'s localised `displayPrice`. Nil whenever
    /// there is nothing to compare against — window closed, or the standard SKU did not load.
    let strikePrice: String?

    /// How much cheaper the offer is than the struck price, as whole percent. Nil exactly when
    /// `strikePrice` is nil.
    ///
    /// COMPUTED WITH THE STRIKE, NOT BESIDE IT. Both come from the same two products under the same
    /// guard, so they cannot disagree — a savings figure derived from a price the row is not
    /// actually striking out would be a claim about nothing, and one that survived without the
    /// strike would be unsourced.
    ///
    /// ROUNDED DOWN. 59.99 against 89.99 is 33.34%, and floor gives 33 where rounding would too —
    /// but on some other pair rounding up would overstate the discount by a hair, and a paywall
    /// should never claim a bigger saving than the arithmetic supports.
    let savingsPercent: Int?

    /// True when the new SKUs could not be resolved and this is the pre-repricing product set.
    /// Paywalls must suppress ALL promotional chrome in this state: there is no offer, and a
    /// countdown over a $39.99 product would be a straightforwardly false claim.
    let isLegacyFallback: Bool

    // MARK: Display strings

    var yearlyPriceText: String { SubscriptionConfig.yearlyPrice(yearly) }
    var monthlyPriceText: String { SubscriptionConfig.monthlyPrice(monthly) }
    var yearlyPerMonthText: String { SubscriptionConfig.yearlyPerMonth(yearly) }

    /// Promotional chrome — countdown, strikethrough, the word "intro" — appears only here.
    /// Both conditions matter: an active window over fallback pricing is not an offer.
    var showsPromotion: Bool { offer.isActive && !isLegacyFallback }

    // MARK: Analytics

    /// Raw numbers, not a "promo"/"standard" label. A label goes ambiguous the next time prices
    /// move; 59.99 is self-describing forever and survives a repricing without a client release.
    var yearlyPriceValue: Double? { yearly.map { NSDecimalNumber(decimal: $0.price).doubleValue } }
    var monthlyPriceValue: Double? { monthly.map { NSDecimalNumber(decimal: $0.price).doubleValue } }
    var currencyCode: String {
        yearly?.priceFormatStyle.currencyCode ?? monthly?.priceFormatStyle.currencyCode ?? "USD"
    }
}

/// NOT `ObservableObject`, unlike `PurchaseService` and `EntitlementsService` beside it.
///
/// It publishes nothing and nothing observes it: both paywalls `await pricingContext(...)` once
/// and hold the result in their own `@State`, which is deliberate — re-resolving pricing
/// underneath a reader who is mid-decision would let the price change while they look at it.
/// Declaring the conformance anyway was a reflex copied from the services around it, and it does
/// not even compile without `import Combine`, since that is where `objectWillChange`'s default
/// implementation comes from. Adding Combine to satisfy a protocol nothing uses would have been
/// the wrong fix.
///
/// `@MainActor` is still needed: it reads `PurchaseService`, which is main-actor isolated.
@MainActor
final class IntroOfferService {
    static let shared = IntroOfferService()

    /// 72 hours. Long enough to survive a night's sleep and a skipped day, short enough that the
    /// hours column moves while the paywall is open.
    static let window: TimeInterval = 72 * 60 * 60

    /// A `UserDefaults` date the pre-repricing UI study wrote on first sighting of the paywall,
    /// and anchored its countdown to.
    ///
    /// NOTHING READS IT. It is named here only so the Developer menu's reset button can clear it
    /// off devices that ran that build. The real anchor is the account's creation date, which is
    /// deliberately not resettable — a device-local clock turns an introductory offer into a
    /// discount anyone can re-trigger by reinstalling, which is the bug that key represents.
    static let legacyFirstSeenKey = "introOfferPaywallFirstSeenAt"

    private init() {}

    // MARK: - Offer state

    /// Resolved from the account's creation date, which is the one clock the user cannot reset.
    ///
    /// WHY NOT A LOCAL FIRST-SEEN DATE, which is what the prototype used: a `UserDefaults` anchor
    /// is wiped by deleting the app, so "introductory offer" would become a 33% discount anyone
    /// could re-trigger by reinstalling. `createdDatetime` comes from the server, is written once
    /// at registration, and is identical on every device the account touches.
    ///
    /// COST OF THIS CHOICE, accepted knowingly: the clock starts at signup, so time spent in
    /// onboarding is spent out of the window.
    ///
    /// EXCEPT ACCOUNTS CREATED BEFORE 1.2.0 (since 1.2.2). They were long past their 72 hours, so
    /// they get a one-time promotion instead, ending for all of them on `returningLastDay` — see
    /// `returningCutoff`.
    func offerState() -> OfferState {
        switch IntroOfferStateOverride.value {
        case .active:  return .active(deadline: Date().addingTimeInterval(Self.window))
        case .returning:
            guard let deadline = Self.returningDeadline(), deadline > Date() else { return .expired }
            return .active(deadline: deadline)
        case .expired: return .expired
        case .default: break
        }

        // FAIL OPEN. A missing or unparseable anchor almost always means a brand-new account
        // whose first user-properties sync has not landed yet — `AuthResponse` does not carry
        // the date, so there is a real gap between registering and knowing when you registered.
        // Showing $89.99 on a new user's very first paywall is the worst outcome available here;
        // the worst case of failing open is that someone marginally outside the window gets
        // $59.99, which costs $30 once.
        guard let raw = KeychainService.shared.getCreatedDatetime(),
              let created = Date.fromServerString(raw) else {
            return .active(deadline: Date().addingTimeInterval(Self.window))
        }

        // PRE-1.2.0 ACCOUNTS: ONE SHARED END DATE, NOT 72 HOURS (1.2.2). See `returningCutoff`.
        if created < Self.returningCutoff {
            guard let deadline = Self.returningDeadline(), deadline > Date() else { return .expired }
            return .active(deadline: deadline)
        }

        let deadline = created.addingTimeInterval(Self.window)
        return deadline > Date() ? .active(deadline: deadline) : .expired
    }

    // MARK: - Returning-user promotion (1.2.2)

    /// Accounts created before this instant get the intro price until `returningLastDay`.
    ///
    /// 2026-12-09T15:30:00Z — 1.2.0's App Store release, the same boundary `make subs` and
    /// `make onboarding` use. "Created before 1.2.0 went live" stands in for "first app version
    /// missing or below 1.2.0": that field is returned by the user-properties GET but never
    /// decoded here, and the app does not refetch user properties after its first sync, so an
    /// existing user updating to 1.2.2 would never receive it. `createdDatetime` is already in the
    /// Keychain for every such account. One 1.1.8 account was created after the cutoff (Dec 10);
    /// leaving it out was accepted.
    ///
    /// ONE-TIME, AND IT ENDS BY ITSELF. Once the deadline passes these accounts read `.expired`
    /// again with no further release.
    static let returningCutoff = Date(timeIntervalSince1970: 1_796_830_200)

    /// The promotion's last day. It runs to the END of this day in the device's own time zone.
    static let returningLastDay = DateComponents(year: 2027, month: 1, day: 5)

    /// Local midnight going into the day after `returningLastDay`. Computed per call so it
    /// follows the device's current time zone.
    static func returningDeadline(calendar: Calendar = .current) -> Date? {
        guard let lastDay = calendar.date(from: returningLastDay) else { return nil }
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: lastDay))
    }

    /// `"new_user"`, `"returning_2027_01"`, or nil when no offer is running. See
    /// `PricingContext.offerCohort`.
    func offerCohort(for state: OfferState) -> String? {
        guard state.isActive else { return nil }
        switch IntroOfferStateOverride.value {
        case .returning: return "returning_2027_01"
        case .active:    return "new_user"
        case .expired, .default: break
        }
        guard let raw = KeychainService.shared.getCreatedDatetime(),
              let created = Date.fromServerString(raw) else { return "new_user" }
        return created < Self.returningCutoff ? "returning_2027_01" : "new_user"
    }

    // MARK: - Pricing

    /// The full context for one paywall presentation.
    ///
    /// Async because trial eligibility is a StoreKit round trip. Callers resolve this in `.task`
    /// and hold it for the life of the presentation rather than recomputing per body pass — the
    /// window boundary moving mid-presentation is handled by the countdown reaching zero, not by
    /// re-resolving pricing underneath the user.
    func pricingContext(purchaseService: PurchaseService) async -> PricingContext {
        let state = offerState()
        let trial = await trialState(purchaseService: purchaseService)

        let promo = purchaseService.yearlyPromoProduct
        let standard = purchaseService.yearlyStandardProduct
        let monthly = purchaseService.monthlyProduct

        // NEITHER NEW YEARLY SKU RESOLVED. `Product.products(for:)` does not error on a product
        // that is in "Missing Metadata" or still awaiting review — it simply omits it from the
        // array. So this is the state on any day the App Store Connect work is incomplete, and
        // the app has to stay sellable rather than show a dead CTA.
        if promo == nil && standard == nil {
            reportUnresolvedSKUs(purchaseService: purchaseService)
            return PricingContext(
                offer: .expired,
                trial: trial,
                yearly: purchaseService.legacyYearlyProduct,
                monthly: purchaseService.legacyMonthlyProduct ?? monthly,
                offerCohort: nil,
                strikePrice: nil,
                // Nil with the strike, necessarily: there is no offer here to have saved anything
                // against, and a percentage over legacy pricing would be a false claim — the same
                // reason this branch suppresses every other piece of promotional chrome.
                savingsPercent: nil,
                isLegacyFallback: true
            )
        }

        // Falling back to whichever one DID load, rather than to legacy pricing: if only one of
        // the two new SKUs is live, selling at that price is closer to intent than reverting the
        // whole repricing. A nil `strikePrice` suppresses the strikethrough on its own.
        let sellable = state.isActive ? (promo ?? standard) : (standard ?? promo)

        return PricingContext(
            offer: state,
            trial: trial,
            yearly: sellable,
            monthly: monthly,
            offerCohort: offerCohort(for: state),
            // Only while the window is open, and only if there is a genuinely higher price to
            // show. Striking out a price equal to or below what we are charging is a lie that
            // would survive a casual glance.
            strikePrice: state.isActive ? higherPriceText(than: sellable, candidate: standard) : nil,
            savingsPercent: state.isActive ? savingsPercent(paying: sellable, against: standard) : nil,
            isLegacyFallback: false
        )
    }

    // MARK: - Trial eligibility

    /// Read off the YEARLY product specifically.
    ///
    /// Monthly carries no introductory offer in App Store Connect, so asking it is meaningless —
    /// `isEligibleForIntroOffer` would still answer, because eligibility is a property of the
    /// subscription group rather than the product, but the answer would describe an offer that
    /// does not exist on the thing being asked about. Trial copy belongs on the yearly row only,
    /// which is already how every paywall behaves.
    /// Last resolved eligibility. `isEligibleForIntroOffer` is a StoreKit round trip, and it was
    /// being made on every paywall presentation — the second visible delay after the product load.
    ///
    /// SAFE TO HOLD FOR A SESSION, because there is exactly one thing that can change the answer
    /// and the app is told when it happens: buying. `invalidateTrialState()` is called from the
    /// purchase path, so a stale "available" cannot survive the purchase that consumed it.
    ///
    /// NOT PERSISTED. A fresh launch asks again, which is the right trade for an answer that can
    /// also change outside the app — a refund, or a subscription bought on another device.
    private var cachedTrialState: TrialState?

    /// Drops the cached eligibility. Call after anything that could consume the trial.
    func invalidateTrialState() {
        cachedTrialState = nil
    }

    private func trialState(purchaseService: PurchaseService) async -> TrialState {
        // BEFORE THE CACHE, deliberately. The override is a developer switch meant to take effect
        // the moment it is flipped; reading a cache first would make it apply only after a relaunch.
        switch TrialStateOverride.value {
        case .available: return .available
        case .consumed:  return .consumed
        case .default:   break
        }

        if let cachedTrialState { return cachedTrialState }

        let yearly = purchaseService.yearlyPromoProduct
            ?? purchaseService.yearlyStandardProduct
            ?? purchaseService.legacyYearlyProduct

        guard let subscription = yearly?.subscription else {
            // No product, so no eligibility answer. Claim the trial is available: the fallback
            // state already suppresses the offer, and promising a trial we then honour is a far
            // smaller error than withholding one the user is entitled to.
            //
            // NOT CACHED. This branch means products have not loaded yet, which is a temporary
            // condition — caching it would pin the guess for the session.
            return .available
        }
        let resolved: TrialState = await subscription.isEligibleForIntroOffer ? .available : .consumed
        cachedTrialState = resolved
        return resolved
    }

    // MARK: - Helpers

    /// `candidate`'s display price, but only when it is actually more expensive than what we are
    /// charging. Returns nil otherwise so the caller draws no strikethrough.
    private func higherPriceText(than sellable: Product?, candidate: Product?) -> String? {
        guard let sellable, let candidate, candidate.price > sellable.price else { return nil }
        return candidate.displayPrice
    }

    /// Whole percent saved, or nil under exactly the conditions that suppress the strikethrough.
    ///
    /// THE GUARD IS DELIBERATELY IDENTICAL to `higherPriceText`'s, including the strict `>`: the
    /// two are a pair, and a row that strikes a price without stating the saving — or states one
    /// without the strike — is the failure this symmetry prevents.
    ///
    /// `Decimal` throughout, because these are currency amounts from StoreKit and converting to
    /// `Double` to divide is how a 33% discount becomes 32.999999%.
    private func savingsPercent(paying sellable: Product?, against candidate: Product?) -> Int? {
        guard let sellable, let candidate, candidate.price > sellable.price else { return nil }
        let saved = candidate.price - sellable.price
        // Rounded down — see the note on `PricingContext.savingsPercent`. `NSDecimalRound` needs
        // its input `inout`, hence the local.
        var fraction = saved / candidate.price * 100
        var floored = Decimal()
        NSDecimalRound(&floored, &fraction, 0, .down)
        return NSDecimalNumber(decimal: floored).intValue
    }

    /// Reported ONCE per launch. The whole point of the legacy fallback is that the app keeps
    /// working, which also means nothing in the UI reveals that the repricing never went live —
    /// so without this the app could sell at $39.99 indefinitely while looking perfectly healthy.
    private var hasReportedUnresolvedSKUs = false
    private func reportUnresolvedSKUs(purchaseService: PurchaseService) {
        guard !hasReportedUnresolvedSKUs else { return }
        hasReportedUnresolvedSKUs = true

        let loaded = purchaseService.products.map(\.id).sorted().joined(separator: ", ")
        let crumb = Breadcrumb(level: .error, category: "pricing")
        crumb.message = "Intro-offer SKUs unresolved; fell back to legacy pricing. Loaded: [\(loaded)]"
        SentrySDK.addBreadcrumb(crumb)
        SentrySDK.capture(message: "Intro-offer SKUs unresolved — paywall fell back to legacy pricing") { scope in
            scope.setLevel(.error)
            scope.setContext(value: [
                "loadedProductIds": loaded,
                "expectedPromo": SubscriptionConfig.yearlyPromoProductId,
                "expectedStandard": SubscriptionConfig.yearlyStandardProductId,
            ], key: "pricing")
        }
    }
}
