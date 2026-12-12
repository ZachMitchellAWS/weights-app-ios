//
//  MorePremiumCard.swift
//  WeightApp
//
//  The upsell card at the top of the More tab.
//
//  WHAT IT REPLACED. A 79pt row carrying the app icon, the app name, a star and an "Upgrade to
//  Premium >" link — four pieces of chrome, none of which said what Premium does. The logo and
//  the name told a reader who had just opened the app what app they were in.
//
//  It is now the paywall's own headline on the paywall's own artwork, at 164pt. One tap target,
//  one proposition, and nothing on it that the reader already knows.
//
//  EXTRACTED RATHER THAN INLINED, following the note in `PricingDevRows`: `MoreView`'s body is
//  already deep enough that the type-checker has had to be helped with `AnyView` elsewhere in it,
//  and this view is a `GeometryReader` wrapping a four-layer `ZStack`.
//
//  THE FIGURE IS A RENDERED ASSET, not `BullMuscleMapView`. See `bull(width:)` for why. This file
//  therefore has no dependency on the muscle-map package at all.
//

import SwiftUI

struct MorePremiumCard: View {
    /// Which card this is. The bull, the surface and every dimension are shared; only the type
    /// column differs.
    ///
    /// ONE COMPONENT, TWO STATES, because the geometry below took many iterations to get the horns
    /// breaking the top edge cleanly — a second card copying those numbers would drift the first
    /// time either was touched. The subscriber's card is this card with different words on it.
    enum Style {
        /// Free reader: the paywall's headline and a CTA.
        case upsell
        /// Subscriber: membership, and a way into what it includes. No price, no countdown.
        ///
        /// QUIETER THAN THE UPSELL, ON PURPOSE. The upsell has to win attention; a membership card
        /// only has to be recognised — so the light, the rim and the glow behind it are all turned
        /// down, the type is set smaller, and there is no button, only a line. Closer to a metal
        /// card in a wallet than to an advert. The bull and every dimension are untouched.
        case member(since: Date?)
    }

    private var isMember: Bool {
        if case .member = style { return true }
        return false
    }

    /// Declared before `onTap` so existing `MorePremiumCard { ... }` call sites still read as a
    /// trailing closure and keep the upsell default.
    var style: Style = .upsell

    /// Opens the paywall — or, for a member, the benefits page. The whole card is the target — the gold pill is a label, not a second
    /// control, because two tap targets that do the same thing is how a reader learns to distrust
    /// the one they picked.
    let onTap: () -> Void

    /// Resolved once, for the pill's label. Defaults to the trial wording because that is what
    /// the overwhelming majority of readers are eligible for, and a card that says "Unlock
    /// Premium" for a second and then changes its mind reads as broken.
    @State private var trialAvailable = true

    // MARK: Geometry

    private static let height: CGFloat = 164
    private static let radius: CGFloat = 24
    private static let textInset: CGFloat = 20

    /// How far the horns are allowed above the card's top edge. Also the height of the unclipped
    /// strip in `MorePremiumBullMask` — the two are the same number by construction.
    ///
    /// CAPPED BY THE LIST ROW, not by taste. A `Form` row clips to its own bounds, so the only
    /// space above the card is the row's top inset — which is 8. At 18 the strip reached 10pt
    /// beyond that, and everything in those 10pt was cut by a straight horizontal line: the flat
    /// tops on the horns.
    ///
    /// RAISING THIS MOVES THE CARD DOWN, and there is no way around it. The card chrome is padded
    /// down by the overhang inside a component that is `height + overhang` tall, and the row's top
    /// inset is already 0 — there is nothing left to take the increase out of. Going 8 -> 11 to
    /// give the taller horns room costs exactly 3pt of downward shift, which is the trade.
    private static let hornOverhang: CGFloat = 11

    /// The exported asset's display size — and therefore the crop, since the card's mask never
    /// moves. Bigger asset, tighter crop.
    ///
    /// THE FILE IS NOW CROPPED TO THE FIGURE. Its ray burst padded it to 936px wide, 84% of
    /// which carried ink — so the artwork ran about 20pt past the card's right edge and the List
    /// row sliced it with a vertical line. That cut, beside the horn, was the "chunk". With the
    /// padding gone nothing reaches the row's edge at all.
    ///
    /// THE ASSET IS THE CROP NOW, so these only scale it. `BullGoldBust` is authored as a bust —
    /// horn tips to mid-torso, 808 x 740, no ray burst — which is why there is no longer a crop
    /// fraction to reason about and nothing here tries to hide part of a full figure.
    ///
    /// 186 is the largest width that satisfies all three constraints at once, solved against the
    /// asset's own per-row silhouette rather than estimated:
    ///
    ///   * the horns clear the mask's right edge, INCLUDING the corner curve — their widest point
    ///     lands around y=21, inside the radius, so the straight edge is not the limit there;
    ///   * the figure reaches past the card's bottom, so its hard bottom edge is cut by the mask
    ///     instead of floating as a flat line across the card. This is what sets the floor at
    ///     ~185: anything smaller leaves a visible horizontal cut;
    ///   * the type clears it on a 375pt phone — see `textTrailingReserve`.
    ///
    /// Height follows the asset's own 808 x 740, so nothing is stretched.
    private static let assetWidth: CGFloat = 196
    private static let assetHeight: CGFloat = 179.5

    /// Zero, now that the asset is cropped to the figure and fits inside the card. Kept as a
    /// parameter with a warning attached: the List row clips at the ROW's bounds whatever this
    /// says, so widening it can never rescue artwork genuinely wider than the card.
    private static let maskOvershoot: CGFloat = 0

    /// Where the horn tips sit above the card's top edge.
    ///
    /// WELL UNDER `hornOverhang`, DELIBERATELY. The asset's first ink is within 2pt of its own
    /// top edge, so offsetting by the full overhang put the tips level with the strip's ceiling
    /// and the top millimetre was sliced flat.
    ///
    /// This is the knob for how far the horns break the top edge, and it must stay a few points
    /// under `hornOverhang` — the strip is only that tall, and the tips are sliced flat the moment
    /// they reach its ceiling.
    private static let hornTipAboveCard: CGFloat = 8

    /// Transparent padding above the artwork inside the asset, at the current display size —
    /// measured from the file (first opaque row is y=4 of 740).
    private static var assetInkTop: CGFloat { 4.0 / 740.0 * assetHeight }

    /// Distance from the card's TRAILING edge to the bull's centre line.
    ///
    /// ANCHORED RIGHT, NOT LEFT. Measuring from the trailing edge keeps the figure identical on
    /// every phone; measuring from the leading edge would push it off a narrow screen.
    ///
    /// It also means HORN CLEARANCE DOES NOT VARY BY DEVICE — the bull and the right edge move
    /// together — so this number is the single knob controlling it. Larger moves the bull left and
    /// buys horn clearance at the cost of the type's; 79 leaves the horns ~5pt clear of the mask.
    private static let bullCentreFromTrailing: CGFloat = 79

    /// The interior glow, centred behind the head and chest.
    private static let glowRadius: CGFloat = 150
    private static let glowCentreY: CGFloat = 62

    // MARK: Colours

    /// The spec samples #F6CA66 off a screenshot and says to use the app's gold, which is
    /// `Color.appAccent` (#FFC850).
    private static let gold = Color.appAccent
    private static let fill = Color(white: 0x14 / 255)
    private static let pillText = Color(white: 0x11 / 255)

    var body: some View {
        Button(action: onTap) {
            card
        }
        .buttonStyle(.plain)
        .task {
            let context = await IntroOfferService.shared
                .pricingContext(purchaseService: PurchaseService.shared)
            trialAvailable = context.trial.isAvailable
        }
    }

    private var card: some View {
        GeometryReader { geo in
            let width = geo.size.width

            ZStack(alignment: .topLeading) {
                // EXPLICITLY SIZED, ALL OF THEM. This is what was eating the bottom border, and
                // pinning the ZStack below did not fix it.
                //
                // A `Shape` is infinitely flexible: it fills the rect it is finally laid out in,
                // not the size that was proposed to it. The ZStack takes the union of its
                // children, and the bull's container is deliberately taller than the card — so
                // the union was 164 + overhang, and the fill, glow and border drew into THAT.
                // Their bottom edge landed below the card and outside the List row, which clips.
                // Hence a border on three sides and nothing underneath.
                //
                // A fixed frame removes the flexibility. The bull still overflows, because it
                // sets its own.
                //
                // The shadow is on the shape rather than the stack, so the horns above the card
                // do not get one.
                RoundedRectangle(cornerRadius: Self.radius)
                    .fill(Self.fill)
                    .frame(width: width, height: Self.height)
                    .shadow(color: Self.gold.opacity(isMember ? 0.05 : 0.14), radius: 22)

                interiorGlow(width: width)
                    .frame(width: width, height: Self.height)
                border
                    .frame(width: width, height: Self.height)
                bull(width: width)
                textColumn
                    // `.leading`, AND THE ALIGNMENT IS THE WHOLE POINT. A bare `.frame(width:)`
                    // defaults to `.center`, so adding one here to pin the height silently
                    // centred the type in the card — the badge, headline, subhead and CTA all
                    // drifted right, away from the 20pt inset they are specified at.
                    .frame(width: width, height: Self.height, alignment: .leading)
            }
            // PINNED, AND THIS IS WHY THE BOTTOM BORDER WAS MISSING.
            //
            // A `ZStack` takes the size of its largest child, and the bull's container is
            // deliberately taller than the card — 164 plus the horn overhang. The fill, the glow
            // and the border carry no frame of their own, so they inherited that height and drew
            // their bottom edge 18pt below where the card ends. Nothing clipped it, so the stroke
            // simply ran off into the gap above the first row.
            //
            // Fixing it here rather than by framing each shape: one constraint, and the bull
            // still overflows on purpose because it sets its own explicit frame.
            .frame(width: width, height: Self.height, alignment: .topLeading)
            // THE OVERHANG LIVES INSIDE THIS COMPONENT. It cannot live above it.
            //
            // The horns are drawn by offsetting the bull up past the card's top edge, and that
            // only works if there is something to draw into. A `List`/`Form` row clips to its own
            // bounds, so anything above the component's frame is cut by a straight horizontal
            // line — which is what put flat tops on the horns and left the card's top border
            // visibly crossing them. Relying on the row's top inset for that space does not work
            // either; the inset is outside the content area the row clips to.
            //
            // So the component reserves the strip itself: it is `height + hornOverhang` tall and
            // the card chrome is pushed down by `hornOverhang`. The horns now overflow into space
            // this view owns. MoreView's row inset drops from 8 to 0 to compensate, which leaves
            // the card at exactly the same place on screen as before.
            .padding(.top, Self.hornOverhang)
        }
        .frame(height: Self.height + Self.hornOverhang)
        .contentShape(
            RoundedRectangle(cornerRadius: Self.radius)
                .offset(y: Self.hornOverhang)
        )
    }

    // MARK: Surface

    /// A soft pool of gold behind the head and chest, so the figure sits in light rather than on
    /// a flat panel. Left third stays plain dark — that is where the type lives, and a gradient
    /// under white text costs legibility for nothing.
    private func interiorGlow(width: CGFloat) -> some View {
        RadialGradient(
            stops: [
                .init(color: Self.gold.opacity(isMember ? 0.13 : 0.26), location: 0.0),
                .init(color: Self.gold.opacity(isMember ? 0.05 : 0.10), location: 0.5),
                .init(color: Self.gold.opacity(0.0), location: 1.0),
            ],
            center: UnitPoint(
                x: (width - Self.bullCentreFromTrailing) / width,
                y: Self.glowCentreY / Self.height
            ),
            startRadius: 0,
            endRadius: Self.glowRadius
        )
        .clipShape(RoundedRectangle(cornerRadius: Self.radius))
        .allowsHitTesting(false)
    }

    /// UNDER THE BULL IN THE STACK, which is what lets the horns cross it. At the bottom and
    /// right the bull's mask stops 1pt inside, so the line stays unbroken there.
    private var border: some View {
        RoundedRectangle(cornerRadius: Self.radius)
            .strokeBorder(Self.gold.opacity(isMember ? 0.28 : 0.5), lineWidth: 1)
            .allowsHitTesting(false)
    }

    // MARK: Bull

    /// A RENDERED ASSET, NOT THE LIVE MODEL.
    ///
    /// `.wholeFigure` got the whole mesh gold, but it is still the runtime renderer: flat Lambert
    /// shading, no ambient occlusion, no rim light. The mock was exported from the authoring tool
    /// with all of that baked in, and on a crop this tight the difference is the whole point of
    /// the card. The live model stays where it earns its keep — the Body tab, onboarding and the
    /// paywall hero, all of which need per-muscle state that an image cannot carry.
    ///
    /// THE EXPORT CARRIES ITS OWN GLOW. A soft ray burst is baked in behind the figure, so the
    /// card's `interiorGlow` and this now overlap. Kept both: the interior glow still lights the
    /// panel where the asset's own falls off, and the asset's rays are what make the figure read
    /// as lit from behind rather than pasted on.
    private func bull(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Image("BullGoldBust")
                .resizable()
                .scaledToFit()
                .frame(width: Self.assetWidth, height: Self.assetHeight)
                // MEASURED FROM THE STRIP'S TOP, NOT THE CARD'S. This is the one that kept
                // cutting the horns flat through every other fix.
                //
                // The container below is `height + hornOverhang` tall and is pushed up by the
                // overhang, so ITS local y=0 is the top of the horn strip — card-y `-overhang`,
                // not the card's top edge. The offset used to read `-hornTipAboveCard`, which is
                // written as though y=0 were the card edge; it put the artwork at local y=-5,
                // entirely above the mask rect, and the mask threw those 5pt away. The tips were
                // being clipped by their own container.
                //
                // Correct placement: the ink wants to sit `hornOverhang - hornTipAboveCard` below
                // local zero, and the image's top edge sits `assetInkTop` above its ink.
                .offset(
                    x: width - Self.bullCentreFromTrailing - Self.assetWidth / 2,
                    y: Self.hornOverhang - Self.hornTipAboveCard - Self.assetInkTop
                )
        }
        .frame(width: width, height: Self.height + Self.hornOverhang, alignment: .topLeading)
        .clipShape(
            MorePremiumBullMask(
                overhang: Self.hornOverhang,
                radius: Self.radius,
                // ZERO. The figure is meant to run to the card's edge and be cut by it, so any
                // inset here reads as a gap down the right side and along the bottom.
                //
                // It was 3 to keep a dark gutter for the border stroke to read against — but that
                // solved the wrong problem. The border looked missing because the card's shapes
                // were drawing into the wrong rect entirely (see the ZStack), which is fixed; and
                // the border is supposed to pass BEHIND the horns, which is what 0 gives.
                inset: 0,
                overshoot: Self.maskOvershoot
            )
        )
        .offset(y: -Self.hornOverhang)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Text

    /// Centred vertically: the stack is 134pt tall in the default state and the card is 164, so
    /// centring produces the specified 15pt above and below without stating either.
    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch style {
            case .upsell: upsellText
            case .member(let since): memberText(since: since)
            }
        }
        .padding(.leading, Self.textInset)
        // RESERVED FOR THE BULL. Without a trailing bound the stack is free to run underneath the
        // figure, and on a 375pt phone the intro-offer countdown — the widest thing in the card at
        // about 204pt — did exactly that, sliding under the left horn.
        //
        // Bounding it instead lets the type do what it was already built to do: `headline` carries
        // `lineLimit(1)` + `minimumScaleFactor(0.8)`, so it shrinks rather than collides. 145 is
        // the bull's deepest intrusion from the trailing edge across the rows the type occupies,
        // plus a little air.
        .padding(.trailing, Self.textTrailingReserve)
        .frame(maxHeight: .infinity, alignment: .center)
    }

    @ViewBuilder
    private var upsellText: some View {
        if let deadline = IntroOfferService.shared.offerState().deadline {
            countdown(until: deadline)
            Spacer().frame(height: 6)
        } else {
            tagRow
            Spacer().frame(height: 8)
        }

        headline
        Spacer().frame(height: 8)
        ctaPill
    }

    /// The subscriber's column: a membership card's lines, not an advert's.
    ///
    /// SMALL, TRACKED, AND QUIET — the way a premium card is lettered. The status line, the name at
    /// a modest size on one line, the year joined in small caps, and a text link where the upsell
    /// has its button. Tried first at the upsell's own scale ("LIFT THE / BULL" at 40, a gold ghost
    /// pill): correct, but it shouted, and a member has nothing left to be sold.
    @ViewBuilder
    private func memberText(since: Date?) -> some View {
        HStack(spacing: 7) {
            Image("LiftTheBullIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 14)
            Text("PREMIUM MEMBER")
                .font(.system(size: 10, weight: .semibold))
                .tracking(2.2)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(Self.gold.opacity(0.85))
        .frame(height: 14)
        Spacer().frame(height: 12)

        Text("LIFT THE BULL")
            .font(.bebasNeue(size: 30))
            .tracking(0.8)
            .foregroundStyle(.white.opacity(0.94))
            .lineLimit(1)
            .minimumScaleFactor(0.75)

        if let since {
            Text("SINCE \(since.formatted(.dateTime.year()))")
                .font(.system(size: 10, weight: .medium))
                .tracking(1.8)
                .foregroundStyle(.white.opacity(0.4))
                .padding(.top, 2)
        }
        Spacer().frame(height: 16)

        HStack(spacing: 4) {
            Text("Your benefits")
                .font(.system(size: 13, weight: .medium))
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
        }
        .foregroundStyle(Self.gold.opacity(0.8))
    }

    /// Horizontal space kept clear for the figure, measured from the card's trailing edge.
    private static let textTrailingReserve: CGFloat = 170

    private var tagRow: some View {
        HStack(spacing: 7) {
            Image("LiftTheBullIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 16)
                .foregroundStyle(Self.gold)

            Text("PREMIUM")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.8)
                .foregroundStyle(Self.gold)
        }
        .frame(height: 16)
    }

    /// The intro offer's clock, in the tag row's slot.
    ///
    /// `TimelineView` recomputes from the deadline every second rather than decrementing a stored
    /// value — a counter that ticks itself drifts, and worse, keeps counting while the app is
    /// backgrounded. Same construction as `OfferCountdownBadge` on the paywall, and it shares
    /// that type's formatter so the two can never disagree about what the clock says.
    private func countdown(until deadline: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, deadline.timeIntervalSince(context.date))

            HStack(spacing: 5) {
                Text("INTRO OFFER ENDS IN")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Self.gold)
                    // The one row wide enough to need it on a 375pt phone; see
                    // `textTrailingReserve`. Shrinking the label is preferable to truncating it,
                    // and 0.75 rather than the headline's 0.8 because this row is the widest thing
                    // in the card — at 0.8 it still overran the reserve by a couple of points.
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Text(OfferCountdownBadge.formatted(remaining))
                    .font(.system(size: 11, weight: .heavy).monospacedDigit())
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(Self.gold.opacity(0.16)))
        }
    }

    /// The paywall's own headline, verbatim. A card that promises one thing and opens a screen
    /// promising another is a card the reader has to re-read.
    private var headline: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("SHOW UP.")
                .foregroundStyle(.white)
                .frame(height: 33, alignment: .leading)
            Text("NO GUESSWORK.")
                .foregroundStyle(Self.gold)
                .frame(height: 33, alignment: .leading)
        }
        .font(.bebasNeue(size: 34))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    /// SIZED TO ITS LABEL, not full width. A pill that spans the card reads as the card's own
    /// edge and stops looking pressable; at its natural width it reads as a button sitting on a
    /// surface, which is what it is.
    private var ctaPill: some View {
        Text(trialAvailable ? "Try 7 Days Free" : "Unlock Premium")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Self.pillText)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .background(Capsule().fill(Self.gold))
    }
}

/// The card's rounded rectangle, with an unclipped strip above it.
///
/// WHY NOT JUST A ROUNDED RECTANGLE. The horns are meant to break the top edge and the border,
/// while the bottom and right are meant to be cut by the card and follow its corner — so the
/// figure needs a mask that is open on one side and closed on the others. Adding the strip above
/// the card to the same path does exactly that in one shape, with no second clip and no overlay
/// to keep in sync.
private struct MorePremiumBullMask: Shape {
    let overhang: CGFloat
    let radius: CGFloat
    let inset: CGFloat
    /// How far past the card's sides the unclipped strip reaches.
    ///
    /// THIS WAS THE "PHANTOM EDGE" FIX, and it is now 0 because the cause is gone: `BullGoldBust`
    /// is sized to sit inside the card, so nothing overflows up there to be cut. It mattered when
    /// the asset was wider than the card — the strip used to stop exactly at
    /// the card's width. Above the card that cut the overflow with a hard vertical line sitting
    /// right beside the horn, which read as the card's own edge carrying on upward and slicing
    /// through it. Letting the strip run past means the asset simply fades out up there, which
    /// is what "nothing clips the horns" has to mean when the asset is wider than the card.
    let overshoot: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()

        path.addRoundedRect(
            in: CGRect(
                x: rect.minX + inset,
                y: rect.minY + overhang,
                width: rect.width - inset * 2,
                height: rect.height - overhang - inset
            ),
            cornerSize: CGSize(width: radius, height: radius)
        )

        path.addRect(
            CGRect(
                x: rect.minX - overshoot,
                y: rect.minY,
                width: rect.width + overshoot * 2,
                height: overhang
            )
        )

        return path
    }
}
