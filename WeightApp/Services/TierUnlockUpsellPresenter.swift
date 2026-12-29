//
//  TierUnlockUpsellPresenter.swift
//  WeightApp
//
//  Raises the premium paywall once, ten seconds after a user first sees the Strength tab
//  following the unlock of their starting strength tier, wherever they are by then.
//
//  TWO STEPS (since 1.2.4). The unlock ARMS it (`armAfterUnlock`); the first Strength-tab
//  appearance after that STARTS the ten-second clock (`strengthTabAppeared`). Before, the clock
//  started at the unlock itself, so the paywall could land while the user was still on the
//  Lift tab and had never seen the tier it was selling against. The armed flag is persisted,
//  so a user who unlocks, leaves, and opens the Strength tab days later still gets it then.
//
//  AUDIO. If a Strength insight is playing when the ten seconds are up, the paywall waits for it
//  to finish (or be paused), plus a 1.5s beat. Otherwise the timing is unchanged.
//
//  WHY THIS MOMENT. Unlocking the tier is the first time the app has told the user something
//  about themselves they did not already know, and it is the strongest predictor the funnel has:
//  tier unlock fires at ~16.8% of users and predicts a trial start at 4.6x the base rate (18% vs
//  3.9%, p=1.19e-05) — the same finding that made it a Google Ads conversion proxy. Showing the
//  offer immediately after is showing it at the one point where the product has just proven
//  itself.
//
//  WHY TEN SECONDS AND NOT ZERO. The Strength tab is where the user first reads their tier, and a
//  paywall landing on top of it would read as the app interrupting its own good news to ask for
//  money. Ten seconds is long enough for that to land, short enough that the connection between
//  the two is still obvious.
//
//  WHY A PRESENTER RATHER THAN A SHEET ON `CheckInView`. "Regardless of where they are in the
//  app" is the requirement, and the unlock is detected deep inside the Lift tab. This is the
//  same shape as `TutorialPresenter` — a tiny observable the app root watches so a child view
//  can raise something that covers the whole window. Kept separate from `TutorialPresenter`
//  because it owns a timer and a persisted once-ever guard, neither of which belongs in a
//  coordinator named for tutorials.
//

import Foundation
import Combine

@MainActor
final class TierUnlockUpsellPresenter: ObservableObject {
    static let shared = TierUnlockUpsellPresenter()

    /// Ten seconds after the first post-unlock Strength-tab appearance. See the header.
    static let delay: TimeInterval = 10

    /// Pause between a Strength insight finishing and the paywall, when one was playing.
    static let afterAudioBeat: TimeInterval = 1.5

    /// Watched by `WeightAppApp`, which owns the cover.
    @Published var isPresented = false

    /// ONCE EVER, PERSISTED. `markStartingTierUnlocked` is itself once-ever — its guard on
    /// `hasMetStrengthTierConditions` has no un-set path anywhere in the app — so this is
    /// belt-and-braces rather than the primary mechanism. It exists because the two are
    /// separated by ten seconds and a process boundary: if the schedule were ever moved, or the
    /// unlock re-detected after a reinstall-and-resync, this is what stops a second showing.
    private static let shownKey = "tierUnlockUpsellShown"

    /// Set at the unlock, cleared when the paywall fires. Persisted so the Strength-tab trigger
    /// survives a relaunch between the unlock and the first visit — and a kill DURING the ten
    /// seconds, since it is only cleared at fire time.
    private static let armedKey = "tierUnlockUpsellArmed"

    private var pending: Task<Void, Never>?

    private init() {}

    var hasShown: Bool { UserDefaults.standard.bool(forKey: Self.shownKey) }

    /// Called from the unlock itself. Arms the paywall; nothing is shown yet.
    ///
    /// - Parameter isPremium: subscribers are never armed.
    func armAfterUnlock(isPremium: Bool) {
        guard !isPremium, !hasShown else { return }
        UserDefaults.standard.set(true, forKey: Self.armedKey)
    }

    /// Called whenever the Strength tab appears. Starts the ten-second clock the first time it
    /// appears while armed; a no-op otherwise.
    ///
    /// - Parameter isPremium: checked HERE, not only at arming, because the gap between the
    ///   unlock and the first Strength-tab visit can now be days — long enough to have
    ///   subscribed through some other paywall. A subscriber is disarmed for good.
    func strengthTabAppeared(isPremium: Bool) {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Self.armedKey), !hasShown, pending == nil else { return }
        if isPremium {
            defaults.removeObject(forKey: Self.armedKey)
            return
        }

        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.delay))
            guard !Task.isCancelled else { return }
            // Never over a Strength insight the user is listening to: if one is playing when
            // the ten seconds are up, wait for it to finish (or be paused), then a short beat so
            // the paywall doesn't land on the last word. Not playing = the normal timing.
            if AudioPlayerManager.shared.isPlaying {
                while AudioPlayerManager.shared.isPlaying {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { return }
                }
                try? await Task.sleep(for: .seconds(Self.afterAudioBeat))
                guard !Task.isCancelled else { return }
            }
            guard let self, !self.hasShown else { return }
            UserDefaults.standard.set(true, forKey: Self.shownKey)
            UserDefaults.standard.removeObject(forKey: Self.armedKey)
            self.isPresented = true
        }
    }

    /// `Task.sleep` suspends rather than dies when the app backgrounds, so a user who leaves
    /// mid-window gets the paywall when they return. A user who KILLS the app inside the window
    /// is still armed, so the next Strength-tab visit starts the clock again.
    func dismiss() {
        isPresented = false
    }

    /// Developer menu only.
    func resetForTesting() {
        pending?.cancel()
        pending = nil
        isPresented = false
        UserDefaults.standard.removeObject(forKey: Self.shownKey)
        UserDefaults.standard.removeObject(forKey: Self.armedKey)
    }
}
