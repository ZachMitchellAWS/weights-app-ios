//
//  SessionPremiumPlaceholder.swift
//  WeightApp
//
//  What a free user sees on the Session tab.
//
//  Deliberately NOT the blur-and-lock treatment used elsewhere. Blurring hides the one
//  thing that would sell this — a draft is a genuinely nice-looking object, and the
//  fastest way to explain Sessions is to let someone read one. So the sample is shown
//  fully legible, plainly marked as a sample, and the tab sells itself by demonstration
//  rather than by obstruction.
//
//  The sample uses the real draft card's vocabulary — same effort tiles, same per-lift
//  reasoning — so what a user gets after upgrading is recognisably the thing they were
//  shown. It deliberately omits the real card's "Built 9:41 AM" marker: that timestamp
//  earns its place by telling you a real draft is current, and inventing one here would
//  be a small fiction in service of nothing.
//
//  The screen is hero → sample → CTA, with nothing between. The sample is the argument;
//  feature bullets sitting under it only restated what it had already demonstrated, and
//  more weakly.
//
//  DRESSED AS PREMIUM, 2026-12-10. Same three parts, now in the language the app's other premium
//  surfaces speak — the paywall, the More tab card: a tracked gold eyebrow, a two-line Bebas
//  headline with its second line in gold, the sample sitting in gold light, and the gradient
//  button the Session tab's own primary actions use. It read before as a feature explainer with
//  a button under it; the content was right and the presentation was ordinary.
//
//  The previous version is in git; the structure and copy are unchanged, so reverting is a
//  styling revert only.
//

import SwiftUI

struct SessionPremiumPlaceholder: View {
    let onUpgrade: () -> Void

    @State private var glow = false
    /// Resolved once, for the caption under the button. Defaults to the trial wording, as the
    /// More tab card does: that is what nearly every reader is eligible for, and a caption that
    /// changes its mind a second after appearing reads as broken.
    @State private var trialAvailable = true

    private static let gold = Color.appAccent

    var body: some View {
        VStack(spacing: 22) {
            hero

            SessionSampleCard(saturated: true)
                .sessionShowcaseGlow(glow)

            cta
        }
        .onAppear { glow = true }
        .task {
            let context = await IntroOfferService.shared
                .pricingContext(purchaseService: PurchaseService.shared)
            trialAvailable = context.trial.isAvailable
        }
    }

    // MARK: - Hero

    private var hero: some View {
        VStack(spacing: 12) {
            // THE FEATURE'S NAME, AS A STATUS LINE. The old hero opened on a pulsing sparkle in a
            // circle, which said "something magic" without saying what. The name does that job,
            // and the sparkle survives as its glyph.
            SmartSessionsEyebrow()

            // The paywall's headline construction — two Bebas lines, the second in gold — with
            // this tab's own promise. Same words as before; a premium face on them.
            VStack(spacing: 0) {
                Text("SHOW UP.")
                    .foregroundStyle(.white)
                Text("WE\u{2019}LL PICK.")
                    .foregroundStyle(Self.gold)
            }
            .font(.bebasNeue(size: 46))
            .lineSpacing(0)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            // "How hard to push them" is what the effort levels actually are — "how to
            // do them" implied form or technique coaching, which this does not do. The
            // credibility claim is the tail, and the sample below is what backs it up.
            //
            // Two authored lines rather than one wrapping string: the break belongs after
            // the comma, so the claim and its basis each get their own line instead of
            // breaking wherever the width happens to land.
            VStack(spacing: 2) {
                Text("Which lifts and how hard to push them,")
                Text("based on your recent training.")
            }
            .font(.system(size: 14))
            .foregroundStyle(.white.opacity(0.62))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .sessionHeroLight()
    }

    // MARK: - CTA

    private var cta: some View {
        VStack(spacing: 10) {
            Button(action: onUpgrade) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .bold))
                    Text("Unlock Smart Sessions")
                        .font(.interSemiBold(size: 17))
                }
                .foregroundStyle(Color(white: 0.07))
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                // THE SESSION TAB'S OWN BUTTON GRADIENT, so the button that sells Sessions and
                // the buttons inside Sessions are visibly the same object.
                .background(
                    LinearGradient(
                        colors: [ProgramMockView.ctaTop, ProgramMockView.ctaBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipShape(Capsule())
                // A top-edge highlight, the detail that makes a gold fill read as metal rather
                // than paint.
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(colors: [.white.opacity(0.45), .clear],
                                           startPoint: .top, endPoint: .center),
                            lineWidth: 1
                        )
                )
                .shadow(color: Self.gold.opacity(0.35), radius: 16, y: 6)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            // NO LOCK GLYPH. The old button led with a padlock, which made the one action on the
            // screen read as a refusal. The sparkle is the feature's own mark.

            // THE OFFER, WHEN THERE IS ONE. "Logging your lifts is always free" reassured but did
            // not invite; the trial line does both — nothing to pay today — and the reassurance
            // returns for anyone who has already used their trial.
            Text(trialAvailable ? "Free for 7 days. Cancel anytime." : "Logging your lifts is always free.")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)
        }
    }
}

// MARK: - Shared with `SessionTierPrerequisite`

// The Session tab's two "not yet" screens — locked, and waiting on a baseline — share these, so
// they stay one design rather than two that drift.

/// "✦ SMART SESSIONS" in a gold capsule: the feature's name, as the first thing read.
struct SmartSessionsEyebrow: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .bold))
            Text("SMART SESSIONS")
                .font(.system(size: 11, weight: .heavy))
                .tracking(1.8)
        }
        .foregroundStyle(Color.appAccent)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.appAccent.opacity(0.12)))
        .overlay(Capsule().strokeBorder(Color.appAccent.opacity(0.35), lineWidth: 1))
    }
}

extension View {
    /// A wash of gold from above, behind a hero — the same light the More tab's card and the
    /// paywall hero sit in. Behind, not over: nothing is tinted except the black.
    func sessionHeroLight() -> some View {
        background(
            RadialGradient(
                colors: [Color.appAccent.opacity(0.16), .clear],
                center: .top,
                startRadius: 0,
                endRadius: 220
            )
            .padding(.horizontal, -40)
            .padding(.top, -60)
            .allowsHitTesting(false)
        )
    }

    /// A soft, slowly breathing gold bloom behind the sample card, so it reads as the object being
    /// presented rather than one more grey panel. `on` is flipped once on appear by the caller.
    ///
    /// Scoped with `.animation(_:value:)`, never a bare repeating `withAnimation`: these screens
    /// sit under a branch that swaps as sync lands, and a transaction-wide repeating animation
    /// once produced a ghosted second copy of the card, pulsing forever.
    func sessionShowcaseGlow(_ on: Bool) -> some View {
        background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.appAccent.opacity(0.18))
                .blur(radius: 28)
                .scaleEffect(on ? 1.02 : 0.97)
                .opacity(on ? 1 : 0.7)
                .animation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true), value: on)
        )
    }
}
