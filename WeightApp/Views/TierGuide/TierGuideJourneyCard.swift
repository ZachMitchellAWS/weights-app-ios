//
//  TierGuideJourneyCard.swift
//  WeightApp
//
//  TIER GUIDE EXPERIMENT — see `TierGuideExperiment` (APIConfig.swift).
//
//  Stands in for `TierJourneyOverlay`'s `.intro` and `.progress` modes while the experiment
//  is on: the welcome card after onboarding, the same card on every cold launch until the
//  starting tier unlocks, and the card the Lift-tab widget reopens.
//
//  BEHAVIOUR IS THE SHIPPED CARD'S. When it appears is still `evaluateTierJourney`'s call;
//  the CTA branches and what they do are copied from `TierJourneyOverlay.ctaButton`, including
//  the relaunch-race case where `.intro` arrives with lifts already logged.
//
//  New here: the video; "READY TO LIFT" in place of "LET'S GO"; no X — instead a quiet
//  "Not yet" under the CTA, so every exit is a choice we can count (`Tier Guide Card Choice`:
//  ready / not_yet / backdrop); and the checklist lighting each lift while the welcome
//  video names it (`TierGuideClip.liftCues`).
//
//  `.completion` (later tier-ups) is never routed here — it stays on `TierJourneyOverlay`.
//

import SwiftUI

struct TierGuideJourneyCard: View {
    let mode: TierJourneyMode
    let exerciseTiers: TierGuideExerciseTiers
    let surface: TierGuideSurface
    let namespace: Namespace.ID
    let onDismiss: () -> Void
    /// "Not yet": dismiss without the log-set flash.
    let onNotYet: () -> Void
    let onNavigateToExercise: (UUID) -> Void

    @AppStorage(TierGuideWatchStore.key) private var watchedRaw = ""
    @State private var player = TierGuidePlayerController()
    @State private var highlightedLift: UUID?
    @State private var cues: [TierGuideLiftCue] = []

    private var loggedCount: Int { exerciseTiers.filter { $0.e1rm != nil }.count }

    private var clip: TierGuideClip { .forLoggedCount(loggedCount) }

    private var nextUnlogged: TrendsCalculator.FundamentalExercise? {
        exerciseTiers.first(where: { $0.e1rm == nil })?.exercise
    }

    private var watched: Bool { TierGuideWatchStore.contains(clip, in: watchedRaw) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.7)
                .ignoresSafeArea()
                .onTapGesture {
                    track("backdrop")
                    onDismiss()
                }

            VStack(spacing: 14) {
                TierGuideVideoPanel(clip: clip, surface: surface, namespace: namespace,
                                    controller: player,
                                    onPlaybackTime: { time in
                    let id = TierGuideLiftCue.active(in: cues, at: time)
                    if id != highlightedLift { highlightedLift = id }
                })

                VStack(spacing: 6) {
                    Text(loggedCount == 0 ? "Unlock Your Starting Tier" : "\(loggedCount) of 5 Lifts Logged")
                        .font(.bebasNeue(size: 24))
                        .foregroundStyle(Color.appAccent)

                    Text(loggedCount == 0
                         ? "One set of each lift. Any weight, any effort."
                         : "One set of the next lift, whenever you're ready.")
                        .font(.inter(size: 13))
                        .foregroundStyle(.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                }

                TierGuideChecklist(exerciseTiers: exerciseTiers, highlightedId: highlightedLift)
                    .padding(.vertical, 2)

                VStack(spacing: 8) {
                    cta
                    TierGuideSecondaryButton(label: "Not yet") {
                        track("not_yet")
                        onNotYet()
                    }
                }
                .padding(.top, 8)
            }
            .tierGuideCard(onClose: nil)
        }
        .task(id: clip) { cues = clip.liftCues }
        .onAppear {
            AmplitudeService.shared.track(.tierGuideCardShown(
                clip: clip.rawValue, surface: surface.rawValue, liftsLogged: loggedCount
            ))
        }
    }

    private func track(_ choice: String) {
        player.trackChoice(choice, clip: clip, surface: surface, liftsLogged: loggedCount)
    }

    @ViewBuilder
    private var cta: some View {
        // Same branches as `TierJourneyOverlay.ctaButton` (see the relaunch-race note there):
        // with a lift still to do, name it and go there; with nothing logged, "Ready to lift"
        // just dismisses and `onDismiss` flashes the log-set inputs.
        if loggedCount > 0, let next = nextUnlogged {
            TierGuideCTA(label: "NEXT UP: \(TierGuideStyle.shortName(for: next.name).uppercased())",
                         emphasized: watched) {
                track("ready")
                onDismiss()
                onNavigateToExercise(next.id)
            }
        } else if loggedCount == 0 {
            TierGuideCTA(label: "READY TO LIFT", emphasized: watched) {
                track("ready")
                onDismiss()
            }
        }
    }
}
