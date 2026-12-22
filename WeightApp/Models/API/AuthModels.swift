//
//  AuthModels.swift
//  WeightApp
//
//  Created by Zach Mitchell on 1/23/26.
//

import Foundation

// MARK: - Request Models

struct CreateUserRequest: Codable {
    let emailAddress: String
    let password: String
    /// Recorded once as `firstAppVersion` when the account is created. No custom `encode(to:)`
    /// here, so nil goes over the wire as JSON null — which the backend treats as not provided.
    let appVersion: String?
}

struct LoginRequest: Codable {
    let emailAddress: String
    let password: String
}

struct RefreshTokenRequest: Codable {
    let refreshToken: String
}

struct InitiatePasswordResetRequest: Codable {
    let emailAddress: String
}

struct ConfirmPasswordResetRequest: Codable {
    let emailAddress: String
    let code: String
    let newPassword: String
}

struct AppleSignInRequest: Codable {
    let identityToken: String
    let authorizationCode: String
    let email: String?
    let fullName: String?
    /// Sent on every Apple request, sign-up or sign-in. Only the new-user branch of the handler
    /// creates a user-properties row, so a returning user cannot have theirs re-seeded.
    let appVersion: String?
}

// MARK: - Response Models

struct AuthResponse: Codable {
    let userId: String
    let emailAddress: String
    let accessToken: String
    let refreshToken: String
    let accessTokenExpiresIn: Int
    let refreshTokenExpiresIn: Int
    let isNewUser: Bool?
}

struct RefreshResponse: Codable {
    let userId: String
    let accessToken: String
    let accessTokenExpiresIn: Int
}

struct MessageResponse: Codable {
    let message: String
}

struct ErrorResponse: Codable {
    let message: String
}

struct UserPropertiesRequest: Codable {
    var bodyweight: Double?
    var availableChangePlates: [Double]?
    var minReps: Int?
    var maxReps: Int?
    var clearBodyweight: Bool = false
    var biologicalSex: String?
    var clearBiologicalSex: Bool = false
    var weightUnit: String?
    var activeSetPlanId: String?
    var clearActiveSetPlan: Bool = false
    var stepsGoal: Int?
    var proteinGoal: Int?
    var bodyweightTarget: Double?
    var timezone: String?
    /// Device's current UTC offset in seconds east of UTC. A cache synced beside
    /// `timezone`; the identifier remains authoritative for resolving "right now".
    var utcOffsetSeconds: Int?
    var clearStepsGoal: Bool = false
    var clearProteinGoal: Bool = false
    var clearBodyweightTarget: Bool = false
    var hasMetStrengthTierConditions: Bool?
    // Push-only device metadata (never pulled back into local state)
    var locale: String?
    var language: String?
    var hasCompletedOnboarding: Bool?
    var latestAppVersion: String?
    /// When a new user first reached the Lift tab, i.e. got past the post-onboarding paywall.
    /// Push-only and write-once on the backend — see `SyncService.recordFirstLiftTabSeenIfArmed`.
    var firstLiftTabSeenAt: String?

    private enum CodingKeys: String, CodingKey {
        case bodyweight, availableChangePlates, minReps, maxReps
        case biologicalSex
        case weightUnit
        case activeSetPlanId
        case stepsGoal, proteinGoal, bodyweightTarget
        case timezone
        case utcOffsetSeconds
        case hasMetStrengthTierConditions
        case locale, language, hasCompletedOnboarding
        case latestAppVersion
        case firstLiftTabSeenAt
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if clearBodyweight {
            try container.encodeNil(forKey: .bodyweight)
        } else if let bodyweight = bodyweight {
            try container.encode(bodyweight, forKey: .bodyweight)
        }
        if let plates = availableChangePlates {
            try container.encode(plates, forKey: .availableChangePlates)
        }
        if let minReps = minReps {
            try container.encode(minReps, forKey: .minReps)
        }
        if let maxReps = maxReps {
            try container.encode(maxReps, forKey: .maxReps)
        }
        if clearBiologicalSex {
            try container.encodeNil(forKey: .biologicalSex)
        } else if let biologicalSex = biologicalSex {
            try container.encode(biologicalSex, forKey: .biologicalSex)
        }
        if let weightUnit = weightUnit {
            try container.encode(weightUnit, forKey: .weightUnit)
        }
        if clearActiveSetPlan {
            try container.encodeNil(forKey: .activeSetPlanId)
        } else if let activeSetPlanId = activeSetPlanId {
            try container.encode(activeSetPlanId, forKey: .activeSetPlanId)
        }
        if clearStepsGoal {
            try container.encodeNil(forKey: .stepsGoal)
        } else if let stepsGoal = stepsGoal {
            try container.encode(stepsGoal, forKey: .stepsGoal)
        }
        if clearProteinGoal {
            try container.encodeNil(forKey: .proteinGoal)
        } else if let proteinGoal = proteinGoal {
            try container.encode(proteinGoal, forKey: .proteinGoal)
        }
        if clearBodyweightTarget {
            try container.encodeNil(forKey: .bodyweightTarget)
        } else if let bodyweightTarget = bodyweightTarget {
            try container.encode(bodyweightTarget, forKey: .bodyweightTarget)
        }
        if let utcOffsetSeconds = utcOffsetSeconds {
            try container.encode(utcOffsetSeconds, forKey: .utcOffsetSeconds)
        }
        if let timezone = timezone {
            try container.encode(timezone, forKey: .timezone)
        }
        if let hasMetStrengthTierConditions = hasMetStrengthTierConditions {
            try container.encode(hasMetStrengthTierConditions, forKey: .hasMetStrengthTierConditions)
        }
        if let locale = locale {
            try container.encode(locale, forKey: .locale)
        }
        if let language = language {
            try container.encode(language, forKey: .language)
        }
        if let hasCompletedOnboarding = hasCompletedOnboarding {
            try container.encode(hasCompletedOnboarding, forKey: .hasCompletedOnboarding)
        }
        if let latestAppVersion = latestAppVersion {
            try container.encode(latestAppVersion, forKey: .latestAppVersion)
        }
        if let firstLiftTabSeenAt = firstLiftTabSeenAt {
            try container.encode(firstLiftTabSeenAt, forKey: .firstLiftTabSeenAt)
        }
    }
}

struct UserPropertiesResponse: Codable {
    let userId: String
    let bodyweight: Double?
    let availableChangePlates: [Double]?
    let minReps: Int?
    let maxReps: Int?
    let biologicalSex: String?
    let weightUnit: String?
    let activeSetPlanId: String?
    let stepsGoal: Int?
    let proteinGoal: Int?
    let bodyweightTarget: Double?
    let timezone: String?
    let utcOffsetSeconds: Int?
    let hasMetStrengthTierConditions: Bool?
    let createdDatetime: String
    let lastModifiedDatetime: String

    private enum CodingKeys: String, CodingKey {
        case userId, bodyweight, availableChangePlates, minReps, maxReps
        case biologicalSex, weightUnit
        case activeSetPlanId
        case stepsGoal, proteinGoal, bodyweightTarget, timezone, utcOffsetSeconds
        case hasMetStrengthTierConditions
        case createdDatetime, lastModifiedDatetime
    }
}

// MARK: - Token Storage

struct TokenStorage {
    let accessToken: String
    let refreshToken: String
    let userId: String
    let expiresAt: Date
    let refreshTokenExpiresAt: Date?
    let accessTokenLifetime: TimeInterval  // total lifetime in seconds

    var isExpired: Bool {
        Date() >= expiresAt
    }

    var shouldRefresh: Bool {
        let timeUntilExpiry = expiresAt.timeIntervalSince(Date())
        return timeUntilExpiry <= accessTokenLifetime * 0.25
    }

    var isRefreshTokenExpired: Bool {
        guard let refreshExpiry = refreshTokenExpiresAt else { return false }
        return Date() >= refreshExpiry
    }
}
