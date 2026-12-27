//
//  APIService.swift
//  WeightApp
//
//  Created by Zach Mitchell on 1/23/26.
//

import Foundation
import OSLog
import Sentry

enum APIError: Error, LocalizedError {
    case invalidURL
    case networkError(Error)
    case invalidResponse
    case httpError(Int, String)
    case decodingError(Error)
    case unauthorized
    case noTokensStored
    case notImplemented(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid URL"
        case .networkError(let error):
            return "Network error: \(error.localizedDescription)"
        case .invalidResponse:
            return "Invalid response from server"
        case .httpError(let code, let message):
            return "HTTP \(code): \(message)"
        case .decodingError(let error):
            return "Failed to decode response: \(error.localizedDescription)"
        case .unauthorized:
            return "Unauthorized"
        case .noTokensStored:
            return "No authentication tokens found"
        case .notImplemented(let feature):
            return "\(feature)"
        }
    }
}

class APIService {
    static let shared = APIService()

    private init() {}

    // MARK: - Generic Request Method

    private func request<T: Decodable>(
        endpoint: String,
        method: String = "GET",
        body: Encodable? = nil,
        headers: [String: String]? = nil,
        requiresAuth: Bool = false
    ) async throws -> T {
        // Refresh token if needed before making authenticated requests
        if requiresAuth {
            try await refreshTokenIfNeeded()
        }

        guard let url = URL(string: APIConfig.baseURL + endpoint) else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method

        // Set headers
        var allHeaders = headers ?? APIConfig.commonHeaders
        if requiresAuth, let token = KeychainService.shared.getAccessToken() {
            allHeaders["Authorization"] = "Bearer \(token)"
        }

        for (key, value) in allHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }

        // Set body if present
        if let body = body {
            request.httpBody = try JSONEncoder().encode(body)
        }

        SyncLogger.api.debug("\(method) \(endpoint)")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw APIError.invalidResponse
            }

            if httpResponse.statusCode == 401 {
                SyncLogger.api.error("401 Unauthorized: \(method) \(endpoint)")
                throw APIError.unauthorized
            }

            if !(200...299).contains(httpResponse.statusCode) {
                // Try to decode error message
                if let errorResponse = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
                    SyncLogger.api.error("HTTP \(httpResponse.statusCode): \(method) \(endpoint) — \(errorResponse.message)")
                    throw APIError.httpError(httpResponse.statusCode, errorResponse.message)
                }
                SyncLogger.api.error("HTTP \(httpResponse.statusCode): \(method) \(endpoint)")
                throw APIError.httpError(httpResponse.statusCode, "Unknown error")
            }

            SyncLogger.api.debug("\(method) \(endpoint) → \(httpResponse.statusCode)")

            do {
                let decodedData = try JSONDecoder().decode(T.self, from: data)
                return decodedData
            } catch {
                SyncLogger.api.error("Decode error: \(method) \(endpoint) — \(error)")
                throw APIError.decodingError(error)
            }
        } catch let error as APIError {
            switch error {
            case .unauthorized, .httpError(403, _):
                break
            default:
                SentrySDK.capture(error: error)
            }
            throw error
        } catch {
            let isTransient = [.cancelled, .timedOut, .networkConnectionLost].contains((error as? URLError)?.code)
            if !isTransient {
                SyncLogger.api.error("Network error: \(method) \(endpoint) — \(error)")
                SentrySDK.capture(error: error)
            }
            throw APIError.networkError(error)
        }
    }

    // MARK: - Token Management

    func refreshTokenIfNeeded() async throws {
        guard let tokenStorage = KeychainService.shared.getTokenStorage() else {
            SyncLogger.api.error("No tokens stored, cannot refresh")
            throw APIError.noTokensStored
        }

        // Check if we should refresh (at 75% of lifetime)
        if tokenStorage.shouldRefresh && !tokenStorage.isExpired {
            SyncLogger.api.debug("Token nearing expiry, refreshing proactively")
            try await refreshToken()
        } else if tokenStorage.isExpired {
            // Token is completely expired, force refresh
            SyncLogger.api.debug("Token expired, forcing refresh")
            try await refreshToken()
        }
    }

    // MARK: - Auth Endpoints

    func createUser(email: String, password: String) async throws -> AuthResponse {
        let body = CreateUserRequest(emailAddress: email, password: password,
                                     appVersion: APIConfig.appVersion)
        let response: AuthResponse = try await request(
            endpoint: "/auth/create-user",
            method: "POST",
            body: body,
            headers: APIConfig.commonHeaders
        )

        // Store tokens and email
        KeychainService.shared.saveTokens(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken,
            userId: response.userId,
            accessTokenExpiresIn: response.accessTokenExpiresIn,
            refreshTokenExpiresIn: response.refreshTokenExpiresIn,
            email: response.emailAddress
        )

        return response
    }

    func login(email: String, password: String) async throws -> AuthResponse {
        let body = LoginRequest(emailAddress: email, password: password)
        let response: AuthResponse = try await request(
            endpoint: "/auth/login",
            method: "POST",
            body: body,
            headers: APIConfig.commonHeaders
        )

        // Store tokens and email
        KeychainService.shared.saveTokens(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken,
            userId: response.userId,
            accessTokenExpiresIn: response.accessTokenExpiresIn,
            refreshTokenExpiresIn: response.refreshTokenExpiresIn,
            email: response.emailAddress
        )

        return response
    }

    func refreshToken() async throws {
        guard let refreshToken = KeychainService.shared.getRefreshToken() else {
            throw APIError.noTokensStored
        }

        let body = RefreshTokenRequest(refreshToken: refreshToken)
        let response: RefreshResponse = try await request(
            endpoint: "/auth/refresh",
            method: "POST",
            body: body,
            headers: APIConfig.commonHeaders
        )

        // Update access token
        KeychainService.shared.updateAccessToken(
            accessToken: response.accessToken,
            userId: response.userId,
            accessTokenExpiresIn: response.accessTokenExpiresIn
        )
    }

    func logout() async throws {
        let _: MessageResponse = try await request(
            endpoint: "/auth/logout",
            method: "POST",
            requiresAuth: true
        )

        // Clear all stored tokens
        KeychainService.shared.clearTokens()
    }

    func initiatePasswordReset(email: String) async throws -> MessageResponse {
        let body = InitiatePasswordResetRequest(emailAddress: email)
        return try await request(
            endpoint: "/auth/initiate-password-reset",
            method: "POST",
            body: body,
            headers: APIConfig.commonHeaders
        )
    }

    func confirmPasswordReset(email: String, code: String, newPassword: String) async throws -> MessageResponse {
        let body = ConfirmPasswordResetRequest(emailAddress: email, code: code, newPassword: newPassword)
        return try await request(
            endpoint: "/auth/confirm-password-reset",
            method: "POST",
            body: body,
            headers: APIConfig.commonHeaders
        )
    }

    func authenticateWithApple(identityToken: String, authorizationCode: String, email: String?, fullName: String?) async throws -> AuthResponse {
        let body = AppleSignInRequest(identityToken: identityToken, authorizationCode: authorizationCode, email: email, fullName: fullName, appVersion: APIConfig.appVersion)
        let response: AuthResponse = try await request(
            endpoint: "/auth/apple-signin",
            method: "POST",
            body: body,
            headers: APIConfig.commonHeaders
        )

        KeychainService.shared.saveTokens(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken,
            userId: response.userId,
            accessTokenExpiresIn: response.accessTokenExpiresIn,
            refreshTokenExpiresIn: response.refreshTokenExpiresIn,
            email: response.emailAddress
        )

        return response
    }

    // Note: User properties use String timestamps with standard JSONDecoder (not .iso8601),
    // while checkin DTOs use Date with .iso8601 decoder via requestWithDateDecoding(). This is intentional.
    func getUserProperties() async throws -> UserPropertiesResponse {
        return try await request(
            endpoint: "/user/properties",
            method: "GET",
            requiresAuth: true
        )
    }

    func updateUserProperties(_ request: UserPropertiesRequest) async throws -> UserPropertiesResponse {
        return try await self.request(
            endpoint: "/user/properties",
            method: "POST",
            body: request,
            headers: APIConfig.commonHeaders,
            requiresAuth: true
        )
    }

    // MARK: - Account Management

    func requestAccountDeletion() async throws -> MessageResponse {
        return try await request(
            endpoint: "/user/delete-account",
            method: "POST",
            requiresAuth: true
        )
    }

    // MARK: - Feedback

    func submitFeedback(message: String) async throws -> MessageResponse {
        let body = ["message": message]
        return try await request(
            endpoint: "/user/feedback",
            method: "POST",
            body: body,
            requiresAuth: true
        )
    }

    // MARK: - Exercise Sync Endpoints

    func getExercises() async throws -> GetExercisesResponse {
        return try await requestWithDateDecoding(
            endpoint: "/checkin/exercises",
            method: "GET",
            requiresAuth: true
        )
    }

    func upsertExercises(_ exercises: [ExerciseDTO]) async throws -> UpsertExercisesResponse {
        let body = UpsertExercisesRequest(exercises: exercises)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/exercises",
            method: "POST",
            body: body,
            requiresAuth: true
        )
    }

    func deleteExercises(_ exerciseIds: [UUID]) async throws -> DeleteExercisesResponse {
        let body = DeleteExercisesRequest(exerciseItemIds: exerciseIds)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/exercises",
            method: "DELETE",
            body: body,
            requiresAuth: true
        )
    }

    // MARK: - Lift Set Sync Endpoints

    func getLiftSet(limit: Int = 100, pageToken: String? = nil) async throws -> GetLiftSetsResponse {
        var endpoint = "/checkin/lift-sets?limit=\(limit)"
        if let pageToken = pageToken {
            endpoint += "&pageToken=\(pageToken)"
        }
        return try await requestWithDateDecoding(
            endpoint: endpoint,
            method: "GET",
            requiresAuth: true
        )
    }

    func createLiftSet(_ liftSets: [LiftSetDTO], isPremiumOnClient: Bool = false) async throws -> CreateLiftSetsResponse {
        let body = CreateLiftSetsRequest(liftSets: liftSets, isPremiumOnClient: isPremiumOnClient ? true : nil)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/lift-sets",
            method: "POST",
            body: body,
            requiresAuth: true
        )
    }

    func deleteLiftSet(_ liftSetIds: [UUID]) async throws -> DeleteLiftSetsResponse {
        let body = DeleteLiftSetsRequest(liftSetIds: liftSetIds)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/lift-sets",
            method: "DELETE",
            body: body,
            requiresAuth: true
        )
    }

    // MARK: - Estimated 1RM Sync Endpoints

    func getEstimated1RM(limit: Int = 100, pageToken: String? = nil) async throws -> GetEstimated1RMResponse {
        var endpoint = "/checkin/estimated-1rm?limit=\(limit)"
        if let pageToken = pageToken {
            endpoint += "&pageToken=\(pageToken)"
        }
        return try await requestWithDateDecoding(
            endpoint: endpoint,
            method: "GET",
            requiresAuth: true
        )
    }

    func createEstimated1RM(_ estimated1RMs: [Estimated1RMDTO]) async throws -> CreateEstimated1RMResponse {
        let body = CreateEstimated1RMRequest(estimated1RMs: estimated1RMs)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/estimated-1rm",
            method: "POST",
            body: body,
            requiresAuth: true
        )
    }

    func deleteEstimated1RM(liftSetIds: [UUID]) async throws -> DeleteEstimated1RMResponse {
        let body = DeleteEstimated1RMRequest(liftSetIds: liftSetIds)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/estimated-1rm",
            method: "DELETE",
            body: body,
            requiresAuth: true
        )
    }


    // MARK: - Set Plans

    func getSetPlans() async throws -> GetSetPlansResponse {
        return try await requestWithDateDecoding(
            endpoint: "/checkin/set-plans",
            method: "GET",
            requiresAuth: true
        )
    }

    func upsertSetPlans(_ plans: [SetPlanDTO]) async throws -> UpsertSetPlansResponse {
        let body = UpsertSetPlansRequest(plans: plans)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/set-plans",
            method: "POST",
            body: body,
            requiresAuth: true
        )
    }

    func deleteSetPlans(_ planIds: [UUID]) async throws -> DeleteSetPlansResponse {
        let body = DeleteSetPlansRequest(planIds: planIds)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/set-plans",
            method: "DELETE",
            body: body,
            requiresAuth: true
        )
    }

    // MARK: - Groups

    func getGroups() async throws -> GetGroupsResponse {
        return try await requestWithDateDecoding(
            endpoint: "/checkin/groups",
            method: "GET",
            requiresAuth: true
        )
    }

    func upsertGroups(_ groups: [GroupDTO]) async throws -> UpsertGroupsResponse {
        let body = UpsertGroupsRequest(groups: groups)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/groups",
            method: "POST",
            body: body,
            requiresAuth: true
        )
    }

    func deleteGroups(_ groupIds: [UUID]) async throws -> DeleteGroupsResponse {
        let body = DeleteGroupsRequest(groupIds: groupIds)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/groups",
            method: "DELETE",
            body: body,
            requiresAuth: true
        )
    }

    // MARK: - Accessory Goal Checkin Endpoints

    func getAccessoryGoalCheckins(limit: Int = 100, pageToken: String? = nil, metricType: String? = nil) async throws -> GetAccessoryGoalCheckinsResponse {
        var endpoint = "/checkin/accessory-goal-checkins?limit=\(limit)"
        if let pageToken = pageToken {
            endpoint += "&pageToken=\(pageToken)"
        }
        if let metricType = metricType {
            endpoint += "&metricType=\(metricType)"
        }
        return try await requestWithDateDecoding(
            endpoint: endpoint,
            method: "GET",
            requiresAuth: true
        )
    }

    func createAccessoryGoalCheckins(_ checkins: [AccessoryGoalCheckinDTO]) async throws -> CreateAccessoryGoalCheckinsResponse {
        let body = CreateAccessoryGoalCheckinsRequest(checkins: checkins)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/accessory-goal-checkins",
            method: "POST",
            body: body,
            requiresAuth: true
        )
    }

    func deleteAccessoryGoalCheckins(_ checkinIds: [UUID]) async throws -> DeleteAccessoryGoalCheckinsResponse {
        let body = DeleteAccessoryGoalCheckinsRequest(checkinIds: checkinIds)
        return try await requestWithDateDecoding(
            endpoint: "/checkin/accessory-goal-checkins",
            method: "DELETE",
            body: body,
            requiresAuth: true
        )
    }

    // MARK: - Push Notification Endpoints

    /// Register (or re-register) this device's APNs token.
    ///
    /// `apnsEnvironment` is a property of the BUILD, not of which backend we talk to: Xcode
    /// rewrites the `aps-environment` entitlement to `production` for App Store *and
    /// TestFlight* distribution, so only an Xcode-installed build produces a sandbox token.
    /// The backend files the token under whichever we send and picks the APNs host per token;
    /// a wrong value self-corrects on the first `BadDeviceToken`.
    func registerDeviceToken(_ token: String) async throws -> UserPropertiesResponse {
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        let body = ["apnsDeviceToken": token, "apnsEnvironment": environment]
        return try await request(
            endpoint: "/user/properties",
            method: "POST",
            body: body,
            headers: APIConfig.commonHeaders,
            requiresAuth: true
        )
    }

    /// Tell the backend this device's token is no longer bound to the signed-in account.
    ///
    /// Must be called while the JWT is still valid — i.e. BEFORE auth credentials are cleared,
    /// or this 401s and the token stays attached to the account that just left.
    func deregisterDeviceToken() async throws -> UserPropertiesResponse {
        return try await request(
            endpoint: "/user/properties",
            method: "POST",
            body: DeregisterTokenRequest(),
            headers: APIConfig.commonHeaders,
            requiresAuth: true
        )
    }

    /// Staging-only: ask the backend to push to this account after a short delay.
    /// The route does not exist in production, so this 403s there.
    func postTestNotification(type: String = "unlock-strength-tier-nudge",
                              delaySeconds: Int = 5) async throws -> MessageResponse {
        return try await request(
            endpoint: "/notifications/test",
            method: "POST",
            body: TestNotificationRequest(notificationType: type, delaySeconds: delaySeconds),
            requiresAuth: true
        )
    }

    /// Body for `deregisterDeviceToken`.
    ///
    /// Emits `{"apnsDeviceToken": null}` — an explicit null, never an omitted key. User
    /// properties use key-presence semantics: present means update, absent means leave alone,
    /// null means remove. `UserPropertiesRequest` deliberately OMITS nil fields, which is the
    /// opposite of what deregistering needs, so this cannot reuse it.
    private struct DeregisterTokenRequest: Encodable {
        enum CodingKeys: String, CodingKey { case apnsDeviceToken }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeNil(forKey: .apnsDeviceToken)
        }
    }

    private struct TestNotificationRequest: Encodable {
        let notificationType: String
        let delaySeconds: Int
    }

    // MARK: - Insights Endpoints

    // Only the tier-unlock pair remains. `/insights/weekly` served Weekly Progress Narratives,
    // which Smart Sessions replaced; `/insights/starter` was superseded by tier unlocks and had
    // no caller for some time before that.
    func postTierUnlock(tier: String) async throws -> TierUnlockResponse {
        return try await request(
            endpoint: "/insights/tier-unlock",
            method: "POST",
            body: ["tier": tier],
            requiresAuth: true
        )
    }

    /// Record which Apple Ads campaign produced this install.
    ///
    /// Fire-and-forget from the caller's point of view: it runs in a background task after
    /// authentication and must never affect what the user sees.
    func postAdAttribution(_ payload: AdAttributionRequest) async throws {
        let _: MessageResponse = try await request(
            endpoint: "/user/ad-attribution",
            method: "POST",
            body: payload,
            requiresAuth: true
        )
    }

    // MARK: - Sessions

    /// Generate today's session. Premium-only; expect this to take up to ~20 seconds.
    ///
    /// Makes exactly one attempt, matching the backend, which also makes exactly one. It
    /// sits behind API Gateway's fixed 29s ceiling, so a retry loop on either side would
    /// risk a bare 504 with no error body. A 503 carries `retryable: true` and means "ask
    /// again" — the Session tab's Retry button is the retry.
    func generateSession(
        mode: SessionMode,
        catalog: [SetPlanCatalogEntry],
        chips: [String],
        note: String,
        excludedLifts: [String]
    ) async throws -> GeneratedSessionResponse {
        let body = GeneratedSessionRequest(
            mode: mode,
            setPlanCatalog: catalog,
            userContext: SessionUserContext(chips: chips, note: note, excludedLifts: excludedLifts)
        )

        // The whole response, not just `session` — `nothing_to_recommend` sits beside it
        // and the caller needs both to tell "already trained today" from a real failure.
        return try await request(
            endpoint: "/sessions/generate",
            method: "POST",
            body: body,
            requiresAuth: true
        )
    }

    func getTierUnlocks() async throws -> TierUnlocksListResponse {
        return try await request(
            endpoint: "/insights/tier-unlocks",
            method: "GET",
            requiresAuth: true
        )
    }

    // MARK: - Request Method with Date Decoding

    private func requestWithDateDecoding<T: Decodable>(
        endpoint: String,
        method: String = "GET",
        body: Encodable? = nil,
        requiresAuth: Bool = false
    ) async throws -> T {
        if requiresAuth {
            try await refreshTokenIfNeeded()
        }

        guard let url = URL(string: APIConfig.baseURL + endpoint) else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method

        var allHeaders = APIConfig.commonHeaders
        if requiresAuth, let token = KeychainService.shared.getAccessToken() {
            allHeaders["Authorization"] = "Bearer \(token)"
        }

        for (key, value) in allHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }

        if let body = body {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            request.httpBody = try encoder.encode(body)
        }

        SyncLogger.api.debug("\(method) \(endpoint)")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw APIError.invalidResponse
            }

            if httpResponse.statusCode == 401 {
                SyncLogger.api.error("401 Unauthorized: \(method) \(endpoint)")
                throw APIError.unauthorized
            }

            if !(200...299).contains(httpResponse.statusCode) {
                if let errorResponse = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
                    SyncLogger.api.error("HTTP \(httpResponse.statusCode): \(method) \(endpoint) — \(errorResponse.message)")
                    throw APIError.httpError(httpResponse.statusCode, errorResponse.message)
                }
                SyncLogger.api.error("HTTP \(httpResponse.statusCode): \(method) \(endpoint)")
                throw APIError.httpError(httpResponse.statusCode, "Unknown error")
            }

            SyncLogger.api.debug("\(method) \(endpoint) → \(httpResponse.statusCode) (\(data.count) bytes)")

            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .custom { decoder in
                    let container = try decoder.singleValueContainer()
                    let string = try container.decode(String.self)

                    let iso = ISO8601DateFormatter()
                    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    if let date = iso.date(from: string) { return date }

                    iso.formatOptions = [.withInternetDateTime]
                    if let date = iso.date(from: string) { return date }

                    // Python's +00:00 offset with microseconds
                    let df = DateFormatter()
                    df.locale = Locale(identifier: "en_US_POSIX")
                    df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSSZZZZZ"
                    if let date = df.date(from: string) { return date }

                    df.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
                    if let date = df.date(from: string) { return date }

                    throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unable to parse date: \(string)"))
                }
                let decodedData = try decoder.decode(T.self, from: data)
                return decodedData
            } catch {
                let rawBody = String(data: data.prefix(500), encoding: .utf8) ?? "<non-utf8>"
                SyncLogger.api.error("Decode error: \(method) \(endpoint) — \(error)\nRaw body: \(rawBody)")
                throw APIError.decodingError(error)
            }
        } catch let error as APIError {
            switch error {
            case .unauthorized, .httpError(403, _):
                break
            default:
                SentrySDK.capture(error: error)
            }
            throw error
        } catch {
            let isTransient = [.cancelled, .timedOut, .networkConnectionLost].contains((error as? URLError)?.code)
            if !isTransient {
                SyncLogger.api.error("Network error: \(method) \(endpoint) — \(error)")
                SentrySDK.capture(error: error)
            }
            throw APIError.networkError(error)
        }
    }
}
