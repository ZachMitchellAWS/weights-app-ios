//
//  TierGuideRevealCard.swift
//  WeightApp
//
//  TIER GUIDE EXPERIMENT — see `TierGuideExperiment` (APIConfig.swift).
//
//  Stands in for `BaselineRevealOverlay` while the experiment is on: the receipt after a
//  fundamental lift gets its first e1RM (lifts 1-4), and the starting-tier unlock (lift 5).
//
//  Reorganized around the video: clip first, then a compact receipt row (lift, starting
//  e1RM), the checklist, the CTA and Undo. The two-line e1RM explanation the shipped card
//  carries is moved behind a small info button above the number, so it still exists without
//  costing the card its height; saying what the number is and what moves it is otherwise
//  the clip's job.
//
//  BEHAVIOUR IS THE SHIPPED CARD'S: same CTA labels and actions, Undo only on lifts 1-4
//  (see `BaselineRevealOverlay.undoButton` for why never on the unlock), tier name never
//  shown.
//

import SwiftUI

struct TierGuideRevealCard: View {
    let mode: BaselineRevealMode
    let exercise: TrendsCalculator.FundamentalExercise
    let e1rm: Double
    let exerciseTiers: TierGuideExerciseTiers
    let unit: WeightUnit
    let namespace: Namespace.ID

    let onDismiss: () -> Void
    let onNavigateToExercise: (UUID) -> Void
    let onNavigateToStrength: () -> Void
    let onReset: () -> Void

    @AppStorage(TierGuideWatchStore.key) private var watchedRaw = ""
    @State private var showDetails = false
    @State private var player = TierGuidePlayerController()

    private var unlockedTier: StrengthTier? {
        if case .unlocked(let tier) = mode { return tier }
        return nil
    }

    private var accent: Color { unlockedTier?.color ?? .appAccent }

    private var loggedCount: Int { exerciseTiers.filter { $0.e1rm != nil }.count }

    private var clip: TierGuideClip { .forLoggedCount(loggedCount, unlocked: unlockedTier != nil) }

    /// One `Tier Guide Card Choice` per exit: next_up, keep_going, undo, see_tier, close (the X),
    /// or backdrop.
    private func track(_ choice: String) {
        player.trackChoice(choice, clip: clip, surface: .receipt, liftsLogged: loggedCount)
    }

    private var watched: Bool { TierGuideWatchStore.contains(clip, in: watchedRaw) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .onTapGesture {
                    track("backdrop")
                    onDismiss()
                }

            VStack(spacing: 14) {
                TierGuideVideoPanel(clip: clip, surface: .receipt, namespace: namespace,
                                    controller: player, accent: accent)

                receiptRow

                if let tier = unlockedTier {
                    // Separates the receipt row from the unlock title, which otherwise read as
                    // one crowded block.
                    Rectangle()
                        .fill(tier.color.opacity(0.25))
                        .frame(height: 1)
                        .padding(.horizontal, 8)

                    Text("Strength Tier Unlocked")
                        .font(.bebasNeue(size: 24))
                        .foregroundStyle(tier.color)
                }

                TierGuideChecklist(exerciseTiers: exerciseTiers, justLoggedId: exercise.id, tint: accent)

                footer
            }
            .overlay {
                if showDetails {
                    detailsPanel
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .tierGuideCard(border: accent.opacity(0.35), onClose: {
                track("close")
                onDismiss()
            })
        }
        .onAppear {
            AmplitudeService.shared.track(.tierGuideCardShown(
                clip: clip.rawValue, surface: TierGuideSurface.receipt.rawValue, liftsLogged: loggedCount
            ))
        }
    }

    // MARK: - Receipt row

    /// Lift on the left, its starting e1RM on the right. The shipped card's 56pt icon and
    /// 48pt figure, compressed into one line under the video.
    private var receiptRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(exercise.icon)
                .resizable()
                .scaledToFit()
                .frame(width: 36, height: 36)
                .foregroundStyle(accent)

            VStack(alignment: .leading, spacing: 1) {
                Text(unlockedTier != nil ? "STARTING TIER SET" : "STARTING POINT SET")
                    .font(.interSemiBold(size: 9))
                    .tracking(2)
                    .foregroundStyle(accent)
                    // One line, always: wrapping it pushed the row (and the card) taller.
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text(exercise.name.uppercased())
                    .font(.bebasNeue(size: 24))
                    .tracking(1)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Spacer(minLength: 6)

            HStack(alignment: .center, spacing: 5) {
                Text(unit.formatWeightRounded(e1rm))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                VStack(alignment: .leading, spacing: 0) {
                    Text(unit.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("e1RM")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(StrengthTier.elite.color)
                }
            }
        }
        .padding(.horizontal, 4)
        // Small info glyph in the row's top-right corner, floated into the gap above the row
        // so it takes no layout space. The tap target is larger than the glyph.
        .overlay(alignment: .topTrailing) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { showDetails = true }
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("What this number means")
            .offset(x: 10, y: -18)
        }
    }

    // MARK: - Details (behind the info button)

    /// The shipped card's explanation, word for word (see `BaselineRevealOverlay.explanation`
    /// for why each term is named and accented), laid over the whole card. With the card's full
    /// height to work in it is laid out as a small reference sheet rather than two centred lines:
    /// the number itself as the hero, then one labelled block per idea. Tap anywhere to close.
    ///
    /// Always amber, even on the unlock card: this is reference material about e1RM, not part of
    /// the tier reveal, so it does not take the tier colour.
    private var detailsPanel: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(white: 0.08).opacity(0.98))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(Color.appAccent.opacity(0.3), lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 0) {
                // Hero: the lift and its number, larger than on the card.
                HStack(spacing: 12) {
                    Image(exercise.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 44)
                        .foregroundStyle(Color.appAccent)
                    Text(exercise.name.uppercased())
                        .font(.bebasNeue(size: 28))
                        .tracking(1)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(unit.formatWeightRounded(e1rm))
                        .font(.system(size: 52, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(unit.label)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("e1RM")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(StrengthTier.elite.color)
                }
                .padding(.top, 14)

                Rectangle()
                    .fill(Color.white.opacity(0.1))
                    .frame(height: 1)
                    .padding(.vertical, 20)

                detailBlock(eyebrow: "WHAT THIS IS") {
                    Text("This is your starting ")
                        + Text("estimated 1-rep max (e1RM)").foregroundColor(Color.appAccent)
                        + Text(" for \(exercise.name).")
                }

                detailBlock(eyebrow: "HOW IT GROWS") {
                    // Non-breaking space, so "Progress sets" stays one term across a wrap.
                    Text("Move this number up by performing ")
                        + Text("Progress\u{00A0}sets").foregroundColor(Color.appAccent)
                        + Text(".")
                }
                .padding(.top, 18)

                Spacer(minLength: 16)

                Text("Tap anywhere to close")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.35))
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 22)
            .padding(.top, 26)
            .padding(.bottom, 18)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.2)) { showDetails = false }
        }
    }

    /// A small amber label over one sentence of explanation.
    private func detailBlock(eyebrow: String, _ text: () -> Text) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(eyebrow)
                .font(.interSemiBold(size: 10))
                .tracking(2)
                .foregroundStyle(Color.appAccent.opacity(0.85))
            text()
                .font(.inter(size: 17))
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        switch mode {
        case .progress(let nextUp):
            VStack(spacing: 6) {
                if let next = nextUp {
                    TierGuideCTA(label: "NEXT UP: \(TierGuideStyle.shortName(for: next.name).uppercased())",
                                 emphasized: watched) {
                        track("next_up")
                        onDismiss()
                        onNavigateToExercise(next.id)
                    }
                } else {
                    TierGuideCTA(label: "KEEP GOING", emphasized: watched) {
                        track("keep_going")
                        onDismiss()
                    }
                }

                Button {
                    track("undo")
                    onReset()
                } label: {
                    Text("Undo this set")
                        .font(.inter(size: 13))
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)

        case .unlocked(let tier):
            TierGuideCTA(label: "SEE MY STRENGTH TIER", color: tier.color, emphasized: watched) {
                track("see_tier")
                onDismiss()
                onNavigateToStrength()
            }
            .padding(.top, 4)
        }
    }
}
