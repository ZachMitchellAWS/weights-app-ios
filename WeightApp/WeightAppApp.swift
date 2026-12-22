//
//  WeightAppApp.swift
//  WeightApp
//
//  Created by Zach Mitchell on 1/13/26.
//

import SwiftUI
import SwiftData
import Sentry
import FirebaseCore
import FirebaseAnalytics

// Needed in EVERY configuration: `BullAsset.prewarm()` below runs in release builds too. (It was
// once DEBUG-only, when the only use was validating the muscle data at launch — that validation
// is still DEBUG-only, but the import can't be.) `MuscleActivation` deliberately does not import
// the package itself — it takes the set of legal region ids as a parameter, which is what keeps
// the anatomy data decoupled from the renderer.
import BullMuscleMap

@main
struct WeightAppApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var authViewModel = AuthViewModel()
    @State private var showSplash = true
    @State private var showWelcome = true
    @State private var initialExerciseId: UUID? = nil
    @State private var showOnboarding = true
    @State private var showUpsell = false
    @State private var showOnboardingTutorial = false
    @AppStorage("hasSeenOnboardingTutorial") private var hasSeenOnboardingTutorial = false
    @AppStorage("hasSeenLiftTutorialAfterTierUnlock") private var hasSeenLiftTutorialAfterTierUnlock = false
    @ObservedObject private var tutorialPresenter = TutorialPresenter.shared
    /// Raises the paywall ten seconds after the starting strength tier unlocks. Owned here
    /// rather than by the Lift tab because the requirement is "wherever they are by then" —
    /// the unlock is detected inside `CheckInView`, but the user may well have navigated away
    /// in the intervening seconds.
    @ObservedObject private var tierUnlockUpsell = TierUnlockUpsellPresenter.shared
    @ObservedObject private var paywallLink = PaywallLinkPresenter.shared
    /// Watched here only to clear the post-onboarding paywall on a notification tap — see the
    /// `onChange` on it below. `ContentView` still owns the actual landing.
    @ObservedObject private var notificationRouter = NotificationRouter.shared
    @State private var transactionListenerTask: Task<Void, Error>?

    let modelContainer: ModelContainer

    init() {
        // Initialize Sentry
        SentrySDK.start { options in
            options.dsn = "https://73f9a7fbe9001ee3fcbb9247a04f7803@o4511134320033792.ingest.us.sentry.io/4511134323638272"
            options.enableAutoSessionTracking = true
            options.enableAppHangTracking = true
            options.enableMetricKit = true
            #if DEBUG
            options.debug = true
            #endif
            options.environment = APIConfig.environment
        }

        // Initialize Firebase for Google Ads conversion tracking — PRODUCTION ONLY.
        //
        // Not configuring it at all is the only thing that stops `first_open`.
        // `first_open` is an AUTOMATIC Firebase event: the SDK emits it during startup,
        // the app never logs it, and so `AnalyticsService.envName()`'s `_staging` suffix —
        // which keeps every event we DO log out of the production conversion actions —
        // cannot touch it. `Analytics.setAnalyticsCollectionEnabled(false)` after
        // `configure()` is likewise too late; it is racing the event it means to suppress.
        //
        // That mattered because staging and production are indistinguishable to Firebase:
        // one project, one GoogleService-Info.plist, and `APP_BUNDLE_ID_SUFFIX` is empty in
        // BOTH xcconfigs, so both resolve to `io.anthroverse.WeightApp`. Every simulator run,
        // device build and TestFlight install was firing an unsuffixed `first_open` into the
        // property Google Ads optimises against — and every delete-and-reinstall fired
        // another, since a reinstall mints a new app instance id.
        //
        // Nothing is lost by going dark on staging. Firebase here is *only* Google Ads
        // conversion tracking (see AnalyticsService); product analytics is Amplitude, which
        // is already keyed per build config. Push is APNs via AppDelegate, not FCM, so it is
        // unaffected — FirebaseMessaging is not even a dependency.
        //
        // The alternative — a staging bundle-id suffix and a second Firebase app — is
        // cleaner in the abstract and costs new provisioning profiles plus an App Store
        // Connect entry, to preserve data that has no reader.
        if AnalyticsService.isEnabled {
            FirebaseApp.configure()
            Analytics.setDefaultEventParameters(["environment": APIConfig.environment])
        }

        // Initialize Amplitude product analytics. Key is injected per build config
        // (AMPLITUDE_API_KEY → Info.plist), so staging/production hit separate
        // Amplitude projects; no-ops if the key is unset.
        AmplitudeService.shared.configure()

        // Clear stale keychain tokens on fresh install.
        // UserDefaults is wiped on uninstall but Keychain persists,
        // so if the flag is missing we know this is a new install.
        let hasLaunchedKey = "hasLaunchedBefore"
        if !UserDefaults.standard.bool(forKey: hasLaunchedKey) {
            KeychainService.shared.clearTokens()
            UserDefaults.standard.set(true, forKey: hasLaunchedKey)
        }

        // Lock to portrait orientation
        AppDelegate.orientationLock = .portrait

        // Create the model container
        do {
            modelContainer = try ModelContainer(
                for: Exercise.self, LiftSet.self, UserProperties.self,
                Estimated1RM.self, EntitlementGrant.self, SetPlan.self,
                AccessoryGoalCheckin.self, ExerciseGroup.self,
                migrationPlan: AppMigrationPlan.self
            )
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
         }

        // Restore Sentry user identity from Keychain if logged in
        if let userId = KeychainService.shared.getUserId() {
            let sentryUser = Sentry.User(userId: userId)
            SentrySDK.setUser(sentryUser)
            AmplitudeService.shared.identify(userId: userId)
        }
    }

    /// Settles a pending paywall link once the app can show it: after the splash, the request is
    /// honoured if the user is signed in, past onboarding and not premium, and dropped otherwise.
    /// See `PaywallLinkPresenter` for why it is dropped rather than held.
    ///
    /// WAITS FOR `.active` AS WELL AS THE SPLASH. A link tapped in Mail with the app already running
    /// arrives while the scene is still coming back to the foreground, and a full-screen cover
    /// raised in that window can be silently dropped. The short delay after `.active` is margin for
    /// the same reason. The `.active` handler below calls this again, so nothing is lost by waiting.
    ///
    /// THE POST-ONBOARDING PAYWALL COUNTS AS "PAST ONBOARDING". A reader who left it for Mail and
    /// tapped the welcome email's CTA used to land straight back on it: it sits inside the
    /// post-auth flow, which read as mid-onboarding, so the link was dropped. Now the link is
    /// honoured there too, and that screen is swapped for the tab view underneath the link's own
    /// paywall, which always carries an X. Dismissing it leaves them in the app. Kept while the
    /// post-onboarding paywall has its own fading X, in case that X is removed again.
    private func resolvePaywallLinkIfReady() {
        guard !showSplash, scenePhase == .active else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            let onPostOnboardingPaywall = isOnPostOnboardingPaywall
            let presented = paywallLink.resolve(
                signedIn: authViewModel.isAuthenticated,
                pastOnboarding: !authViewModel.showPostAuthFlow || onPostOnboardingPaywall,
                premium: isPremiumNow()
            )
            // Under the cover, so no animation: the reader sees only the new paywall arrive.
            if presented && onPostOnboardingPaywall {
                authViewModel.completePostAuthFlow()
            }
        }
    }

    /// The new user's post-onboarding paywall is on screen: signed in, onboarding finished, the
    /// post-auth flow not yet ended. The welcome email's paywall link replaces it with the link's
    /// own paywall (`resolvePaywallLinkIfReady`); a notification tap or the `open=lift` link clears
    /// it (the `onChange` on `notificationRouter.pendingDestination`).
    private var isOnPostOnboardingPaywall: Bool {
        authViewModel.isAuthenticated
            && authViewModel.showPostAuthFlow
            && authViewModel.isNewUser
            && !showOnboarding
    }

    /// `https://liftthebull.io/app?open=lift`: "take me into the app", from the free welcome email
    /// (`welcome-free`, 1.2.3+). Routed exactly like a notification tap — the Lift tab destination
    /// — so it clears the post-onboarding paywall through the same `onChange` and `ContentView`
    /// lands on the Lift tab. Bare `/app` and `?open=paywall` are untouched. Delivered through both
    /// `onOpenURL` and the browsing activity at times; setting the same destination twice is
    /// harmless.
    private static func routeLiftLink(_ url: URL) {
        guard url.path == "/app" || url.path.hasPrefix("/app/") else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "open" })?.value == "lift" else { return }
        NotificationRouter.shared.pendingDestination = .liftTab
    }

    /// The same premium test every gated surface uses, overrides included — read from the store
    /// directly because the app root has no `@Query`.
    private func isPremiumNow() -> Bool {
        if FreeOverride.isEnabled { return false }
        if PremiumOverride.isEnabled { return true }
        let grants = (try? modelContainer.mainContext.fetch(FetchDescriptor<EntitlementGrant>())) ?? []
        return EntitlementGrant.isPremium(grants)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                Group {
                    if authViewModel.isAuthenticated {
                        if authViewModel.showPostAuthFlow {
                            if authViewModel.isNewUser {
                                // Onboarding, then the upsell, then the tab view.
                                //
                                // Restored from the block that was preserved here while it
                                // was disabled. Two deviations from that block, both
                                // deliberate:
                                //
                                // 1. The `OnboardingView` call keeps the arguments it
                                //    gained while the upsell was off — `isDevelopmentPreview`
                                //    and the `onboardingCompleted` event. The preserved copy
                                //    predates both, and pasting it back verbatim would have
                                //    silently dropped them.
                                // 2. The tutorial-popup chain is NOT revived. It guarded on
                                //    `tutorialPopupEnabled`, which is not declared anywhere,
                                //    and it set `showOnboardingTutorial`, which nothing
                                //    renders any more — the live tutorial goes through
                                //    `TutorialPresenter`. The tutorial is also switched off
                                //    by a later decision than the one that wrote this block.
                                //
                                // `showOnboarding` is the gate between the two steps, so
                                // finishing onboarding no longer ends the post-auth flow —
                                // the upsell's own completion does.
                                if showOnboarding {
                                    OnboardingView(isDevelopmentPreview: authViewModel.isOnboardingDebugPreview) {
                                        authViewModel.markOnboardingComplete()
                                        AnalyticsService.logOnboardingComplete()
                                        AmplitudeService.shared.track(.onboardingCompleted)
                                        withAnimation(.easeInOut(duration: 0.4)) {
                                            showOnboarding = false
                                        }
                                    }
                                    .transition(.opacity)
                                } else {
                                    // POST-ONBOARDING ONLY. Every other entry point uses
                                    // `UpsellView`, because those are reached by tapping a
                                    // specific locked feature and its carousel opens on that
                                    // feature via `initialPage`. There is nothing to deep-link
                                    // to here — a user arriving straight out of onboarding has
                                    // not tapped anything — which is why this screen can be a
                                    // single scrolling story instead.
                                    //
                                    // Third state for this slot. It shipped in 1.1.5
                                    // (2026-10-01), was reverted to `UpsellView` on 2026-10-09
                                    // because ~60% of users were reaching the paywall and
                                    // neither converting nor dismissing, and is restored here
                                    // now that the dismissal has been rebuilt: "Not now" was a
                                    // 15pt label between two hairlines and is now a full-width
                                    // outlined button matching the CTA. Both paywalls carry
                                    // that change, so this is the design question on its own
                                    // rather than the design plus a missing exit.
                                    // `IntroOfferPaywallView`, replacing `FirstWeekPaywallView` as of the
                        // repricing. This slot now carries the introductory offer, so the
                        // 72-hour window opens on precisely the surface it was designed for —
                        // the clock runs from account creation, so a reader arriving here
                        // straight out of onboarding has almost all of it left.
                        //
                        // The screen decides promotional vs standard itself, so there is
                        // nothing to branch on here. An existing user replaying onboarding from
                        // the Developer menu will correctly see the standard price, because
                        // their account creation date is months old.
                        //
                        // `FirstWeekPaywallView` is kept, unreferenced except for its own
                        // Developer row: it is the design every conversion number before this
                        // release was measured against, and the only honest comparison if the
                        // new one underperforms.
                        //
                        // FOURTH STATE, AND THE FIRST ONE NOT SHIPPED TO EVERYONE AT ONCE.
                        // `BodyMapPaywallView` (2026-12-02) leads with the muscle map instead of
                        // with a described session — it can, because every built-in exercise is
                        // now mapped across muscle-map v3's 37 regions, which was not true for
                        // any previous version of this slot.
                        //
                        // STAGING ONLY until it is explicitly promoted. A paywall is the one
                        // screen where being wrong costs revenue directly rather than costing a
                        // retry, and the three states before this one were each shipped whole
                        // and judged afterwards — one of them had to be reverted eight days
                        // later. This mirrors `OnboardingView`'s `devScreens` / `realScreens`
                        // split, which exists for the same reason.
                        //
                        // THE SPLIT MOVED TO `PremiumPaywall`, which now carries it for every CTA
                        // in the app rather than for this slot and the More tab header separately.
                        // The gate and its reasoning are unchanged; promoting is one line there.
                        PremiumPaywall(source: .postOnboarding) { _ in
                            withAnimation(.easeInOut(duration: 0.4)) {
                                authViewModel.completePostAuthFlow()
                            }
                        }
                        .transition(.opacity)
                                }
                            } else {
                                WelcomeBackView {
                                    withAnimation(.easeInOut(duration: 0.4)) {
                                        authViewModel.completePostAuthFlow()
                                    }
                                }
                                .transition(.opacity)
                            }
                        } else {
                            ContentView(authViewModel: authViewModel, initialExerciseId: initialExerciseId)
                                .transition(.opacity)
                                .onAppear {
                                    initialExerciseId = nil
                                }
                        }
                    } else {
                        if showWelcome {
                            // PROMOTED 2026-12-04, replacing `WelcomeView` — the logo, "Strength
                            // Tracker" and four bullets. The new screen leads with the muscle map,
                            // which is the thing the app can do that nothing else can, and drops
                            // the bullets and the staggered entrance entirely: the button is on
                            // screen in the first frame.
                            //
                            // `WelcomeView` IS STILL HERE AND STILL BUILDS. Reverting is swapping
                            // the type name back on this line; nothing else refers to either. It
                            // is also reachable from More -> Developer -> Flows & Previews, so the
                            // two can be compared without editing code.
                            WelcomeViewV2(onContinue: {
                                withAnimation(.easeInOut(duration: 0.4)) {
                                    showWelcome = false
                                }
                            }, splashVisible: showSplash)
                            .transition(.opacity)
                        } else {
                            // STRAIGHT TO SIGN-UP as of 2026-12-04. A full-screen safety
                            // disclaimer used to sit here, between the welcome screen and this
                            // one, and everybody had to dismiss it before they could make an
                            // account. The same content is now a sheet behind "Safety info" in
                            // `AuthView`'s legal line, and the acknowledgement it carried is in
                            // that line — above the button that actually constitutes agreeing.
                            AuthView(authViewModel: authViewModel)
                                .transition(.opacity)
                        }
                    }
                }
                .animation(.easeInOut(duration: 0.4), value: authViewModel.isAuthenticated)
                .animation(.easeInOut(duration: 0.4), value: authViewModel.showPostAuthFlow)
                .animation(.easeInOut(duration: 0.4), value: showOnboarding)
                .animation(.easeInOut(duration: 0.4), value: showUpsell)
                .animation(.easeInOut(duration: 0.4), value: showWelcome)
                .preferredColorScheme(.dark)
                .opacity(showSplash ? 0 : 1)
                .ignoresSafeArea(.keyboard)

                if showSplash {
                    SplashView()
                        .transition(.opacity)
                        .zIndex(1)
                }

                if tutorialPresenter.showLiftTutorial,
                   let resource = ResourceCatalog.all.first {
                    OnboardingTutorialPopup(resource: resource) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            tutorialPresenter.showLiftTutorial = false
                        }
                        // Once the tour card closes (watched or skipped), point the
                        // user at where they can find it again. Slight delay so it
                        // sequences after the tutorial's exit animation.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                tutorialPresenter.showResourcesHint = true
                            }
                        }
                    }
                    .transition(.opacity)
                    .zIndex(2)
                }

                if tutorialPresenter.showResourcesHint {
                    ResourcesHintPopup(resource: ResourceCatalog.all.first) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            tutorialPresenter.showResourcesHint = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(3)
                }
            }
            // A COVER, NOT AN OVERLAY IN THE ZSTACK ABOVE. The two popups above are small cards
            // over a scrim and sit happily in the stack; this is a full paywall that must cover
            // the tab bar and the status-bar area, which an overlay inside the stack does not.
            //
            // Attached to the ZStack rather than to any branch inside it, so it is reachable
            // from every tab and from the post-auth flow alike — "regardless of where they are
            // in the app" is the requirement, and the unlock that schedules it happens on the
            // Lift tab ten seconds earlier, by which time they may be anywhere.
            .fullScreenCover(isPresented: $tierUnlockUpsell.isPresented) {
                // Through the presenter like every other surface. This one is unprompted rather
                // than tapped, which is why `tierUnlock` keeps its own funnel row — but there is no
                // reason for it to show a different DESIGN from the paywall a tap would open.
                PremiumPaywall(source: .tierUnlock) { _ in
                    tierUnlockUpsell.dismiss()
                }
            }
            // A universal link that asked for the paywall — see `PaywallLinkPresenter`. Same
            // placement as the cover above, for the same reason: it has to sit over every tab.
            .fullScreenCover(isPresented: $paywallLink.isPresented) {
                PremiumPaywall(source: paywallLink.source) { _ in
                    paywallLink.dismiss()
                }
            }
            .onAppear {
                // Initialize user samples on first launch
                UserSamples.shared.initializeIfNeeded()

                // Sync per-user Amplitude properties (cohorts, app version/build, language/locale/timezone)
                AmplitudeService.shared.syncUserProperties()

                // Wire up ModelContainer/Context for SyncService, AuthViewModel, and EntitlementsService
                SyncService.shared.setModelContainer(modelContainer)
                let context = modelContainer.mainContext
                authViewModel.setModelContext(context)
                EntitlementsService.shared.setModelContext(context)

                // THE MUSCLE DATA IS CHECKED HERE, LOUDLY, AND ONLY IN DEBUG.
                //
                // `muscle_involvement.json` is the app's first bundled JSON, and the project uses
                // a synchronized root group — so the file's membership in Copy Bundle Resources
                // is inferred by Xcode rather than declared by anyone. If that inference fails,
                // every exercise maps to nothing and the figure simply never lights, which looks
                // exactly like a rendering bug. This turns that into a sentence naming the cause.
                //
                // The unmapped count is reported, not failed. All 137 are mapped as of map v3,
                // so the useful signal now is a NON-zero count: it means a newly added exercise
                // has no muscle data yet. This also catches the reverse — a muscle-map drop that
                // adds or renames regions makes previously-legal ids illegal, and that is
                // reported by name rather than as a dark figure.
                #if DEBUG
                let muscleCheck = MuscleActivation.validate(
                    knownRegionIDs: Set(BullAsset.regions.map(\.id))
                )
                if !muscleCheck.problems.isEmpty {
                    print("⚠️ muscle_involvement.json — \(muscleCheck.problems.count) problem(s):")
                    muscleCheck.problems.prefix(25).forEach { print("   \($0)") }
                    if muscleCheck.problems.count > 25 {
                        print("   …and \(muscleCheck.problems.count - 25) more")
                    }
                    assertionFailure("muscle_involvement.json is invalid — see console")
                } else {
                    print("✅ muscle_involvement.json valid — "
                          + "\(muscleCheck.unmapped) of \(Exercise.builtInTemplates.count) "
                          + "exercises still have no muscles")
                }
                #endif

                // Seed set plan, exercise and group defaults
                SeedService.seedSetPlans(context: context)

                // Separate call because it is the one part of set-plan seeding that TALKS to the
                // backend, and so is gated on the initial sync having finished. Seeding itself is
                // purely local and safe at any time; defaulting the active plan is not, because a
                // nil active plan on an unsynced device means "not fetched yet", not "none".
                SyncService.shared.applyActiveSetPlanDefaultIfNeeded(context: context)

                // EXERCISES SEEDED AT LAUNCH, which they were not before.
                //
                // `seedExercises` only ever ran from a debug button in More, so a built-in added
                // in a release reached fresh installs and nobody else — with no error anywhere.
                // The initial sync could not deliver it either: it returns early once
                // `syncComplete` is set, and even when it does run, its create-defaults branch
                // fires only if the backend is EMPTY. An existing account has 132 rows up there,
                // so it takes the import branch, which writes back only what is already there.
                //
                // Safe to run every launch: it matches on the reserved exercise id, so it
                // inserts only what is genuinely absent, and on rows that already exist it
                // rewrites nothing but the template-derived fields — name, icon, load type,
                // movement type. Notes, weight increment, barbell weight and the e1RM cache are
                // untouched, and custom exercises are never looked at.
                SyncService.shared.queueExerciseUpserts(
                    SeedService.seedExercises(context: context)
                )

                // THE PATH BY WHICH "YOUR LIFTS" REACHES EXISTING USERS.
                //
                // This call already created the group locally for everyone — it runs on every
                // launch and is gated on neither `syncComplete` nor authentication. What was
                // missing is anything telling the sync layer a group had appeared, so it never
                // left the device. `createAndSyncDefaultGroups`, the only code that pushes
                // groups up, sits inside `performInitialSync`, which returns immediately for
                // anyone who already has an account.
                //
                // Queueing rather than pushing is deliberate: this runs before the
                // `isAuthenticated` check below, so a direct upsert would fail for a signed-out
                // user and be lost. The queue is drained a few lines down and on every
                // subsequent launch, so a failure here simply retries rather than stranding
                // anyone.
                SyncService.shared.queueGroupUpserts(
                    SeedService.seedGroups(context: context)
                )

                // AFTER `seedGroups`, NOT WITH THE OTHER CONTEXT INJECTIONS ABOVE.
                //
                // The Body tab's Your Lifts reads the real `ExerciseGroup`, and `setModelContext`
                // immediately refreshes from it. Wiring this up before seeding would read a store
                // where the group does not exist yet on a first launch, publish an empty list, and
                // leave the figure's Coverage blank until something else happened to refresh it.
                BodyLiftBasket.shared.setModelContext(context)

                // Refresh currentE1RMLocalCache from 12 months of Estimated1RM data
                do {
                    let cacheRefreshCutoff = Calendar.current.date(byAdding: .month, value: -12, to: Date())!
                    let e1rmDescriptor = FetchDescriptor<Estimated1RM>(
                        predicate: #Predicate { !$0.deleted && $0.createdAt >= cacheRefreshCutoff }
                    )
                    let allE1RMs = try context.fetch(e1rmDescriptor)
                    let grouped = Dictionary(grouping: allE1RMs.filter { $0.exercise != nil }) { $0.exercise!.id }
                    for (exerciseId, records) in grouped {
                        guard let maxRecord = records.max(by: { $0.value < $1.value }) else { continue }
                        if let exercise = records.first(where: { $0.exercise?.id == exerciseId })?.exercise {
                            exercise.currentE1RMLocalCache = maxRecord.value
                            exercise.currentE1RMDateLocalCache = maxRecord.createdAt
                        }
                    }
                    try context.save()
                } catch {
                    print("Failed to refresh currentE1RMLocalCache: \(error)")
                }

                // Start listening for StoreKit transaction updates (renewals, etc.)
                transactionListenerTask = PurchaseService.shared.listenForTransactions()

                // Process any pending sync operations on app launch
                if authViewModel.isAuthenticated {
                    Task {
                        await SyncService.shared.processRetryQueue()
                        await SyncService.shared.processUserPropertiesRetryQueue()
                        await SyncService.shared.processLiftSetRetryQueue()
                        await SyncService.shared.processEstimated1RMRetryQueue()
                        await SyncService.shared.processPlanRetryQueue()
                        await SyncService.shared.processGroupRetryQueue()
                        await SyncService.shared.processAccessoryGoalCheckinRetryQueue()

                        // Sync device metadata (timezone/locale/language) to backend if changed
                        await SyncService.shared.syncDeviceMetadataIfNeeded()

                        // Retry the onboarding-complete push if it failed offline at completion time
                        await SyncService.shared.syncOnboardingCompleteIfNeeded()

                        // Same, for the first-Lift-tab arrival captured while offline
                        await SyncService.shared.syncFirstLiftTabSeenIfNeeded()

                        // Push newly-added built-in set plans to the backend. Same shape as
                        // its neighbours: runs every launch, no-ops unless the catalog
                        // version moved. It lives HERE rather than in `performInitialSync`
                        // because that returns early once sync is complete — so an existing
                        // install, the only cohort that needs this, would never reach it.
                        await SyncService.shared.syncBuiltInCatalogIfNeeded()

                        // Which Apple Ads campaign produced this install, recorded against
                        // the user who signed up from it. Here rather than in AuthViewModel
                        // because this block is the only place covering all four ways a
                        // user becomes authenticated — login, signup, Apple Sign-In, and
                        // token restore on launch. Once resolved it never runs again for
                        // the life of the install, including after signing in as someone
                        // else.
                        await AdAttributionService.shared.syncIfNeeded()

                        // Sync entitlement status from backend
                        await EntitlementsService.shared.syncEntitlementStatus()

                        // Resume incomplete sync if needed (e.g. app was killed mid-sync)
                        await SyncService.shared.resumeSyncIfNeeded()

                        // Silently re-register for push notifications if previously authorized
                        PushNotificationService.shared.refreshTokenIfAuthorized()

                        // The session reminder is scheduled on whichever device ran
                        // onboarding, so unlocking the tier on another device only
                        // reaches this one via sync. Reconcile here.
                        let unlocked = try? modelContainer.mainContext
                            .fetch(FetchDescriptor<UserProperties>())
                            .first?.hasMetStrengthTierConditions
                        if unlocked == true {
                            PushNotificationService.shared.cancelSessionReminder(reason: "tier_unlocked")
                        }

                        // Check for new narrative badge (throttled to every 6 hours)
                        await NarrativeBadgeService.shared.refreshOnAppOpen()
                    }
                }

                // DECODE THE BULL BEHIND THE SPLASH.
                //
                // The muscle map is 14.6MB across four files, and decoding it was the long pole
                // in the first frame any figure drew. It used to happen lazily, on first draw —
                // which on a cold install meant it happened while the user was looking at the
                // welcome screen, so the figure arrived in two stages. The splash is 1.5s of
                // cover; starting the work here means it is finished before the screen it is for
                // even appears.
                //
                // ONLY WHEN SIGNED OUT, because that is the only path that opens on a figure. It
                // allocates ~15MB for the life of the process, and a signed-in user going to the
                // Lift tab may never show a map at all — their first one is behind a tab tap,
                // which is a far less exposed place to spend the time.
                if !authViewModel.isAuthenticated {
                    BullAsset.prewarm()
                }

                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    withAnimation(.easeOut(duration: 0.5)) {
                        showSplash = false
                    }
                }
            }
            .alert("Session Expired", isPresented: $authViewModel.sessionExpired) {
                Button("Sign In") {
                    authViewModel.dismissSessionExpiredAlert()
                }
            } message: {
                Text("Your session has expired. Please sign in again to continue.")
            }
            .onChange(of: authViewModel.isAuthenticated) { _, isAuthenticated in
                if !isAuthenticated {
                    showWelcome = true
                    showOnboarding = true
                }
            }
            .onChange(of: authViewModel.showPostAuthFlow) { _, showFlow in
                if showFlow {
                    showOnboarding = true
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                // A link that arrived while the app was still coming to the foreground.
                resolvePaywallLinkIfReady()

                // WARM THE STOREKIT PRODUCT CACHE, and it is an analytics fix as much as a
                // latency one.
                //
                // `premiumUpsellShown` moved from `onAppear` into the `.task` that resolves
                // pricing, because an impression that cannot say which price was on screen
                // is useless for measuring a repricing. The cost of that move is a window:
                // on the FIRST paywall of a launch, products are cold, and a reader who
                // dismisses inside the round trip generates no impression at all — which
                // does not merely lose a row, it biases the conversion RATE upward by
                // shrinking its denominator precisely for the least interested readers.
                //
                // `Product.products(for:)` caches on `PurchaseService`, so doing it here
                // makes every paywall's resolution effectively instant and closes the
                // window. It also means the tier-unlock paywall, which appears unprompted
                // ten seconds after an unlock, never shows a price-less first frame.
                //
                // DELIBERATELY OUTSIDE THE `isAuthenticated` GATE BELOW, and this was a real bug.
                // On a fresh install the scene reaches `.active` BEFORE the account exists, so the
                // gate skipped the warm — and because the app then stays active through sign-up and
                // the whole onboarding flow, `scenePhase` never changes again and the warm never
                // fired at all. The post-onboarding paywall was therefore the one paywall
                // guaranteed to hit a cold cache, which is exactly where it was observed: prices
                // blank, then popping in a moment later.
                //
                // Nothing here needs an account. `Product.products(for:)` is an App Store catalogue
                // query, not a purchase or an entitlement check, so gating it on auth only ever
                // withheld the warm from the readers who had not signed in yet — the new ones.
                Task {
                    await PurchaseService.shared.loadProducts()
                    // AND THE PRICING CONTEXT, WHICH IS THE OTHER HALF OF THE LATENCY.
                    //
                    // Warming `loadProducts` alone was not enough and the reason is a second round
                    // trip: `pricingContext` awaits `trialState`, which asks StoreKit
                    // `subscription.isEligibleForIntroOffer`. That answer is cached — but only once
                    // something has asked for it, and until this ran nothing did until the paywall
                    // itself. So the catalogue was warm, the eligibility was not, and the paywall
                    // still blocked on a network call before it could say whether the CTA offers a
                    // trial. Resolving it here makes the paywall's own `.task` a cache read.
                    //
                    // The result is DISCARDED on purpose. Nothing here needs the value; the point
                    // is the side effect of populating `cachedTrialState`. The offer window and
                    // countdown are deliberately NOT cached and are recomputed per presentation, so
                    // warming cannot pin a stale clock.
                    _ = await IntroOfferService.shared.pricingContext(
                        purchaseService: PurchaseService.shared
                    )
                }

                guard authViewModel.isAuthenticated else { return }
                Task { await NarrativeBadgeService.shared.refreshOnAppOpen() }
                // Periodic re-push of device metadata; change-detected, so it's a no-op network-wise
                // unless the timezone/locale/language actually changed since last sync.
                Task { await SyncService.shared.syncDeviceMetadataIfNeeded() }
            }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                // Universal link opened the app. Only `/app?open=paywall` does anything; a bare
                // `/app` just opens the app, as it always has.
                guard let url = activity.webpageURL else { return }
                paywallLink.handle(url)
                Self.routeLiftLink(url)
                resolvePaywallLinkIfReady()
            }
            // SwiftUI can hand the same universal link here instead of (or as well as) the
            // activity above; the presenter de-duplicates.
            .onOpenURL { url in
                paywallLink.handle(url)
                Self.routeLiftLink(url)
                resolvePaywallLinkIfReady()
            }
            // A cold launch delivers the link while the splash is still up; this is the moment the
            // app can actually show something.
            .onChange(of: showSplash) { _, _ in resolvePaywallLinkIfReady() }
            // A NOTIFICATION TAP ENDS THE POST-ONBOARDING PAYWALL, and so does the free welcome
            // email's `/app?open=lift` link (`routeLiftLink`). A reader who left it and came back
            // through either used to land on it again. The tap means "take me into the app", so the paywall is simply dismissed,
            // no other paywall in its place. The destination is
            // left set: `ContentView` appears as a result and its `onAppear` consumes it.
            // (A cold launch never shows this screen, since onboarding is already marked complete.)
            //
            // ANY destination dismisses it. If a future push routes to the paywall, that case must
            // open a paywall after this, from the tab view.
            .onChange(of: notificationRouter.pendingDestination) { _, destination in
                guard destination != nil, isOnPostOnboardingPaywall else { return }
                withAnimation(.easeInOut(duration: 0.4)) {
                    authViewModel.completePostAuthFlow()
                }
            }
        }
        .modelContainer(modelContainer)
    }
}

class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock = UIInterfaceOrientationMask.all

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Required for BOTH foreground presentation and tap handling. Without a
        // delegate, a reminder that fires while the app is open is silently dropped
        // by iOS, and taps can't be routed or measured.
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return AppDelegate.orientationLock
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        PushNotificationService.shared.handleNewToken(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("APNS registration failed: \(error)")
    }
}

// MARK: - Notification handling

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// Show the reminder even when the app is already open. "Today" fires two hours
    /// out, so the app being foregrounded at that moment is a likely case, not an
    /// edge one.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.identifier == PushNotificationService.sessionReminderIdentifier {
            let intent = PushNotificationService.shared.pendingReminderIntent ?? "unknown"
            AmplitudeService.shared.track(.sessionReminderDelivered(intent: intent))
        }
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let identifier = response.notification.request.identifier
        if identifier == PushNotificationService.sessionReminderIdentifier {
            let intent = PushNotificationService.shared.pendingReminderIntent ?? "unknown"
            AmplitudeService.shared.track(.sessionReminderOpened(intent: intent))
            // It has been delivered, so drop the bookkeeping without emitting a
            // cancellation — otherwise a later logout would report it as cancelled.
            PushNotificationService.shared.clearReminderRecord()
            NotificationRouter.shared.pendingDestination = .liftTab
        } else if response.notification.request.trigger is UNPushNotificationTrigger {
            // A BACKEND PUSH (the tier nudge today). Routed like the reminder, so a tap also
            // clears the post-onboarding paywall — but through the payload, so a later push can
            // ask for somewhere else. See `NotificationRouter.destination(forRemotePayload:)`.
            NotificationRouter.shared.pendingDestination = NotificationRouter.destination(
                forRemotePayload: response.notification.request.content.userInfo
            )
        }
        completionHandler()
    }
}
