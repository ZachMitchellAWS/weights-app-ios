import Foundation
import SwiftData

@Model
final class ExerciseGroup {
    @Attribute(.unique) var groupId: UUID
    var name: String
    var exerciseIds: [UUID]
    var sortOrder: Int
    var isCustom: Bool
    var createdAt: Date
    var createdTimezone: String
    /// UTC offset in effect where and when this record was created, in seconds EAST of
    /// UTC (negative in the Americas). Captured on device, where the OS has current
    /// timezone rules — strictly more accurate than re-deriving it later from a bundled
    /// tzdata snapshot, and immune to retroactive revisions of historical offset rules.
    ///
    /// Optional because records written before this field existed have none; readers fall
    /// back to resolving `createdTimezone` against `createdAt`. Note `0` is a legal value
    /// (UTC, London in winter), so presence checks must test for nil, not falsiness.
    var createdUtcOffsetSeconds: Int?
    var lastModifiedDatetime: Date
    var deleted: Bool
    var pendingSync: Bool

    init(groupId: UUID = UUID(), name: String, exerciseIds: [UUID], sortOrder: Int, isCustom: Bool = true) {
        self.groupId = groupId
        self.name = name
        self.exerciseIds = exerciseIds
        self.sortOrder = sortOrder
        self.isCustom = isCustom
        let now = Date()
        self.createdAt = now
        self.createdTimezone = TimeZone.current.identifier
        // `now`, not `self.createdAt` — Swift forbids reading a stored property back until
        // every one of them is initialised, and several are assigned after this point.
        self.createdUtcOffsetSeconds = TimeZone.current.secondsFromGMT(for: now)
        self.lastModifiedDatetime = Date()
        self.deleted = false
        self.pendingSync = false
    }

    init(groupId: UUID, name: String, exerciseIds: [UUID], sortOrder: Int, isCustom: Bool,
         createdAt: Date, createdTimezone: String, createdUtcOffsetSeconds: Int? = nil,
         lastModifiedDatetime: Date,
         deleted: Bool = false, pendingSync: Bool = false) {
        self.groupId = groupId
        self.name = name
        self.exerciseIds = exerciseIds
        self.sortOrder = sortOrder
        self.isCustom = isCustom
        self.createdAt = createdAt
        self.createdTimezone = createdTimezone
        self.createdUtcOffsetSeconds = createdUtcOffsetSeconds ?? TimeZone.current.secondsFromGMT(for: createdAt)
        self.lastModifiedDatetime = lastModifiedDatetime
        self.deleted = deleted
        self.pendingSync = pendingSync
    }

    // MARK: - Built-in Group IDs (deterministic, segment 0002)

    static let tierExercisesId          = UUID(uuidString: "00000000-0000-0000-0002-000000000001")!
    static let deadliftsPlusId   = UUID(uuidString: "00000000-0000-0000-0002-000000000002")!
    static let squatsPlusId      = UUID(uuidString: "00000000-0000-0000-0002-000000000003")!
    static let benchPressPlusId  = UUID(uuidString: "00000000-0000-0000-0002-000000000004")!
    static let barbellRowPlusId  = UUID(uuidString: "00000000-0000-0000-0002-000000000005")!
    static let ohpPlusId         = UUID(uuidString: "00000000-0000-0000-0002-000000000006")!
    static let yourLiftsId       = UUID(uuidString: "00000000-0000-0000-0002-000000000007")!

    static let builtInIds: Set<UUID> = [
        tierExercisesId,
        deadliftsPlusId, squatsPlusId, benchPressPlusId,
        barbellRowPlusId, ohpPlusId,
        yourLiftsId
    ]

    /// Built-in groups whose CONTENTS belong to the user after they are first created.
    ///
    /// `SeedService.seedGroups` normally rewrites a built-in group's `exerciseIds` from the
    /// template on every launch, which is what keeps the presets authoritative. Your Lifts is
    /// seeded and then owned: it arrives with the five fundamentals and the user adds to it, so
    /// re-applying the template would silently delete every accessory they added on the next cold
    /// start. Name and sort order are still kept in step.
    static let userOwnedContentIds: Set<UUID> = [yourLiftsId]

    static let accessoryGroupForFundamental: [UUID: UUID] = [
        Exercise.deadliftsId: deadliftsPlusId,
        Exercise.squatsId: squatsPlusId,
        Exercise.benchPressId: benchPressPlusId,
        Exercise.barbellRowId: barbellRowPlusId,
        Exercise.overheadPressId: ohpPlusId,
    ]

    var isBuiltIn: Bool {
        ExerciseGroup.builtInIds.contains(groupId)
    }

    // MARK: - Built-in Definitions

    static let builtInTemplates: [ExerciseGroup] = [
        // BUILT IN RATHER THAN HAND-MADE, so it survives a reinstall and arrives identical on
        // every device, and `seedGroups` can repair it if it is ever missing.
        //
        // SEEDED WITH THE FIVE FUNDAMENTALS AND NOTHING ELSE. This is the state a user reaches the
        // first time they finish onboarding: the programme's spine, and an add button. Accessories
        // are theirs to choose — seeding pull-ups and curls would be the app deciding someone's
        // programme for them, and it would also make the add button look like a feature nobody
        // needs.
        //
        // Listed in `userOwnedContentIds`, so the template below seeds this group ONCE and never
        // rewrites it. Without that, every accessory the user added would be deleted on the next
        // cold start.
        ExerciseGroup(
            groupId: yourLiftsId,
            name: "Your Lifts",
            exerciseIds: [
                Exercise.deadliftsId,
                Exercise.squatsId,
                Exercise.benchPressId,
                Exercise.barbellRowId,
                Exercise.overheadPressId,
            ],
            sortOrder: 0,
            isCustom: false
        ),
        ExerciseGroup(
            groupId: tierExercisesId,
            name: "Strength Tier",
            exerciseIds: [
                Exercise.deadliftsId,
                Exercise.squatsId,
                Exercise.benchPressId,
                Exercise.barbellRowId,
                Exercise.overheadPressId,
            ],
            sortOrder: 1,
            isCustom: false
        ),
        ExerciseGroup(
            groupId: deadliftsPlusId,
            name: "Deadlifts+",
            exerciseIds: [
                Exercise.deadliftsId,
                Exercise.frontSquatsId,
                Exercise.backExtensionsId,
                Exercise.hangingLegRaisesId,
            ],
            sortOrder: 2,
            isCustom: false
        ),
        ExerciseGroup(
            groupId: squatsPlusId,
            name: "Squats+",
            exerciseIds: [
                Exercise.squatsId,
                Exercise.bulgarianSplitSquatsId,
                Exercise.romanianDeadliftsId,
                Exercise.standingCalfRaisesId,
            ],
            sortOrder: 3,
            isCustom: false
        ),
        ExerciseGroup(
            groupId: benchPressPlusId,
            name: "Bench Press+",
            exerciseIds: [
                Exercise.benchPressId,
                Exercise.dipsId,
                Exercise.flyesId,
                Exercise.lateralRaisesId,
            ],
            sortOrder: 4,
            isCustom: false
        ),
        ExerciseGroup(
            groupId: barbellRowPlusId,
            name: "Barbell Rows+",
            exerciseIds: [
                Exercise.barbellRowId,
                Exercise.pullUpsId,
                Exercise.barbellCurlsId,
                Exercise.pulloversId,
            ],
            sortOrder: 5,
            isCustom: false
        ),
        ExerciseGroup(
            groupId: ohpPlusId,
            name: "OHP+",
            exerciseIds: [
                Exercise.overheadPressId,
                Exercise.closeGripBenchPressId,
                Exercise.rearDeltFlysId,
                Exercise.cableYRaisesId,
            ],
            sortOrder: 6,
            isCustom: false
        ),
    ]
}
