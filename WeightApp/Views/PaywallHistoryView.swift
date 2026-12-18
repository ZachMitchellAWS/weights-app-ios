//
//  PaywallHistoryView.swift
//  WeightApp
//
//  Developer menu. Every post-onboarding paywall the app has shipped, in order, one page each:
//  when it ran, how it converted, what it was like AT THE TIME, and a button that opens today's
//  copy of the view.
//
//  WHY "AT THE TIME" IS SPELLED OUT. The preview opens the view as it exists now, and most of
//  these views kept changing after they stopped being the post-onboarding paywall — prices moved
//  to the intro-offer SKUs, "Not now" was rebuilt. So each page lists how what ran differed from
//  what the preview shows. Without that list the preview would quietly misrepresent history.
//
//  THE NUMBERS ARE A SNAPSHOT, not live. They come from the backend's
//  `make plot-paywalls` (scripts/plot_conversion_by_paywall.py), which prints this exact table
//  and draws the same eras over time. Re-run it and update `PaywallEra.all` together; the era
//  boundaries and version mapping live in that script's `ERAS` / `VERSION_ERA`.
//
//  Previews use each design's own `…DevPreview` source, so opening them never lands in the real
//  funnel. A purchase made from a preview is a real (sandbox) purchase.
//

import SwiftUI

struct PaywallEra: Identifiable {
    enum Design {
        case originalCarousel, none, carousel, firstWeek, introOffer, bodyMap

        /// Same colours as the backend chart's era bands, so the two read together.
        var color: Color {
            switch self {
            case .originalCarousel: return Color(red: 0x2a / 255, green: 0x78 / 255, blue: 0xd6 / 255)
            case .none: return Color(white: 0.6)
            case .carousel: return Color(red: 0xeb / 255, green: 0x68 / 255, blue: 0x34 / 255)
            case .firstWeek: return Color(red: 0x1b / 255, green: 0xaf / 255, blue: 0x7a / 255)
            case .introOffer: return Color(red: 0x90 / 255, green: 0x85 / 255, blue: 0xe9 / 255)
            case .bodyMap: return Color(red: 0xe8 / 255, green: 0x7b / 255, blue: 0xa4 / 255)
            }
        }
    }

    struct Results {
        let signups: Int
        /// Started a trial or a subscription within 72 hours of sign-up.
        let subscribed: Int
        /// 95% Wilson interval for `subscribed / signups`, in percent.
        let low: Double
        let high: Double
        /// Ever held a 28+ day grant: a converted trial or a direct purchase.
        let paid: Int
        let note: String?
    }

    let id: Int
    let design: Design
    let name: String
    let releases: String
    let liveFrom: String
    let liveTo: String
    let viewName: String
    let results: Results
    let atTheTime: [String]
    let differsToday: [String]
}

extension PaywallEra {
    /// Production snapshot, 2026-12-12. Sign-ups are assigned to the paywall they actually saw:
    /// `firstAppVersion` when recorded, otherwise the release live at sign-up. Owner, reviewer and
    /// known test accounts excluded; sandbox grants ignored.
    static let snapshotDate = "Dec 12, 2026"

    static let all: [PaywallEra] = [
        PaywallEra(
            id: 0, design: .originalCarousel,
            name: "Original carousel",
            releases: "1.0.0 – 1.0.5",
            liveFrom: "Apr 15", liveTo: "Jul 27",
            viewName: "LegacyUpsellView (was UpsellView)",
            results: .init(signups: 54, subscribed: 2, low: 1.0, high: 12.5, paid: 1,
                           note: "Almost no traffic before June."),
            atTheTime: [
                "Header \u{201C}Unlock Your Strength\u{201D} with a glowing GO PREMIUM badge",
                "Swipeable carousel of feature screenshots: Narratives, Strength Balance, Analytics, Set Plans, Progress Card",
                "$39.99/yr (7 DAYS FREE notch, selected) or $4.99/mo",
                "CTA \u{201C}Start Free Trial\u{201D} / \u{201C}Subscribe Now\u{201D}; trial copy hardcoded",
                "Faint X top-right, fades in ~0.9s",
                "1.0.5 chained a tutorial popup after it closed",
            ],
            differsToday: [
                "Prices: ran $39.99/yr ($3.33/mo) and $4.99/mo. Preview shows $89.99/yr ($7.49/mo) and $12.99/mo \u{2014} and $59.99 for a moment before StoreKit loads",
                "Opening page: ran an overview page (bull art), then Weekly Progress Narratives. Today the overview is gone and Smart Sessions replaced Narratives as the first page",
                "Slightly larger bullet text and icons",
                "A purchase buys today\u{2019}s $89.99 SKU, not the $39.99 one",
            ]
        ),
        PaywallEra(
            id: 1, design: .none,
            name: "No post-onboarding paywall",
            releases: "1.0.9 – 1.1.1",
            liveFrom: "Jul 27", liveTo: "Aug 27",
            viewName: "—",
            results: .init(signups: 62, subscribed: 0, low: 0, high: 5.8, paid: 1,
                           note: "The one payer bought weeks later, from a locked feature."),
            atTheTime: [
                "Onboarding went straight to the tabs (\u{201C}temporarily disabled\u{201D} in WeightAppApp)",
                "Paywall only from locked features (the original carousel)",
            ],
            differsToday: []
        ),
        PaywallEra(
            id: 2, design: .carousel,
            name: "Redesigned carousel",
            releases: "1.1.3 – 1.1.4",
            liveFrom: "Aug 27", liveTo: "Oct 1",
            viewName: "UpsellView",
            results: .init(signups: 254, subscribed: 26, low: 7.1, high: 14.6, paid: 19,
                           note: "Nearly all of it after Sep 14, when sign-ups jumped. 1.1.4 (Sep 7, paywall unchanged) fixed Google Ads conversion tracking."),
            atTheTime: [
                "No header \u{2014} opens straight on SMART SESSIONS: \u{201C}SHOW UP. WE\u{2019}LL PICK.\u{201D}",
                "Live-drawn \u{201C}Today\u{2019}s Session\u{201D} card, no screenshots",
                "Price and CTA on the first screen",
                "$39.99/yr with 7 DAYS FREE, or $4.99/mo; \u{201C}Start Free Trial\u{201D}",
                "No X. Only a small \u{201C}Not now\u{201D} text between hairlines",
            ],
            differsToday: [
                "Prices: ran $39.99/yr ($3.33/mo) and $4.99/mo. Preview shows today\u{2019}s intro pricing: $59.99 with $89.99 struck through inside your 72h window, else $89.99; $12.99/mo",
                "\u{201C}Not now\u{201D}: ran as a small text link between hairlines; preview shows the full-width outlined button added in 1.1.7",
                "Badge over yearly: ran an always-on 7 DAYS FREE; preview shows a countdown, or 7 DAYS FREE only if trial-eligible",
                "\u{201C}Start Free Trial\u{201D} and the trial line ran unconditionally; preview shows \u{201C}Subscribe Now\u{201D} when not eligible",
                "Price and CTA now wait for pricing to resolve instead of fading in on a fixed timer",
                "Pages, order, hero and feature copy are unchanged",
            ]
        ),
        PaywallEra(
            id: 3, design: .firstWeek,
            name: "First-week page",
            releases: "1.1.5",
            liveFrom: "Oct 1", liveTo: "Oct 13",
            viewName: "FirstWeekPaywallView",
            results: .init(signups: 105, subscribed: 6, low: 2.6, high: 11.9, paid: 3,
                           note: "Same traffic level as the carousel\u{2019}s last week, half the rate."),
            atTheTime: [
                "One vertical scroll: \u{201C}STRONGER EVERY WEEK. / JUST SHOW UP.\u{201D}",
                "\u{201C}YOUR FIRST WEEK \u{2014} FREE\u{201D} timeline: Day 1 \u{2192} Day 5 (session card) \u{2192} Day 7 trial ends",
                "Show-Up Guarantee, EVERYTHING IN PREMIUM list, coach price anchor",
                "$39.99/yr with 7-day trial or $4.99/mo, prices from StoreKit",
                "Small \u{201C}Not now\u{201D} text, no X",
            ],
            differsToday: [
                "Prices: ran $39.99/yr ($3.33/mo) and $4.99/mo. Preview shows $89.99 ($7.49/mo) and $12.99/mo, in the timeline\u{2019}s Day 7 line, the anchor line and the footer too",
                "\u{201C}Not now\u{201D}: 1.1.5 ran a small text link; preview shows 1.1.7\u{2019}s full-width button",
                "Everything else is unchanged",
            ]
        ),
        PaywallEra(
            id: 4, design: .carousel,
            name: "Redesigned carousel, again",
            releases: "1.1.6",
            liveFrom: "Oct 13", liveTo: "Oct 23",
            viewName: "UpsellView",
            results: .init(signups: 60, subscribed: 6, low: 4.7, high: 20.1, paid: 3,
                           note: "Reverted to because ~60% of users neither converted nor dismissed the first-week page."),
            atTheTime: [
                "Identical to the 1.1.3 carousel, plus a \u{201C}carousel_v1\u{201D} analytics tag",
                "$39.99/yr with 7 DAYS FREE, or $4.99/mo",
                "Small \u{201C}Not now\u{201D} text, no X",
            ],
            differsToday: [
                "Prices: ran $39.99/yr ($3.33/mo) and $4.99/mo. Preview shows today\u{2019}s intro pricing: $59.99 / $89.99 struck, else $89.99; $12.99/mo",
                "\u{201C}Not now\u{201D}: ran as a small text link; preview shows the full-width button added in 1.1.7",
                "Badge and CTA now depend on the countdown and trial eligibility",
                "Pages and copy are unchanged",
            ]
        ),
        PaywallEra(
            id: 5, design: .firstWeek,
            name: "First-week page, real dismiss",
            releases: "1.1.7",
            liveFrom: "Oct 23", liveTo: "Nov 19",
            viewName: "FirstWeekPaywallView",
            results: .init(signups: 109, subscribed: 5, low: 2.0, high: 10.3, paid: 4, note: nil),
            atTheTime: [
                "Same content as 1.1.5",
                "\u{201C}Not now\u{201D} rebuilt as a full-width outlined button, the CTA\u{2019}s size",
                "$39.99/yr with 7-day trial or $4.99/mo",
            ],
            differsToday: [
                "Prices: ran $39.99/yr ($3.33/mo) and $4.99/mo. Preview shows $89.99 ($7.49/mo) and $12.99/mo",
                "Everything else is unchanged since 1.1.7",
            ]
        ),
        PaywallEra(
            id: 6, design: .introOffer,
            name: "Intro offer",
            releases: "1.1.8",
            liveFrom: "Nov 19", liveTo: "Dec 10",
            viewName: "IntroOfferPaywallView",
            results: .init(signups: 69, subscribed: 1, low: 0.3, high: 7.8, paid: 1,
                           note: "Prices rose in the same release, so design and price cannot be separated."),
            atTheTime: [
                "\u{201C}SHOW UP. / WE\u{2019}LL PICK.\u{201D} \u{2014} THE LIFTS / THE WEIGHTS / THE EFFORT",
                "\u{201C}YOUR NEXT SESSION\u{201D} card as the centrepiece; guarantee; coach anchor",
                "NEW PRICES: $59.99/yr promo vs $89.99 struck through, $12.99/mo",
                "72-hour countdown from account creation",
                "7-day trial only if StoreKit says eligible",
                "Full-width \u{201C}Not now\u{201D}, toned down; no X",
                "New: the same paywall 10s after the starting tier unlocks",
            ],
            differsToday: [
                "View is unchanged since 1.1.8; only the yearly card\u{2019}s strike price (larger) and badge font changed",
                "Outside your 72h window the preview shows $89.99, not the $59.99 most 1.1.8 sign-ups saw \u{2014} use the pricing overrides to force the promo state",
            ]
        ),
        PaywallEra(
            id: 7, design: .bodyMap,
            name: "Body map",
            releases: "1.2.0",
            liveFrom: "Dec 10", liveTo: "now",
            viewName: "BodyMapPaywallView (via PremiumPaywall)",
            results: .init(signups: 22, subscribed: 0, low: 0, high: 14.9, paid: 0,
                           note: "Too early: every sign-up is still inside its 72 hours."),
            atTheTime: [
                "Live 3D muscle map hero: \u{201C}SHOW UP. / NO GUESSWORK.\u{201D}",
                "After onboarding: YOUR COVERAGE / YOUR GAPS TODAY from the lifts picked in onboarding",
                "\u{201C}YOUR NEXT SESSION, WRITTEN FOR YOU\u{201D}, AFTER YOUR FIRST WEEK, guarantee",
                "$49.99 vs $89.99 with SAVE 44% (was $59.99 / SAVE 33% until 2026-12-14), countdown, $12.99/mo, trial if eligible",
                "No \u{201C}Not now\u{201D}: thin X top-left, held 3s then fades in over 2s",
                "Every premium CTA in the app now opens this design",
            ],
            differsToday: [
                "Preview shows the GENERIC hero; post-onboarding users saw theirs personalised to the lifts they picked",
                "Hero beats changed after 1.2.0: ran Know Your Gaps / Know What\u{2019}s Due / Know When to Push; now Master Your Base / Fill In Your Gaps / Know What\u{2019}s Due",
                "Due beat: ran \u{201C}Squats 6 days ago\u{201D} chips; now zoomed muscle viewports",
                "Hero is now swipeable, starts on the figure\u{2019}s back, and is a little taller",
                "Session card: \u{201C}Go for a new best.\u{201D} became \u{201C}You\u{2019}re ready for a new best.\u{201D}",
                "Close X is fainter and hides during the payment sheet",
                "Outside your 72h window prices show $89.99, not the $49.99 promo",
                "From 1.2.2, accounts created before 1.2.0 (Dec 9, 15:30 UTC) get the promo until the end of Jan 5, 2027, local time; the countdown shows days while 48h+ remain",
            ]
        ),
    ]
}

// MARK: - Screen

struct PaywallHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var previewing: PaywallEra?

    private let eras = PaywallEra.all

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $index) {
                    ForEach(eras) { era in
                        PaywallEraPage(era: era, onPreview: { previewing = era })
                            .tag(era.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                pager
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Paywall History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $previewing) { era in
            PaywallEraPreview(design: era.design) { previewing = nil }
        }
    }

    private var pager: some View {
        HStack(spacing: 16) {
            Button {
                withAnimation { index = max(0, index - 1) }
            } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }
            .disabled(index == 0)

            HStack(spacing: 6) {
                ForEach(eras) { era in
                    Capsule()
                        .fill(era.design.color.opacity(era.id == index ? 1 : 0.35))
                        .frame(width: era.id == index ? 18 : 8, height: 8)
                        .onTapGesture { withAnimation { index = era.id } }
                }
            }
            .frame(maxWidth: .infinity)

            Button {
                withAnimation { index = min(eras.count - 1, index + 1) }
            } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }
            .disabled(index == eras.count - 1)
        }
        .tint(.white)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

// MARK: - One era

private struct PaywallEraPage: View {
    let era: PaywallEra
    let onPreview: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                resultsCard
                section("WHAT RAN", era.atTheTime, bullet: "circle.fill")
                if !era.differsToday.isEmpty {
                    section("PREVIEW DIFFERS FROM WHAT RAN", era.differsToday, bullet: "exclamationmark.triangle.fill")
                }
                if era.design != .none {
                    Button(action: onPreview) {
                        HStack {
                            Image(systemName: "play.rectangle.fill")
                            Text("Open \(era.viewName.components(separatedBy: " ").first ?? "") as it is today")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(era.design.color.opacity(0.9), in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.black)
                    }
                }
            }
            .padding(16)
        }
        .scrollIndicators(.hidden)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(era.design.color).frame(width: 10, height: 10)
                Text("v\(era.releases)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.6))
            }
            Text(era.name)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
            Text("\(era.liveFrom) \u{2192} \(era.liveTo)  \u{00B7}  2026")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
            Text(era.viewName)
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.45))
        }
    }

    private var resultsCard: some View {
        let r = era.results
        let rate = r.signups > 0 ? 100 * Double(r.subscribed) / Double(r.signups) : 0
        let paidRate = r.signups > 0 ? 100 * Double(r.paid) / Double(r.signups) : 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(String(format: "%.1f%%", rate))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("subscribed within 72h")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            Text(String(format: "%ld of %ld sign-ups  \u{00B7}  95%% range %.1f\u{2013}%.1f%%", r.subscribed, r.signups, r.low, r.high))
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
            rangeBar(rate: rate, low: r.low, high: r.high)
            Text(String(format: "Paid ever: %ld (%.1f%%)", r.paid, paidRate))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
            if let note = r.note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Production snapshot, \(PaywallEra.snapshotDate)")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.35))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    /// 0–25% scale, shared by every page so the bars compare across eras when swiping.
    private func rangeBar(rate: Double, low: Double, high: Double) -> some View {
        GeometryReader { geo in
            let scale = geo.size.width / 25
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08)).frame(height: 8)
                Capsule().fill(era.design.color.opacity(0.35))
                    .frame(width: max(4, (min(high, 25) - low) * scale), height: 8)
                    .offset(x: low * scale)
                Circle().fill(era.design.color)
                    .frame(width: 12, height: 12)
                    .offset(x: min(rate, 25) * scale - 6)
            }
        }
        .frame(height: 12)
        .overlay(alignment: .bottomTrailing) {
            Text("25%").font(.system(size: 9)).foregroundStyle(.white.opacity(0.3)).offset(y: 12)
        }
        .padding(.bottom, 8)
    }

    private func section(_ title: String, _ items: [String], bullet: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.bold))
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.5))
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: bullet)
                        .font(.system(size: bullet == "circle.fill" ? 5 : 10))
                        .foregroundStyle(era.design.color)
                    Text(item)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// MARK: - Previews of today's views

private struct PaywallEraPreview: View {
    let design: PaywallEra.Design
    let close: () -> Void

    var body: some View {
        switch design {
        case .originalCarousel:
            LegacyUpsellView { _ in close() }
        case .carousel:
            UpsellView(source: SubscriptionConfig.UpsellSource.paywallHistoryDevPreview) { _ in close() }
        case .firstWeek:
            FirstWeekPaywallView(source: SubscriptionConfig.UpsellSource.firstWeekDevPreview) { _ in close() }
        case .introOffer:
            IntroOfferPaywallView(source: SubscriptionConfig.UpsellSource.introOfferDevPreview) { _ in close() }
        case .bodyMap:
            BodyMapPaywallView(source: SubscriptionConfig.UpsellSource.bodyMapDevPreview) { _ in close() }
        case .none:
            Color.black.onTapGesture(perform: close)
        }
    }
}
