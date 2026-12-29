//
//  TierGuideComponents.swift
//  WeightApp
//
//  TIER GUIDE EXPERIMENT — see `TierGuideExperiment` (APIConfig.swift).
//
//  Pieces shared by the two Tier Guide cards. Copied from `TierJourneyOverlay` and
//  `BaselineRevealOverlay` rather than shared with them, so those two stay byte-for-byte what
//  ships when the experiment is off, and deleting this folder cannot break them.
//

import SwiftUI

typealias TierGuideExerciseTiers = [(exercise: TrendsCalculator.FundamentalExercise, e1rm: Double?, tier: StrengthTier)]

enum TierGuideStyle {
    static let cardWidth: CGFloat = 320

    static func shortName(for name: String) -> String {
        switch name {
        case "Overhead Press": return "OH Press"
        case "Bench Press": return "Bench"
        case "Barbell Rows": return "Rows"
        default: return name
        }
    }
}

/// The five-lift checklist: amber with a tick when logged, hollow ring when not. The
/// just-logged lift fades in with a soft glow, as in the shipped cards.
struct TierGuideChecklist: View {
    let exerciseTiers: TierGuideExerciseTiers
    var justLoggedId: UUID? = nil
    var tint: Color = .appAccent
    /// The lift the video is naming right now, lit up while it is said (welcome clip).
    var highlightedId: UUID? = nil

    @State private var revealed = false

    var body: some View {
        HStack(spacing: 10) {
            ForEach(exerciseTiers, id: \.exercise.id) { item in
                let isLogged = item.e1rm != nil
                let isJustLogged = item.exercise.id == justLoggedId
                let isHighlighted = item.exercise.id == highlightedId

                VStack(spacing: 4) {
                    Image(item.exercise.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                        .foregroundStyle(isLogged || isHighlighted ? tint : .white.opacity(0.42))
                        .shadow(color: tint.opacity(isHighlighted ? 0.8 : 0), radius: 8)

                    Text(TierGuideStyle.shortName(for: item.exercise.name))
                        .font(.system(size: 9, weight: isHighlighted ? .semibold : .regular))
                        .foregroundStyle(isHighlighted ? tint : .white.opacity(isLogged ? 0.7 : 0.5))

                    if isLogged {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(tint)
                    } else {
                        Circle()
                            .stroke(.white.opacity(0.4), lineWidth: 1)
                            .frame(width: 8, height: 8)
                    }
                }
                .frame(maxWidth: .infinity)
                .scaleEffect(isHighlighted ? 1.18 : 1.0)
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: isHighlighted)
                .scaleEffect(isJustLogged && !revealed ? 0.8 : 1.0)
                .opacity(isJustLogged && !revealed ? 0.0 : 1.0)
                .background {
                    if isHighlighted {
                        Circle()
                            .fill(tint.opacity(0.22))
                            .frame(width: 48, height: 48)
                            .blur(radius: 10)
                    } else if isJustLogged && revealed {
                        Circle()
                            .fill(tint.opacity(0.15))
                            .frame(width: 40, height: 40)
                            .blur(radius: 8)
                    }
                }
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.4).delay(0.35)) { revealed = true }
        }
    }
}

/// The card's main action. Quiet (outlined) until the card's clip has been played once, then
/// solid — the play button carries the emphasis first, the CTA after. Never disabled.
struct TierGuideCTA: View {
    let label: String
    var color: Color = .appAccent
    let emphasized: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 16, weight: .bold))
                .tracking(1)
                .foregroundStyle(emphasized ? .black : color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background {
                    if emphasized {
                        Capsule().fill(color)
                    } else {
                        Capsule().strokeBorder(color.opacity(0.55), lineWidth: 1.5)
                    }
                }
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.3), value: emphasized)
    }
}

/// The journey card's quiet escape under the CTA: plainly tappable, plainly not the
/// preferred route. Tracked separately from the CTA so the split says where people are.
struct TierGuideSecondaryButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Card chrome shared by both Tier Guide cards: the gradient, border, close button and shadow
/// from `BaselineRevealOverlay`, at the wider Tier Guide width.
struct TierGuideCardChrome: ViewModifier {
    var border: Color = Color.appAccent.opacity(0.3)
    /// nil = no X. The journey card has none: its "Not yet" is the escape, so it can be counted.
    let onClose: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 16)
            .frame(maxWidth: TierGuideStyle.cardWidth)
            .background(
                LinearGradient(colors: [Color(white: 0.14), Color(white: 0.09)],
                               startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 22)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(border, lineWidth: 1)
            )
            .overlay(alignment: .topTrailing) {
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 30, height: 30)
                            .background(Color.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(22)
                }
            }
            .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
            .padding(.horizontal, 24)
    }
}

extension View {
    func tierGuideCard(border: Color = Color.appAccent.opacity(0.3), onClose: (() -> Void)?) -> some View {
        modifier(TierGuideCardChrome(border: border, onClose: onClose))
    }
}
