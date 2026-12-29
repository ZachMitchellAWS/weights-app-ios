//
//  SessionModels.swift
//  WeightApp
//
//  Wire types for POST /sessions/generate.
//
//  Contract: WeightApp-backend/frontend-api-context/sessions.md
//
//  The backend assembles the model's inputs itself — recent training, strength tiers,
//  local dates — by reading DynamoDB. We send only the two things it cannot know: the set
//  plan catalog (which lives in client code and includes plans the user wrote) and
//  whatever the user said about today.
//
//  These use snake_case on the wire, unlike the rest of the app's DTOs. `APIService`
//  encodes with a plain `JSONEncoder` and no key strategy, so every property here carries
//  explicit `CodingKeys` rather than relying on a converter that is not configured.
//

import Foundation

// MARK: - Mode

/// Which lifts a session is built from.
///
/// `tier` is the original Session feature — the five strength-tier lifts — and what the
/// backend assumes when no mode is sent, so builds before 1.2.4 are unaffected. `all` builds
/// from the user's own recently trained lifts (the backend picks the 25 most recent in the last
/// 90 days, or 25 from the collection when there are none).
///
/// The raw values are the wire values. They are also what `@AppStorage` persists and what the
/// analytics `mode` property carries, so do not rename them.
enum SessionMode: String, Codable, CaseIterable, Identifiable {
    case tier
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tier: return "Tier Lifts"
        case .all: return "All Lifts"
        }
    }
}

// MARK: - Request

struct GeneratedSessionRequest: Encodable {
    let mode: SessionMode
    let setPlanCatalog: [SetPlanCatalogEntry]
    let userContext: SessionUserContext

    enum CodingKeys: String, CodingKey {
        case mode
        case setPlanCatalog = "set_plan_catalog"
        case userContext = "user_context"
    }
}

struct SetPlanCatalogEntry: Encodable {
    let id: String
    let name: String
    /// Sent as the app stores them — "redline" and "pr" included. The backend normalizes
    /// those to its own "near_max"/"progress" spellings, so translating here would be
    /// duplicated work with two chances to drift.
    let sequence: [String]
    let description: String
}

struct SessionUserContext: Encodable {
    let chips: [String]
    let note: String
    /// Fundamentals the user switched OFF in the context panel, by name.
    ///
    /// NAMES, not ids. The backend keys its own `strength.lifts` by lift name and resolves
    /// `exerciseItemId` itself; sending ids would mean the client choosing a key the backend
    /// does not use.
    ///
    /// Exclusions rather than inclusions, matching `DraftContext`: the default — every lift
    /// eligible — is then the empty array, and an older client that omits the field entirely
    /// means the same thing.
    let excludedLifts: [String]

    enum CodingKeys: String, CodingKey {
        case chips
        case note
        case excludedLifts = "excluded_lifts"
    }
}

// MARK: - Response

struct GeneratedSessionResponse: Decodable {
    let session: GeneratedSession
    /// True when the user has already trained everything worth recommending today, so the
    /// generator deliberately chose nothing. A real answer, not a failure.
    ///
    /// Sent explicitly rather than inferred from `session.items.isEmpty`, because the
    /// client must distinguish this from the different case where items arrived but none
    /// resolved to a local exercise — one is normal, the other is a bug worth reporting.
    let nothingToRecommend: Bool?
    /// False when the free-text note was withheld from the generator — flagged by
    /// moderation, or unscreenable because the service was down.
    ///
    /// Deliberately one boolean with no reason code. Both causes are "couldn't be used" to
    /// the user, and distinguishing them would tell anyone probing the filter which of the
    /// two they hit. Optional so older responses decode as "used".
    let noteUsed: Bool?
    /// The mode the backend actually used. Absent from responses served before modes existed.
    let mode: SessionMode?

    enum CodingKeys: String, CodingKey {
        case session
        case nothingToRecommend = "nothing_to_recommend"
        case noteUsed = "note_used"
        case mode
    }
}

struct GeneratedSession: Decodable {
    let summary: String
    let items: [GeneratedSessionItem]
}

struct GeneratedSessionItem: Decodable {
    /// `exerciseItemId`. Guaranteed to be a lift the backend offered — it rejects its own
    /// generation with a 502 rather than returning an id that resolves to nothing. In Tier Lifts
    /// mode always one of the five; in All Lifts mode any of the user's exercises.
    let exerciseId: String
    let exerciseName: String
    let setPlanId: String
    let setPlanName: String
    let rationale: String

    enum CodingKeys: String, CodingKey {
        case exerciseId = "exercise_id"
        case exerciseName = "exercise_name"
        case setPlanId = "set_plan_id"
        case setPlanName = "set_plan_name"
        case rationale
    }
}
