//
//  SyncService.swift
//  WeightApp
//
//  Created by Zach Mitchell on 1/30/26.
//

import Foundation
import SwiftData
import Combine
import Sentry
import OSLog

/// UTC offset to stamp on a record rebuilt from the backend.
///
/// Prefers the value the originating device stored. Falls back to resolving the record's own
/// IANA timezone against its own instant.
///
/// Deliberately never uses `TimeZone.current` and never leaves the value an initialiser
/// derived: those initialisers compute the offset from `Date()`, and every fetch path below
/// overwrites `createdAt` with the record's real timestamp immediately afterwards. Trusting
/// either would stamp historical records with today's offset in today's timezone — worse
/// than having no offset at all, because it looks authoritative.
/// `nonisolated` because file-scope declarations inherit the project's default actor
/// isolation (MainActor), while every caller below runs inside a nonisolated async sync
/// routine. Safe to mark: the function is pure, reads no shared state, and `TimeZone` is a
/// Sendable value type.
fileprivate nonisolated func resolvedUtcOffsetSeconds(_ stored: Int?, timezone: String, at date: Date) -> Int? {
    if let stored { return stored }
    guard let tz = TimeZone(identifier: timezone) else { return nil }
    return tz.secondsFromGMT(for: date)
}

@MainActor
class SyncService: ObservableObject {
    static let shared = SyncService()

    private var modelContainer: ModelContainer?
    private var modelContext: ModelContext?
    private let retryQueue = SyncRetryQueue.shared

    // Sync state for UI indicators
    @Published var isSyncingLiftSet = false
    @Published var liftSetSyncProgress: String?
    @Published var isSyncingEstimated1RM = false
    @Published var estimated1RMSyncProgress: String?
    @Published var initialSyncComplete = false
    @Published var syncFailed = false

    // MARK: - Persisted Sync State

    struct SyncState: Codable {
        var syncComplete: Bool = false

        // Per-step completion
        var userPropertiesComplete: Bool = false
        var exercisesComplete: Bool = false
        var plansComplete: Bool = false
        var groupsComplete: Bool = false
        var liftSetsComplete: Bool = false
        var estimated1RMsComplete: Bool = false
        var accessoryGoalCheckinsComplete: Bool = false

        // Pagination cursors (nil = start from beginning)
        var liftSetPageToken: String? = nil
        var estimated1RMPageToken: String? = nil
        var accessoryGoalCheckinPageToken: String? = nil

        // Running totals for progress display on resume
        var liftSetsFetched: Int = 0
        var estimated1RMsFetched: Int = 0
        var accessoryGoalCheckinsFetched: Int = 0
    }

    private static let syncStateKey = "SyncService.SyncState"

    var currentSyncState: SyncState { syncState }

    private var syncState: SyncState {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.syncStateKey) else {
                return SyncState()
            }
            return (try? JSONDecoder().decode(SyncState.self, from: data)) ?? SyncState()
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: Self.syncStateKey)
            }
        }
    }

    private init() {
        initialSyncComplete = syncState.syncComplete
    }

    // MARK: - Configuration

    func setModelContainer(_ container: ModelContainer) {
        self.modelContainer = container
        self.modelContext = container.mainContext
    }

    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    // MARK: - Initial Sync

    func performInitialSync(isNewUser: Bool) async {
        guard let context = modelContext else {
            SyncLogger.sync.error("ModelContext not set, cannot sync")
            return
        }

        var state = syncState

        // Already completed — nothing to do
        if state.syncComplete {
            SyncLogger.sync.debug("Sync already complete, skipping")
            return
        }

        syncFailed = false
        SyncLogger.sync.info("Starting initial sync (isNewUser: \(isNewUser))")

        // Step 1: Sync user properties (non-blocking - failure doesn't stop exercise sync)
        if !state.userPropertiesComplete {
            SyncLogger.sync.info("Step 1: Syncing user properties")
            await syncUserProperties()
            state.userPropertiesComplete = true
            syncState = state
        } else {
            SyncLogger.sync.debug("Step 1: User properties already synced, skipping")
        }

        // Step 2: Sync exercises
        if !state.exercisesComplete {
            SyncLogger.sync.info("Step 2: Syncing exercises")
            do {
                let response = try await APIService.shared.getExercises()
                SyncLogger.sync.info("[DEBUG] getExercises returned \(response.exercises.count) exercise(s)")

                if response.exercises.isEmpty {
                    SyncLogger.sync.info("No exercises on backend, creating defaults")
                    await createAndSyncDefaultExercises(context: context)
                } else {
                    SyncLogger.sync.info("Importing \(response.exercises.count) exercises from backend")
                    let deletedCount = response.exercises.filter { $0.deleted == true }.count
                    if deletedCount > 0 {
                        SyncLogger.sync.info("[DEBUG] \(deletedCount) of \(response.exercises.count) exercises are marked deleted")
                    }
                    await importExercisesFromBackend(response.exercises)
                }

                await processRetryQueue()
                state.exercisesComplete = true
                syncState = state
            } catch {
                SyncLogger.sync.error("Initial exercise sync failed: \(error)")
                SentrySDK.capture(error: error)
                syncFailed = true
                return
            }
        } else {
            SyncLogger.sync.debug("Step 2: Exercise already synced, skipping")
        }


        // Step 2.7: Sync set plans
        if !state.plansComplete {
            SyncLogger.sync.info("Step 2.7: Syncing set plans")
            let backendPlanCount = await syncSetPlansFromBackend()
            await processPlanRetryQueue()
            state.plansComplete = true
            syncState = state

            // Seed only if backend had nothing (new user)
            if backendPlanCount == 0, let ctx = modelContext {
                SyncLogger.sync.info("No set plans on backend, creating defaults")
                await createAndSyncDefaultSetPlans(context: ctx)
            }
        } else {
            SyncLogger.sync.debug("Step 2.7: Plans already synced, skipping")
        }

        // Step 2.8: Sync groups
        if !state.groupsComplete {
            SyncLogger.sync.info("Step 2.8: Syncing groups")
            let backendGroupCount = await syncGroupsFromBackend()
            await processGroupRetryQueue()
            state.groupsComplete = true
            syncState = state

            // Seed only if backend had nothing (new user)
            if backendGroupCount == 0, let ctx = modelContext {
                SyncLogger.sync.info("No groups on backend, creating defaults")
                await createAndSyncDefaultGroups(context: ctx)
            }
        } else {
            SyncLogger.sync.debug("Step 2.8: Groups already synced, skipping")
        }

        // Step 3: Sync lift sets and estimated 1RMs (interleaved, resumable)
        if !state.liftSetsComplete || !state.estimated1RMsComplete {
            SyncLogger.sync.info("Step 3: Syncing lift sets and estimated 1RMs")
            await syncLiftSetsAndEstimated1RM(resumeState: &state)
        } else {
            SyncLogger.sync.debug("Step 3: Lift sets and E1RMs already synced, skipping")
        }

        await processLiftSetRetryQueue()
        await processEstimated1RMRetryQueue()

        // Step 4: Sync accessory goal checkins
        if !state.accessoryGoalCheckinsComplete {
            SyncLogger.sync.info("Step 4: Syncing accessory goal checkins")
            await syncAccessoryGoalCheckinsFromBackend(resumeState: &state)
            state.accessoryGoalCheckinsComplete = true
            syncState = state
        } else {
            SyncLogger.sync.debug("Step 4: Accessory goal checkins already synced, skipping")
        }

        await processAccessoryGoalCheckinRetryQueue()

        // All done
        state.syncComplete = true
        syncState = state
        initialSyncComplete = true
        SyncLogger.sync.info("Initial sync complete")
    }

    /// Resumes an incomplete sync if one was interrupted (e.g. app killed mid-sync)
    func resumeSyncIfNeeded() async {
        let state = syncState
        guard !state.syncComplete else { return }
        SyncLogger.sync.info("Resuming incomplete sync (liftSets: \(state.liftSetsComplete), e1rms: \(state.estimated1RMsComplete))")
        await performInitialSync(isNewUser: false)
    }

    /// Force a complete re-sync by clearing persisted state and re-downloading everything
    func forceResync() async {
        SyncLogger.sync.info("Force resync requested, clearing sync state")
        UserDefaults.standard.removeObject(forKey: Self.syncStateKey)
        await performInitialSync(isNewUser: false)
    }

    // MARK: - User Properties Sync

    func syncUserProperties() async {
        guard let context = modelContext else { return }

        do {
            let response = try await APIService.shared.getUserProperties()

            print("📋 UserProperties from backend: bodyweight=\(String(describing: response.bodyweight)), biologicalSex=\(String(describing: response.biologicalSex)), weightUnit=\(String(describing: response.weightUnit))")

            // Update local UserProperties with backend data
            let userProperties = fetchOrCreateUserProperties(context: context)
            if let plates = response.availableChangePlates {
                userProperties.availableChangePlates = plates
            }
            if let bodyweight = response.bodyweight {
                userProperties.bodyweight = bodyweight
            }
            if let minReps = response.minReps {
                userProperties.progressMinReps = minReps
            }
            if let maxReps = response.maxReps {
                userProperties.progressMaxReps = maxReps
            }
            if let activeSetPlanId = response.activeSetPlanId {
                userProperties.activeSetPlanId = UUID(uuidString: activeSetPlanId)
            }
            if let stepsGoal = response.stepsGoal {
                userProperties.stepsGoal = stepsGoal
            }
            if let proteinGoal = response.proteinGoal {
                userProperties.proteinGoal = proteinGoal
            }
            if let bodyweightTarget = response.bodyweightTarget {
                userProperties.bodyweightTarget = bodyweightTarget
            }
            if let timezone = response.timezone {
                userProperties.timezoneIdentifier = timezone
            }
            if let utcOffsetSeconds = response.utcOffsetSeconds {
                userProperties.utcOffsetSeconds = utcOffsetSeconds
            }
            userProperties.biologicalSex = response.biologicalSex
            if let weightUnit = response.weightUnit {
                userProperties.weightUnit = weightUnit
            }
            if let hasMetStrength = response.hasMetStrengthTierConditions {
                userProperties.hasMetStrengthTierConditions = hasMetStrength
            }

            try? context.save()
            print("📋 UserProperties saved locally: bodyweight=\(String(describing: userProperties.bodyweight)), biologicalSex=\(String(describing: userProperties.biologicalSex))")

            // Also save createdDatetime to keychain
            KeychainService.shared.saveUserProperties(createdDatetime: response.createdDatetime)
        } catch {
            print("📋 UserProperties sync FAILED: \(error.localizedDescription)")
            SyncLogger.sync.error("Failed to sync user properties: \(error.localizedDescription)")
            SentrySDK.capture(error: error)
            // Don't block exercise sync - user properties are not critical
        }
    }

    /// Key for the pending onboarding-complete push flag (see `syncOnboardingCompleteIfNeeded`).
    private static let onboardingCompletePendingSyncKey = "onboardingCompletePendingSync"

    /// Pushes push-only device metadata (timezone, locale, language) to the backend.
    /// - `force == false` (launch / foreground): sends only the fields that differ from the local
    ///   mirrors, and returns early if nothing changed.
    /// - `force == true` (signup): sends all three regardless, so the metadata lands on the backend
    ///   row immediately after account creation rather than on a later launch.
    /// Best-effort — logs and moves on if the push fails (a launch/foreground call will retry later).
    func syncDeviceMetadataIfNeeded(force: Bool = false) async {
        guard let context = modelContext else {
            SyncLogger.sync.warning("syncDeviceMetadataIfNeeded: no modelContext")
            return
        }
        let currentTz = TimeZone.current.identifier
        let currentOffset = TimeZone.current.secondsFromGMT()
        let currentLocale = Locale.current.identifier
        let currentLanguage = Locale.current.language.languageCode?.identifier
        let currentAppVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String

        let userProperties = fetchOrCreateUserProperties(context: context)

        // Offset is checked separately from the identifier: a DST transition moves the
        // offset while the identifier stays put, and the cached value would otherwise sit
        // wrong until something else happened to change.
        let tzChanged = userProperties.timezoneIdentifier != currentTz
        let offsetChanged = userProperties.utcOffsetSeconds != currentOffset
        let localeChanged = userProperties.localeIdentifier != currentLocale
        let languageChanged = userProperties.languageCode != currentLanguage
        let appVersionChanged = userProperties.syncedAppVersion != currentAppVersion

        // Freshness heartbeat: also push everything if it's been more than a week since the last
        // successful sync, even when nothing changed.
        let oneWeekAgo = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        let isStale = userProperties.lastMetadataSyncAt.map { $0 < oneWeekAgo } ?? true
        let sendAll = force || isStale

        guard sendAll || tzChanged || offsetChanged || localeChanged || languageChanged || appVersionChanged else {
            SyncLogger.sync.debug("syncDeviceMetadataIfNeeded: already up to date")
            return
        }

        var request = UserPropertiesRequest()
        if sendAll || tzChanged { request.timezone = currentTz }
        if sendAll || offsetChanged { request.utcOffsetSeconds = currentOffset }
        if sendAll || localeChanged { request.locale = currentLocale }
        if sendAll || languageChanged { request.language = currentLanguage }
        if sendAll || appVersionChanged { request.latestAppVersion = currentAppVersion }

        SyncLogger.sync.info("syncDeviceMetadataIfNeeded: pushing (force=\(force)) tz=\(currentTz) locale=\(currentLocale) language=\(currentLanguage ?? "nil") appVersion=\(currentAppVersion ?? "nil")")
        do {
            _ = try await APIService.shared.updateUserProperties(request)
            userProperties.timezoneIdentifier = currentTz
            userProperties.utcOffsetSeconds = currentOffset
            userProperties.localeIdentifier = currentLocale
            userProperties.languageCode = currentLanguage
            userProperties.syncedAppVersion = currentAppVersion
            userProperties.lastMetadataSyncAt = Date()
            try? context.save()
            SyncLogger.sync.info("syncDeviceMetadataIfNeeded: success")
        } catch {
            SyncLogger.sync.error("Failed to sync device metadata: \(error.localizedDescription)")
        }
    }

    /// Marks that an onboarding completion needs to be pushed to the backend.
    /// Called from `AuthViewModel.markOnboardingComplete()`. The flag persists in UserDefaults so an
    /// offline completion is retried on the next launch. Existing/pre-feature users never set this
    /// flag, so they are never sent `hasCompletedOnboarding` (no backfill).
    func markOnboardingCompletePending() {
        UserDefaults.standard.set(true, forKey: Self.onboardingCompletePendingSyncKey)
    }

    /// Pushes `hasCompletedOnboarding = true` if a completion is pending, then clears the flag.
    /// Deliberately does not use the shared user-properties retry queue (which rebuilds the full
    /// request from the model) so it can never accidentally backfill unrelated users.
    func syncOnboardingCompleteIfNeeded() async {
        guard UserDefaults.standard.bool(forKey: Self.onboardingCompletePendingSyncKey) else { return }
        SyncLogger.sync.info("syncOnboardingCompleteIfNeeded: pushing hasCompletedOnboarding=true")
        do {
            let request = UserPropertiesRequest(hasCompletedOnboarding: true)
            _ = try await APIService.shared.updateUserProperties(request)
            UserDefaults.standard.set(false, forKey: Self.onboardingCompletePendingSyncKey)
            SyncLogger.sync.info("syncOnboardingCompleteIfNeeded: success")
        } catch {
            SyncLogger.sync.error("Failed to sync onboarding completion: \(error.localizedDescription)")
        }
    }

    // MARK: - First Lift tab arrival

    /// Set when THIS install completes onboarding; cleared once the arrival is captured.
    private static let firstLiftTabArmedKey = "firstLiftTabSeenArmed"
    /// The captured arrival time, held until the backend has it.
    private static let firstLiftTabPendingValueKey = "firstLiftTabSeenPendingValue"

    /// Called from `AuthViewModel.markOnboardingComplete()`.
    ///
    /// ARMED ONLY BY THE NEW-USER FLOW. Since 1.2.2 the post-onboarding paywall has no X, so the
    /// first Lift tab after onboarding means the user got past it — by purchasing, the welcome
    /// email's link, a notification tap, or a relaunch. An existing account opening the Lift tab
    /// means nothing of the kind, so it is never armed and never sends `firstLiftTabSeenAt`.
    func armFirstLiftTabSeen() {
        UserDefaults.standard.set(true, forKey: Self.firstLiftTabArmedKey)
    }

    /// Called whenever the Lift tab shows (`ContentView`). Captures the time once, then sends it.
    ///
    /// CAPTURED BEFORE SENDING, so an offline arrival keeps its real time: the value waits in
    /// UserDefaults and `syncFirstLiftTabSeenIfNeeded` retries it on later launches.
    func recordFirstLiftTabSeenIfArmed() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Self.firstLiftTabArmedKey) else { return }
        if defaults.string(forKey: Self.firstLiftTabPendingValueKey) == nil {
            defaults.set(Date().toUTCDateTimeString(), forKey: Self.firstLiftTabPendingValueKey)
        }
        defaults.set(false, forKey: Self.firstLiftTabArmedKey)
        Task { await syncFirstLiftTabSeenIfNeeded() }
    }

    /// Pushes a captured `firstLiftTabSeenAt`, clearing it only on success. The backend keeps the
    /// first value it receives, so a retry or a second install cannot move it.
    ///
    /// Same shape as `syncOnboardingCompleteIfNeeded`, and for the same reason it stays off the
    /// shared user-properties retry queue: that rebuilds the request from the model and could
    /// send this for accounts that never went through the new-user flow.
    func syncFirstLiftTabSeenIfNeeded() async {
        guard let value = UserDefaults.standard.string(forKey: Self.firstLiftTabPendingValueKey) else { return }
        SyncLogger.sync.info("syncFirstLiftTabSeenIfNeeded: pushing firstLiftTabSeenAt=\(value)")
        do {
            var request = UserPropertiesRequest()
            request.firstLiftTabSeenAt = value
            _ = try await APIService.shared.updateUserProperties(request)
            UserDefaults.standard.removeObject(forKey: Self.firstLiftTabPendingValueKey)
            SyncLogger.sync.info("syncFirstLiftTabSeenIfNeeded: success")
        } catch {
            SyncLogger.sync.error("Failed to sync first Lift tab arrival: \(error.localizedDescription)")
        }
    }

    func updateChangePlates(_ plates: [Double]) async {
        do {
            let request = UserPropertiesRequest(availableChangePlates: plates)
            _ = try await APIService.shared.updateUserProperties(request)
            retryQueue.removePendingUserPropertiesSync()
        } catch {
            SyncLogger.sync.error("Failed to update change plates: \(error.localizedDescription)")
            retryQueue.addPendingUserPropertiesSync()
        }
    }

    func updateBodyweight(_ bodyweight: Double?) async {
        do {
            var request = UserPropertiesRequest()
            if let bodyweight = bodyweight {
                request.bodyweight = bodyweight
            } else {
                request.clearBodyweight = true
            }
            _ = try await APIService.shared.updateUserProperties(request)
            retryQueue.removePendingUserPropertiesSync()
        } catch {
            SyncLogger.sync.error("Failed to update bodyweight: \(error.localizedDescription)")
            retryQueue.addPendingUserPropertiesSync()
        }
    }

    func updateBiologicalSex(_ sex: String?) async {
        do {
            var request = UserPropertiesRequest()
            if let sex = sex {
                request.biologicalSex = sex
            } else {
                request.clearBiologicalSex = true
            }
            _ = try await APIService.shared.updateUserProperties(request)
            retryQueue.removePendingUserPropertiesSync()
        } catch {
            SyncLogger.sync.error("Failed to update biological sex: \(error.localizedDescription)")
            retryQueue.addPendingUserPropertiesSync()
        }
    }

    func updateWeightUnit(_ unit: String) async {
        do {
            let request = UserPropertiesRequest(weightUnit: unit)
            _ = try await APIService.shared.updateUserProperties(request)
            retryQueue.removePendingUserPropertiesSync()
        } catch {
            SyncLogger.sync.error("Failed to update weight unit: \(error.localizedDescription)")
            retryQueue.addPendingUserPropertiesSync()
        }
    }

    func updateBodyProfile(bodyweight: Double, biologicalSex: String, weightUnit: String) async {
        do {
            let request = UserPropertiesRequest(
                bodyweight: bodyweight,
                biologicalSex: biologicalSex,
                weightUnit: weightUnit
            )
            _ = try await APIService.shared.updateUserProperties(request)
            retryQueue.removePendingUserPropertiesSync()
        } catch {
            SyncLogger.sync.error("Failed to update body profile: \(error.localizedDescription)")
            retryQueue.addPendingUserPropertiesSync()
        }
    }

    func updateProgressRepRange(minReps: Int, maxReps: Int) async {
        do {
            let request = UserPropertiesRequest(
                minReps: minReps,
                maxReps: maxReps
            )
            _ = try await APIService.shared.updateUserProperties(request)
            retryQueue.removePendingUserPropertiesSync()
        } catch {
            SyncLogger.sync.error("Failed to update rep ranges: \(error.localizedDescription)")
            retryQueue.addPendingUserPropertiesSync()
        }
    }

    func updateActiveSetPlan(_ planId: UUID?) async {
        do {
            var request = UserPropertiesRequest()
            if let planId = planId {
                request.activeSetPlanId = planId.uuidString
            } else {
                request.clearActiveSetPlan = true
            }
            _ = try await APIService.shared.updateUserProperties(request)
            retryQueue.removePendingUserPropertiesSync()
        } catch {
            SyncLogger.sync.error("Failed to update active set plan: \(error.localizedDescription)")
            retryQueue.addPendingUserPropertiesSync()
        }
    }

    func processUserPropertiesRetryQueue() async {
        guard let context = modelContext else { return }
        guard retryQueue.hasUserPropertiesPending() else { return }

        let userProperties = fetchOrCreateUserProperties(context: context)

        do {
            var request = UserPropertiesRequest(
                bodyweight: userProperties.bodyweight,
                availableChangePlates: userProperties.availableChangePlates,
                minReps: userProperties.progressMinReps,
                maxReps: userProperties.progressMaxReps,
                weightUnit: userProperties.weightUnit,
                timezone: userProperties.timezoneIdentifier
            )
            request.utcOffsetSeconds = userProperties.utcOffsetSeconds
            if let planId = userProperties.activeSetPlanId {
                request.activeSetPlanId = planId.uuidString
            } else {
                request.clearActiveSetPlan = true
            }
            _ = try await APIService.shared.updateUserProperties(request)
            retryQueue.removePendingUserPropertiesSync()
        } catch {
            retryQueue.incrementUserPropertiesRetryCount()
        }
    }

    private func fetchOrCreateUserProperties(context: ModelContext) -> UserProperties {
        let descriptor = FetchDescriptor<UserProperties>()
        if let existing = try? context.fetch(descriptor).first {
            return existing
        }
        let props = UserProperties()
        context.insert(props)
        return props
    }

    // MARK: - Exercise CRUD Sync

    func syncExercise(_ exercise: Exercise) async {
        let dto = exercise.toDTO()

        do {
            _ = try await APIService.shared.upsertExercises([dto])
            retryQueue.removePendingOperation(exerciseId: exercise.id)
            SyncLogger.sync.debug("Synced exercise \(exercise.id)")
        } catch {
            SyncLogger.sync.error("Failed to sync exercise \(exercise.id): \(error.localizedDescription)")
            retryQueue.addPendingUpsert(exerciseId: exercise.id)
        }
    }

    func deleteExercise(_ exerciseId: UUID) async {
        do {
            _ = try await APIService.shared.deleteExercises([exerciseId])
            retryQueue.removePendingOperation(exerciseId: exerciseId)
            SyncLogger.sync.debug("Deleted exercise \(exerciseId)")
        } catch {
            SyncLogger.sync.error("Failed to delete exercise \(exerciseId): \(error.localizedDescription)")
            retryQueue.addPendingDelete(exerciseId: exerciseId)
        }
    }

    // MARK: - Interleaved Lift Set & Estimated 1RM Sync

    /// Fetches lift sets and estimated 1RMs in interleaved pages for more even progress
    func syncLiftSetsAndEstimated1RM() async {
        var state = syncState
        // Reset lift set / E1RM state for a fresh full sync
        state.liftSetsComplete = false
        state.estimated1RMsComplete = false
        state.liftSetPageToken = nil
        state.estimated1RMPageToken = nil
        state.liftSetsFetched = 0
        state.estimated1RMsFetched = 0
        await syncLiftSetsAndEstimated1RM(resumeState: &state)
        state.syncComplete = true
        syncState = state
        initialSyncComplete = true
    }

    /// Resumable version that persists pagination state after each page.
    /// Runs all SwiftData work in a single background context to avoid repeated full-table scans
    /// and minimizes saves to reduce @Query-triggered UI refreshes.
    private func syncLiftSetsAndEstimated1RM(resumeState state: inout SyncState) async {
        guard let container = modelContainer else { return }

        isSyncingLiftSet = true
        liftSetSyncProgress = "Syncing..."

        var totalLiftSet = state.liftSetsFetched
        var totalE1RMs = state.estimated1RMsFetched
        var liftSetsDone = state.liftSetsComplete
        var e1rmsDone = state.estimated1RMsComplete
        var liftSetPageToken = state.liftSetPageToken
        var e1rmPageToken = state.estimated1RMPageToken

        do {
            // Run the entire paginated sync in a single background context
            let sendableContainer = container
            let initialLS = totalLiftSet
            let initialE1RM = totalE1RMs
            let initialLSDone = liftSetsDone
            let initialE1RMDone = e1rmsDone
            let initialLSToken = liftSetPageToken
            let initialE1RMToken = e1rmPageToken
            let (finalLiftSet, finalE1RMs, finalLSDone, finalE1RMDone, finalLSToken, finalE1RMToken) = try await Task.detached {
                let context = ModelContext(sendableContainer)
                context.autosaveEnabled = false

                // Build dedup dictionaries once upfront
                let existingLiftSet = (try? context.fetch(FetchDescriptor<LiftSet>(predicate: #Predicate { !$0.deleted }))) ?? []
                var liftSetById = Dictionary(uniqueKeysWithValues: existingLiftSet.map { ($0.id, $0) })

                let existingE1RMs = (try? context.fetch(FetchDescriptor<Estimated1RM>(predicate: #Predicate { !$0.deleted }))) ?? []
                var e1rmById = Dictionary(uniqueKeysWithValues: existingE1RMs.map { ($0.id, $0) })

                // Cache exercise lookup
                let allExercises = (try? context.fetch(FetchDescriptor<Exercise>())) ?? []
                let exerciseById = Dictionary(uniqueKeysWithValues: allExercises.map { ($0.id, $0) })

                var tLS = initialLS
                var tE1RM = initialE1RM
                var lsDone = initialLSDone
                var e1rmDone = initialE1RMDone
                var lsToken = initialLSToken
                var e1rmToken = initialE1RMToken
                var pagesSinceSave = 0

                while !lsDone || !e1rmDone {
                    // Fetch one page of lift sets
                    if !lsDone {
                        let response = try await APIService.shared.getLiftSet(limit: 500, pageToken: lsToken)
                        tLS += response.count

                        for dto in response.liftSets {
                            if let existing = liftSetById[dto.liftSetId] {
                                existing.reps = dto.reps
                                existing.weight = dto.weight
                                existing.createdTimezone = dto.createdTimezone
                                existing.createdAt = dto.createdDatetime
                                existing.isBaselineSet = dto.isBaselineSet ?? false
                            } else if let exercise = exerciseById[dto.exerciseId] {
                                let liftSet = LiftSet(exercise: exercise, reps: dto.reps, weight: dto.weight)
                                liftSet.id = dto.liftSetId
                                liftSet.createdTimezone = dto.createdTimezone
                                liftSet.createdAt = dto.createdDatetime
                        liftSet.createdUtcOffsetSeconds = resolvedUtcOffsetSeconds(
                            dto.createdUtcOffsetSeconds,
                            timezone: dto.createdTimezone,
                            at: dto.createdDatetime
                        )
                                liftSet.createdUtcOffsetSeconds = resolvedUtcOffsetSeconds(
                                    dto.createdUtcOffsetSeconds,
                                    timezone: dto.createdTimezone,
                                    at: dto.createdDatetime
                                )
                                liftSet.isBaselineSet = dto.isBaselineSet ?? false
                                context.insert(liftSet)
                                liftSetById[dto.liftSetId] = liftSet
                            }
                        }

                        lsToken = response.hasMore ? response.nextPageToken : nil
                        lsDone = !response.hasMore
                    }

                    // Fetch one page of estimated 1RMs
                    if !e1rmDone {
                        let response = try await APIService.shared.getEstimated1RM(limit: 500, pageToken: e1rmToken)
                        tE1RM += response.count

                        for dto in response.estimated1RMs {
                            if let existing = e1rmById[dto.estimated1RMId] {
                                existing.value = dto.value
                                existing.setId = dto.liftSetId
                                existing.createdTimezone = dto.createdTimezone
                                existing.createdAt = dto.createdDatetime
                            } else if let exercise = exerciseById[dto.exerciseId] {
                                let estimated1RM = Estimated1RM(exercise: exercise, value: dto.value, setId: dto.liftSetId)
                                estimated1RM.id = dto.estimated1RMId
                                estimated1RM.createdTimezone = dto.createdTimezone
                                estimated1RM.createdAt = dto.createdDatetime
                                estimated1RM.createdUtcOffsetSeconds = resolvedUtcOffsetSeconds(
                                    dto.createdUtcOffsetSeconds,
                                    timezone: dto.createdTimezone,
                                    at: dto.createdDatetime
                                )
                                context.insert(estimated1RM)
                                e1rmById[dto.estimated1RMId] = estimated1RM
                            }
                        }

                        e1rmToken = response.hasMore ? response.nextPageToken : nil
                        e1rmDone = !response.hasMore
                    }

                    pagesSinceSave += 1

                    // Save every 5 page-pairs for crash safety without excessive UI churn
                    if pagesSinceSave >= 5 || (lsDone && e1rmDone) {
                        try? context.save()
                        pagesSinceSave = 0

                        // Persist cursors so a crash can resume from here
                        let snapLS = lsToken
                        let snapE1RM = e1rmToken
                        let snapTLS = tLS
                        let snapTE1RM = tE1RM
                        let snapLSDone = lsDone
                        let snapE1RMDone = e1rmDone
                        await MainActor.run {
                            var s = self.syncState
                            s.liftSetPageToken = snapLS
                            s.estimated1RMPageToken = snapE1RM
                            s.liftSetsFetched = snapTLS
                            s.estimated1RMsFetched = snapTE1RM
                            s.liftSetsComplete = snapLSDone
                            s.estimated1RMsComplete = snapE1RMDone
                            self.syncState = s
                        }
                    }

                    // Update progress on main actor
                    let progressLS = tLS
                    let progressE1RM = tE1RM
                    await MainActor.run {
                        self.liftSetSyncProgress = "Synced \(progressLS) sets, \(progressE1RM) e1RMs..."
                    }
                }

                // Final save for any remaining unsaved changes
                try? context.save()

                return (tLS, tE1RM, lsDone, e1rmDone, lsToken, e1rmToken)
            }.value

            totalLiftSet = finalLiftSet
            totalE1RMs = finalE1RMs
            liftSetsDone = finalLSDone
            e1rmsDone = finalE1RMDone
            liftSetPageToken = finalLSToken
            e1rmPageToken = finalE1RMToken

            SyncLogger.sync.info("Completed interleaved sync: \(totalLiftSet) lift sets + \(totalE1RMs) estimated 1RMs")

            // Compute currentE1RMLocalCache per exercise from all synced e1RM records
            if totalE1RMs > 0, let mainCtx = modelContext {
                await MainActor.run {
                    let allE1RMs = (try? mainCtx.fetch(FetchDescriptor<Estimated1RM>(predicate: #Predicate { !$0.deleted }))) ?? []
                    var maxByExercise: [UUID: (value: Double, date: Date)] = [:]
                    for e1rm in allE1RMs {
                        guard let eid = e1rm.exercise?.id else { continue }
                        if let current = maxByExercise[eid] {
                            if e1rm.value > current.value {
                                maxByExercise[eid] = (e1rm.value, e1rm.createdAt)
                            }
                        } else {
                            maxByExercise[eid] = (e1rm.value, e1rm.createdAt)
                        }
                    }
                    for (exerciseId, best) in maxByExercise {
                        let descriptor = FetchDescriptor<Exercise>(predicate: #Predicate { $0.id == exerciseId })
                        if let exercise = try? mainCtx.fetch(descriptor).first {
                            if best.value > (exercise.currentE1RMLocalCache ?? 0) {
                                exercise.currentE1RMLocalCache = best.value
                                exercise.currentE1RMDateLocalCache = best.date
                            }
                        }
                    }
                    try? mainCtx.save()
                    SyncLogger.sync.info("Updated currentE1RMLocalCache on \(maxByExercise.count) exercises")
                }
            }
        } catch {
            SyncLogger.sync.error("Failed during interleaved sync: \(error.localizedDescription)")
            SentrySDK.capture(error: error)
        }

        // Persist final state
        state.liftSetPageToken = liftSetPageToken
        state.estimated1RMPageToken = e1rmPageToken
        state.liftSetsFetched = totalLiftSet
        state.estimated1RMsFetched = totalE1RMs
        state.liftSetsComplete = liftSetsDone
        state.estimated1RMsComplete = e1rmsDone
        syncState = state

        isSyncingLiftSet = false
        liftSetSyncProgress = nil
    }

    // MARK: - Lift Set Sync

    /// Fetches all lift sets from backend using pagination and imports them locally
    func syncLiftSetsFromBackend() async {
        isSyncingLiftSet = true
        liftSetSyncProgress = "Syncing..."

        var pageToken: String? = nil
        var totalFetched = 0

        do {
            repeat {
                let response = try await APIService.shared.getLiftSet(limit: 500, pageToken: pageToken)
                totalFetched += response.count

                await importLiftSetsFromBackend(response.liftSets)

                liftSetSyncProgress = "Synced \(totalFetched) sets..."
                pageToken = response.hasMore ? response.nextPageToken : nil

            } while pageToken != nil

            SyncLogger.sync.info("Completed lift set sync, fetched \(totalFetched) total")
        } catch {
            SyncLogger.sync.error("Failed to sync lift sets: \(error.localizedDescription)")
        }

        isSyncingLiftSet = false
        liftSetSyncProgress = nil
    }

    /// Syncs a single lift set to the backend (for new creations)
    func syncLiftSet(_ liftSet: LiftSet, isPremiumOnClient: Bool = false) async {
        let dto = liftSet.toDTO()

        do {
            _ = try await APIService.shared.createLiftSet([dto], isPremiumOnClient: isPremiumOnClient)
            retryQueue.removePendingLiftSetOperation(liftSetId: liftSet.id)
            SyncLogger.sync.debug("Synced lift set \(liftSet.id)")
        } catch {
            SyncLogger.sync.error("Failed to sync lift set \(liftSet.id): \(error.localizedDescription)")
            SentrySDK.capture(error: error)
            retryQueue.addPendingLiftSetCreate(liftSetId: liftSet.id)
        }
    }

    /// Syncs multiple lift sets to the backend (batch create)
    func syncLiftSet(_ liftSets: [LiftSet], isPremiumOnClient: Bool = false) async {
        guard !liftSets.isEmpty else { return }

        let dtos = liftSets.map { $0.toDTO() }

        do {
            _ = try await APIService.shared.createLiftSet(dtos, isPremiumOnClient: isPremiumOnClient)
            for liftSet in liftSets {
                retryQueue.removePendingLiftSetOperation(liftSetId: liftSet.id)
            }
        } catch {
            SyncLogger.sync.error("Failed to batch sync \(liftSets.count) lift sets: \(error.localizedDescription)")
            SentrySDK.capture(error: error)
            for liftSet in liftSets {
                retryQueue.addPendingLiftSetCreate(liftSetId: liftSet.id)
            }
        }
    }

    /// Deletes a lift set from the backend
    func deleteLiftSet(_ liftSetId: UUID) async {
        do {
            _ = try await APIService.shared.deleteLiftSet([liftSetId])
            retryQueue.removePendingLiftSetOperation(liftSetId: liftSetId)
            SyncLogger.sync.debug("Deleted lift set \(liftSetId)")
        } catch {
            SyncLogger.sync.error("Failed to delete lift set \(liftSetId): \(error.localizedDescription)")
            retryQueue.addPendingLiftSetDelete(liftSetId: liftSetId)
        }
    }

    /// Deletes multiple lift sets from the backend (batch delete)
    func deleteLiftSet(_ liftSetIds: [UUID]) async {
        guard !liftSetIds.isEmpty else { return }

        do {
            _ = try await APIService.shared.deleteLiftSet(liftSetIds)
            for id in liftSetIds {
                retryQueue.removePendingLiftSetOperation(liftSetId: id)
            }
        } catch {
            SyncLogger.sync.error("Failed to batch delete \(liftSetIds.count) lift sets: \(error.localizedDescription)")
            for id in liftSetIds {
                retryQueue.addPendingLiftSetDelete(liftSetId: id)
            }
        }
    }

    /// Process pending lift set operations from retry queue
    func processLiftSetRetryQueue() async {
        guard let context = modelContext else { return }

        let pendingOperations = retryQueue.getPendingLiftSetOperations()

        for operation in pendingOperations {
            switch operation.operationType {
            case .upsert:
                if let liftSet = fetchLiftSet(by: operation.liftSetId, context: context) {
                    do {
                        _ = try await APIService.shared.createLiftSet([liftSet.toDTO()])
                        retryQueue.removePendingLiftSetOperation(liftSetId: operation.liftSetId)
                    } catch {
                        retryQueue.incrementLiftSetRetryCount(for: operation.liftSetId)
                    }
                } else {
                    // Lift set no longer exists locally, remove from queue
                    retryQueue.removePendingLiftSetOperation(liftSetId: operation.liftSetId)
                }

            case .delete:
                do {
                    _ = try await APIService.shared.deleteLiftSet([operation.liftSetId])
                    retryQueue.removePendingLiftSetOperation(liftSetId: operation.liftSetId)
                } catch {
                    retryQueue.incrementLiftSetRetryCount(for: operation.liftSetId)
                }
            }
        }
    }

    private func importLiftSetsFromBackend(_ dtos: [LiftSetDTO]) async {
        guard let container = modelContainer else { return }
        let sendableDtos = dtos
        let sendableContainer = container
        await Task.detached {
            let context = ModelContext(sendableContainer)
            context.autosaveEnabled = false

            let existingLiftSet = (try? context.fetch(FetchDescriptor<LiftSet>())) ?? []
            let existingById = Dictionary(uniqueKeysWithValues: existingLiftSet.map { ($0.id, $0) })

            for dto in sendableDtos {
                if let existing = existingById[dto.liftSetId] {
                    existing.reps = dto.reps
                    existing.weight = dto.weight
                    existing.createdTimezone = dto.createdTimezone
                    existing.createdAt = dto.createdDatetime
                    existing.isBaselineSet = dto.isBaselineSet ?? false
                } else {
                    let descriptor = FetchDescriptor<Exercise>(predicate: #Predicate { $0.id == dto.exerciseId })
                    if let exercise = try? context.fetch(descriptor).first {
                        let liftSet = LiftSet(exercise: exercise, reps: dto.reps, weight: dto.weight)
                        liftSet.id = dto.liftSetId
                        liftSet.createdTimezone = dto.createdTimezone
                        liftSet.createdAt = dto.createdDatetime
                        liftSet.isBaselineSet = dto.isBaselineSet ?? false
                        context.insert(liftSet)
                    } else {
                        SyncLogger.sync.debug("Skipping lift set \(dto.liftSetId) — exercise \(dto.exerciseId) not found")
                    }
                }
            }

            try? context.save()
        }.value
    }

    private func fetchLiftSet(by id: UUID, context: ModelContext) -> LiftSet? {
        let descriptor = FetchDescriptor<LiftSet>(predicate: #Predicate { $0.id == id })
        return try? context.fetch(descriptor).first
    }

    // MARK: - Estimated 1RM Sync

    func syncEstimated1RM(_ estimated1RM: Estimated1RM) async {
        let dto = Estimated1RMDTO(from: estimated1RM)
        do {
            _ = try await APIService.shared.createEstimated1RM([dto])
            retryQueue.removePendingEstimated1RMOperation(estimated1RMId: estimated1RM.id)
        } catch {
            SyncLogger.sync.error("Failed to sync estimated 1RM: \(error.localizedDescription)")
            // Previously this logged and gave up, so a PR set offline never reached the server
            // and nothing ever noticed. The phone stayed right — `currentE1RMLocalCache` is
            // rebuilt from local rows each launch — while session generation and insights, which
            // read these rows server-side, worked from a history with holes in it.
            retryQueue.addPendingEstimated1RMCreate(
                estimated1RMId: estimated1RM.id,
                liftSetId: estimated1RM.setId
            )
        }
    }

    func deleteEstimated1RM(estimated1RMId: UUID, liftSetId: UUID) async {
        do {
            _ = try await APIService.shared.deleteEstimated1RM(liftSetIds: [liftSetId])
            retryQueue.removePendingEstimated1RMOperation(estimated1RMId: estimated1RMId)
        } catch {
            SyncLogger.sync.error("Failed to delete estimated 1RM: \(error.localizedDescription)")
            retryQueue.addPendingEstimated1RMDelete(
                estimated1RMId: estimated1RMId,
                liftSetId: liftSetId
            )
        }
    }

    /// Drains the estimated-1RM retry queue.
    ///
    /// This body used to be empty, under the comment "handled via lift set retry queue since
    /// deletes use liftSetId as the key". Half of that was true: deletes DO key on `liftSetId`.
    /// The other half was not — `processLiftSetRetryQueue` re-pushes only the LiftSet, never the
    /// e1RM, and the backend does not cascade. The whole queue API already existed and had zero
    /// callers; only these call sites were missing.
    ///
    /// Shaped to match `processLiftSetRetryQueue` directly above, deliberately: two queues that
    /// do the same job in different shapes is how the next one of these gets missed.
    func processEstimated1RMRetryQueue() async {
        guard let context = modelContext else { return }

        for operation in retryQueue.getPendingEstimated1RMOperations() {
            switch operation.operationType {
            case .upsert:
                // GUARD AGAINST RESURRECTION. The backend's delete is
                // `SET deleted = :deleted` on the existing item, but its create is a bare
                // `put_item` carrying no `deleted` key — which replaces the whole item and
                // drops the flag — and its read treats an absent flag as not-deleted. So a
                // create queued before a delete and flushed after it would silently bring the
                // record back. Dropping the queue entry when the local row is gone OR
                // soft-deleted is what makes that impossible.
                guard let estimated1RM = fetchEstimated1RM(by: operation.estimated1RMId, context: context),
                      !estimated1RM.deleted else {
                    retryQueue.removePendingEstimated1RMOperation(estimated1RMId: operation.estimated1RMId)
                    continue
                }

                do {
                    _ = try await APIService.shared.createEstimated1RM([Estimated1RMDTO(from: estimated1RM)])
                    retryQueue.removePendingEstimated1RMOperation(estimated1RMId: operation.estimated1RMId)
                } catch {
                    noteEstimated1RMRetryFailure(operation: operation, error: error)
                }

            case .delete:
                do {
                    _ = try await APIService.shared.deleteEstimated1RM(liftSetIds: [operation.liftSetId])
                    retryQueue.removePendingEstimated1RMOperation(estimated1RMId: operation.estimated1RMId)
                } catch {
                    noteEstimated1RMRetryFailure(operation: operation, error: error)
                }
            }
        }
    }

    /// Counts a failed retry, and reports to Sentry ONLY when that exhausts the budget.
    ///
    /// Ordinary failures are expected — offline is the normal case this queue exists for — and
    /// reporting each one would bury the signal under noise proportional to how often people
    /// train without signal. Exhaustion is different: at that point the record is genuinely lost
    /// and nothing will try again, which is exactly the event that would have surfaced this bug
    /// years ago.
    private func noteEstimated1RMRetryFailure(
        operation: PendingEstimated1RMOperation,
        error: Error
    ) {
        let dropped = retryQueue.incrementEstimated1RMRetryCount(for: operation.estimated1RMId)
        guard dropped else { return }

        SentrySDK.capture(error: error) { scope in
            scope.setTag(value: "estimated_1rm_retry_exhausted", key: "sync_failure")
            scope.setContext(value: [
                "estimated1RMId": operation.estimated1RMId.uuidString,
                "liftSetId": operation.liftSetId.uuidString,
                "operation": "\(operation.operationType)"
            ], key: "estimated_1rm")
        }
    }

    private func fetchEstimated1RM(by id: UUID, context: ModelContext) -> Estimated1RM? {
        let descriptor = FetchDescriptor<Estimated1RM>(predicate: #Predicate { $0.id == id })
        return try? context.fetch(descriptor).first
    }


    // MARK: - Set Plan Sync

    func syncSetPlansFromBackend() async -> Int {
        guard let context = modelContext else { return 0 }

        do {
            let response = try await APIService.shared.getSetPlans()
            await importSetPlansFromBackend(response.plans)

            // Push any local-only plans (including built-ins) to backend
            let allLocal = fetchAllPlans(context: context)
            let backendIds = Set(response.plans.map { $0.planId })
            let localOnly = allLocal.filter { !$0.deleted && !backendIds.contains($0.id) }

            if !localOnly.isEmpty {
                let dtos = localOnly.map { $0.toDTO() }
                do {
                    _ = try await APIService.shared.upsertSetPlans(dtos)
                } catch {
                    SyncLogger.sync.error("Failed to push local plans: \(error.localizedDescription)")
                    for plan in localOnly {
                        retryQueue.addPendingPlanUpsert(planId: plan.id)
                    }
                }
            }

            SyncLogger.sync.info("Completed set plan sync, fetched \(response.plans.count) from backend")
            return response.plans.count
        } catch {
            SyncLogger.sync.error("Failed to sync set plans: \(error.localizedDescription)")
            return 0
        }
    }

    func syncSetPlan(_ plan: SetPlan) async {
        let dto = plan.toDTO()

        do {
            _ = try await APIService.shared.upsertSetPlans([dto])
            retryQueue.removePendingPlanOperation(planId: plan.id)
            SyncLogger.sync.debug("Synced set plan \(plan.id)")
        } catch {
            SyncLogger.sync.error("Failed to sync set plan \(plan.id): \(error.localizedDescription)")
            retryQueue.addPendingPlanUpsert(planId: plan.id)
        }
    }

    func deleteSetPlan(_ planId: UUID) async {
        do {
            _ = try await APIService.shared.deleteSetPlans([planId])
            retryQueue.removePendingPlanOperation(planId: planId)
            SyncLogger.sync.debug("Deleted set plan \(planId)")
        } catch {
            SyncLogger.sync.error("Failed to delete set plan \(planId): \(error.localizedDescription)")
            retryQueue.addPendingPlanDelete(planId: planId)
        }
    }

    func processPlanRetryQueue() async {
        guard let context = modelContext else { return }

        let pendingOperations = retryQueue.getPendingPlanOperations()

        for operation in pendingOperations {
            switch operation.operationType {
            case .upsert:
                if let plan = fetchPlan(by: operation.planId, context: context) {
                    do {
                        _ = try await APIService.shared.upsertSetPlans([plan.toDTO()])
                        retryQueue.removePendingPlanOperation(planId: operation.planId)
                    } catch {
                        retryQueue.incrementPlanRetryCount(for: operation.planId)
                    }
                } else {
                    retryQueue.removePendingPlanOperation(planId: operation.planId)
                }

            case .delete:
                do {
                    _ = try await APIService.shared.deleteSetPlans([operation.planId])
                    retryQueue.removePendingPlanOperation(planId: operation.planId)
                } catch {
                    retryQueue.incrementPlanRetryCount(for: operation.planId)
                }
            }
        }
    }

    private func importSetPlansFromBackend(_ dtos: [SetPlanDTO]) async {
        guard let container = modelContainer else { return }
        let sendableDtos = dtos
        let sendableContainer = container
        await Task.detached {
            let context = ModelContext(sendableContainer)
            context.autosaveEnabled = false

            let existingPlans = (try? context.fetch(FetchDescriptor<SetPlan>())) ?? []
            let existingById = Dictionary(uniqueKeysWithValues: existingPlans.map { ($0.id, $0) })

            for dto in sendableDtos {
                if dto.deleted == true {
                    if let existing = existingById[dto.planId] {
                        existing.deleted = true
                    }
                    continue
                }

                if let existing = existingById[dto.planId] {
                    existing.name = dto.name
                    existing.effortSequence = dto.effortSequence
                    existing.isCustom = dto.isCustom
                    existing.planDescription = dto.planDescription
                    existing.deleted = dto.deleted ?? false
                } else {
                    let plan = SetPlan(
                        id: dto.planId,
                        name: dto.name,
                        effortSequence: dto.effortSequence,
                        isCustom: dto.isCustom,
                        planDescription: dto.planDescription,
                        createdAt: dto.createdDatetime ?? Date(),
                        createdTimezone: dto.createdTimezone,
                        createdUtcOffsetSeconds: resolvedUtcOffsetSeconds(
                            dto.createdUtcOffsetSeconds,
                            timezone: dto.createdTimezone,
                            at: dto.createdDatetime ?? Date()
                        ),
                        deleted: dto.deleted ?? false
                    )
                    context.insert(plan)
                }
            }

            try? context.save()
        }.value
    }

    private func fetchPlan(by id: UUID, context: ModelContext) -> SetPlan? {
        let descriptor = FetchDescriptor<SetPlan>(predicate: #Predicate { $0.id == id })
        return try? context.fetch(descriptor).first
    }

    private func fetchAllPlans(context: ModelContext) -> [SetPlan] {
        let descriptor = FetchDescriptor<SetPlan>()
        return (try? context.fetch(descriptor)) ?? []
    }

    // MARK: - Groups Sync

    func syncGroupsFromBackend() async -> Int {
        guard let context = modelContext else { return 0 }

        do {
            let response = try await APIService.shared.getGroups()
            await importGroupsFromBackend(response.groups)

            // Push any local-only groups to backend
            let allLocal = fetchAllGroups(context: context)
            let backendIds = Set(response.groups.map { $0.groupId })
            let localOnly = allLocal.filter { !$0.deleted && !backendIds.contains($0.groupId) }

            if !localOnly.isEmpty {
                let dtos = localOnly.map { $0.toDTO() }
                do {
                    _ = try await APIService.shared.upsertGroups(dtos)
                } catch {
                    SyncLogger.sync.error("Failed to push local groups: \(error.localizedDescription)")
                    for group in localOnly {
                        retryQueue.addPendingGroupUpsert(groupId: group.groupId)
                    }
                }
            }

            SyncLogger.sync.info("Completed group sync, fetched \(response.groups.count) from backend")
            return response.groups.count
        } catch {
            SyncLogger.sync.error("Failed to sync groups: \(error.localizedDescription)")
            return 0
        }
    }

    func syncGroup(_ group: ExerciseGroup) async {
        let dto = group.toDTO()

        do {
            _ = try await APIService.shared.upsertGroups([dto])
            retryQueue.removePendingGroupOperation(groupId: group.groupId)
            SyncLogger.sync.debug("Synced group \(group.groupId)")
        } catch {
            SyncLogger.sync.error("Failed to sync group \(group.groupId): \(error.localizedDescription)")
            retryQueue.addPendingGroupUpsert(groupId: group.groupId)
        }
    }

    func deleteGroup(_ groupId: UUID) async {
        do {
            _ = try await APIService.shared.deleteGroups([groupId])
            retryQueue.removePendingGroupOperation(groupId: groupId)
            SyncLogger.sync.debug("Deleted group \(groupId)")
        } catch {
            SyncLogger.sync.error("Failed to delete group \(groupId): \(error.localizedDescription)")
            retryQueue.addPendingGroupDelete(groupId: groupId)
        }
    }

    /// Queues groups that were just created locally, so they reach the backend.
    ///
    /// QUEUED, NOT PUSHED. The caller is `WeightAppApp`'s `.onAppear`, which runs before any
    /// authentication check — a direct upsert there would fail for a signed-out user and the
    /// group would never be heard of again. The queue survives that: it is drained on every
    /// launch once authenticated (`processGroupRetryQueue`), and that drain is gated on nothing
    /// but `isAuthenticated`.
    ///
    /// This is the path by which Your Lifts reaches the 728 existing accounts.
    /// `createAndSyncDefaultGroups` cannot do it — it lives inside `performInitialSync`, which
    /// returns immediately once `syncComplete` is set, so it only ever runs at signup.
    ///
    /// Safe to call with the same group repeatedly: the queue replaces by id, and the upsert
    /// itself is keyed on `userId` + `groupId`, so a redundant push overwrites rather than
    /// duplicating.
    func queueGroupUpserts(_ groups: [ExerciseGroup]) {
        guard !groups.isEmpty else { return }
        guard seedingMayPush else { return }
        for group in groups {
            SyncLogger.sync.info("Queuing seeded group for upsert: \(group.name)")
            retryQueue.addPendingGroupUpsert(groupId: group.groupId)
        }
    }

    /// Queues exercises that seeding had to create, so a built-in added in a release reaches
    /// accounts that already exist.
    ///
    /// Without this a new exercise is visible ONLY to fresh installs, silently. The initial sync
    /// returns early once `syncComplete` is set, and even when it does run its create-defaults
    /// branch only fires if the backend is EMPTY — an existing account has 132 rows up there, so
    /// it takes the import branch, which writes back only what the backend already has. There is
    /// no third path.
    func queueExerciseUpserts(_ exercises: [Exercise]) {
        guard !exercises.isEmpty else { return }
        guard seedingMayPush else { return }
        for exercise in exercises {
            SyncLogger.sync.info("Queuing seeded exercise for upsert: \(exercise.name)")
            retryQueue.addPendingUpsert(exerciseId: exercise.id)
        }
    }

    /// Whether seeded rows may be pushed yet.
    ///
    /// ONLY ONCE THE INITIAL SYNC HAS FINISHED, and this guard is the difference between
    /// "deliver a new built-in" and "destroy the user's data".
    ///
    /// Seeding runs at launch from `.onAppear`, before any fetch. On a device that has not synced
    /// — a reinstall, a second phone — the local store is empty, so seeding creates the full
    /// template set and would queue ALL of it. Draining that before the import lands would push
    /// template defaults over the server's real rows: notes gone, increments gone, a Your Lifts
    /// holding five lifts instead of the user's twelve.
    ///
    /// After the initial sync the local store is known to reflect the backend, so anything
    /// seeding had to create is genuinely new and genuinely ought to go up.
    ///
    /// The keychain-clear-on-fresh-install in `WeightAppApp.init` happens to close most of this
    /// window already, by leaving a reinstalled device unauthenticated so the drain is skipped.
    /// That is luck, not design, and it would stop being true the moment that logic changed.
    private var seedingMayPush: Bool { initialSyncComplete }

    /// Defaults the active set plan to Standard for a user who has none — locally and on the
    /// backend, together, and only once a nil can be trusted to mean "none".
    ///
    /// GATED, AND DELIBERATELY ALL-OR-NOTHING. `SeedService.seedSetPlans` used to do this itself:
    /// it set the field locally and fired `updateActiveSetPlan` from a detached Task with no gate
    /// of any kind. Seeding runs at launch before anything is fetched, so on a device whose
    /// initial sync has not completed `activeSetPlanId` is nil because the fetch has not happened
    /// — not because the user picked nothing. That push sent Standard over the plan they had
    /// actually chosen, and the local write made the damage invisible afterwards: local and
    /// backend agreed, on the wrong value.
    ///
    /// The path is not exotic. `syncDeviceMetadataIfNeeded` calls `fetchOrCreateUserProperties`
    /// BEFORE its API call, so a launch that fails to reach the network still leaves a
    /// UserProperties row behind with a nil plan — and the next launch found it and pushed.
    ///
    /// Skipping entirely, rather than writing locally and withholding the push, is what keeps
    /// the two in step: a device that may not push also does not pretend locally, so the next
    /// launch after a completed sync does the whole thing properly.
    func applyActiveSetPlanDefaultIfNeeded(context: ModelContext) {
        guard seedingMayPush else {
            SyncLogger.sync.debug("Active set plan default deferred until initial sync completes")
            return
        }
        guard let props = try? context.fetch(FetchDescriptor<UserProperties>()).first,
              props.activeSetPlanId == nil else { return }

        props.activeSetPlanId = SetPlan.standardId
        try? context.save()
        Task { await updateActiveSetPlan(SetPlan.standardId) }
    }

    func processGroupRetryQueue() async {
        guard let context = modelContext else { return }

        let pendingOperations = retryQueue.getPendingGroupOperations()

        for operation in pendingOperations {
            switch operation.operationType {
            case .upsert:
                if let group = fetchGroup(by: operation.groupId, context: context) {
                    do {
                        _ = try await APIService.shared.upsertGroups([group.toDTO()])
                        retryQueue.removePendingGroupOperation(groupId: operation.groupId)
                    } catch {
                        retryQueue.incrementGroupRetryCount(for: operation.groupId)
                    }
                } else {
                    retryQueue.removePendingGroupOperation(groupId: operation.groupId)
                }

            case .delete:
                do {
                    _ = try await APIService.shared.deleteGroups([operation.groupId])
                    retryQueue.removePendingGroupOperation(groupId: operation.groupId)
                } catch {
                    retryQueue.incrementGroupRetryCount(for: operation.groupId)
                }
            }
        }
    }

    private func importGroupsFromBackend(_ dtos: [GroupDTO]) async {
        guard let container = modelContainer else { return }
        let sendableDtos = dtos
        let sendableContainer = container
        await Task.detached {
            let context = ModelContext(sendableContainer)
            context.autosaveEnabled = false

            let existingGroups = (try? context.fetch(FetchDescriptor<ExerciseGroup>())) ?? []
            let existingById = Dictionary(uniqueKeysWithValues: existingGroups.map { ($0.groupId, $0) })

            for dto in sendableDtos {
                if dto.deleted == true {
                    if let existing = existingById[dto.groupId] {
                        existing.deleted = true
                    }
                    continue
                }

                if let existing = existingById[dto.groupId] {
                    existing.name = dto.name
                    existing.exerciseIds = dto.exerciseIds
                    existing.isCustom = dto.isCustom
                    existing.sortOrder = dto.sortOrder
                    existing.deleted = dto.deleted ?? false
                    if let lastModified = dto.lastModifiedDatetime {
                        existing.lastModifiedDatetime = lastModified
                    }
                } else {
                    let group = ExerciseGroup(
                        groupId: dto.groupId,
                        name: dto.name,
                        exerciseIds: dto.exerciseIds,
                        sortOrder: dto.sortOrder,
                        isCustom: dto.isCustom,
                        createdAt: dto.createdDatetime ?? Date(),
                        createdTimezone: dto.createdTimezone,
                        createdUtcOffsetSeconds: resolvedUtcOffsetSeconds(
                            dto.createdUtcOffsetSeconds,
                            timezone: dto.createdTimezone,
                            at: dto.createdDatetime ?? Date()
                        ),
                        lastModifiedDatetime: dto.lastModifiedDatetime ?? Date(),
                        deleted: dto.deleted ?? false
                    )
                    context.insert(group)
                }
            }

            try? context.save()
        }.value
    }

    private func fetchGroup(by id: UUID, context: ModelContext) -> ExerciseGroup? {
        let descriptor = FetchDescriptor<ExerciseGroup>(predicate: #Predicate { $0.groupId == id })
        return try? context.fetch(descriptor).first
    }

    private func fetchAllGroups(context: ModelContext) -> [ExerciseGroup] {
        let descriptor = FetchDescriptor<ExerciseGroup>()
        return (try? context.fetch(descriptor)) ?? []
    }

    @MainActor
    private func createAndSyncDefaultGroups(context: ModelContext) async {
        SeedService.seedGroups(context: context)
        let allGroups = fetchAllGroups(context: context)
        let dtos = allGroups.filter { !$0.deleted }.map { $0.toDTO() }
        if !dtos.isEmpty {
            do {
                _ = try await APIService.shared.upsertGroups(dtos)
            } catch {
                SyncLogger.sync.error("Failed to push default groups: \(error.localizedDescription)")
                for group in allGroups where !group.deleted {
                    retryQueue.addPendingGroupUpsert(groupId: group.groupId)
                }
            }
        }
    }

    // MARK: - Retry Queue Processing

    func processRetryQueue() async {
        guard let context = modelContext else { return }

        let pendingOperations = retryQueue.getPendingOperations()

        for operation in pendingOperations {
            switch operation.operationType {
            case .upsert:
                if let exercise = fetchExercise(by: operation.exerciseId, context: context) {
                    do {
                        _ = try await APIService.shared.upsertExercises([exercise.toDTO()])
                        retryQueue.removePendingOperation(exerciseId: operation.exerciseId)
                    } catch {
                        retryQueue.incrementRetryCount(for: operation.exerciseId)
                    }
                } else {
                    retryQueue.removePendingOperation(exerciseId: operation.exerciseId)
                }

            case .delete:
                do {
                    _ = try await APIService.shared.deleteExercises([operation.exerciseId])
                    retryQueue.removePendingOperation(exerciseId: operation.exerciseId)
                } catch {
                    retryQueue.incrementRetryCount(for: operation.exerciseId)
                }
            }
        }
    }

    // MARK: - Fallback: Create Default Exercise

    func createDefaultExercisesLocally() async {
        guard let context = modelContext else { return }
        for def in Exercise.builtInTemplates {
            let exercise = Exercise(
                id: def.id,
                name: def.name,
                isCustom: false,
                loadType: def.loadType,
                movementType: def.movementType,
                icon: def.icon
            )
            context.insert(exercise)
        }
        try? context.save()
    }

    func createDefaultExercisesAndSync() async {
        guard let context = modelContext else { return }

        let existingExercises = fetchAllExercises(context: context)
        guard existingExercises.isEmpty else { return }

        await createAndSyncDefaultExercises(context: context)
    }

    func retryFetchExercises() async -> Bool {
        do {
            let response = try await APIService.shared.getExercises()

            if response.exercises.isEmpty {
                return false
            } else {
                await importExercisesFromBackend(response.exercises)
                return true
            }
        } catch {
            SyncLogger.sync.error("Retry fetch exercises failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Private Helpers

    private func createAndSyncDefaultExercises(context: ModelContext) async {
        var exerciseDTOs: [ExerciseDTO] = []

        for def in Exercise.builtInTemplates {
            let exercise = Exercise(
                id: def.id,
                name: def.name,
                isCustom: false,
                loadType: def.loadType,
                movementType: def.movementType,
                icon: def.icon
            )
            context.insert(exercise)
            exerciseDTOs.append(exercise.toDTO())
        }

        try? context.save()

        do {
            _ = try await APIService.shared.upsertExercises(exerciseDTOs)
        } catch {
            SyncLogger.sync.error("Failed to batch POST default exercises: \(error.localizedDescription)")
            for dto in exerciseDTOs {
                retryQueue.addPendingUpsert(exerciseId: dto.exerciseItemId)
            }
        }
    }


    /// Push the built-in catalog to the backend once per catalog version.
    ///
    /// Exists because new built-ins reach existing users LOCALLY for free —
    /// `SeedService.seedSetPlans` runs every launch — but never reach their backend.
    /// `createAndSyncDefaultSetPlans` is the only thing that pushes built-ins, and it fires
    /// only when the backend returned zero plans, i.e. at account creation. Without this an
    /// existing user sits at 21 plans locally and 16 on the backend, permanently.
    ///
    /// MUST NOT be called from `performInitialSync`: that returns immediately when
    /// `syncState.syncComplete` is true, which it is for every existing install — the exact
    /// cohort this is for. It is called from the per-launch authenticated block in
    /// `WeightAppApp`, alongside `syncDeviceMetadataIfNeeded()`.
    ///
    /// Pushes the WHOLE catalog rather than a computed diff. Diffing would mean asking the
    /// backend what it has, and `GET /checkin/set-plans` returns only non-deleted plans — so
    /// a deleted plan is indistinguishable from a missing one and would be resurrected. A
    /// version counter never infers intent from absence.
    func syncBuiltInCatalogIfNeeded() async {
        let key = "builtInSetPlanCatalogVersion"
        let stored = UserDefaults.standard.integer(forKey: key)   // absent → 0
        guard stored < SetPlan.builtInCatalogVersion else { return }

        guard let context = modelContext else { return }
        let plans = (try? context.fetch(
            FetchDescriptor<SetPlan>(predicate: #Predicate { $0.isCustom == false })
        )) ?? []
        guard !plans.isEmpty else {
            // Seeding runs earlier in the same `.onAppear`, so this should not happen —
            // but writing the version here would mark the catalog synced without sending it.
            SyncLogger.sync.error("Built-in catalog push skipped: no local plans")
            return
        }

        do {
            _ = try await APIService.shared.upsertSetPlans(plans.map { $0.toDTO() })
            // Only on success. A failed push leaves the version behind so the next launch
            // retries, rather than silently declaring the backend current.
            UserDefaults.standard.set(SetPlan.builtInCatalogVersion, forKey: key)
            SyncLogger.sync.info("Pushed \(plans.count) built-in set plans (catalog v\(SetPlan.builtInCatalogVersion))")
        } catch {
            SyncLogger.sync.error("Built-in catalog push failed: \(error.localizedDescription)")
        }
    }

    private func createAndSyncDefaultSetPlans(context: ModelContext) async {
        var dtos: [SetPlanDTO] = []
        for def in SetPlan.builtInPlans {
            let plan = SetPlan(
                id: def.id,
                name: def.name,
                effortSequence: def.sequence,
                isCustom: false,
                planDescription: def.description
            )
            context.insert(plan)
            dtos.append(plan.toDTO())
        }
        try? context.save()

        // Set default active set plan if none
        if let userProps = try? context.fetch(FetchDescriptor<UserProperties>()).first,
           userProps.activeSetPlanId == nil {
            userProps.activeSetPlanId = SetPlan.standardId
            try? context.save()
            Task { await SyncService.shared.updateActiveSetPlan(SetPlan.standardId) }
        }

        // Push to backend
        do {
            _ = try await APIService.shared.upsertSetPlans(dtos)
            // These ARE the current catalog, so record it — otherwise every new user does a
            // redundant full upsert on their second launch.
            UserDefaults.standard.set(SetPlan.builtInCatalogVersion, forKey: "builtInSetPlanCatalogVersion")
        } catch {
            SyncLogger.sync.error("Failed to batch POST default set plans: \(error.localizedDescription)")
            for dto in dtos {
                retryQueue.addPendingPlanUpsert(planId: dto.planId)
            }
        }
    }


    // MARK: - Fallback: Set Plans

    func retryFetchSetPlans() async -> Bool {
        do {
            let response = try await APIService.shared.getSetPlans()
            if response.plans.isEmpty {
                return false
            } else {
                await importSetPlansFromBackend(response.plans)
                return true
            }
        } catch {
            SyncLogger.sync.error("Retry fetch set plans failed: \(error.localizedDescription)")
            return false
        }
    }

    func createDefaultSetPlansAndSync() async {
        guard let context = modelContext else { return }
        let existingPlans = fetchAllPlans(context: context).filter { !$0.deleted }
        guard existingPlans.isEmpty else { return }
        await createAndSyncDefaultSetPlans(context: context)
    }

    private func importExercisesFromBackend(_ dtos: [ExerciseDTO]) async {
        guard let container = modelContainer else { return }
        let sendableDtos = dtos
        let sendableContainer = container
        await Task.detached {
            let context = ModelContext(sendableContainer)
            context.autosaveEnabled = false

            let existingExercises = (try? context.fetch(FetchDescriptor<Exercise>())) ?? []
            let existingById = Dictionary(uniqueKeysWithValues: existingExercises.map { ($0.id, $0) })

            for dto in sendableDtos {
                if dto.deleted == true {
                    if let existing = existingById[dto.exerciseItemId] {
                        existing.deleted = true
                    }
                    continue
                }

                if let existing = existingById[dto.exerciseItemId] {
                    existing.name = dto.name
                    existing.isCustom = dto.isCustom
                    existing.loadType = dto.loadType
                    existing.notes = dto.notes
                    existing.deleted = dto.deleted ?? false
                    existing.icon = dto.icon ?? "LiftTheBullIcon"
                    if let mt = dto.movementType {
                        existing.movementType = mt
                    }
                    existing.weightIncrement = dto.weightIncrement
                    existing.barbellWeight = dto.barbellWeight
                    // currentE1RMLocalCache is computed client-side from Estimated1RM records — don't overwrite from DTO
                } else {
                    let loadType = ExerciseLoadType(rawValue: dto.loadType) ?? .barbell
                    let movementType = ExerciseMovementType(rawValue: dto.movementType ?? "") ?? .other
                    let exercise = Exercise(
                        id: dto.exerciseItemId,
                        name: dto.name,
                        isCustom: dto.isCustom,
                        loadType: loadType,
                        movementType: movementType,
                        createdAt: dto.createdDatetime ?? Date(),
                        createdTimezone: dto.createdTimezone,
                        createdUtcOffsetSeconds: resolvedUtcOffsetSeconds(
                            dto.createdUtcOffsetSeconds,
                            timezone: dto.createdTimezone,
                            at: dto.createdDatetime ?? Date()
                        ),
                        notes: dto.notes,
                        deleted: dto.deleted ?? false,
                        icon: dto.icon ?? "LiftTheBullIcon"
                    )
                    context.insert(exercise)
                    exercise.weightIncrement = dto.weightIncrement
                    exercise.barbellWeight = dto.barbellWeight
                    // currentE1RMLocalCache starts nil, gets populated during e1RM import (step 3)
                }
            }

            try? context.save()
        }.value
    }


    private func fetchExercise(by id: UUID, context: ModelContext) -> Exercise? {
        let descriptor = FetchDescriptor<Exercise>(predicate: #Predicate { $0.id == id })
        return try? context.fetch(descriptor).first
    }

    private func fetchAllExercises(context: ModelContext) -> [Exercise] {
        let descriptor = FetchDescriptor<Exercise>()
        return (try? context.fetch(descriptor)) ?? []
    }

    // MARK: - Accessory Goal Checkin Sync

    /// Fetches all accessory goal checkins from backend using pagination and imports them locally
    private func syncAccessoryGoalCheckinsFromBackend(resumeState state: inout SyncState) async {
        var pageToken = state.accessoryGoalCheckinPageToken
        var totalFetched = state.accessoryGoalCheckinsFetched

        do {
            repeat {
                let response = try await APIService.shared.getAccessoryGoalCheckins(limit: 500, pageToken: pageToken)
                totalFetched += response.count

                await importAccessoryGoalCheckinsFromBackend(response.checkins)

                state.accessoryGoalCheckinsFetched = totalFetched
                pageToken = response.hasMore ? response.nextPageToken : nil
                state.accessoryGoalCheckinPageToken = pageToken
                syncState = state

            } while pageToken != nil

            SyncLogger.sync.info("Completed accessory goal checkin sync, fetched \(totalFetched) total")
        } catch {
            SyncLogger.sync.error("Failed to sync accessory goal checkins: \(error.localizedDescription)")
        }
    }

    /// Syncs a single accessory goal checkin to the backend (for new creations)
    func syncAccessoryGoalCheckin(_ checkin: AccessoryGoalCheckin) async {
        let dto = checkin.toDTO()

        do {
            _ = try await APIService.shared.createAccessoryGoalCheckins([dto])
            retryQueue.removePendingAccessoryGoalCheckinOperation(checkinId: checkin.id)
            SyncLogger.sync.debug("Synced accessory goal checkin \(checkin.id)")
        } catch {
            SyncLogger.sync.error("Failed to sync accessory goal checkin \(checkin.id): \(error.localizedDescription)")
            retryQueue.addPendingAccessoryGoalCheckinCreate(checkinId: checkin.id)
        }
    }

    /// Deletes an accessory goal checkin from the backend
    func deleteAccessoryGoalCheckin(_ checkinId: UUID) async {
        do {
            _ = try await APIService.shared.deleteAccessoryGoalCheckins([checkinId])
            retryQueue.removePendingAccessoryGoalCheckinOperation(checkinId: checkinId)
            SyncLogger.sync.debug("Deleted accessory goal checkin \(checkinId)")
        } catch {
            SyncLogger.sync.error("Failed to delete accessory goal checkin \(checkinId): \(error.localizedDescription)")
            retryQueue.addPendingAccessoryGoalCheckinDelete(checkinId: checkinId)
        }
    }

    /// Process pending accessory goal checkin operations from retry queue
    func processAccessoryGoalCheckinRetryQueue() async {
        guard let context = modelContext else { return }

        let pendingOperations = retryQueue.getPendingAccessoryGoalCheckinOperations()

        for operation in pendingOperations {
            switch operation.operationType {
            case .upsert:
                if let checkin = fetchAccessoryGoalCheckin(by: operation.checkinId, context: context) {
                    do {
                        _ = try await APIService.shared.createAccessoryGoalCheckins([checkin.toDTO()])
                        retryQueue.removePendingAccessoryGoalCheckinOperation(checkinId: operation.checkinId)
                    } catch {
                        retryQueue.incrementAccessoryGoalCheckinRetryCount(for: operation.checkinId)
                    }
                } else {
                    retryQueue.removePendingAccessoryGoalCheckinOperation(checkinId: operation.checkinId)
                }

            case .delete:
                do {
                    _ = try await APIService.shared.deleteAccessoryGoalCheckins([operation.checkinId])
                    retryQueue.removePendingAccessoryGoalCheckinOperation(checkinId: operation.checkinId)
                } catch {
                    retryQueue.incrementAccessoryGoalCheckinRetryCount(for: operation.checkinId)
                }
            }
        }
    }

    private func importAccessoryGoalCheckinsFromBackend(_ dtos: [AccessoryGoalCheckinDTO]) async {
        guard let container = modelContainer else { return }
        let sendableDtos = dtos
        let sendableContainer = container
        await Task.detached {
            let context = ModelContext(sendableContainer)
            context.autosaveEnabled = false

            let existingCheckins = (try? context.fetch(FetchDescriptor<AccessoryGoalCheckin>())) ?? []
            let existingById = Dictionary(uniqueKeysWithValues: existingCheckins.map { ($0.id, $0) })

            for dto in sendableDtos {
                if let existing = existingById[dto.checkinId] {
                    existing.metricType = dto.metricType
                    existing.value = dto.value
                    existing.createdTimezone = dto.createdTimezone
                    existing.createdAt = dto.createdDatetime
                } else {
                    let checkin = AccessoryGoalCheckin(metricType: dto.metricType, value: dto.value)
                    checkin.id = dto.checkinId
                    checkin.createdTimezone = dto.createdTimezone
                    checkin.createdAt = dto.createdDatetime
                    checkin.createdUtcOffsetSeconds = resolvedUtcOffsetSeconds(
                        dto.createdUtcOffsetSeconds,
                        timezone: dto.createdTimezone,
                        at: dto.createdDatetime
                    )
                    context.insert(checkin)
                }
            }

            try? context.save()
        }.value
    }

    private func fetchAccessoryGoalCheckin(by id: UUID, context: ModelContext) -> AccessoryGoalCheckin? {
        let descriptor = FetchDescriptor<AccessoryGoalCheckin>(predicate: #Predicate { $0.id == id })
        return try? context.fetch(descriptor).first
    }

    // MARK: - Cleanup

    func clearOnLogout() {
        SyncLogger.sync.info("Clearing sync state on logout")
        initialSyncComplete = false
        syncFailed = false
        retryQueue.clearAll()
        UserDefaults.standard.removeObject(forKey: Self.syncStateKey)
        UserDefaults.standard.removeObject(forKey: "hasSeenTierIntro")
        UserDefaults.standard.removeObject(forKey: "tierGuideWatched")  // TIER GUIDE EXPERIMENT
        UserDefaults.standard.removeObject(forKey: "hasSeenLiftTutorialAfterTierUnlock")
        // Cleared alongside the tutorial flag above — they are two stages of the same
        // intro flow, so a re-login replays it from the start rather than half of it.
        UserDefaults.standard.removeObject(forKey: "hasSeenResourcesHint")
        UserDefaults.standard.removeObject(forKey: "contiguousAccessoryCharts")
        UserDefaults.standard.removeObject(forKey: "starterInsightViewed")
        UserDefaults.standard.removeObject(forKey: "starterInsightCachedResponse")
        // Tier-unlock insight (the Strength tab audio clip). `narratives_*` is a historical
        // spelling — these are not narratives keys and must not be dropped with them.
        UserDefaults.standard.removeObject(forKey: "tierUnlocksCachedResponse")
        UserDefaults.standard.removeObject(forKey: "narratives_last_viewed_tier")
        UserDefaults.standard.removeObject(forKey: "narratives_last_auto_refreshed_at")
        UserDefaults.standard.removeObject(forKey: "activeGroupId")
        UserDefaults.standard.removeObject(forKey: "activeGroupIdTimestamp")
        UserDefaults.standard.removeObject(forKey: "activeExerciseId")
        UserDefaults.standard.removeObject(forKey: "activeExerciseIdTimestamp")
        UserDefaults.standard.removeObject(forKey: "lastSelectedExerciseId")

        // In-memory, so it survives logout unless reset here. A manual tap of the
        // next-focus chip consumes it for the session by design; without this, that
        // also suppressed the automatic popup for the next account signed in on the
        // same app run.
        TutorialPresenter.shared.readyToLiftShownThisLaunch = false

        // Withdraws any pending session reminder and clears the stored APNs token, so
        // the next account doesn't inherit them. Account deletion routes through
        // `logout(onDataCleanup:)`, so this covers deletion too.
        PushNotificationService.shared.clearOnLogout()
    }
}
