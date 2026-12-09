//
//  BodyMapPaywallView.swift
//  WeightApp
//
//  A COPY of `IntroOfferPaywallView`, taken 2026-12-02. Same pricing, same purchase path, same
//  analytics — a different argument for buying.
//
//  WHY A COPY. `IntroOfferPaywallView` is the shipping post-onboarding paywall and the one every
//  current conversion number is measured against. It stays byte-identical so it remains the
//  honest comparison; this file changes freely and can be deleted in one commit. Third time this
//  pattern has been used on this screen — see that file's own header, and the running history at
//  the call site in `WeightAppApp`.
//
//  WHAT CHANGED FROM THAT SCREEN, AND WHY
//
//  1. IT LEADS WITH THE MUSCLE MAP, which is new and which nothing else on the market has. Every
//     one of the 137 built-in exercises is now mapped across the 37 regions of muscle-map v3, so
//     the screen can show a live 3D body lighting up lift by lift instead of describing a session
//     in prose. The old screen's argument — "we pick your sessions" — is a claim. This one is a
//     demonstration, and it runs before the user has read a word.
//
//  2. THE PER-LIFT REASONING IS GONE. The demo card used to carry a sentence under each lift
//     explaining why it was chosen. The body now says it: the row highlights, the muscles light,
//     and the sub-line is three words. Prose that the figure already says is prose nobody reads.
//
//  3. A WEEK-ONE PREVIEW REPLACES NOTHING — it is new, below the guarantee. The hero answers
//     "what will my first session do"; this answers "what does this look like once I am using
//     it", which is the question the hero provokes and used to leave unanswered.
//
//  4. A SIXTH FEATURE ROW, Body Map, carrying the Body tab's own icon so the thing just
//     demonstrated has a name the user will recognise in the tab bar later.
//
//  WHAT IS SHARED, AND WHAT IS NOT
//
//  SHARED: `OfferPlanCard`, `OfferTrialBadge`, `OfferCountdownBadge`, `PlanCard`,
//  `IntroOfferService`, `PurchaseService`, and the whole purchase/dismiss/section-tracking path.
//  Pricing behaviour is deliberately identical so a conversion difference is attributable to the
//  argument rather than to the offer.
//
//  NOT SHARED: every file-scoped type here is `BM`-prefixed against the original's `IO`, so
//  traces and jump-to-definition stay unambiguous while both exist. `BMSection` is the only
//  non-private one and had to be renamed or it would collide with `IOSection`.
//
//  THE VARIANT STRING IS `body_map_v1_*`, so its rows never pool with `intro_offer_v1_*`.
//
import SwiftUI
import SwiftData
import StoreKit
import Sentry
// The 3D figure. This screen is the first thing outside the Body tab and onboarding to draw it.
import BullMuscleMap

struct BodyMapPaywallView: View {
    /// Which carousel page to open on. Index into `SubscriptionConfig.premiumFeatures`, so a
    /// lock state can land the user on the feature they just tapped; `SubscriptionConfig
    /// .upsellPage(for:)` resolves those by title. Defaults to 0 — Smart Sessions.
    /// Where this was presented from. Defaulted only so a forgotten call site is loud in the
    /// data ("unspecified") rather than silently pooled with a real source.
    let source: SubscriptionConfig.UpsellSource
    let onComplete: (Bool) -> Void

    /// No `initialPage`. `UpsellView` takes one so a locked feature can open its carousel on
    /// the matching page; this screen has no pages to land on.
    init(source: SubscriptionConfig.UpsellSource,
         onComplete: @escaping (Bool) -> Void) {
        self.source = source
        self.onComplete = onComplete
    }

    @Environment(\.modelContext) private var modelContext

    /// The reader's own lifts, or nil to use the illustrative panel.
    ///
    /// NON-NIL ONLY STRAIGHT AFTER ONBOARDING. Every other presentation — the More tab's card,
    /// a locked feature, anything added later — gets the generic panel, because the customised
    /// one's claim ("these are your gaps") is only reliable while the account is known to be
    /// fresh. See `BMBeat.all(customisedFor:)`.
    ///
    /// Read once, on the main actor, rather than held in `@Query`: this screen does not react to
    /// Your Lifts changing while it is open, and a live query would rebuild the hero mid-loop.
    private var personalLifts: [UUID]? {
        guard source == .postOnboarding else { return nil }
        // Fetched whole and filtered in Swift, which is what every other Your Lifts lookup in the
        // app does — `#Predicate` on a static UUID is the kind of thing that compiles and then
        // matches nothing at runtime.
        let groups = (try? modelContext.fetch(FetchDescriptor<ExerciseGroup>())) ?? []
        guard let group = groups.first(where: { $0.groupId == ExerciseGroup.yourLiftsId }),
              !group.exerciseIds.isEmpty else { return nil }
        return group.exerciseIds
    }
    @StateObject private var purchaseService = PurchaseService.shared
    @State private var selectedPlan: Plan = .yearly
    @State private var isProcessing = false
    @State private var errorMessage: String?
    /// Sections that have already reported `Upsell Section Viewed`. Per presentation, so
    /// scrolling back up does not re-fire one.
    @State private var viewedSections: Set<BMSection> = []
    /// Furthest point reached, 0-100. Reported on dismiss and on a completed purchase.
    @State private var maxScrollDepth: Int = 0
    @State private var safariURL: URL?

    // Entrance stagger. Carried over from `LegacyUpsellView`, minus the two stages that animated
    // a title and a badge this design no longer has.
    //
    // It matters most where this screen is seen first — straight out of onboarding, where the
    // whole thing appearing at once lands as an ambush. Building it top-down over about a second
    // reads as the screen arriving rather than being thrown at you.
    /// When the paywall appeared, for `seconds_on_screen` on dismissal.
    @State private var shownAt = Date()

    /// Half-respecting Reduce Motion would be worse than ignoring it: the scroll sections
    /// would appear instantly while the pricing block below still faded in.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One opacity per scroll section, driven from the root's `onAppear` — the same place and
    /// the same mechanism as `pricingOpacity` below.
    ///
    /// An earlier attempt put the animation in a `ViewModifier` with its own `@State` and its
    /// own `onAppear`. It did not animate: the modifier's first render and its `onAppear` land
    /// in the same pass, so there is no prior value for SwiftUI to interpolate from and the
    /// opacity simply snaps. Driving it from a root that has already rendered is what makes
    /// the transition real.
    /// ALL ONES, AND THE ENTRANCE IS GONE. These began at 0 and were animated up in a cascade;
    /// starting them visible is what makes the screen instantaneous, because there is then no
    /// first frame at zero to get through and nothing for the compositor to interpolate.
    ///
    /// Kept as state rather than deleted: `priceBlockOpacity` still gates the price block on
    /// pricing having resolved, which is a real condition and not an entrance.
    @State private var sectionOpacity: [Double] = Array(repeating: 1, count: BMSection.allCases.count + 1)

    @State private var pricingOpacity: Double = 1
    @State private var ctaOpacity: Double = 1
    /// The close control, on its own clock — see `closeDelay` / `closeFade`.
    @State private var closeOpacity: Double = 0

    enum Plan { case monthly, yearly }

    /// Identifies this design in analytics. Every event fired from here carries it.
    ///
    /// Distinct from `first_week_v2` so these rows never pool with the shipping paywall's.
    ///
    /// SUFFIXED BY OFFER STATE, not by design. The screen has two pricing presentations —
    /// promotional and standard — and they are different offers to different people, so a
    /// single variant would average two conversion rates into one meaningless number. There was
    /// briefly a per-headline suffix here while two headlines were being compared; that
    /// comparison is settled and the suffix now carries the thing that actually varies.
    ///
    /// An INSTANCE property because it depends on resolved pricing, which arrives async.
    private var variant: String {
        // Derived from the SAME helper the view draws from, so the label can never describe a
        // presentation other than the one on screen. These were briefly two expressions with
        // different nil defaults, which is a reporting bug waiting to happen.
        "body_map_v1_" + (showsPromotion ? "promo" : "standard")
    }

    /// Page margin. 24 to match `pricingSection` and `subscribeButton`, so the demo card's
    /// edges line up with the plan cards below it.
    private static let hMargin: CGFloat = 24

    // Bottom fade over the scroll region. TWO KNOBS, and they do different things:
    //
    //   `fadeHeight`  — how tall the obscuring band is. This is the one that controls how far
    //                   down the page content stays legible. SHORTER means the scroll content
    //                   remains visible closer to the purchase block, which is what makes it
    //                   apparent that there is more below.
    //   `fadeSolidAt` — the fraction of that height at which the gradient reaches FULL
    //                   background. Everything past it is a flat band sitting directly above
    //                   the badge. Raise it for less flat band, lower it for more separation.
    //
    // 16pt, down from 30. At 30 the content dissolved a full half-inch above the purchase
    // block, and that dead band read as the natural end of the content rather than as a hint
    // that more was below it. At 16 the fade is short enough that a reader can still make out
    // the shape of whatever is being cut off, which is the actual cue.
    //
    // 0.92 of 16pt leaves ~1.3pt of solid — enough to land on background before the badge
    // without the flat band becoming the thing you see.
    private static let fadeHeight: CGFloat = 16
    private static let fadeSolidAt: CGFloat = 0.92

    /// When the close control starts arriving, and how long it takes.
    ///
    /// SEPARATE FROM THE ENTRANCE STAGGER, which finishes inside a second. The X used to ride
    /// `ctaOpacity` and landed at ~0.95s; this holds it back so the hero has the screen to itself
    /// first. Fully visible at 5s, which is one panel of the hero.
    ///
    /// ANY DELAY HERE IS A REVIEW SURFACE. Apple looks for an obvious way out of a paywall, and
    /// a close control that is not there yet is the pattern that gets flagged under 3.1.2. The
    /// legal footer's "no Restore link" reasoning also assumes a visible exit. Reverting is
    /// setting both to 0.
    /// Drives the scroll hint's nudge. Flipped once, on the close control's delay.
    @State private var hintBob = false
    /// Live scroll offset, used only to fade the hint out — see `scrollHintScrollFade`.
    @State private var scrollY: CGFloat = 0

    private static let closeDelay: Double = 3.0
    private static let closeFade: Double = 2.0


    var body: some View {
        ZStack {
            // Flat, not the shipping paywall's top-down gradient. The gradient reads as a
            // vignette behind a header that no longer exists, and it puts the lightest part of
            // the screen where there is now only the carousel.
            Color(white: 0x0A/255.0)   // #0A0A0A
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Takes the slot the carousel had: `maxHeight: .infinity` against a purchase
                // block that stays its natural size. KEEPING that arrangement is what keeps the
                // block pixel-identical to the shipping paywall — it is not a `safeAreaInset`,
                // and converting it to one would move it.
                scrollRegion
                    .frame(maxHeight: .infinity)
                    .task {
                        // ORDER MATTERS. Products first: `pricingContext()` reads them to pick
                        // the sellable SKU and to ask StoreKit about trial eligibility, so
                        // resolving pricing before the load returns would resolve it against an
                        // empty product list and fall back to legacy prices every time.
                        await purchaseService.loadProducts()
                        let resolved = await IntroOfferService.shared.pricingContext(
                            purchaseService: purchaseService
                        )
                        pricing = resolved
                        // Attribution and the shown event both wait for this point, because
                        // both have to carry the prices that are actually on screen.
                        purchaseService.setActivePaywall(
                            variant: variant, scrollDepth: maxScrollDepth, pricing: resolved
                        )

                        // `initialPage`/`initialFeature` are carousel concepts and this screen
                        // has no carousel. Reported as what is on screen at offset 0 rather than
                        // left blank, so the properties keep a consistent meaning across
                        // paywalls.
                        AmplitudeService.shared.track(.premiumUpsellShown(
                            source: source.rawValue,
                            initialPage: 0,
                            initialFeature: BMSection.hero.rawValue,
                            paywallVariant: variant,
                            pricing: resolved
                        ))
                    }

                pricingSection
                    .padding(.horizontal, 24)
                    .opacity(priceBlockOpacity)

                // The gap between choosing and committing. Every step in this block was
                // packed to 4-10pt while "Not now" was still taking 60pt below it; with that
                // gone, each step can be its own step.
                // 24, UP FROM 16. The CTA sat close enough to the monthly row to read as part of
                // the plan group rather than as the thing you do about it — and a reader who taps
                // "Monthly" and then the button immediately beneath it has no visual beat between
                // choosing and committing.
                Spacer().frame(height: 24)

                subscribeButton
                    .padding(.horizontal, 24)
                    .opacity(priceCtaOpacity)

                // Restates the guarantee where the card itself is three sections up and out of
                // sight. A LABEL, NOT A BUTTON — there is nothing to navigate to, and making it
                // tappable would promise detail that doess not exist.
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 13))
                        .accessibilityHidden(true)
                    Text(BMCopy.guaranteeLine)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(BMPalette.amberText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                // THE BLOCK IS BOTTOM-ANCHORED, SO THESE FOUR PADDINGS ARE WHAT THE CTA'S HEIGHT
                // OFF THE SCREEN EDGE IS MADE OF. The scroll region takes `maxHeight: .infinity`,
                // so the purchase block sits at its natural height against the bottom: adding space
                // ABOVE the CTA pushes the cards up and moves the CTA not at all. The only way down
                // is to take it from below — 12 -> 8 here, 8 -> 6 on the terms line, 16 -> 10 and
                // 8 -> 6 on the links. 14pt of travel, and that is all there is without shortening
                // copy: the guarantee is the promise the screen is built on, the terms line states
                // what the reader will be charged, and the links are required.
                .padding(.top, 8)
                .accessibilityElement(children: .combine)
                .opacity(ctaOpacity)

                // The shipping paywall's line, with this screen's price in it. Trial length,
                // rate, cancel — nothing else. Earlier drafts appended a renewal price (wrong)
                // and then a "your rate for as long as you stay subscribed" clause (right, but
                // it turned one plain line into two lines of reassurance for a commitment
                // nobody has made yet). The struck-out price and the clock make the offer; this
                // line states the terms.
                // TRIAL STATE IS LOAD-BEARING HERE. Until now "7 days free" was unconditional
                // across three paywalls, so a customer who had already used their trial — on
                // the legacy product, months ago — was promised it again. Apple evaluates
                // eligibility per subscription group, so that promise was one the store would
                // have refused to honour at the sheet.
                Text(selectedPlan == .yearly
                     ? (trialAvailable
                        ? "7 days free, then \(yearlyPriceText)/year. Cancel anytime."
                        : "\(yearlyPriceText)/year. Cancel anytime.")
                     : "\(monthlyPriceText)/month. Cancel anytime.")
                    .font(.inter(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
                    .opacity(priceCtaOpacity)

                // 14 ABOVE. The terms line and the legal links are both 12pt grey and were 4pt
                // apart, so they read as one four-line block of small print — and the terms line
                // is the one that states what the reader is about to be charged.
                footerLinks
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                    .opacity(ctaOpacity)
            }
            .padding(.top, 8)
        }
        .sheet(item: $safariURL) { SafariView(url: $0).ignoresSafeArea() }
        .onAppear {
            shownAt = Date()

            // `premiumUpsellShown` IS NOT FIRED HERE. It is fired from the `.task` above, once
            // pricing has resolved.
            //
            // `onAppear` runs before the StoreKit load returns, so anything reported from here
            // describes the pre-resolution fallback rather than what the reader saw — every row
            // would read "standard" with no prices, including the promotional presentations.
            // This event is the denominator for price-level conversion, so it has to be right.

            // THE CLOSE CONTROL IS THE ONLY THING LEFT WITH A CLOCK.
            //
            // Everything else now starts visible, so there is no entrance to run — the content
            // is simply there on the first frame. What was removed was a cascade of six sections
            // 0.07s apart, then pricing, then the CTA, finishing at 0.55s; it looked considered
            // and cost half a second before the screen could be read.
            //
            // The close delay is NOT part of that and is deliberately kept: it is a hold so the
            // dismissal is not the first thing offered, which is a decision about the screen
            // rather than about its construction.
            guard !reduceMotion else {
                // No delayed reveal under Reduce Motion: a control that appears from nothing is
                // exactly the kind of unannounced change the setting asks us not to make.
                closeOpacity = 1.0
                return
            }

            // 3.0s, over 2.0s — the close control, last and slowest. UNCHANGED BY THE ABOVE: its
            // delay is not entrance pacing, it is a deliberate hold so the dismissal is not the
            // first thing offered. Compressing it with the rest would undo that on purpose.
            withAnimation(.easeOut(duration: Self.closeFade).delay(Self.closeDelay)) {
                closeOpacity = 1.0
            }

            // A SMALL REPEATING NUDGE, on the same delay. A chevron that simply appears is a mark
            // on the page; one that moves is an instruction. Autoreversing so it returns to rest
            // rather than creeping downward, and slow enough not to compete with the hero's own
            // rotation for attention.
            withAnimation(
                .easeInOut(duration: 1.1).repeatForever(autoreverses: true).delay(Self.closeDelay)
            ) {
                hintBob = true
            }
        }
    }

    /// The chevron under the hero, pointing at the rest of the page.
    ///
    /// THE PAGE DOES NOT LOOK SCROLLABLE. The hero fills the screen and ends in a fade to the
    /// background, so the fold lands in what reads as deliberate empty space rather than a cut-off
    /// — there is no half-visible row to pull. `BMGuaranteeCard` was moved up specifically so a
    /// reader who has not scrolled catches its top edge; this says the same thing outright.
    ///
    /// AT PAGE LEVEL, NOT ON THE FIGURE, which is why it moved. It was an overlay on the figure, so
    /// it centred on the figure — and the figure is the left column of a two-column hero that is
    /// itself bled 19pt off the leading edge. That put the chevron 95pt left of centre on a 375pt
    /// screen and 109pt on a 402: not only off-centre but off-centre BY A DIFFERENT AMOUNT per
    /// device, which no fixed nudge corrects. Out here `frame(maxWidth: .infinity)` centres it on
    /// the page at every width.
    ///
    /// ZERO LAYOUT HEIGHT, POSITIONED BY OFFSET. The hero is 300pt tall — the figure governs, the
    /// right column being clear from 259 — and `BMGuaranteeCard`'s clearance below is derived by
    /// hand from that number. A chevron taking real height would move the card and invalidate that
    /// derivation; taking none and offsetting up into the figure's bottom fade leaves every
    /// measurement below it untouched.
    ///
    /// At rest the glyph spans y 285-295 of the hero and the bob carries it to 289-299 — inside the
    /// 16pt between the label pill's base (284) and the hero's own, so it meets neither.
    ///
    /// AMBER, NOT `current.accent`. The pill above is tinted per panel — teal, red, amber as the
    /// showcase cycles — and a chevron changing colour with it would read as part of the panel's
    /// content. This points at the page, which does not change, so it holds one colour.
    private var scrollHint: some View {
        BMChevronGlyph()
            .stroke(
                BMPalette.amberText,
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )
            .frame(width: Self.scrollHintWidth, height: Self.scrollHintHeight)
            .frame(maxWidth: .infinity)
            .frame(height: 0)
            .offset(y: Self.scrollHintRestY + (hintBob ? Self.scrollHintBob : 0))
            // ON THE CLOSE CONTROL'S CLOCK, not the entrance stagger's. Both are offered once the
            // reader has had a moment with the hero rather than being part of its arrival, and
            // appearing together makes them one beat: here is the way out, here is the way on.
            // TWO GATES, MULTIPLIED. `closeOpacity` decides whether it has arrived yet; the scroll
            // fade decides whether it still has anything to say. A hint to scroll is answered the
            // moment the reader scrolls, and one that rides up the page still pointing downward is
            // instructing someone who has already complied.
            .opacity(closeOpacity * scrollHintScrollFade)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// 1 at rest, 0 once the reader has scrolled past `scrollHintFadeDistance`.
    ///
    /// GONE WELL BEFORE IT LEAVES THE SCREEN. 70pt is a short flick — about a quarter of the hero —
    /// so the hint is already fading while it is still in full view rather than being carried off
    /// the top edge intact. Clamped at both ends because `contentOffset.y` goes negative on a
    /// rubber-band pull downward, which would otherwise push the opacity above 1.
    private static let scrollHintFadeDistance: CGFloat = 70
    private var scrollHintScrollFade: Double {
        let progress = min(max(scrollY, 0), Self.scrollHintFadeDistance) / Self.scrollHintFadeDistance
        return Double(1 - progress)
    }

    /// 26 x 10 — a 2.6:1 box, against roughly 1.6:1 for SF's `chevron.down`. See `BMChevronGlyph`.
    private static let scrollHintWidth: CGFloat = 26
    private static let scrollHintHeight: CGFloat = 10
    /// Centre of the glyph relative to the hero's base; negative is upward.
    ///
    /// FREE TO RISE PAST THE LABEL PILL, now that this is page-centred rather than overlaid on the
    /// figure. The pill sits in the figure's column, well left of here, so the 284pt floor that
    /// constrained the old figure-anchored version does not apply — only the hero's own base and
    /// the guarantee card below it do.
    private static let scrollHintRestY: CGFloat = -14
    private static let scrollHintBob: CGFloat = 4

    // MARK: - Close

    /// The way off the screen.
    ///
    /// IN THE CORNER, NOT UNDER THE CTA. This was a full-width "Not now" below the subscribe
    /// button, which cost about 60pt of vertical space — a 40pt row plus its padding — at the one
    /// end of the screen where space is scarcest, competing with the price block for the same
    /// inches. As an overlay it costs nothing: it sits in the header's empty top-left corner.
    ///
    /// OVERLAID ON THE HEADER, NOT ON THE SCREEN. It used to be an overlay on the whole `ZStack`,
    /// which pinned it to the device and left it floating over whatever had scrolled underneath —
    /// so it drifted away from the header it is positioned against and ended up hovering over the
    /// hero. On `BMHeader` it scrolls with the thing it belongs to.
    ///
    /// 44pt SQUARE, Apple's minimum, rather than the 36 it started at. Nothing sits adjacent to it
    /// so a smaller target was survivable, but "survivable" is the wrong bar for the only way off
    /// a paywall.
    ///
    /// Dismissal is unchanged — same `dismiss()`, so the same `Upsell Dismissed` event with the
    /// same seconds-on-screen and scroll depth. Only the affordance moved.
    private var closeButton: some View {
        Button { dismiss() } label: {
            // DRAWN, NOT `xmark`. The SF Symbol's thinnest weight is still heavier than this
            // wants, and its stroke scales with point size — so making it bigger made it bolder,
            // which is the opposite of what was asked for. A stroked path lets the two move
            // independently: 16pt across at 1.2pt thick.
            BMCloseGlyph()
                .stroke(
                    // The same mid grey as the "Cancel anytime" line below. At 0.30 it read as
                    // decoration, and this is the one control a reader may be actively hunting for.
                    Color.white.opacity(0.5),
                    style: StrokeStyle(lineWidth: 1.2, lineCap: .round)
                )
                .frame(width: 16, height: 16)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Not tappable while it is still arriving — a control at 10% opacity that already works is
        // worse than one that visibly is not ready.
        .disabled(isProcessing || closeOpacity < 1)
        .opacity(closeOpacity)
        .padding(.leading, 10)
        .padding(.top, 2)
        .accessibilityLabel("Close")
    }

    // MARK: - Scroll region  (first_week_v1)

    /// Everything above the purchase block: one vertical scroll view, nothing tappable.
    ///
    /// Replaces the five-page horizontal carousel. The carousel showed five equal features and
    /// asked the reader to swipe through and decide; this tells one story in order — what the
    /// first week looks like, what happens if it does not work, what else is included, what it
    /// costs. The scroll indicator is deliberately left on: it is the cue that there is more.
    private var scrollRegion: some View {
        ScrollView(.vertical) {
            // A plain VStack, NOT a LazyVStack — every child is created up front, so each
            // one's `onAppear` fires immediately and the stagger is driven purely by the
            // delays. Switching this to lazy would make sections below the fold animate only
            // when scrolled to, which is a different effect entirely.
            VStack(spacing: 0) {
                BMHeader()
                    .opacity(sectionOpacity[0])
                    // THE X TRAVELS WITH THE HEADER, which is what it is positioned against.
                    //
                    // It was an overlay on the whole `ZStack`, so it was pinned to the screen and
                    // floated over the scrolling content — and because the header scrolls away
                    // while the X does not, the two drifted apart and it ended up hovering over
                    // the hero with nothing to belong to.
                    //
                    // Overlaid on `BMHeader` instead of inserted above it, because the position is
                    // already right and a real row would push the headline down by its own height.
                    // An overlay occupies no space: the X sits in the header's empty top-left
                    // corner, as it did, and leaves the screen with it.
                    .overlay(alignment: .topLeading) { closeButton }

                BMHeroShowcase(beats: BMBeat.all(customisedFor: personalLifts))
                    .padding(.top, 20)
                    .opacity(sectionOpacity[1])
                    .bmTrack(.hero, seen: markSectionViewed)

                scrollHint

                // Back to 24. The 28 was borrowed while this section had no container — plain
                // text needs whitespace to separate itself, a bordered box does not.
                // THE GUARANTEE SITS SECOND, AND THAT IS WHAT IS MEANT TO PEEK.
                //
                // It was below the week-one card. Moving it up puts the strongest single line on
                // the screen — three months free — at the fold, where a reader who has not
                // scrolled still catches its top edge. The week card is a longer, quieter read
                // and works better once someone has committed to scrolling.
                // CLEARS THE FIGURE'S LABEL, AND THAT IS THE ONLY HARD CONSTRAINT.
                //
                // The bull's bottom 96pt fade looks like free space, but the
                // COVERAGE/TRAINING/PROGRESS pill lives inside it — 16pt up from the figure's
                // base and about 21pt tall, so it occupies y 263..284 of a 300pt figure. An
                // earlier -24 put this card straight through it.
                //
                // DERIVED, NOT EYEBALLED, and device-independent: the figure height and the
                // pill's inset are both fixed constants, so the clearance holds on every screen
                // rather than happening to look right on one.
                //
                //     hard floor        label bottom 284           ->  -16 from the 300pt hero
                //     here              284 + about a label        ->  +4
                //     was               284 + two labels           ->  +27
                //
                // Anything below -16 is a collision, not a tight fit. The right column is clear
                // from 259, so the pill is what governs, not the chips.
                BMGuaranteeCard()
                    .padding(.top, 4)
                    .opacity(sectionOpacity[2])
                    .bmTrack(.guarantee, seen: markSectionViewed)

                // SMART SESSIONS, WHERE THE WEEK PREVIEW WAS. Same slot, same padding, same
                // section index — so the stagger, the scroll-depth tracking and the `.weekPreview`
                // funnel row are all unchanged and this release's numbers stay comparable to last
                // one's for the same position on the page.
                BMSmartSessionCard()
                    .padding(.top, 24)
                    .opacity(sectionOpacity[3])
                    .bmTrack(.weekPreview, seen: markSectionViewed)

                BMPremiumStackList()
                    .padding(.top, 28)
                    .opacity(sectionOpacity[4])
                    .bmTrack(.everythingInPremium, seen: markSectionViewed)

                BMPriceAnchor(yearlyPrice: yearlyPriceText, perMonth: perMonthText)
                    .padding(.top, 28)
                    .opacity(sectionOpacity[5])
                    .bmTrack(.priceAnchor, seen: markSectionViewed)
            }
            .padding(.horizontal, Self.hMargin)
            .padding(.bottom, 28)
        }
        // Furthest point reached, as (offset + viewport) / content height. Reported on dismiss
        // and on a completed purchase, so a scroll that stopped at the guarantee is
        // distinguishable from one that read to the price.
        // SEPARATE FROM THE DEPTH TRACKER BELOW, which reports a high-water percentage and never
        // comes back down — exactly wrong for a hint that has to reappear if the reader scrolls
        // back to the top. This one is the live offset.
        .onScrollGeometryChange(for: CGFloat.self) { geo in
            geo.contentOffset.y
        } action: { _, y in
            scrollY = y
        }
        .onScrollGeometryChange(for: Double.self) { geo in
            let content = geo.contentSize.height
            guard content > 0 else { return 0 }
            return (geo.contentOffset.y + geo.containerSize.height) / content * 100
        } action: { _, pct in
            let depth = max(maxScrollDepth, min(100, max(0, Int(pct.rounded()))))
            guard depth != maxScrollDepth else { return }
            maxScrollDepth = depth
            // Mirrored onto PurchaseService because `purchaseCompleted` is fired from there,
            // after this view may already be gone.
            purchaseService.setActivePaywall(variant: variant, scrollDepth: depth)
        }
        // The scroll view's own frame IS the area above the purchase block, so a 30pt fade
        // pinned to its bottom edge sits exactly where content disappears. Non-interactive: the
        // purchase block starts below it, and a fade that ate touches would be a dead strip.
        .overlay(alignment: .bottom) {
            // Three stops, not two. A plain clear->bg gradient only reaches FULL bg at its
            // very last pixel, so content stayed faintly visible right up against the badge
            // below.
            //
            // But the solid band is the thing you SEE, and it reads as dead space between the
            // content and the badge rather than as separation. At 12pt it looked like a gap;
            // at ~2.5pt the fade appears to terminate right at the badge while still landing
            // on solid background before it.
            //
            // A PANEL TREATMENT WAS TRIED HERE AND REVERTED: the fixed block below was given a
            // lighter fill, a top hairline and an upward shadow to make the scroll region read
            // as passing underneath it. It looked bad on device. If scroll affordance is
            // revisited, that is the approach that did not work.
            LinearGradient(
                stops: [
                    .init(color: BMPalette.bg.opacity(0), location: 0.0),
                    .init(color: BMPalette.bg, location: Self.fadeSolidAt),
                    .init(color: BMPalette.bg, location: 1.0),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: Self.fadeHeight)
            .allowsHitTesting(false)
        }
    }

    /// One `Upsell Section Viewed` per section per presentation.
    private func markSectionViewed(_ section: BMSection) {
        guard viewedSections.insert(section).inserted else { return }
        AmplitudeService.shared.track(.upsellSectionViewed(
            source: source.rawValue,
            section: section.rawValue,
            paywallVariant: variant
        ))
    }

    /// The resolved offer state, prices and trial eligibility for this presentation.
    ///
    /// Resolved ONCE in `.task` and held, rather than recomputed per body pass. Trial
    /// eligibility is a StoreKit round trip, and re-resolving pricing underneath a reader who
    /// is mid-decision would let the price change while they look at it. The one state that
    /// does move during a presentation — the window closing — is handled by the countdown
    /// reaching zero, which is a visual change rather than a repricing.
    ///
    /// Nil until resolved. Everything that reads it falls back to the non-promotional
    /// presentation, so the first frame never flashes a countdown it then has to withdraw.
    @State private var pricing: PricingContext?

    /// StoreKit prices with `SubscriptionConfig`'s literals as the pre-load fallback.
    private var yearlyPriceText: String {
        pricing?.yearlyPriceText ?? SubscriptionConfig.yearlyDisplayPrice
    }
    private var perMonthText: String {
        pricing?.yearlyPerMonthText ?? SubscriptionConfig.yearlyPerMonthPrice
    }
    private var monthlyPriceText: String {
        pricing?.monthlyPriceText ?? SubscriptionConfig.monthlyDisplayPrice
    }

    /// Whether to draw the countdown, the strikethrough and the word "intro" at all.
    /// Opacity for anything that states a PRICE, gated on resolution.
    ///
    /// WHY NOT JUST THE STAGGER'S OPACITY. The fallback literals in `SubscriptionConfig` can
    /// only match one of the two presentations. Rendering them and then correcting produces a
    /// visible price change: $59.99 flashing to $89.99 for a reader outside the window reads as
    /// a bait and switch, and $59.99 flashing to $39.99 — which is what the unresolved-SKU
    /// fallback does — reads as a bug. A price that moves after the reader has seen it is worse
    /// than a price that arrives 200ms late.
    ///
    /// SAFE AGAINST A STOREKIT FAILURE. `loadProducts()` catches its own errors and returns
    /// normally, so `pricing` is always assigned — offline included, where it resolves to a
    /// context with nil products and the literals show. There is no path that leaves this at
    /// zero forever.
    ///
    /// Deliberately NOT applied to the legal footer: it states no price, and
    /// gating the only way off the screen on a network round trip would be a worse bug than the
    /// one this fixes.
    private var priceBlockOpacity: Double { pricing == nil ? 0 : pricingOpacity }
    private var priceCtaOpacity: Double { pricing == nil ? 0 : ctaOpacity }

    private var showsPromotion: Bool { pricing?.showsPromotion ?? false }

    /// Whether the 7-day trial is still available to this customer.
    ///
    /// Defaults to TRUE before resolution, matching every paywall that shipped before trial
    /// state existed. The cost of being wrong in that direction is one frame of an over-generous
    /// promise; the other direction withholds a trial from someone entitled to it.
    private var trialAvailable: Bool { pricing?.trial.isAvailable ?? true }

    // MARK: - Countdown
    //
    // THERE IS NO TICKER HERE ANY MORE. This screen used to own a `Timer.publish`, a
    // `countdownRemaining` `@State` and a `refreshCountdown()` that recomputed it from a
    // deadline — about thirty lines, all so a child view could be handed a `TimeInterval`.
    // `OfferCountdownBadge` now takes the deadline and runs its own `TimelineView`, which the
    // carousel paywall also needed and could not have borrowed from a `private` type in here.
    // The deadline comes from `pricing?.offer.deadline`.

    // MARK: - Pricing (identical to the shipping paywall — not what this experiment varies)

    private var pricingSection: some View {
        // BACK TO 16. The note here used to read "12/10 rather than the shipping 16/14 — two
        // plan cards is the one block that can give up height without losing anything". That was
        // true while a 60pt "Not now" row sat below them; with it gone the constraint is lifted,
        // and at 12 the two cards read as one control with a dividing line rather than as the
        // choice the screen is asking the reader to make.
        VStack(spacing: 16) {
            // The countdown sits HERE, in the fixed block, not in the scroll region. It is the
            // only thing on the screen with a deadline, and a deadline the reader can scroll
            // away from is decoration.
            //
            // A TAB, notched onto the top-leading corner of the card it is about — the slot
            // and the shape the "7 DAYS FREE" badge occupied on the shipping paywall, so this
            // costs no vertical space over it.
            //
            // KNOWN WEAKNESS, DELIBERATELY ACCEPTED. The tab does not reliably catch the eye,
            // and the reason is structural rather than stylistic: amber is this screen's only
            // accent, and the CTA 60pt below is a 40pt solid amber slab. Two elements in the
            // same hue resolve by area, so a ~22pt tab loses. Two fixes were tried and both
            // were rejected as worse than the problem — a full-width fuse to the card (too
            // heavy) and a second hue (off-palette). What is left as an actual lever is motion
            // or a second placement higher up the scroll; neither is in yet.
            VStack(alignment: .leading, spacing: 0) {
                // ONE SLOT, THREE OCCUPANTS, driven by offer state and trial state together.
                // This is the slot the shipping paywall used for its "7 DAYS FREE" badge, which
                // is why the non-promotional states cost no layout work:
                //
                //   offer active              -> the countdown
                //   expired + trial available -> "7 DAYS FREE"
                //   expired + trial used      -> nothing
                //
                // Trial state cannot promote itself over the countdown: a reader inside the
                // window is being sold a price, and two competing badges on one card is how you
                // get neither read.
                if showsPromotion, let deadline = pricing?.offer.deadline {
                    OfferCountdownBadge(deadline: deadline)
                        .padding(.leading, 24)
                } else if trialAvailable {
                    OfferTrialBadge()
                        .padding(.leading, 24)
                }

                OfferPlanCard(
                    isSelected: selectedPlan == .yearly,
                    title: "Yearly",
                    price: yearlyPriceText,
                    // NIL OUTSIDE THE WINDOW, and nil whenever there is no genuinely higher
                    // price to show — `IntroOfferService` only supplies this when the standard
                    // SKU is both loaded and more expensive than what is being charged. A
                    // strikethrough over a price equal to or below the one we are selling at is
                    // a lie that would survive a casual glance.
                    strikePrice: pricing?.strikePrice,
                    // Just the per-month figure, exactly as the shipping paywall has it. Two
                    // attempts at qualifying it here — "first year", then "locked in" — were
                    // both wrong: the first misdescribed the offer, and the second explains a
                    // deal the reader has not agreed to yet in the row where they are still
                    // choosing a plan. The subtitle converts a yearly price to a monthly one.
                    // That is all it is for.
                    priceSubtitle: "(\(perMonthText)/mo)",
                    // THE SAVING, IN THE BADGE SLOT. This said "NO DISCOUNT BADGE" and argued that
                    // "33% OFF" sat two inches from a struck price and a running clock, all three
                    // saying the same thing. That reasoning held while the figure was a round
                    // number nobody had sourced; it is now computed from the two real SKU prices
                    // under the same guard that draws the strike (`PricingContext.savingsPercent`),
                    // so it states what the strike leaves the reader to work out.
                    //
                    // THE BADGE SLOT, NOT BESIDE THE PRICE. It was tried between the price and
                    // "Yearly" and read as a third number in the price group — and outlined, to
                    // avoid a second amber fill, it was too faint to read at 9pt. Out here it gets
                    // the row's existing solid capsule, which is the one treatment on this screen
                    // already proven legible at that size.
                    badge: pricing?.savingsPercent.map { "SAVE \($0)%" },
                    onTap: { selectPlan(.yearly) }
                )
            }

            // Shared `PlanCard`, so this row and the one above are two different components
            // drawn to look alike. They will drift the moment either is restyled — if this
            // design survives, fork the monthly row too rather than reverse-engineering the
            // match a second time.
            PlanCard(
                isSelected: selectedPlan == .monthly,
                title: "Monthly",
                price: monthlyPriceText,
                priceSubtitle: nil,
                badge: nil,
                verticalPadding: 10,
                onTap: { selectPlan(.monthly) }
            )
        }
    }

    /// Only reports an actual change, so repeat taps on the already-selected card do not look
    /// like the user is deliberating.
    private func selectPlan(_ plan: Plan) {
        guard plan != selectedPlan else { return }
        selectedPlan = plan
        AmplitudeService.shared.track(.upsellPlanSelected(
            source: source.rawValue,
            plan: plan == .yearly ? "yearly" : "monthly",
            pricing: pricing
        ))
    }

    private var subscribeButton: some View {
        VStack(spacing: 8) {
            Button {
                Task { await handlePurchase() }
            } label: {
                HStack {
                    if isProcessing {
                        ProgressView().tint(.black)
                    } else {
                        // The trial LENGTH, not just "Free Trial". The screen never said seven
                        // anywhere, and "free trial" without a number is the kind of vagueness
                        // a reader discounts. On the button it costs no vertical space.
                        Text(ctaLabel)
                            .font(.system(size: 16, weight: .semibold))
                    }
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(Color.appAccent)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .disabled(isProcessing)
            .padding(.horizontal, 8)

            if let errorMessage {
                Text(errorMessage)
                    .font(.inter(size: 12))
                    .foregroundStyle(.red.opacity(0.8))
                    .multilineTextAlignment(.center)
            }
        }
    }

    /// Terms and Privacy, as the shipping paywall has them.
    ///
    /// NO RESTORE HERE. A Restore link was added when this screen was briefly a hard paywall
    /// with no way out — at that point there was nowhere else on the reader's path to put one.
    /// There is a way out again (the X in the top-left), so the path exists: decline, More ->
    /// Restore Purchases, which is where the app has always kept it and which is what satisfies
    /// Apple's expectation of a restore mechanism. A second entry point on the paywall was a
    /// third link competing with two legal ones for the same 12pt line.
    ///
    /// THE DEPENDENCY IS ON THERE BEING AN EXIT, NOT ON ITS SHAPE. If the X is ever removed,
    /// this reasoning fails with it and Restore has to come back.
    /// Switches on BOTH plan and trial state — the button and the terms line beneath it must
    /// agree, and for a while they did not: this read "Start 7 Days Free" unconditionally while
    /// the line under it correctly said "$59.99/year. Cancel anytime." for a customer whose
    /// trial was spent. The button was making a promise the App Store would have refused at the
    /// purchase sheet.
    ///
    /// Four combinations, three labels. Monthly and trial-spent-yearly both read "Subscribe
    /// Now", because for that customer the two plans now differ only in price and duration and
    /// neither offers anything a trial word would describe.
    private var ctaLabel: String {
        guard selectedPlan == .yearly else { return "Subscribe Now" }
        return trialAvailable ? "Start 7 Days Free" : "Subscribe Now"
    }

    private var footerLinks: some View {
        HStack(spacing: 0) {
            Button("Terms and Conditions") { safariURL = SubscriptionConfig.termsURL }
                .font(.inter(size: 12))
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text("|")
                .font(.inter(size: 12))
                .foregroundStyle(.white.opacity(0.5))
                .padding(.horizontal, 10)
            Button("Privacy Policy") { safariURL = SubscriptionConfig.privacyURL }
                .font(.inter(size: 12))
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func dismiss() {
        AmplitudeService.shared.track(.upsellDismissed(
            source: source.rawValue,
            feature: viewedSections.count >= BMSection.allCases.count
                ? BMSection.priceAnchor.rawValue
                : BMSection.hero.rawValue,
            secondsOnScreen: Date().timeIntervalSince(shownAt),
            paywallVariant: variant,
            maxScrollDepthPct: maxScrollDepth,
            pricing: pricing
        ))
        // Dismissed without buying — release the attribution so a later renewal is not tagged
        // with this paywall.
        purchaseService.clearActivePaywall()
        onComplete(false)
    }

    // MARK: - Purchase

    private func handlePurchase() async {
        let planName = selectedPlan == .yearly ? "yearly" : "monthly"
        // FROM THE RESOLVED CONTEXT. There is deliberately no `purchaseService.yearlyProduct`
        // accessor any more: with two yearly SKUs live, "the yearly product" is a question only
        // `IntroOfferService` can answer, and a call site that guessed would charge the wrong
        // price while compiling perfectly.
        let product = selectedPlan == .yearly ? pricing?.yearly : pricing?.monthly
        guard let product else {
            errorMessage = "Product not available. Please try again."
            AmplitudeService.shared.track(.purchaseAbandoned(
                productId: "unknown", plan: planName, reason: "product_unavailable",
                paywallVariant: variant, pricing: pricing
            ))
            return
        }
        AmplitudeService.shared.track(.purchaseStarted(
            productId: product.id,
            plan: selectedPlan == .yearly ? "yearly" : "monthly",
            // REAL ELIGIBILITY, not "is this the yearly plan". Those were the same thing only
            // while the trial was unconditional; now a yearly purchase by someone who has
            // already used their trial is a plain purchase, and reporting it as a trial start
            // would inflate the one funnel step this screen exists to move.
            isFreeTrial: selectedPlan == .yearly && trialAvailable,
            paywallVariant: variant,
            pricing: pricing
        ))

        isProcessing = true
        errorMessage = nil

        let purchaseCrumb = Breadcrumb(level: .info, category: "purchase")
        purchaseCrumb.message = "Purchase initiated: \(product.id)"
        SentrySDK.addBreadcrumb(purchaseCrumb)

        do {
            let userId = KeychainService.shared.getUserId()
            guard let transaction = try await purchaseService.purchase(product, userId: userId) else {
                // nil transaction = the user backed out of the StoreKit sheet. Not an error, but
                // it is the single largest drop between Started and Completed and was previously
                // indistinguishable from closing the app.
                isProcessing = false
                AmplitudeService.shared.track(.purchaseAbandoned(
                    productId: product.id, plan: planName, reason: "cancelled",
                    paywallVariant: variant, pricing: pricing
                ))
                return
            }
            let environment: String? = transaction.environment == .sandbox ? "Sandbox" : nil
            let response = try await EntitlementsService.shared.processTransactions(
                originalTransactionIds: [String(transaction.originalID)],
                environment: environment
            )
            EntitlementsService.shared.updateLocalEntitlements(from: response, context: modelContext)
            isProcessing = false
            let successCrumb = Breadcrumb(level: .info, category: "purchase")
            successCrumb.message = "Subscription purchased: \(product.id)"
            SentrySDK.addBreadcrumb(successCrumb)
            onComplete(true)
        } catch {
            isProcessing = false
            if !(error is CancellationError) {
                errorMessage = error.localizedDescription
                SentrySDK.capture(error: error)
                AmplitudeService.shared.track(.purchaseAbandoned(
                    productId: product.id, plan: planName, reason: "failed",
                    paywallVariant: variant, pricing: pricing
                ))
            }
        }
    }
}

// MARK: - Smart Sessions page

/// Effort colours, diverging from the app's own `ProgramEffort.color` so the squares read as
/// one object when scanned rather than as a row with a hole in it — the app's `hard` violet
/// (#5B3BE8, luminance 0.112) is nearly four times darker than its green (0.411), which is fine
/// in a list you read one row at a time and wrong on a card meant to be taken in at a glance.
/// Lifting violet to #A78BFA (0.336) puts every non-gold square in a 0.320-0.411 band, and gold
/// at 0.570 stays 1.39x above the brightest square beside it so it wins the eye.
///
/// Used in two places at two sizes: the 16pt per-set tiles on the demo session card, and the
/// 7pt abstract grid `BMGlyph` draws as the set-plans icon in the premium list. Neither expects
/// the reader to decode an individual colour — there is no legend on this screen and there is
/// no room for one. What they carry is that the work VARIES across a session, which survives
/// not knowing which shade means what. `gold` is separately this screen's accent, aliased as
/// `BMPalette.amberText`.
private enum BMShowcaseEffort {
    static let gold = Color(red: 0xF0/255, green: 0xC0/255, blue: 0x5A/255)   // #F0C05A

    static func color(_ key: String) -> Color {
        switch key {
        case "easy":     return Color(red: 0x22/255, green: 0xC5/255, blue: 0x5E/255)   // #22C55E
        case "moderate": return Color(red: 0x21/255, green: 0xB7/255, blue: 0xC9/255)   // #21B7C9
        case "hard":     return Color(red: 0xA7/255, green: 0x8B/255, blue: 0xFA/255)   // #A78BFA, lifted
        case "redline":  return Color(red: 0xFF/255, green: 0x6B/255, blue: 0x35/255)   // #FF6B35
        case "pr":       return gold
        default:         return .white.opacity(0.3)
        }
    }
}


// MARK: - first_week_v1 sections
//
// Everything below is the scroll region. All of it is static illustration: nothing is tappable,
// nothing queries SwiftData, and the demo session is hardcoded rather than generated. A paywall
// that called the session generator would be slow, would fail offline, and would show a
// different session to every reader.

/// Sections, in scroll order. Raw values are the `section` property on `Upsell Section Viewed`.
enum BMSection: String, CaseIterable {
    /// Renamed from `session_demo` with the hero. It is no longer a demo session — it is three
    /// beats of "Know ___" — and this variant has shipped no data, so there is nothing to keep
    /// continuity with.
    case hero = "hero"
    case guarantee = "guarantee"
    /// Tracked separately from the hero: the hero says what the app knows, this says what using
    /// it looks like a week in, and a reader who stops before it stopped before the second
    /// argument.
    ///
    /// ORDER HERE MATCHES THE ORDER ON SCREEN, because `allCases.enumerated()` is what times the
    /// entrance stagger — a case out of place would fade a lower section in before a higher one.
    case weekPreview = "week_preview"
    case everythingInPremium = "everything_in_premium"
    case priceAnchor = "price_anchor"
}

private extension View {
    /// Reports a section the first time at least half of it is inside the scroll viewport.
    ///
    /// `onScrollVisibilityChange` measures against the scroll view's own bounds, which here is
    /// exactly the area above the purchase block — so "visible" means what the reader can
    /// actually see, not what is merely laid out.
    func bmTrack(_ section: BMSection, seen: @escaping (BMSection) -> Void) -> some View {
        onScrollVisibilityChange(threshold: 0.5) { visible in
            if visible { seen(section) }
        }
    }
}

/// Palette. Values the spec sampled from the mock; where a real token exists it wins — the
/// gold is `BMShowcaseEffort.gold`, the amber fill is `Color.appAccent`.
private enum BMPalette {
    static let bg = Color(white: 0x0A/255.0)              // #0A0A0A
    // `card` is the GUARANTEE card only. The session demo card gets its own, lighter surface
    // so it reads as a card sitting ON the page rather than a hole cut into it — it is the one
    // element here meant to look like a screenshot of the product.
    static let card = Color(white: 0x16/255.0)            // #161616, guarantee card
    static let cardBorder = Color(white: 0x2A/255.0)      // #2A2A2A, guarantee card
    static let demoCard = Color(white: 0x1C/255.0)        // #1C1C1C, session demo card
    static let demoCardBorder = Color(white: 0x3A/255.0)  // #3A3A3A, demo card + strip hairline
    static let strip = Color(white: 0x12/255.0)           // #121212
    static let chip = Color(white: 0x2A/255.0)            // #2A2A2A
    static let hairline = Color(white: 0x22/255.0)        // #222222
    static let rail = Color(white: 0x33/255.0)            // #333333
    static let textSecondary = Color(white: 0xD2/255.0)   // #D2D2D2
    static let textTyped = Color(white: 0xE4/255.0)       // #E4E4E4
    static let textMuted = Color(white: 0x8B/255.0)       // #8B8B8B
    static let onAmber = Color(white: 0x14/255.0)         // #141414
    static let amberText = BMShowcaseEffort.gold          // #F0C05A
    static let amberFill = Color.appAccent                // #FFC850
    static let guaranteeBorder = Color(red: 0x57/255, green: 0x49/255, blue: 0x2A/255)
}

/// Every string on this screen, in one place. Copy changes between releases without layout
/// changes, and hunting them across six view structs is how a stale line survives a rewrite.
private enum BMCopy {
    // Four words, the whole proposition. Two alternatives were tried and dropped:
    // "STOP PLANNING. / START LIFTING." (asserts planning is a burden the reader carries — a
    // claim about them rather than about the app) and "SHOW UP. / YOUR SESSION'S READY."
    // (present tense, stronger, but untrue at the moment this screen is shown: session
    // generation needs established baselines, so a reader straight out of onboarding has no
    // session waiting). "WE'LL PICK." is a promise about what the app does, which stays true
    // whenever they start.
    static let headline1 = "SHOW UP."
    // "NO GUESSWORK." rather than the shipping screen's "WE'LL PICK." Same promise from the
    // reader's side instead of the app's: what they stop doing, not what we start doing. It also
    // sets up the hero directly — the figure below is the guesswork being removed.
    static let headline2 = "NO GUESSWORK."

    // The former subhead was "The app plans every session around you" — true, and read as a
    // caption. Broken into three nouns it reads as a claim, and it names the three decisions
    // the user is handing over, which is more concrete than "plans".
    // TWO CLAIMS, NOT THREE NOUNS. The shipping screen lists the three decisions handed over
    // (THE LIFTS / THE WEIGHTS / THE EFFORT) and then needs a tail line to say who does the
    // handing. These two say the same thing in one row and need no tail: the first is what is
    // new and is about to be demonstrated, the second is the old promise kept.
    static let triplet = ["EVERY MUSCLE MAPPED", "EVERY SESSION BUILT"]

    // SPLIT SO THE FEATURE NAME CAN BE ACCENTED. "Smart Session" is the product's own name for
    // the thing — `SubscriptionConfig.smartSessionsTitle`, the first row of the premium list
    // and the carousel's first page — and this is the only place on the screen it appears.
    //
    // TITLE CASE, NOT SENTENCE CASE, inside running prose: it is a proper noun here, and
    // lowercasing it would read as a description of a session that happens to be clever rather
    // than as the name of a feature they are being sold. The amber does the same job from the
    // other direction.


    // MARK: Session showcase

    // Replaces "YOUR FIRST WEEK" / "FREE".
    // NO EYEBROW ABOVE THIS. One was tried and removed: the section already sits under a
    // headline and a triplet, and a fourth line of type before the card pushed the one thing
    // worth seeing further down. The feature gets named in the triplet instead.
    // THREE TITLES, ONE SHAPE. "Know ___" is the headline's "NO GUESSWORK" said three times in
    // the concrete: each beat names one thing the reader currently has to guess at and then shows
    // the app answering it. The parallel construction is what makes three beats read as one
    // argument rather than as three features.
    //
    // SPLIT SO THE OBJECT CAN BE ACCENTED — "Know" stays white, the thing known takes the beat's
    // own colour. Same Text-concatenation construction the guarantee card uses for "3 months
    // free."
    // No trailing space: the title is two stacked labels now, not one concatenated line, so the
    // word stands alone on its own row.
    static let beatTitleLead = "KNOW"
    static let beatDue = "WHAT\u{2019}S DUE"
    static let beatGaps = "YOUR GAPS"
    /// Pill under the figure. "COVERED" states what the lighting means in general; the
    /// personalised panel is showing THIS reader's map, so it says whose.
    static let figureLabelPersonal = "YOUR COVERAGE"
    /// Sits between the headline and the two viewports, naming what they are.
    static let gapsToday = "YOUR GAPS TODAY"
    /// The same slot on the illustrative panel, where "your" would be a false claim — see the note
    /// on `BMBeat.gaps`.
    static let commonGaps = "COMMON GAPS"
    static let beatPush = "WHEN TO PUSH"
    // MARK: Week-one preview

    static let weekTitle = "AFTER YOUR FIRST WEEK"

    // MARK: Smart Sessions — the section that replaced the week preview

    /// SMART SESSIONS IS THE PRODUCT, and this section is where the paywall says so. What preceded
    /// it described the body map a second time — the hero had already shown that — so the screen
    /// spent two of its four sections on one feature and never named the thing that writes the
    /// workouts.
    static let sessionTitle = "YOUR NEXT SESSION, WRITTEN FOR YOU"
    /// Says what decides it. "Built for you" was the old line and it is a claim with no mechanism;
    /// this names the input, which is the map directly above it.
    ///
    /// SPLIT IN THREE SO THE FEATURE'S NAME CAN BE AMBER. "Smart Session" is the product and it is
    /// capitalised as one everywhere else in the app; in a grey sentence it read as two ordinary
    /// adjectives. The pieces are separate constants rather than one string with markup, because a
    /// `Text` + `Text` concatenation is how every other mixed-colour line on this screen is built.
    static let sessionLeadPrefix = "Every "
    static let sessionLeadFeature = "Smart Session"
    /// THE CLAUSE AFTER THE DASH IS THE SPECIFIC HALF. "What you have trained and what is due"
    /// says what the decision is made FROM; "which lifts, how many sets, and how hard" says what
    /// gets decided. Dropped once while re-cutting this line for the amber, and it was the half
    /// that makes the sentence a description of a feature rather than a slogan.
    static let sessionLeadSuffix = " is chosen from what you have trained and what is due — "
        + "which lifts, how many sets, and how hard."
    /// Marks the card as an illustration, exactly as the week preview's tag did. The hero's bodies
    /// are derived from real muscle data; this plan is invented, and saying so is what keeps the
    /// hero's honesty worth something.
    static let sessionPreviewTag = "EXAMPLE"
    /// Tightened from "Log a set and the map updates, so you always know what's worked and
    /// what's due." Two clauses doing one job, with the subject ("the map") named twice between
    /// the title above and the figure beside it. The short version keeps both ideas — it is
    /// automatic, and it stays current — and loses the restatement.
    static let weekLead = "Every set you log redraws it, so what\u{2019}s worked and what\u{2019}s "
        + "due is always current."
    /// Says out loud that the figure beside it is an illustration. The hero's bodies are derived
    /// from real muscle data; this one is invented, because a reader here has no history. Marking
    /// the difference is what keeps the hero's honesty worth something.
    static let weekPreviewTag = "PREVIEW"

    // MARK: Guarantee — unchanged from the shipping paywall

    // "Show-Up" is hyphenated with both caps, and is repeated verbatim under the CTA. The two
    // spellings must match the card below, which is now the only place either appears.
    static let guaranteeTitle = "THE SHOW-UP GUARANTEE"
    static let guaranteeBody1 = "Log 3 sessions a week for 8 weeks."
    // "No lift moves up" rather than "no new best". Same condition — e1RM is a running max, so
    // a lift moving up IS a new best — but it says what the user would actually observe.
    //
    // SPLIT IN TWO so the remedy can be accented inside the sentence. The condition is what
    // the reader has to accept; the remedy is what they get, and it was previously rendering
    // in the same grey as everything else in the block.
    static let guaranteeBody2Lead = "No lift moves up? We add "
    static let guaranteeBody2Remedy = "3 months free."
    /// Restates the guarantee at the moment of commitment, where the card itself is three
    /// sections up and out of sight.
    ///
    /// Cut once, against the bar "say the guarantee in five words or drop the line" — the terms
    /// are two conditions and a remedy, and no five-word compression keeps all three. That was
    /// the wrong test. This line is not a compression of the guarantee, it is a POINTER to one:
    /// a reader at the CTA does not need the terms restated, they need to remember that terms
    /// exist. "Show-Up" is hyphenated with both caps and must match `guaranteeTitle`.
    static let guaranteeLine = "Backed by the Show-Up Guarantee"

    static let premiumTitle = "EVERYTHING IN PREMIUM"

    static let anchor1 = "A FULL YEAR FOR LESS THAN"
    static let anchor2 = "ONE SESSION WITH A COACH."
    static func anchorSub(_ year: String, _ month: String) -> String {
        "\(year) a year. That\u{2019}s \(month) a month."
    }
}

/// The introductory offer, in one place.
///
/// EVERY NUMBER HERE IS ILLUSTRATIVE. There is no StoreKit product for an introductory tier, so
/// nothing in this enum is reachable from `PurchaseService` and the CTA still charges the
/// ordinary yearly/monthly price. Treat these as the spec for a product that does not exist
/// yet, not as a description of one that does.

/// Two crossed strokes. Size and weight are set by the caller, which is the whole point of not
/// using the SF Symbol.
private struct BMCloseGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        return path
    }
}

/// The scroll hint's chevron.
///
/// DRAWN, LIKE `BMCloseGlyph` ABOVE, AND FOR THE SAME REASON. `chevron.down`'s stroke weight is
/// derived from its point size, so making it bigger makes it heavier — and the angle is fixed at
/// roughly 1.6:1, which at this size reads as a small sharp arrowhead rather than an invitation.
/// A stroked path lets width, height and thickness move independently: this one is 26 x 10, a
/// 2.6:1 box, which opens the two arms to about 105 degrees against roughly 76 for the symbol.
///
/// WIDE IS THE POINT. A narrow chevron is a direction; a wide shallow one is a gesture — it reads
/// as "keep going down the page" rather than as a cursor key. Changing `scrollHintWidth` alone
/// opens or closes the angle, because the arms are defined off the rect's own corners.
private struct BMChevronGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

// MARK: Section A — header

private struct BMHeader: View {
    var body: some View {
        // NO EYEBROW. The shipping paywall opens with "LIFT THE BULL PREMIUM"; an earlier cut
        // of this one opened with "INTRODUCTORY OFFER". Both spend the first line the reader
        // sees on something other than the product — one on a brand they just onboarded into,
        // the other on a deal the countdown above the plan cards already names. The headline
        // gets the top of the screen.
        VStack(spacing: 0) {
            // Same face and negative leading as the shipping paywall's headline — Bebas carries
            // far more line height than it needs.
            VStack(spacing: -6) {
                Text(BMCopy.headline1).foregroundStyle(.white)
                Text(BMCopy.headline2).foregroundStyle(BMPalette.amberText)
            }
            .font(.bebasNeue(size: 44))
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            BMTriplet()
                .padding(.top, 12)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        // Spoken, not read: the dot separator between the two claims has no voice, so it is
        // replaced with a pause rather than announced.
        .accessibilityLabel("Show up. No guesswork. "
                            + "Every muscle mapped, every session built.")
    }
}

/// The old subhead, restated as three nouns on a rule.
///
/// WHY NOT JUST A SENTENCE. "The app plans every session around you" is one grey line under a
/// headline, and it reads as the caption explaining the headline rather than as a second claim.
/// Split into the three decisions being handed over, with the dots carrying the rhythm, it
/// occupies the same two lines of height but asserts something specific: not "plans", but these
/// three things, which are exactly what a lifter would otherwise have to decide themselves.
private struct BMTriplet: View {
    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 7) {
                ForEach(Array(BMCopy.triplet.enumerated()), id: \.offset) { index, word in
                    if index > 0 {
                        Circle()
                            .fill(BMPalette.amberText.opacity(0.65))
                            .frame(width: 2.5, height: 2.5)
                    }
                    Text(word)
                        .font(.inter(size: 11))
                        .tracking(1.6)
                        .foregroundStyle(.white)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)

        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Section B — the hero

/// Exact colours from the layout spec.
///
/// HELD SEPARATELY FROM `BMPalette` rather than folded into it. Several are near-misses for
/// values already there — the spec's gold is #E9C46A against the palette's #F0C05A, its chip
/// border #333333 against #3A3A3A — and quietly snapping them to the nearest existing constant
/// is how a measured layout stops matching the thing it was measured from.
private enum BMSpec {
    static let gold = Color(red: 0xE9/255, green: 0xC4/255, blue: 0x6A/255)
    static let green = Color(red: 0x5C/255, green: 0xC0/255, blue: 0x68/255)
    static let worked = Color(red: 0xE2/255, green: 0x58/255, blue: 0x3A/255)
    static let inactive = Color(white: 0x5A/255)
    static let keyLabel = Color(white: 0xB4/255)
    static let chipFill = Color(white: 0x1C/255)
    static let chipBorder = Color(white: 0x33/255)
    static let muscleLabel = Color(white: 0xC4/255)
    static let sessionLine = Color(white: 0xE6/255)
    static let track = Color(white: 0x3A/255)
    /// sRGB -> linear, mirroring `MuscleActivation.linearLight` (private there).
    ///
    /// Hand-authored brightness is only writable PERCEPTUALLY — 0.45 means "looks about half
    /// lit". The package blends in linear light, so handing it the perceptual number directly
    /// renders roughly double.
    static func linear(_ perceptual: Double) -> Float {
        let c = min(max(perceptual, 0), 1)
        return Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4))
    }

    /// The session card's four set tiles, left to right.
    static let effort = [
        Color(red: 0x5C/255, green: 0xC0/255, blue: 0x68/255),
        Color(red: 0x58/255, green: 0xB4/255, blue: 0xC4/255),
        Color(red: 0xA0/255, green: 0x8C/255, blue: 0xF0/255),
        Color(red: 0xE8/255, green: 0xC0/255, blue: 0x68/255),
    ]
}

/// Three states of "Know ___", each a thing the reader currently guesses at.
///
/// SIDEWAYS, STEP AND HOLD. The panel is still for four seconds, then slides out left while the
/// next slides in. Horizontal because these are three alternatives, not a list — a vertical
/// column implied an order and a length, and showed half of the next state at all times, which
/// is what made the earlier crawl so hard to read.
///
/// NOTHING ELSE MOVES DURING THE HOLD. The only motion in the right column is the segment filling
/// at the top, and that is motion the reader is not asked to parse.
///
/// THE LOOP NEEDS ONE DUPLICATE. The row is gaps/due/push/gaps and resets when the fourth is in
/// the slot; because exactly one panel is visible at a time, nothing beside it has to match, so
/// unlike the vertical version this needs a single copy rather than two.
private struct BMHeroShowcase: View {
    /// The three panels. Passed in rather than read off `BMBeat.all`, because panel 1 may be
    /// built from the reader's own lifts — see `BMBeat.all(customisedFor:)`.
    let beats: [BMBeat]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// COLOURED FROM THE VERY FIRST FRAME, initialised here rather than in `onAppear`. Filled on
    /// appear, the package baked one pass of a bare grey body and the colour landed on top of it,
    /// which read as the figure being assembled in front of you.
    @State private var weights: [String: Float]
    @State private var tint: UIColor
    /// Which panel is in the slot. Also drives the row's horizontal offset, so no separate
    /// offset state is needed — the slide is this value animating.
    @State private var index: Int = 0
    init(beats: [BMBeat]) {
        self.beats = beats
        // Seeded from the first panel so the figure is correct on frame one — see above.
        _weights = State(initialValue: beats[0].weights)
        _tint = State(initialValue: UIColor(beats[0].figureTint))
        _fills = State(initialValue: Array(repeating: 0, count: beats.count))
    }

    /// Fill of EACH segment, held independently.
    ///
    /// ONE VALUE PER SEGMENT, NOT ONE SHARED VALUE. This was a single `fill` that
    /// `progress(for:)` interpreted against `index` — past segments got 1, future ones 0, the
    /// active one got `fill`. That meant a segment's width could change because `index` moved
    /// rather than because its own fill moved, and since width is animatable and the index change
    /// is animated, the completed segment raced 0 -> 1 across the slide every time.
    ///
    /// Per-slot values have no such cross-talk: a segment's width changes only when its own entry
    /// changes, and `index` moving is invisible to the bar.
    @State private var fills: [CGFloat]
    /// Holds the figure back for one beat so the mesh decode is never on screen.
    @State private var ready = false
    @State private var loop: Task<Void, Never>?

    /// 5.0, up 25%. This is the segment's fill time, so it is also how long a panel is the
    /// subject — the two are the same number by construction.
    /// 5.5, up from 5.0 — each panel holds 10% longer. The segment bar fills over exactly this,
    /// so the two cannot drift.
    private static let hold: Double = 5.5
    /// 0.70 — 0.45 originally, then +25% twice. A panel crossing the full width of the column is
    /// a long way to travel, and at under half a second the eye registered a cut rather than a
    /// move.
    private static let slide: Double = 0.70
    private static let steps = 20

    // 32 + 3 + 28 + 215 = 278, just under the bull's 300, which now sets the hero's height — the panel now
    // runs a little past it, where it used to stop at 229 and leave the bottom third of the
    // column empty beside a full-height body. The slack inside a panel sits between its elements
    // rather than all at the end.
    /// 215, down from 250. The tallest panel's content is 196 (title + two chips), so 250 left
    /// 54pt of empty Spacer under every state — invisible on its own, but it stacked with the
    /// figure's fade to push everything below the hero a long way down.
    private static let contentHeight: CGFloat = 215
    private static let panelTop: CGFloat = 32
    private static let segmentHeight: CGFloat = 3
    /// 7, up from 4. At 4 the segments read as one divided bar rather than three separate ones.
    private static let segmentSpacing: CGFloat = 7
    /// 28, up from 16. The bar sat close enough to "KNOW ___" to read as part of the heading;
    /// the extra air separates it and lifts it on the page, which is the same change twice over.
    private static let segmentGap: CGFloat = 28
    /// Clear air between one panel and the next, seen only while they are sliding past.
    private static let panelSpacing: CGFloat = 28

    private static let figureWidth: CGFloat = 174
    private static let leadingBleed: CGFloat = 19
    private static let columnGap: CGFloat = 9
    private static let figureRenderWidth: CGFloat = 190
    private static let figureRenderHeight: CGFloat = 350
    private static let figureHeight: CGFloat = 300
    private static let figureFadeHeight: CGFloat = 96
    /// How far the label pill's bottom edge sits above the figure's base.
    ///
    /// NAMED BECAUSE TWO THINGS NOW DEPEND ON IT. `BMGuaranteeCard`'s clearance is already derived
    /// from this value by hand in a comment downstream ("label bottom 284"), and the scroll hint
    /// below is derived from it in code. A literal 16 in one place and 284 in a comment somewhere
    /// else is how the chevron ends up on top of the pill the next time the pill moves.
    private static let figureLabelInset: CGFloat = 16

    /// gaps, due, push, and gaps again to close the loop.
    private var panels: [BMBeat] { beats + [beats[0]] }
    private var loopPoint: Int { beats.count }

    private var current: BMBeat { panels[min(index, panels.count - 1)] }

    var body: some View {
        HStack(alignment: .top, spacing: Self.columnGap) {
            figure
            VStack(alignment: .leading, spacing: Self.segmentGap) {
                segments
                panelRow
            }
            .padding(.top, Self.panelTop)
        }
        .padding(.leading, -Self.leadingBleed)
        .onAppear(perform: start)
        .onDisappear {
            loop?.cancel()
            loop = nil
        }
    }

    // MARK: Figure

    private var figure: some View {
        BullMuscleMapView(
            highlight: .weights(weights),
            softness: 0.45,
            // STARTS AN EIGHTH OF A TURN RIGHT AND ROTATES INTO FRONT-ON.
            //
            // A figure already square to the reader when the screen appears has nowhere to
            // arrive; it just happens to be turning. Starting off-axis means the first thing it
            // does is settle.
            //
            // 45 rather than 90: a quarter turn took 5.5s to come round, which is the entire
            // first panel — the bull was still in profile for most of the time the reader was
            // forming an impression of it, and a body seen edge-on reads as narrow rather than
            // as turning. Half that puts it front-on at about 2.75s, early enough to be the
            // thing they settle on and late enough to have visibly moved.
            //
            // THE SIGN AND THE DIRECTION HAVE TO AGREE. +90 faces the figure to the viewer's
            // right; `spinReversed` turns it clockwise seen from above, which walks that yaw back
            // down to zero. Flip one without the other and it starts facing right and immediately
            // turns further away, taking three quarters of a revolution to come round.
            //
            // CONSTANT, NOT STATE. The package cancels the spin when `angle` CHANGES — it reads a
            // change as the user grabbing the figure. The first apply is exempt (it checks
            // `lastAngle == nil`) and the angle branch deliberately runs before the auto-rotate
            // block, so a literal here is placement and nothing more. Driving this from `@State`
            // would stop the spin the first time it moved.
            angle: 45,
            lockTilt: true,
            shade: 0.60,
            background: UIColor(BMPalette.bg),
            tint: tint,
            // AFTER `tint`, because the initialiser's order is positional even with labels. Only
            // the personalised first panel supplies any — the gaps, lit teal on an amber body.
            regionTints: current.regionTints,
            autoRotate: !reduceMotion,
            // Flipped again, to compare. This screen only — the Body tab, onboarding and the
            // studio all keep the package default.
            spinReversed: true,
            // REVEALS THE FIGURE THE INSTANT IT IS REAL, instead of guessing — see `ready`.
            onFirstDraw: { ready = true }
        )
        .frame(width: Self.figureRenderWidth, height: Self.figureRenderHeight)
        .frame(width: Self.figureWidth, height: Self.figureHeight, alignment: .top)
        .clipped()
        .overlay(alignment: .bottom) {
            LinearGradient(
                colors: [BMPalette.bg.opacity(0), BMPalette.bg],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: Self.figureFadeHeight)
            .allowsHitTesting(false)
        }
        // ON TOP OF THE FADE. By this height the gradient is nearly solid, so the pill sits on
        // near-flat ground while the legs dissolve behind it.
        .overlay(alignment: .bottom) {
            figureLabel.padding(.bottom, Self.figureLabelInset)
        }
        // HIDDEN UNTIL GEOMETRY ACTUALLY ARRIVES, which is now a fact rather than an estimate.
        //
        // The package draws nothing meaningful until it has decoded 14.6MB of buffers, so this
        // gate has to exist. It used to be a flat 140ms sleep followed by a 0.35s fade — a guess
        // at the decode, padded to be safe, and paid in full on every presentation even when the
        // mesh had been resident for minutes.
        //
        // `onFirstDraw` reports the real moment. With `BullAsset.prewarm()` having run at launch
        // the cache is already warm by the time a paywall is reached, so this resolves on the
        // first or second frame and there is no delay to see. On a cold cache it waits exactly as
        // long as it must, which is what the old constant could only approximate.
        .opacity(ready ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// One word for what the body is showing.
    ///
    /// NO "YOUR". It said "Your training" to someone who has not trained and "Your progress"
    /// showing Advanced to a novice — sample data labelled as the reader's own. The bare noun
    /// names the view without claiming it is theirs.
    private var figureLabel: some View {
        Text(current.figureLabel)
            .font(.system(size: 9.5, weight: .bold))
            .tracking(1.2)
            .foregroundStyle(current.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(BMPalette.bg.opacity(0.55)))
            .overlay(Capsule().strokeBorder(current.accent.opacity(0.42), lineWidth: 1))
            .id(index)
            // OUT THEN IN, NEVER BOTH. A plain `.opacity` transition cross-fades, so for a moment
            // two words sit stacked on the same pill at partial opacity — worse here than it
            // sounds, because the labels are short, bold and centred, so they overlap almost
            // exactly and the result is unreadable rather than merely soft.
            //
            // The insertion is delayed by the removal's own duration, which is what sequences
            // them. Both fit inside the slide, so the new label has settled before the panel
            // beside it finishes arriving.
            .transition(.asymmetric(
                insertion: .opacity.animation(.easeIn(duration: 0.22).delay(0.22)),
                removal: .opacity.animation(.easeOut(duration: 0.22))
            ))
    }

    // MARK: Segmented progress

    /// One segment per state, filling left to right.
    ///
    /// It carries which state is active, how far through it you are, how many there are and which
    /// you have already seen, in a strip 3pt tall. It replaced a vertical coloured rail that said
    /// only the first of those.
    private var segments: some View {
        HStack(spacing: Self.segmentSpacing) {
            ForEach(beats.indices, id: \.self) { slot in
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(BMSpec.chipBorder)
                        Capsule()
                            // AMBER FOR ALL THREE, not each state's own colour. Per-state tints
                            // made the bar a second legend — a strip that changed meaning as it
                            // filled, competing with the figure and the title that already carry
                            // the state's colour. One colour makes it read as what it is: a
                            // position indicator, not a reading.
                            .fill(BMSpec.gold)
                            .frame(width: geo.size.width * progress(for: slot))
                    }
                }
                .frame(height: Self.segmentHeight)
            }
        }
        .accessibilityHidden(true)
    }

    private func progress(for slot: Int) -> CGFloat { fills[slot] }

    // MARK: The sliding row

    private var panelRow: some View {
        // GEOMETRY READER FOR THE WIDTH, because each panel has to be exactly the column's width
        // for the offset to land one panel per step — and that width is whatever the figure
        // leaves, not a constant.
        GeometryReader { geo in
            // GUTTER BETWEEN PANELS, and the offset has to carry it or the row lands short by
            // one gutter per step. Invisible while a panel is held — it is off screen — and the
            // only time it matters is mid-slide, where without it the outgoing panel's text ran
            // straight into the incoming panel's title with nothing between them.
            HStack(spacing: Self.panelSpacing) {
                ForEach(panels.indices, id: \.self) { slot in
                    BMBeatSection(beat: panels[slot])
                        .frame(width: geo.size.width, alignment: .leading)
                }
            }
            .offset(x: -CGFloat(index) * (geo.size.width + Self.panelSpacing))
        }
        .frame(height: Self.contentHeight)
        .clipped()
        // NOTHING TO GRAB. The outer paywall scroll owns every gesture here.
        .allowsHitTesting(false)
    }

    // MARK: The loop

    private func start() {
        guard loop == nil else { return }

        guard !reduceMotion else {
            ready = true
            fills[0] = 1
            return
        }

        loop = Task { @MainActor in
            // NO SLEEP BEFORE THE PANELS EITHER. The 140ms here was the figure's reveal delay,
            // and the step sequence inherited it — so the first panel's hold did not begin until
            // the wait for the figure was over. `ready` is now set by `onFirstDraw`, which is
            // independent of this loop, so the panels can start immediately.
            while !Task.isCancelled {
                // The fill IS the hold, so the bar can never describe a state other than the one
                // on screen. Each segment fills once, left to right, and then stays put.
                let slot = index % beats.count
                withAnimation(.linear(duration: Self.hold)) { fills[slot] = 1 }
                try? await Task.sleep(for: .seconds(Self.hold))
                guard !Task.isCancelled else { return }

                let next = index + 1
                let arriving = panels[next]

                // ALL THREE BACK TO GREY AT ONCE, AND NOT ANIMATED. Once the third has filled
                // there is nothing left to show, so the bar empties rather than draining or
                // rewinding — set outside `withAnimation` so it snaps.
                if next == loopPoint {
                    fills = Array(repeating: 0, count: beats.count)
                }

                withAnimation(.easeInOut(duration: Self.slide)) { index = next }
                await walk(
                    from: weights, to: arriving.weights,
                    fromTint: tint, toTint: UIColor(arriving.figureTint),
                    seconds: Self.slide
                )
                guard !Task.isCancelled else { return }

                // Landed on the duplicate: snap back with no animation. Invisible, because only
                // one panel is ever in the slot and the two are the same panel.
                if next == loopPoint { index = 0 }
            }
        }
    }

    /// Steps the figure's weights and tint together.
    ///
    /// HAND-STEPPED, NOT `withAnimation`. `BullMuscleMapView` is a `UIViewRepresentable`: SwiftUI
    /// calls `updateUIView` once with the final value and does not interpolate into it, and the
    /// package bakes brightness into vertex colours and swaps geometry whole with no
    /// `SCNTransaction`. Both are walked in one loop so a muscle can never be lit at one state's
    /// level in another state's colour — which is what happened while the tint was animated
    /// declaratively and the weights were not.
    private func walk(
        from: [String: Float], to: [String: Float],
        fromTint: UIColor, toTint: UIColor,
        seconds: Double
    ) async {
        let nanos = UInt64(seconds / Double(Self.steps) * 1_000_000_000)
        for tick in 1...Self.steps {
            guard !Task.isCancelled else { return }
            let t = Float(tick) / Float(Self.steps)
            var out: [String: Float] = [:]
            for region in Set(from.keys).union(to.keys) {
                let a = from[region] ?? 0
                let v = a + ((to[region] ?? 0) - a) * t
                if v > 0.004 { out[region] = v }
            }
            weights = out
            tint = Self.blend(fromTint, toTint, CGFloat(t))
            try? await Task.sleep(for: .nanoseconds(nanos))
        }
        weights = to
        tint = toTint
    }

    /// Component-wise RGBA interpolation. Every colour here is a plain sRGB literal, so `getRed`
    /// resolves without a trait environment.
    private static func blend(_ a: UIColor, _ b: UIColor, _ t: CGFloat) -> UIColor {
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        return UIColor(red: ar + (br - ar) * t, green: ag + (bg - ag) * t,
                       blue: ab + (bb - ab) * t, alpha: aa + (ba - aa) * t)
    }
}

/// One panel: title, lifts, and — for the Smart Sessions state only — a tag above the card.
private struct BMBeatSection: View {
    let beat: BMBeat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            title

            // NAMES THE CARD BELOW IT, so it sits between the title and that card. The two states
            // that used to carry a swatch legend underneath no longer need one: their bodies show
            // lit-versus-unlit, which needs no key.
            if let tag = beat.tag {
                // AMBER, NOT THE STATE'S ACCENT. Everything else in a panel takes the state's
                // colour, and this is the deliberate exception: "Smart Sessions" is a product
                // name, the same one used in the premium list below, so it reads as the feature
                // being named rather than as part of the green state it happens to sit in.
                Text(tag)
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(BMSpec.gold)
                    .padding(.top, 10)
            }

            content.padding(.top, 14)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// TWO SINGLE-LINE LABELS, NOT ONE WRAPPED STRING. A wrapped string breaks wherever it fits,
    /// so "WHEN TO PUSH" would fold after "WHEN" on a narrow device and the two lines would stop
    /// being "KNOW" and the phrase. Fixed 31pt rows hold the pair at 62 whichever phrase is in it.
    private var title: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(BMCopy.beatTitleLead)
                .foregroundStyle(.white)
                .frame(height: 31, alignment: .leading)
            Text(beat.phrase)
                .foregroundStyle(beat.accent)
                .frame(height: 31, alignment: .leading)
        }
        .font(.bebasNeue(size: 30))
        .tracking(0.3)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Know \(beat.phrase.lowercased())")
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var content: some View {
        switch beat.content {
        case .gaps(let gaps, let heading):
            // NAMES, NOT PICTURES. This was two cropped viewports onto the figure; they were
            // accurate and they asked the reader to study them. The body beside this panel is
            // already showing WHERE — lit magenta — so all this has to do is say WHICH, in the
            // same colour, so the two connect without a legend.
            // 14, NOT 9. The label names the list below it, and at 9 the two were close enough
            // to read as one wrapped line of text rather than as a heading over a block.
            VStack(alignment: .leading, spacing: 14) {
                Text(heading)
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(BMSpec.gold)

                // DOT AND NAME BOTH IN THE GAP COLOUR.
                //
                // This was tried with white names and only the dot coloured, on the reasoning
                // that three same-hue rows read as a block. That was true of the magenta it was
                // then — at full brightness it was the loudest thing on the panel. The teal is
                // quiet enough for the whole line to carry it, and the tie between a word here
                // and a lit muscle on the body is stronger when the word itself is the colour.
                // IN ITS OWN PANEL, so three coloured lines read as one list rather than as
                // three loose labels drifting under a heading. There is nothing else on this
                // screen to bound them — the figure beside them has no edge of its own, and the
                // rows' only shared property was their hue.
                //
                // DELIBERATELY ALMOST NOTHING: a 4% fill and a hairline. The rows are already
                // teal on near-black and the panel only has to say "these belong together"; a
                // visible card would make the gaps look like a feature being sold rather than a
                // reading of the reader's own body, which is the one thing this panel is for.
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(gaps) { gap in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(MuscleGap.gapTint)
                                .frame(width: 7, height: 7)

                            Text(gap.shortName)
                                .font(.interSemiBold(size: 15))
                                .foregroundStyle(MuscleGap.gapTint)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.white.opacity(0.04))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(MuscleGap.gapTint.opacity(0.22), lineWidth: 1)
                        )
                )
            }
        case .chips(let chips):
            VStack(spacing: 12) {
                ForEach(chips.indices, id: \.self) { BMLiftChip(chip: chips[$0]) }
            }
        case .session:
            BMSessionCard()
        }
    }
}

// MARK: Beat data

private struct BMChip {
    let exercise: UUID
    /// Shown instead of the catalogue name where a shorter one reads better — "Calf Raises" for
    /// "Standing Calf Raises". The ID still drives the ICON, so a re-iconed lift cannot leave
    /// this showing the fallback bull.
    let name: String
    /// The chip's second line.
    ///
    /// RECENCY, NOT ANATOMY. This said which muscles the lift works — "Legs", "Legs, back" — which
    /// the figure beside it is already showing in colour, so the chip spent its one spare line
    /// repeating the picture. The panel's claim is that the app knows what is DUE, and the only
    /// evidence for that is when each lift was last done. So the line carries the date and the
    /// verdict it produces.
    ///
    /// THE DATE ALONE, NO VERDICT. This briefly read "6 days ago · due soon", which put the app's
    /// conclusion on the chip — and the conclusion is the thing the panel is demonstrating, not
    /// something to assert twice. Six and eight days are long enough that a reader draws "due" for
    /// themselves, which is a more convincing way to be told it.
    let detail: String
}

private enum BMContent {
    case chips([BMChip])
    case session
    /// Uncovered muscles, named. The heading travels with them because the two presentations of
    /// this panel cannot share one: post-onboarding it is the reader's real selection and says so,
    /// and every time after it is an illustration that must not.
    case gaps([MuscleGap], heading: String)
}

/// One state of the hero.
private struct BMBeat {
    /// Second line of the title. "KNOW" is fixed above it.
    let phrase: String
    /// The state's ONE colour: title phrase, progress segment, chips, figure, and the pill at the
    /// figure's feet. Amber, red, green — in panel order.
    let accent: Color
    /// What the body shows. ONE LAYER PER STATE: lit means the thing the state is about, unlit
    /// means its absence. A second highlight layer was tried and removed — see `gaps`.
    let weights: [String: Float]
    let figureTint: Color
    /// Regions painted in their own colour rather than the state's tint. Empty for every panel
    /// but the personalised first one, where the gaps are lit teal on an amber body.
    var regionTints: [String: UIColor] = [:]
    /// One word under the figure naming the view.
    let figureLabel: String
    /// Only the Smart Sessions state carries one.
    let tag: String?
    let content: BMContent

    static let all: [BMBeat] = [gaps, due, push]

    /// The three panels, with panel 1 built from the reader's actual lifts when we can.
    ///
    /// ONLY STRAIGHT AFTER ONBOARDING, and the restriction is the point. The customised panel
    /// claims "these are your gaps", which is only safe while the account is known to hold the
    /// five fundamentals plus zero to five of the lifts onboarding offered — 32 states, between
    /// them leaving exactly four regions uncovered. Someone with forty exercises may have no
    /// gaps at all, and a programmatically generated panel would then have nothing to say.
    ///
    /// Everywhere else keeps `gaps`, which is illustrative and always makes its point.
    static func all(customisedFor selected: [UUID]?) -> [BMBeat] {
        guard let selected, let custom = personalGaps(for: selected) else { return all }
        return [custom, due, push]
    }

    /// Panel 1 against a real selection, or nil if that selection does not produce a clean story.
    private static func personalGaps(for selected: [UUID]) -> BMBeat? {
        let coverage = MuscleActivation.coverageWeights(exerciseIds: selected)

        // RANKED BY EDITORIAL PRIORITY, NOT BY HOW EMPTY THEY ARE. `MuscleGap`'s declaration
        // order puts the consequences of the reader's own choices first — no Sit Ups, so abs —
        // and the permanent gaps after. Sorting by coverage instead would lead with whichever
        // region happens to measure lowest, which is nearly always the forearms and says nothing
        // about them.
        let shown: [MuscleGap] = MuscleGap.ranked(coverage: coverage, limit: 3)

        // Fewer than two and there is no "gaps" story to tell — fall back rather than pad it out
        // with a muscle that is actually covered.
        guard shown.count >= 2 else { return nil }

        // THE GAPS ARE LIT, NOT DARK — which is the opposite of how the illustrative panel works,
        // and only possible because they are a different COLOUR.
        //
        // The note on `gaps` below records an earlier attempt at a second highlight layer that was
        // removed: it lit the gaps in a second amber over a dimmed map, so "missed" and "covered"
        // came out the same brightness in two near-identical hues — a distinction nobody could
        // read. A different hue answers that objection directly. Brightness still means "trained"; the gap
        // is not competing on it.
        //
        // Raised to full so they actually read. At their real coverage these sit near zero, and a
        // magenta tint on a near-zero weight renders as dark as the dark it is meant to replace.
        var map = coverage
        var tints: [String: UIColor] = [:]
        for gap in shown {
            // EVERY region of the gap, not just the one named — "Calves" lights all three heads,
            // or the body shows one lit stripe while the label claims the muscle.
            for region in gap.regions {
                map[region] = 1
                tints[region] = UIColor(MuscleGap.gapTint)
            }
        }

        return BMBeat(
            phrase: BMCopy.beatGaps,
            accent: BMSpec.gold,
            // THE READER'S REAL MAP, not the doctored one below. It can be honest here precisely
            // because the gaps are called out in colour: the illustrative version has to floor
            // every region it is not offering to fix, to stop the body showing five holes while
            // the copy claims two.
            weights: map,
            figureTint: BMSpec.gold,
            regionTints: tints,
            figureLabel: BMCopy.figureLabelPersonal,
            tag: nil,
            content: .gaps(shown, heading: BMCopy.gapsToday)
        )
    }

    // MARK: 1 — the gaps

    /// LIT IS COVERED, UNLIT IS MISSED. Nothing else.
    ///
    /// This briefly lit the gap muscles in a second colour over a dimmed map, on the theory that
    /// the bull should point at whatever the title names. It made "missed" and "covered" the same
    /// brightness in two near-identical ambers, which is a distinction nobody could read and a
    /// claim nobody would believe — a muscle you have never trained rendering as bright as one
    /// you have.
    ///
    /// The honest version needs no key at all: what is dark is what is missing. The two chips
    /// name exactly the dark parts — biceps and calves — so the connection is made by the words,
    /// not by a legend.
    /// Panel 1 for every reader the personalised version cannot be built for.
    ///
    /// SAME TREATMENT, DIFFERENT CLAIM. This used to be a different KIND of panel: dark patches
    /// over a doctored map with two exercise chips beside it. That made the paywall look like two
    /// unrelated designs depending on whether the reader had just onboarded — and the post-onboarding
    /// one is the one the whole screen was built around. The styling is now identical, teal gaps lit
    /// on the body with their names beside them; only the data and the heading differ.
    ///
    /// AND THE HEADING IS WHERE THE HONESTY LIVES. "YOUR GAPS TODAY" over invented muscles is a
    /// claim about the reader that is simply false, and the one thing this screen cannot afford —
    /// the hero's credibility is why the personalised panel works at all. "COMMON GAPS" says the
    /// same shape of thing about nobody in particular.
    private static let gaps = BMBeat(
        phrase: BMCopy.beatGaps,
        accent: BMSpec.gold,
        weights: Self.illustrativeGapMap,
        figureTint: BMSpec.gold,
        regionTints: Self.illustrativeGapTints,
        // Not `figureLabelPersonal`. Same reason as the heading — see above.
        figureLabel: "COVERAGE",
        tag: nil,
        content: .gaps(Self.illustrativeGaps, heading: BMCopy.commonGaps)
    )

    /// THREE GAPS, CHOSEN SO ONE IS ALWAYS FACING YOU. The hero turns continuously, so a reader who
    /// glances at it sees an arbitrary angle — and a set of gaps all on one side would show a plain
    /// body half the time, which is the half that sells nothing.
    ///
    /// Verified against the asset's own `angle` field rather than guessed: abs sit at 0 degrees,
    /// lower traps at 180, forearm extensors at 115. Front, back and the side between them, so
    /// there is no orientation with nothing lit.
    ///
    /// They are also all REAL gaps of the five fundamentals — `MuscleGap`'s permanent set plus abs —
    /// so the illustration is not inventing a weakness the five do not actually leave.
    private static let illustrativeGaps: [MuscleGap] = [.abs, .lowerTraps, .forearms]

    /// The five fundamentals' honest coverage, with the three illustrative gaps lit.
    ///
    /// NO DOCTORING, unlike the map this replaces. That one had to floor biceps, brachialis and the
    /// calves so the body would not show five dark patches while the copy named two — a problem that
    /// only existed because dark meant "gap". Here the gaps are a COLOUR, so the rest of the body
    /// can be exactly what the five lifts really cover.
    private static var illustrativeGapMap: [String: Float] {
        var map = MuscleActivation.coverageWeights(
            exerciseIds: TrendsCalculator.fundamentalExercises.map(\.id)
        )
        for gap in illustrativeGaps {
            for region in gap.regions { map[region] = 1 }
        }
        return map
    }

    private static var illustrativeGapTints: [String: UIColor] {
        var tints: [String: UIColor] = [:]
        for gap in illustrativeGaps {
            // Every region of the gap, not just the named one — same rule as `personalGaps`.
            for region in gap.regions { tints[region] = UIColor(MuscleGap.gapTint) }
        }
        return tints
    }

    /// UNREFERENCED SINCE PANEL 1 BECAME A GAP PANEL, and kept rather than deleted: the doctoring
    /// recorded below is the only written account of what the five fundamentals really cover and
    /// where a derived map misleads. Restoring the dark-patch-and-chips treatment means pointing
    /// `gaps`' `weights` back at this. Swift does not warn on an unused private static.
    ///
    /// NOT THE READER'S COVERAGE, AND IT CANNOT BE — they have logged nothing at this screen.
    /// Built from the five fundamentals, then adjusted twice:
    ///
    /// ARMS CLEARED. Real coverage from the five puts biceps at 0.60 and brachialis at 0.62 —
    /// Barbell Rows carries them — so a derived map would light the arms while the chip beside it
    /// offers Barbell Curls to fix them. Clearing them is what makes the dark patch match the
    /// recommendation.
    ///
    /// ABDOMINALS RAISED, from a perceptual 0.22-0.27 to 0.40-0.46. The five do work the core,
    /// and at the derived values the midsection read as a gap nobody was offering to fix. Partial
    /// on purpose: a primary mover sits at 0.80-1.00, so this stays visibly short of trained.
    ///
    /// The calves need no help — the five genuinely reach them at 0.00, which is why they were
    /// the gap worth naming.
    ///
    /// Values are LINEAR, because that is what `coverageWeights` returns and what the package
    /// blends in.
    private static let illustrativeCoverage: [String: Float] = {
        // The two the chips offer to fix, and nothing else.
        let gaps: Set<String> = ["biceps", "brachialis", "innerCalf", "outerCalf", "soleus"]

        var map = MuscleActivation
            .coverageWeights(exerciseIds: MuscleActivation.defaultCoverageSelection)

        // EVERY OTHER REGION GETS A FLOOR. Derived coverage leaves real holes beyond the two
        // being named — forearm extensors, hip flexors, tibialis and the neck all sit at 0.00
        // under the five fundamentals — and a body with five dark patches cannot claim that two
        // of them are "your gaps". Lifting the rest to a visible minimum is what makes the
        // sentence true.
        //
        // Driven off `BullAsset.regions` rather than a written list, so a future model drop that
        // adds regions cannot quietly reintroduce a dark patch nobody is offering to fix.
        let floor = BMSpec.linear(0.40)
        for region in BullAsset.regions.map(\.id) where !gaps.contains(region) {
            if (map[region] ?? 0) < floor { map[region] = floor }
        }

        // Abdominals above the floor: the five genuinely work the core, and at the floor the
        // midsection read as only just covered.
        map["upperAbs"] = BMSpec.linear(0.56)
        map["lowerAbs"] = BMSpec.linear(0.52)
        map["obliques"] = BMSpec.linear(0.50)

        for region in gaps { map.removeValue(forKey: region) }
        return map
    }()

    // MARK: 2 — what's due

    /// The whole upper body, worked hard and recently — so legs and back are the only grey.
    ///
    /// WIDER THAN IT WAS. This used to be chest, front delts and triceps only, which left most
    /// of the torso dark and made the state read as "one body part trained" rather than "an
    /// upper day done". With the chips proposing Squats and Deadlifts, the useful contrast is
    /// upper-vs-lower, and that only lands if the upper half is unambiguously lit.
    ///
    /// NECK STAYS GREY. It is neither upper-body work nor what the chips address, and lighting
    /// it is the one thing here that reads as a rendering artefact rather than as training.
    ///
    /// AUTHORED PERCEPTUALLY AND CONVERTED, like every other hand-made map on this screen. The
    /// earlier literal values were raw linear, which is why they had to be tuned by eye.
    private static let worked: [String: Float] = {
        let levels: [(Double, [String])] = [
            (0.95, ["upperChest", "midLowerChest"]),
            (0.88, ["frontDelts", "sideDelts", "rearDelts"]),
            (0.84, ["tricepsLateral", "tricepsLong"]),
            (0.80, ["biceps", "brachialis"]),
            (0.70, ["forearmFlexors", "forearmExtensors", "brachioradialis"]),
            (0.62, ["upperAbs", "lowerAbs", "obliques", "serratus"]),
        ]
        var out: [String: Float] = [:]
        for (level, ids) in levels {
            for id in ids { out[id] = BMSpec.linear(level) }
        }
        return out
    }()

    private static let due = BMBeat(
        phrase: BMCopy.beatDue,
        accent: BMSpec.worked,
        weights: worked,
        figureTint: BMSpec.worked,
        figureLabel: "WORKED",
        tag: nil,
        content: .chips([
            BMChip(exercise: Exercise.squatsId, name: "Squats", detail: "6 days ago"),
            BMChip(exercise: Exercise.deadliftsId, name: "Deadlifts", detail: "8 days ago"),
        ])
    )

    // MARK: 3 — when to push

    /// ONE LIFT, AND A BIG ONE. The state shows a Smart Session's real output — the set ladder,
    /// the reason, the tier bar — and three of those stacked is a table. Deadlifts also lights
    /// more of the body than anything else in the catalogue, so one card still fills the figure.
    ///
    /// ADVANCED GREEN, borrowed from `StrengthTier.advanced.color` so the colour is one the
    /// reader will meet again on the Progress tab.
    private static let push = BMBeat(
        phrase: BMCopy.beatPush,
        accent: BMSpec.green,
        weights: MuscleActivation.coverageWeights(exerciseIds: [Exercise.deadliftsId]),
        figureTint: BMSpec.green,
        figureLabel: "PROGRESS",
        tag: "SMART SESSIONS",
        content: .session
    )
}

// MARK: Chips

/// One recommended lift. Icon, name, and what it works.
private struct BMLiftChip: View {
    let chip: BMChip

    private var icon: String {
        Exercise.builtInTemplates.first { $0.id == chip.exercise }?.icon ?? "LiftTheBullIcon"
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(icon)
                .resizable()
                .scaledToFit()
                .frame(width: 26, height: 24)
                .foregroundStyle(.white)

            VStack(alignment: .leading, spacing: 2) {
                Text(chip.name)
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(height: 18, alignment: .leading)
                Text(chip.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BMSpec.muscleLabel)
                    .frame(height: 14, alignment: .leading)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            Spacer(minLength: 0)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BMSpec.chipFill)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(BMSpec.chipBorder, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(chip.name), \(chip.detail)")
    }
}

// MARK: Session card

/// The third state's card — a Smart Session's actual output for one lift.
///
/// THREE ROWS, EACH A DIFFERENT KIND OF CLAIM: what to do and how hard (the set ladder), why
/// (the reason), and where it sits against the tier. Any one of them alone is a feature; together
/// they are the decision the subscription makes.
private struct BMSessionCard: View {
    private var icon: String {
        Exercise.builtInTemplates.first { $0.id == Exercise.deadliftsId }?.icon ?? "LiftTheBullIcon"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 26, height: 24)
                    .foregroundStyle(.white)

                Text("Deadlifts")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 4)

                HStack(spacing: 2.5) {
                    ForEach(BMSpec.effort.indices, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(BMSpec.effort[index])
                            .frame(width: 9, height: 9)
                    }
                }
            }

            Text("Go for a new best.")
                .font(.system(size: 12))
                .foregroundStyle(BMSpec.sessionLine)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            HStack(spacing: 8) {
                Text("ADVANCED")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(BMSpec.green)
                    .fixedSize()

                // Fills whatever the label leaves. A fixed width here would be wrong by a
                // different amount in every localisation.
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(BMSpec.track)
                        Capsule().fill(BMSpec.green).frame(width: geo.size.width * 0.86)
                    }
                }
                .frame(height: 5)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BMSpec.chipFill)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(BMSpec.chipBorder, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Smart Session. Deadlifts, four sets, go for a new best. "
                            + "Advanced tier, 86 percent.")
    }
}


// MARK: Section C2 — Smart Sessions

/// What Smart Sessions produces, as one example session beside the body it was chosen from.
///
/// REPLACED THE WEEK PREVIEW, which showed a figure and three recency bands — the same reading the
/// hero at the top of this screen already spends three rotating panels on. Two of the four sections
/// described the body map and none named the feature that writes the workouts. `BMWeekPreviewCard`
/// is retained below, unreferenced, if that call needs reversing.
///
/// A CUT-DOWN `ActiveSetPlanDetailView`. That screen is the real article — ringed icons, the lift's
/// own reason, its set plan as effort tiles, and the trained body beside it. Reusing its SHAPE
/// rather than inventing a layout means a reader who buys meets this card again as a real screen
/// instead of meeting a pitch they then have to reconcile with the product.
///
/// WHAT GOT CUT, AND WHY. The real screen has a progress bar, a set count, two figures with an
/// arrow between them, and five lifts. Here: three lifts, one figure, no progress. A paywall is
/// read in about four seconds and the full thing needs twenty — and "before and after" is a
/// comparison that only means anything once you have a session in progress, which nobody here has.
private struct BMSmartSessionCard: View {
    /// Three lifts, three plan shapes, three kinds of reason.
    ///
    /// THE REASONS ARE THE POINT, not the tiles. The tiles say what the session asks for; the
    /// reasons say why it asked, which is the only thing a free user cannot already do for
    /// themselves. One is about a lift being ready, one about volume, one about recency — the three
    /// grounds the generator actually gives.
    private struct Row {
        let icon: String
        let name: String
        let sequence: [String]
        let reason: String
    }

    /// THE SAME FOUR LIFTS AS `ActiveSetPlanDetailDevPreview`, verbatim — same order, same
    /// sequences, same reasons. That sample is the one in the Developer menu and the one the real
    /// screen is designed around, so a reader who buys sees this exact session again rather than a
    /// paywall's idea of one.
    private static let rows: [Row] = [
        Row(icon: "DeadliftIcon", name: "Deadlifts",
            sequence: ["easy", "easy", "moderate", "moderate", "hard", "pr"],
            reason: "Ready for a new best."),
        Row(icon: "BenchPressIcon", name: "Bench Press",
            sequence: ["easy", "moderate", "moderate", "moderate", "hard"],
            reason: "Build volume."),
        Row(icon: "OverheadPressIcon", name: "Overhead Press",
            sequence: ["easy", "easy", "easy", "easy"],
            reason: "Worked recently. Easy volume."),
        Row(icon: "BarbellRowIcon", name: "Barbell Rows",
            sequence: ["moderate", "moderate", "hard"],
            reason: "Back is due."),
    ]

    /// The body these three lifts were chosen against.
    ///
    /// DERIVED, NOT HAND-PAINTED. `regionWeights` applies the eased curve, the involvement
    /// multiplier and the perceptual transform, so passing per-lift heat is all that is needed —
    /// and the figure then cannot claim a muscle these lifts do not actually work. The same mistake
    /// was made and caught in `ActiveSetPlanDetailDevPreview`: a hand-written map overstated two
    /// regions and left eight the lifts genuinely reach completely dark.
    ///
    /// The hinge and the presses sit high, the pull is cold — which is what makes "Deadlifts, ready
    /// for a new best" and a dark back the same statement.
    private static var trainedWeights: [String: Float] {
        MuscleActivation.regionWeights(heat: [
            Exercise.deadliftsId: 0.9,
            Exercise.benchPressId: 0.8,
            Exercise.overheadPressId: 0.55,
            // COLD, AND THAT IS THE WHOLE POINT. "Back is due" sits in the fourth row; a lit back
            // beside it would have the card contradicting itself.
            Exercise.barbellRowId: 0.08,
        ])
    }

    private static let figureWidth: CGFloat = 104
    /// THE FIGURE IS NOW THE ONE THAT SETS THE HEIGHT, and the rows stretch to it — the reverse of
    /// how this started. It was 178 and the rows overran it; matching the rows then put the figure
    /// at 203, and once the key and the tag moved to their own row underneath there was nothing
    /// left competing. So this is simply how tall the picture should be, and `minHeight` on the
    /// rows column makes the lifts distribute across it.
    private static let figureHeight: CGFloat = 203
    private static let tileSide: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(BMCopy.sessionTitle)
                .font(.system(size: 11, weight: .bold))
                .tracking(1.3)
                .foregroundStyle(BMSpec.gold)
                .fixedSize(horizontal: false, vertical: true)

            (
                Text(BMCopy.sessionLeadPrefix).foregroundStyle(BMPalette.textSecondary)
                + Text(BMCopy.sessionLeadFeature).foregroundStyle(BMSpec.gold)
                + Text(BMCopy.sessionLeadSuffix).foregroundStyle(BMPalette.textSecondary)
            )
            .font(.inter(size: 13))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)

            card.padding(.top, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// FIGURE LEFT, PLAN RIGHT — the same arrangement the week preview used, so the section it
    /// replaces does not read as a different kind of block in the same slot.
    @ViewBuilder
    private var cardColumns: some View {
        HStack(alignment: .top, spacing: 12) {
            BullMuscleMapView(
                highlight: .weights(Self.trainedWeights),
                softness: 0.12,
                angle: 0,
                lockTilt: true,
                shade: 0.6,
                background: UIColor(BMPalette.card),
                tint: UIColor(BMSpec.worked),
                autoRotate: false
            )
            .frame(width: Self.figureWidth, height: Self.figureHeight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // SPACED, NOT STACKED, AND PINNED TO THE FIGURE'S HEIGHT. Four rows at their natural
            // size came to about 195 of the figure's 203 and sat in a block at the top — close
            // enough to fill it that the 8pt left over read as a mistake rather than as a margin.
            // Distributing instead means the first row's icon lines up with the horns and the last
            // one with the feet, whatever the row count turns out to be.
            //
            // `minLength` on the spacers rather than a fixed gap: four rows is what the generator
            // usually returns but the contract allows one to five, and a fixed gap would either
            // overflow at five or leave a hole at two.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Self.rows.indices, id: \.self) { index in
                    if index > 0 {
                        Spacer(minLength: 6)
                        Divider().overlay(BMPalette.demoCardBorder.opacity(0.5))
                        Spacer(minLength: 6)
                    }
                    row(Self.rows[index])
                }
            }
            .frame(maxWidth: .infinity, minHeight: Self.figureHeight, alignment: .leading)
        }
        // ONE ROW UNDER BOTH COLUMNS for the key and the tag. The key belonged to the figure and
        // the tag to the card, so they sat at different heights in different columns and the card
        // ended in two ragged corners. Sharing a row gives it one bottom edge — and the key reads
        // as belonging to the whole card, which it does: the figure is the only thing on it drawn
        // on that scale.
        HStack(alignment: .center, spacing: 10) {
            scale
            Spacer(minLength: 8)
            tag
        }
        .padding(.top, 10)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardColumns
        }
        .padding(14)
        .background(BMPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(BMPalette.cardBorder, lineWidth: 1))
    }

    /// Name and tiles on one line, reason under it.
    ///
    /// NOT ALL THREE ON ONE ROW. The column is about 190pt here and a six-tile strip is 58 of it;
    /// with the icon and the name there is nothing left for a reason, and the reason is the half of
    /// this that a free user cannot produce themselves.
    private func row(_ row: Row) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(row.icon)
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .foregroundStyle(BMSpec.gold)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(row.name)
                        .font(.interSemiBold(size: 12))
                        .foregroundStyle(BMSpec.sessionLine)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Spacer(minLength: 0)

                    // The app's own set-plan strip, at the smallest size it is used anywhere —
                    // this is a thumbnail of a plan, not a plan to be counted.
                    EffortSquares(
                        sequence: row.sequence,
                        completed: row.sequence.count,
                        side: Self.tileSide,
                        spacing: 2,
                        radius: 2
                    )
                    .fixedSize()
                }

                Text(row.reason)
                    .font(.inter(size: 11))
                    .foregroundStyle(BMPalette.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
    }

    /// The Body tab's Due -> Worked key, five squares, as the hero and the week preview both draw
    /// it — same ramp, so the figure above it is read on a scale the reader has already met twice.
    private var scale: some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { step in
                RoundedRectangle(cornerRadius: 2)
                    .fill(LiftMomentum.tint(Double(step) / 4.0,
                                            toward: MuscleMapReading.redOrangeRamp))
                    .frame(width: 8, height: 8)
            }
        }
        .frame(width: Self.figureWidth)
    }

    private var tag: some View {
        Text(BMCopy.sessionPreviewTag)
            .font(.system(size: 8, weight: .bold))
            .tracking(0.8)
            .foregroundStyle(BMSpec.gold.opacity(0.75))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .overlay(Capsule().strokeBorder(BMSpec.gold.opacity(0.4), lineWidth: 1))
    }
}

// MARK: Section B2 — week-one preview

/// What the hero provokes and used to leave unanswered: fine, it knows what a session reaches —
/// what is it like to USE?
///
/// IT ALSO CARRIES THE WORKED/DUE IDEA THE HERO DROPPED. The "what's due" panel shows only what
/// was worked and leaves the rest dark, which is the honest reading but a binary one. This is the
/// only place on the screen that shows the middle of that scale — a muscle cooling off rather
/// than fresh or untouched — which is what the Body tab actually looks like day to day.
///
/// EVERY NUMBER HERE IS INVENTED, and the PREVIEW tag exists to say so. The hero's bodies are
/// derived from real muscle data; this one cannot be, because a reader on this screen has logged
/// nothing. An unlabelled mock beside a real one teaches the reader to discount both.
///
/// RED-ORANGE, FROM THE BODY TAB'S OWN RAMP rather than the paywall accent — so the colour that
/// means "worked recently" here is the one that will mean it for as long as they use the app.
/// UNREFERENCED SINCE `BMSmartSessionCard` TOOK THIS SLOT, and kept rather than deleted: the
/// recency bands and their levels are a worked example of how this screen expresses the Trained
/// reading, and restoring it is one line at the call site. Swift does not warn on an unused private
/// struct.
private struct BMWeekPreviewCard: View {
    /// Chest and shoulders, trained hard and recently.
    private static let worked = ["upperChest", "midLowerChest", "frontDelts", "sideDelts", "rearDelts"]
    /// Legs and arms, cooling off.
    private static let dueSoon = [
        "outerQuads", "innerQuads", "centralQuads", "gluteMax", "upperGlutes",
        "outerHamstrings", "innerHamstrings", "adductors",
        "biceps", "brachialis", "tricepsLong", "tricepsLateral",
        "forearmFlexors", "forearmExtensors", "brachioradialis",
    ]
    // Calves and core are ABSENT rather than zeroed — the package treats a missing region as
    // unlit, and listing them at 0 only makes the dictionary longer to walk.

    private static let workedLevel = 0.95
    private static let dueSoonLevel = 0.45

    /// Authored perceptually and converted, because the package blends in linear light — handing
    /// it the perceptual number directly renders roughly double.
    private static var weights: [String: Float] {
        var out: [String: Float] = [:]
        for id in worked { out[id] = BMSpec.linear(workedLevel) }
        for id in dueSoon { out[id] = BMSpec.linear(dueSoonLevel) }
        return out
    }

    private struct Band {
        let label: String
        let muscles: String
        let level: Double
    }

    /// Static, so the levels it shares with `weights` cannot drift from them — the swatch beside
    /// "Worked" and the chest on the figure are the same number by construction.
    private static let bands = [
        Band(label: "Worked", muscles: "Chest and shoulders", level: workedLevel),
        Band(label: "Due soon", muscles: "Legs and arms", level: dueSoonLevel),
        Band(label: "Due", muscles: "Calves and core", level: 0),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(BMCopy.weekTitle)
                .font(.bebasNeue(size: 21))
                .tracking(0.6)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)

            Text(BMCopy.weekLead)
                .font(.system(size: 12.5))
                .foregroundStyle(BMPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            card.padding(.top, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var card: some View {
        HStack(alignment: .top, spacing: 14) {
            BullMuscleMapView(
                highlight: .weights(Self.weights),
                softness: 0.45,
                lockTilt: true,
                shade: 0.60,
                background: UIColor(BMPalette.card),
                tint: UIColor(MuscleMapReading.training.tint),
                // STATIC. The hero turns because motion is part of its argument; a second
                // spinning figure on the same screen competes with it for attention.
                autoRotate: false
            )
            .frame(width: 120, height: 190)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                previewTag

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Self.bands.indices, id: \.self) { bandRow(Self.bands[$0]) }
                }
                .padding(.top, 12)

                Spacer(minLength: 10)

                scale
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(BMPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(BMPalette.hairline, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Preview of the body map after a week. Worked: chest and shoulders. "
            + "Due soon: legs and arms. Due: calves and core."
        )
    }

    private var previewTag: some View {
        Text(BMCopy.weekPreviewTag)
            .font(.system(size: 9, weight: .bold))
            .tracking(1.1)
            .foregroundStyle(BMSpec.gold)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .overlay(Capsule().strokeBorder(BMSpec.gold.opacity(0.45), lineWidth: 1))
    }

    private func bandRow(_ band: Band) -> some View {
        HStack(alignment: .top, spacing: 9) {
            RoundedRectangle(cornerRadius: 3)
                .fill(LiftMomentum.tint(band.level, toward: MuscleMapReading.redOrangeRamp))
                .frame(width: 11, height: 11)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 1) {
                Text(band.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(band.muscles)
                    .font(.system(size: 11))
                    .foregroundStyle(BMSpec.muscleLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
        }
    }

    /// The same Due -> Worked key the Body tab puts under its figure, so the scale learned here
    /// is the one they will see there.
    private var scale: some View {
        HStack(spacing: 6) {
            Text("Due")
                .font(.system(size: 9.5))
                .foregroundStyle(BMSpec.keyLabel)
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { step in
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(LiftMomentum.tint(Double(step) / 4.0,
                                                toward: MuscleMapReading.redOrangeRamp))
                        .frame(width: 11, height: 11)
                }
            }
            Text("Worked")
                .font(.system(size: 9.5))
                .foregroundStyle(BMSpec.keyLabel)
            Spacer(minLength: 0)
        }
    }
}

// MARK: Section C — guarantee

/// A CARD AGAIN, BUT NOT A LOUD ONE. Worth reading the two swings this went through, because
/// they separate two things that were being changed together and only one of them was the
/// problem.
///
/// The original was a #161616 fill with a 1pt AMBER-BROWN border (#57492A), a 22pt shield and a
/// 20pt Bebas title — the heaviest element between the headline and the price, reading as a
/// second pitch competing with the session card. Stripping the box fixed that and overshot: a
/// guarantee with no container stops being a distinct promise and becomes another paragraph.
///
/// The container was never what made it loud. The amber border, the 22pt glyph and the 20pt
/// Bebas were. So the box comes back with a neutral #161616 fill and a #222222 hairline — no
/// accent anywhere in the chrome — while the quiet type survives: 14pt shield, and an 11pt
/// tracked Inter title matching "EVERYTHING IN PREMIUM" below, which is its real peer.
private struct BMGuaranteeCard: View {
    var body: some View {
        VStack(spacing: 0) {
            // SEAL AND TITLE ON ONE ROW, centred as a group — a letterhead rather than a stack.
            // The seal had its own row briefly and it was wrong twice over: it cost ~50pt of
            // height on a card that is already the tallest thing in the scroll region, and a
            // disc floating above a title reads as an illustration of the title rather than as
            // a mark issued alongside it. Side by side is how a seal actually sits on a
            // document.
            //
            // Measured against Bebas's own advance widths: the pair is ~202pt of the 281pt
            // available inside the card's padding on a 375pt screen, so nothing scales.
            HStack(spacing: 10) {
                seal
                // 20pt Bebas, back to the size the very first version used. That size was
                // removed once for being too loud — correctly, at the time, when this block sat
                // in the first screenful and competed with the headline. It no longer does: the
                // session showcase pushed it below the fold on every device, so a reader only
                // reaches it deliberately and the loudness has nothing left to shout over.
                Text(BMCopy.guaranteeTitle)
                    .font(.bebasNeue(size: 20))
                    .tracking(1.2)
                    .foregroundStyle(BMPalette.amberText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            // A short centred rule under the row. Cheap, and it is most of what separates "a
            // card with a shield on it" from something that reads as issued.
            Rectangle()
                .fill(BMPalette.amberText.opacity(0.45))
                .frame(width: 46, height: 1)
                .padding(.top, 9)
                .padding(.bottom, 9)

            // CONDITION THEN REMEDY, as two centred lines. Centring is the thing doing the
            // "official" work here — certificates, seals and warranties are centred, and the
            // left-aligned version read as a tip. It also sets this block apart from the
            // premium list below it, which is a left-aligned table, and lines it up with the
            // price anchor underneath, which is already centred.
            VStack(spacing: 3) {
                Text(BMCopy.guaranteeBody1)
                    .foregroundStyle(BMPalette.textSecondary)

                // Accented term inside prose, built by Text concatenation the same way
                // `FirstProgressCelebrationCard` does it. The remedy is the only part of this
                // block the reader is being offered rather than asked for.
                (Text(BMCopy.guaranteeBody2Lead)
                    .foregroundColor(BMPalette.textSecondary)
                 + Text(BMCopy.guaranteeBody2Remedy)
                    .foregroundColor(BMPalette.amberText))
            }
            .font(.system(size: 12.5))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.horizontal, 18)
        // A warm gradient rather than a flat fill, so the block has a light source. Lifted from
        // 5% to 7% amber along with everything else here.
        .background(
            LinearGradient(
                colors: [BMPalette.amberText.opacity(0.07), Color(white: 0x12/255.0)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        // DOUBLE BORDER — the one device that most reliably reads as a document rather than a
        // card. An outer edge at 32% amber, and a hairline at 14% inset 5pt inside it. Neither
        // is loud on its own; it is the pair that signals "certificate", because almost nothing
        // else in an app is drawn this way.
        //
        // The inner rule's radius is 9, not 14: an inset border has to tighten its corners by
        // the inset or the two curves diverge and the frame reads as a rendering mistake.
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(BMPalette.amberText.opacity(0.32), lineWidth: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(BMPalette.amberText.opacity(0.14), lineWidth: 1)
                .padding(5)
        )
        .accessibilityElement(children: .combine)
    }

    /// The seal. A filled shield inside two concentric rings.
    ///
    /// WHY TWO RINGS. One ring is a badge; two is a stamp. The outer ring is dashed, which is
    /// the perforated-edge cue every physical seal and postage stamp carries — it is doing the
    /// same job as the double border around the card, at a different scale, and for the same
    /// reason: it is a shape that exists almost nowhere else in an app, so it reads as issued
    /// rather than as decoration.
    private var seal: some View {
        ZStack {
            // 36, down from 42. Standing alone it had the whole row's width to balance
            // against; beside 20pt caps a 42pt disc dominated the title it is supposed to
            // accompany. 36 outer against a ~14pt cap height reads as a mark on a line of type.
            Circle()
                .fill(BMPalette.amberText.opacity(0.12))
                .frame(width: 36, height: 36)

            Circle()
                .strokeBorder(
                    BMPalette.amberText.opacity(0.30),
                    style: StrokeStyle(lineWidth: 1, dash: [2.5, 2.5])
                )
                .frame(width: 36, height: 36)

            Circle()
                .strokeBorder(BMPalette.amberText.opacity(0.45), lineWidth: 1)
                .frame(width: 28, height: 28)

            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 15))
                .foregroundStyle(BMPalette.amberText)
        }
        .accessibilityHidden(true)
    }
}

// MARK: Section D — everything in premium

private struct BMPremiumStackList: View {
    private struct Row: Identifiable {
        let id = UUID()
        let name: String
        let desc: String
        let glyph: BMGlyph
    }

    private let rows: [Row] = [
        Row(name: "Smart Sessions",
            // "built", matching the subheader. It said "picked" — inherited from the shipping
            // paywall, and the one word on the screen still describing the old argument.
            desc: "Every session built for you, with the reason why.", glyph: .barbell),
        // SECOND, NOT LAST. The screen opens with the body map and spends its two biggest
        // visuals on it; burying its name at the bottom of the list would leave the reader
        // unable to connect what they just watched to anything they are being sold.
        Row(name: "Body Map",
            // GAPS NAMED, because the hero spends a whole state on them and this row was the
            // only place that promise was not carried forward.
            desc: "See what\u{2019}s due and where your gaps are.", glyph: .bull),
        Row(name: "Strength Balance",
            desc: "Find the one lift that\u{2019}s holding the others back.", glyph: .bars),
        Row(name: "Advanced Analytics",
            desc: "Watch your maxes climb, week by week.", glyph: .trend),
        Row(name: "Set Plan Catalog",
            desc: "Stuck? Proven set schemes to break a plateau.", glyph: .grid),
        Row(name: "Progress Cards",
            desc: "Your PRs and tier in one image, ready to share.", glyph: .share),
    ]

    var body: some View {
        // BOUNDED. This was five rows between six full-bleed hairlines with a centred title
        // floating above them — which is a table, not a block, and it ran edge to edge with
        // nothing marking where the section started or ended. Against a session card above it
        // and a guarantee card below, it was the one section with no boundary at all.
        //
        // The container does the bounding, so the rules no longer have to: the leading and
        // trailing hairlines are gone and the remaining four are INTERIOR separators inset
        // from the card edge. Five rows now need four rules instead of six.
        VStack(spacing: 0) {
            // AMBER, not white. This was the only section heading below the fold with no
            // accent in it at all, which is most of why the block read as a cold table sitting
            // between two warm ones. The guarantee above and the price anchor below both carry
            // amber in their titles; this one now joins them.
            Text(BMCopy.premiumTitle)
                .font(.bebasNeue(size: 21))
                .tracking(0.6)
                .foregroundStyle(BMPalette.amberText)
                .frame(height: 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        // Warmed from neutral #222222. At 8% amber it is the same weight of
                        // line, but it stops the interior of a warm card being ruled with cold
                        // grey, which is visible once the fill around it has any colour in it.
                        Rectangle()
                            .fill(BMPalette.amberText.opacity(0.08))
                            .frame(height: 1)
                    }
                    BMPremiumStackRow(name: row.name, desc: row.desc, glyph: row.glyph)
                }
            }
            .padding(.top, 10)
        }
        .padding(.vertical, 13)
        .padding(.horizontal, 14)
        // WARMED, reversing an earlier call. This was deliberately neutral — flat #111111
        // with a grey #2A2A2A border — on the reasoning that five rows is the longest block on
        // the screen and a wash on something that tall would read as demanding attention.
        //
        // That was the wrong trade. Sitting between the guarantee's amber seal above and the
        // amber price anchor below, the one cold block in the sequence did not read as
        // restrained, it read as unfinished, and the eye skipped it at exactly the point it is
        // meant to be itemising what you get.
        //
        // The wash is deliberately lighter than the guarantee's (6% against 7%) and there is no
        // double border or seal, so the two remain distinguishable: one is a certificate, this
        // is a list.
        .background(
            LinearGradient(
                colors: [BMPalette.amberText.opacity(0.06), Color(white: 0x12/255.0)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(BMPalette.amberText.opacity(0.22), lineWidth: 1))
    }
}

private struct BMPremiumStackRow: View {
    let name: String
    let desc: String
    let glyph: BMGlyph

    var body: some View {
        HStack(spacing: 12) {
            // A TILE BEHIND EVERY GLYPH, and this is the change doing most of the work.
            //
            // The five glyphs are deliberately heterogeneous — one amber SF Symbol, one green
            // one, an amber share icon, and two hand-drawn multicoloured figures, because no
            // single symbol set says "these lifts are out of balance" and "a set scheme". The
            // cost of that is a left edge with no repeating element, so there was nothing for
            // the eye to lock onto and the rows read as five unrelated lines.
            //
            // The tile is the repetition. Kept at 8% amber specifically so it unifies the
            // column without competing with the glyphs sitting on it — a saturated tile would
            // fight the green and the multicoloured squares rather than containing them.
            ZStack {
                RoundedRectangle(cornerRadius: 9)
                    .fill(BMPalette.amberText.opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(BMPalette.amberText.opacity(0.16), lineWidth: 1)
                    )
                glyph.view
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 0) {
                // v2 drops the BONUS tags. Four of five rows carried one, which made the tag
                // mean "not Smart Sessions" rather than "extra" — it stopped distinguishing
                // anything. The row keeps its height; only the tag is gone.
                Text(name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Text(desc)
                    .font(.system(size: 12))
                    .foregroundStyle(BMPalette.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

/// Row glyphs. Three are SF Symbols; two are drawn, because no symbol says "these four lifts are
/// out of balance" or "a set scheme" without a caption doing the work.
private enum BMGlyph {
    case barbell, bars, trend, grid, share, bull

    @ViewBuilder var view: some View {
        switch self {
        case .bull:
            // THE BODY TAB'S OWN ICON, not a drawn approximation. `BullFigureIcon` is what
            // `AppTab.body` renders in the tab bar, and it ships `template-rendering`, so it
            // takes the amber directly. The row is therefore showing the reader the exact glyph
            // they will be looking for once they have paid.
            // 26, UP FROM 19, AND TALLER THAN ITS NEIGHBOURS ON PURPOSE.
            //
            // `scaledToFit` on a tall narrow asset is HEIGHT-bound: at 19x19 the figure was 19
            // tall and perhaps 7 wide, so it occupied a third of the area the square-ish SF
            // Symbols beside it fill at the same box size, and read as the smallest thing in the
            // column. Matching their box made it look smaller than them; exceeding it makes it
            // look equal.
            //
            // 26 inside a 34pt tile still leaves 4pt of clearance each side.
            Image("BullFigureIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 26, height: 26)
                .foregroundStyle(BMPalette.amberText)
        case .barbell:
            Image(systemName: "dumbbell.fill")
                .font(.system(size: 17))
                .foregroundStyle(BMPalette.amberText)
        case .bars:
            // Descending widths read as a ranking, and the colours run green-to-red, so the
            // bottom bar is visibly the lagging lift.
            VStack(alignment: .leading, spacing: 2) {
                bar(26, Color(red: 0x5D/255, green: 0xC0/255, blue: 0x68/255))
                bar(19, Color(red: 0x60/255, green: 0xB6/255, blue: 0xC5/255))
                bar(13, Color(red: 0xE9/255, green: 0xA2/255, blue: 0x3A/255))
                bar(6,  Color(red: 0xDE/255, green: 0x53/255, blue: 0x4D/255))
            }
            .frame(width: 28, alignment: .leading)
        case .trend:
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color(red: 0x5D/255, green: 0xC0/255, blue: 0x68/255))
        case .grid:
            VStack(spacing: 2) {
                HStack(spacing: 2) {
                    square("moderate"); square("hard"); square("pr")
                }
                HStack(spacing: 2) {
                    square("hard"); square("moderate"); square("easy")
                }
            }
        case .share:
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 17))
                .foregroundStyle(BMPalette.amberFill)
        }
    }

    private func bar(_ width: CGFloat, _ color: Color) -> some View {
        Capsule().fill(color).frame(width: width, height: 4)
    }

    private func square(_ effort: String) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(BMShowcaseEffort.color(effort))
            .frame(width: 7, height: 7)
    }
}

// MARK: Section E — price anchor

private struct BMPriceAnchor: View {
    let yearlyPrice: String
    let perMonth: String

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: -4) {
                Text(BMCopy.anchor1).foregroundStyle(.white)
                Text(BMCopy.anchor2).foregroundStyle(BMPalette.amberText)
            }
            .font(.bebasNeue(size: 24))
            .tracking(0.5)
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            Text(BMCopy.anchorSub(yearlyPrice, perMonth))
                .font(.system(size: 12.5))
                .foregroundStyle(BMPalette.textMuted)
                .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
