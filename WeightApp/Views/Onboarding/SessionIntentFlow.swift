//
//  SessionIntentFlow.swift
//  WeightApp
//
//  The last two onboarding steps: a next-session question, and a reminder permission
//  ask that schedules a one-time local notification from the answer.
//
//  SCOPE
//  The reminder is a LOCAL notification. The backend has no APNs send path — it stores
//  `apnsDeviceToken` and nothing reads it — so scheduling happens on-device. Granting
//  permission still registers for remote notifications, which keeps the token flowing
//  as groundwork for a future server-side sender.
//
//  The chosen intent lives on-device only (UserDefaults via `PushNotificationService`,
//  plus an Amplitude user property). Nothing server-side consumes it today.
//
//  `MockSystemPermissionAlert` survives for one reason: the standalone dev preview at
//  the bottom of this file passes `usesMockPermissionPrompt: true`. iOS shows its
//  permission dialog once per install, so iterating on this screen against the real
//  prompt would consume it and require a reinstall to test again.
//

import SwiftUI

// MARK: - Intent model

/// The user's answer to "when's your next session?", plus the reminder timestamp
/// each answer implies.
enum NextSessionIntent: String, CaseIterable, Identifiable {
    case today = "Today"
    case tomorrow = "Tomorrow"
    case thisWeekend = "This weekend"
    case notSure = "Not sure yet"

    var id: String { rawValue }

    // MARK: Declared intent

    /// The answer the user gave during onboarding, remembered past the flow.
    ///
    /// Stored here rather than reusing `PushNotificationService`'s reminder key, which is
    /// written only inside the notification-scheduling success callback and cleared whenever
    /// the reminder is cancelled or consumed. Both are wrong for this: a user who DECLINED
    /// notifications still answered the question, and their answer should outlive the
    /// reminder it was collected for.
    private static let declaredKey = "onboardingSessionIntent"

    /// What they said, or nil if they never reached the step (every account created before
    /// it shipped).
    static var declared: NextSessionIntent? {
        guard let raw = UserDefaults.standard.string(forKey: declaredKey) else { return nil }
        return NextSessionIntent(rawValue: raw)
    }

    static func recordDeclared(_ intent: NextSessionIntent) {
        UserDefaults.standard.set(intent.rawValue, forKey: declaredKey)
    }

    static func clearDeclared() {
        UserDefaults.standard.removeObject(forKey: declaredKey)
    }

    /// The single anchor hour for every scheduled reminder. "Today" is the only rule
    /// expressed as an offset, and even it falls back to this hour when clamped.
    static let anchorHour = 11

    /// Lead time for "Today" before any clamping.
    static let todayLeadHours = 2

    /// Days out for "Not sure yet".
    static let notSureLeadDays = 3

    /// Hours outside which a reminder must not land. A "Today" answer late at night
    /// would otherwise fire in the small hours — a poor first impression for the only
    /// notification this app ever sends.
    static let earliestHour = 8
    static let latestHour = 22

    /// Subline on the reminder screen. Deliberately vague for "Not sure yet" even
    /// though it now schedules like the others — someone who said they don't know
    /// their plans shouldn't be handed a specific time back.
    var reminderSublineTail: String {
        switch self {
        case .notSure:
            return " when it's been a few days, so you don't lose momentum."
        default:
            return " before your session so you can unlock your Starting Strength Tier."
        }
    }

    /// Caps label on the timeline's first step.
    var sessionOneLabel: String {
        switch self {
        case .today:       return "SESSION 1 · TODAY"
        case .tomorrow:    return "SESSION 1 · TOMORROW"
        case .thisWeekend: return "SESSION 1 · THIS WEEKEND"
        // The one answer with no date in it. Everything else names a day; this names a
        // condition, which is the honest version of what they told us.
        case .notSure:     return "SESSION 1 · WHEN YOU'RE READY"
        }
    }

    /// Tail of the reminder line, after the gold "one reminder".
    ///
    /// INTERPOLATES `notSureLeadDays` RATHER THAN SAYING "3". The schedule and the sentence
    /// describing it are two statements of the same fact, and a copy edit that moved one without
    /// the other would leave the screen lying about when the notification arrives.
    var reminderLineTail: String {
        switch self {
        case .notSure:
            return " in \(Self.notSureLeadDays) days so you don't lose momentum."
        case .today, .tomorrow, .thisWeekend:
            return " before your session."
        }
    }

    /// Body copy for the sample notification.
    /// Read by both the real notification and the onboarding preview banner, so the
    /// two cannot drift.
    var bannerBody: String {
        switch self {
        case .notSure:
            return "Ready when you are. Log one set of each lift to unlock your Starting Strength Tier."
        default:
            return "Session time. Log one set of each lift to unlock your Starting Strength Tier."
        }
    }

    /// Declarative confirmation, used as the reminder screen's headline so it reads
    /// as acknowledging the answer rather than asking again.
    var confirmationHeadline: String {
        switch self {
        case .today: return "TODAY IT IS."
        case .tomorrow: return "TOMORROW IT IS."
        case .thisWeekend: return "THIS WEEKEND IT IS."
        case .notSure: return "NO PROBLEM."
        }
    }

    /// When the reminder should fire. Every answer now yields a concrete time.
    func targetDate(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        switch self {
        case .today:
            let raw = now.addingTimeInterval(TimeInterval(Self.todayLeadHours) * 3600)
            return Self.clampedToWakingHours(raw, calendar: calendar)

        case .tomorrow:
            return Self.nextAnchorHour(after: now, addingDays: 1, calendar: calendar)

        case .notSure:
            return Self.nextAnchorHour(after: now, addingDays: Self.notSureLeadDays, calendar: calendar)

        case .thisWeekend:
            // Next Saturday morning, strictly after now — so answering on a Saturday
            // afternoon points at the following weekend rather than the past.
            var components = DateComponents()
            components.weekday = 7            // Saturday
            components.hour = Self.anchorHour
            components.minute = 0
            return calendar.nextDate(after: now, matching: components, matchingPolicy: .nextTime)
                ?? now.addingTimeInterval(TimeInterval(Self.todayLeadHours) * 3600)
        }
    }

    /// `anchorHour` on the day `days` from `now`.
    private static func nextAnchorHour(after now: Date, addingDays days: Int, calendar: Calendar) -> Date {
        let shifted = calendar.date(byAdding: .day, value: days, to: now) ?? now
        return calendar.date(bySettingHour: anchorHour, minute: 0, second: 0, of: shifted) ?? shifted
    }

    /// Pushes a time that lands overnight to the next `anchorHour`.
    ///
    /// Handles both tails with one rule, because "the next 11:00 after this instant"
    /// resolves to later the same morning for a pre-dawn target and to the following
    /// morning for a late-evening one. A same-day clamp can't work for the 11:30pm
    /// case — every remaining hour that day is already in the past.
    private static func clampedToWakingHours(_ date: Date, calendar: Calendar) -> Date {
        let hour = calendar.component(.hour, from: date)
        guard hour >= latestHour || hour < earliestHour else { return date }

        var components = DateComponents()
        components.hour = anchorHour
        components.minute = 0
        return calendar.nextDate(after: date, matching: components, matchingPolicy: .nextTime) ?? date
    }

    /// Timestamp shown in the banner's top-right, as iOS would display it.
    func bannerTimeLabel(from now: Date = Date(), calendar: Calendar = .current) -> String {
        let target = targetDate(from: now, calendar: calendar)
        let formatter = DateFormatter()
        switch self {
        case .today:
            // A clamped "Today" lands tomorrow, so name the day rather than an hour
            // that would read as today.
            if !calendar.isDate(target, inSameDayAs: now) { return "tomorrow" }
            formatter.dateFormat = "h:mm a"
            return formatter.string(from: target)
        case .tomorrow:
            return "tomorrow"
        case .thisWeekend:
            formatter.dateFormat = "EEE"
            return formatter.string(from: target)
        case .notSure:
            // Stays vague on purpose, even though a time is now scheduled.
            return "later"
        }
    }

    /// Whole hours from `now` until the reminder — the analytics lead-time property.
    func hoursAhead(from now: Date = Date(), calendar: Calendar = .current) -> Int {
        let seconds = targetDate(from: now, calendar: calendar).timeIntervalSince(now)
        return max(0, Int((seconds / 3600).rounded()))
    }
}

/// What the permission ask resolved to.
enum PermissionOutcome: String {
    case granted = "granted"
    case denied = "denied"
    case skipped = "skipped (No thanks)"
    case notAsked = "not asked"
}

// MARK: - Step 1: the session question

/// Matches the layout contract of the later onboarding steps (`OnboardingBodyProfileStep`
/// et al): own progress dots, own full-width CTA, navigation delegated to the caller.
struct OnboardingSessionIntentStep: View {
    let pageIndex: Int
    let totalPages: Int
    @Binding var intent: NextSessionIntent
    /// Caller decides where Continue goes, since that depends on the answer.
    let onContinue: (NextSessionIntent) -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                Text("WHEN'S YOUR NEXT SESSION?")
                    .font(.bebasNeue(size: 34))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                (
                    Text("The app will help you show up ready to unlock your ")
                        .foregroundStyle(.white.opacity(0.7))
                    + Text("Strength Tier").foregroundStyle(Color.appAccent)
                    + Text(".").foregroundStyle(.white.opacity(0.7))
                )
                .font(.inter(size: 17))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            }

            Spacer().frame(height: 32)

            VStack(spacing: 10) {
                ForEach(NextSessionIntent.allCases) { option in
                    SessionOptionCard(title: option.rawValue, isSelected: option == intent) {
                        // Selection only. Advancing stays with Continue, matching every
                        // other onboarding step and preserving the tap-through rhythm:
                        // a user mashing Continue proceeds on the preselected answer.
                        withAnimation(.easeOut(duration: 0.15)) { intent = option }
                    }
                }
            }
            .padding(.horizontal, 24)

            Spacer()

            VStack(spacing: OnboardingLayout.dotsToCtaGap) {
                OnboardingStepDots(pageIndex: pageIndex, totalPages: totalPages)

                Button {
                    onContinue(intent)
                } label: {
                    Text("Continue")
                        .font(.interSemiBold(size: 16))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color.appAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 32)
            }
            .padding(.bottom, OnboardingLayout.ctaBottomInset)
        }
    }
}

// MARK: - Step 2: the reminder ask

struct OnboardingReminderStep: View {
    let pageIndex: Int
    let totalPages: Int
    let intent: NextSessionIntent
    /// When true, draws a replica of the iOS dialog instead of asking for real. Only
    /// the standalone dev preview sets this — the system prompt appears once per
    /// install, so iterating on this screen would otherwise consume it for good.
    var usesMockPermissionPrompt: Bool = false
    let onResolved: (PermissionOutcome) -> Void

    @State private var showSystemAlert = false
    /// One-way latch: every path that sets it also resolves the step, so it cannot
    /// strand the user. The mock alert has no dismiss-without-answering path.
    @State private var isResolving = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                // NO SUBLINE ON THIS STEP, which every other onboarding screen has.
                //
                // It read "First, set your baseline. / Smart Sessions takes it from there." —
                // a summary of the two things the timeline directly below then draws, labelled
                // and in order. Saying it twice cost about 50pt on the step with the most to
                // show, so the timeline inherited the space instead.
                Text(intent.confirmationHeadline)
                    .font(.bebasNeue(size: 34))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                // FLEXIBLE ON BOTH SIDES, so the timeline sits centred in whatever is left
                // between the header and the reminder line rather than hanging off the top. The
                // minimums stop it touching either on a small phone, where there is nothing
                // spare to distribute.
                Spacer(minLength: 28)

                // ONE CARD AROUND BOTH STEPS, matching every other screen in the flow.
                //
                // `Color(white: 0.12)` at radius 16 inset 24 is the flow's card — screens one,
                // three, four and five all use it, and this was the one step whose content sat
                // loose on the background. A two-row timeline is exactly the kind of thing a card
                // helps: the rows are a sequence, and a shared edge says they are one object rather
                // than two headings that happen to be stacked.
                //
                // Inner padding is 18 rather than the 20 the chart cards use, because the timeline
                // already carries its own leading rail and reads as inset without it.
                // VERTICAL 28 AGAINST HORIZONTAL 18. The first row's label sits right at the top
                // of the timeline and the last row's detail right at the bottom, so even padding
                // left both ends looking clipped by the card — a sequence has to look like it
                // starts and stops inside its container. The sides need less because the timeline
                // already carries its own leading rail.
                FirstSessionTimeline(intent: intent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity)
                    .background(Color(white: 0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .padding(.horizontal, 24)

                Spacer(minLength: 28)

                // MOVED DOWN HERE, out of the subline. The ask used to be the second thing on
                // the screen, before anything had explained what the reminder was for; it now
                // sits directly above the button that acts on it.
                (
                    Text("Get ").foregroundStyle(.white.opacity(0.55))
                    + Text("one reminder").foregroundStyle(Color.appAccent)
                    + Text(intent.reminderLineTail).foregroundStyle(.white.opacity(0.55))
                )
                .font(.inter(size: 14))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.bottom, 18)

                // 20, matching every other step — see the note on the bottom inset below. This
                // was 16, the last 4pt of the same drift.
                VStack(spacing: OnboardingLayout.dotsToCtaGap) {
                    OnboardingStepDots(pageIndex: pageIndex, totalPages: totalPages)

                    VStack(spacing: 14) {
                        Button {
                            // Same latch as the other self-advancing steps. Without it,
                            // repeated taps spawn concurrent requests that each call
                            // `onResolved`, completing onboarding more than once and
                            // double-firing the scheduled event.
                            guard !isResolving else { return }
                            isResolving = true
                            if usesMockPermissionPrompt {
                                showSystemAlert = true
                            } else {
                                Task { await requestAndSchedule() }
                            }
                        } label: {
                            Text("Remind me")
                                .font(.interSemiBold(size: 16))
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .background(Color.appAccent)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)

                        // Quiet, but deliberately still legible. Burying this reads as a
                        // dark pattern to exactly the skeptical users worth keeping.
                        //
                        // Skipping leaves authorization `.notDetermined`, so the Progress
                        // tab's ask stays reachable for exactly these users.
                        Button {
                            guard !isResolving else { return }
                            isResolving = true
                            // Only tracked for the real flow — the dev preview would
                            // otherwise pollute the funnel with internal runs.
                            if !usesMockPermissionPrompt {
                                AmplitudeService.shared.track(
                                    .notificationPermissionSkipped(
                                        source: "onboarding",
                                        intent: intent.rawValue
                                    )
                                )
                            }
                            onResolved(.skipped)
                        } label: {
                            Text("No thanks")
                                .font(.inter(size: 15))
                                .foregroundStyle(.white.opacity(0.55))
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 32)
                }
                // 10, NOT 46, AND THE NUMBER IS DERIVED.
                //
                // THE PRIMARY BUTTON HAS TO LAND WHERE CONTINUE LANDS. Every other onboarding step
                // puts its button 50pt off the bottom; this step has a second, quieter button under
                // it, so the same 46 put "Remind me" 36pt HIGHER than the Continue a reader has
                // just tapped through four times — close enough to "No thanks" that anyone moving
                // fast taps the wrong one. The ask reads as a dark pattern by accident.
                //
                // Working up from the bottom: 10 + 26 for "No thanks" + 14 of inner spacing puts
                // the primary's lower edge back at 50. The step dots follow for free, because they
                // sit a fixed 20 above the primary on every screen — so 121 off the bottom here and
                // 121 everywhere else, and nothing in the control block moves between steps.
                .padding(.bottom, OnboardingLayout.secondaryCtaBottomInset)
            }

            if showSystemAlert {
                MockSystemPermissionAlert(
                    onAllow: { showSystemAlert = false; onResolved(.granted) },
                    onDeny: { showSystemAlert = false; onResolved(.denied) }
                )
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: showSystemAlert)
    }

    /// Ask for real, and schedule only on a grant.
    ///
    /// The fire date is computed here rather than reusing the one the banner previewed,
    /// so a user who sits on this screen for a while still gets an accurate offset for
    /// the "Today" case.
    @MainActor
    private func requestAndSchedule() async {
        let granted = await PushNotificationService.shared.requestAuthorization(source: "onboarding")
        guard granted else {
            onResolved(.denied)
            return
        }
        let firesAt = Date()
        PushNotificationService.shared.scheduleSessionReminder(
            intent: intent,
            at: intent.targetDate(from: firesAt),
            now: firesAt
        )
        onResolved(.granted)
    }
}

// MARK: - First-session timeline

/// The two-step plan: a baseline session, then Smart Sessions forever after.
///
/// STATIC ILLUSTRATION, DELIBERATELY. The session in step 2 is hardcoded and identical for
/// everyone — at this point in onboarding there is no training history to generate from, and a
/// screen that called the generator would be slow, would fail offline, and would show a different
/// session to every reader. The same decision the paywall's demo session makes, for the same
/// reasons.
///
/// ALWAYS THE FIVE FUNDAMENTALS in step 1, even for a user who added accessories on the lift
/// selection step. The baseline is what unlocks a Strength Tier, and that is defined by the five.
private struct FirstSessionTimeline: View {
    let intent: NextSessionIntent

    /// Rail geometry. The marker column is this wide and the connecting line runs down its centre.
    private static let railWidth: CGFloat = 12
    private static let markerSize: CGFloat = 10
    /// Gap between the two steps. The rail has to bridge it, so it is referenced rather than
    /// written twice — see the background below.
    ///
    /// 40, up from 26 then 18. With the subline gone this step has room to spend, and the gap is
    /// the only thing separating two halves that otherwise look alike — a caps label over a title
    /// over content, twice. Widening it is what makes them read as two moments rather than as one
    /// list with a line down the side.
    ///
    /// Measured from the bottom of the five ring icons to the top of "EVERY SESSION AFTER".
    /// 46, up from 40. The card around this timeline gave the two steps a shared edge, and inside
    /// one the gap that separates them has to work harder than it did against open background —
    /// two labelled blocks inside a single box read as one list unless the space between them is
    /// clearly larger than the space within either.
    private static let stepGap: CGFloat = 46

    var body: some View {
        VStack(spacing: 0) {
            // ONE LINE WHERE THERE WERE TWO. "Your baseline" over "One set of each lift unlocks
            // your Strength Tier." said the same thing twice — the title named the idea and the
            // line underneath explained it, on a step whose five icons were already doing the
            // explaining. The merged sentence states the deal and the icons show the lifts.
            step(
                marker: filledDot,
                label: intent.sessionOneLabel,
                title: "Five sets to unlock your Strength Tier.",
                bridgesToNext: true
            ) {
                HStack(spacing: 11) {
                    ForEach(TrendsCalculator.fundamentalExercises, id: \.id) { lift in
                        LiftRingIcon(icon: lift.icon)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 10)
            }

            step(
                marker: hollowRing,
                label: "EVERY SESSION AFTER",
                title: "Smart Sessions, built for you",
                bridgesToNext: false
            ) {
                VStack(spacing: 0) {
                    SampleSessionRow(
                        icon: "DeadliftIcon",
                        name: "Deadlifts",
                        efforts: [.easy, .easy, .moderate, .moderate, .hard, .progress],
                        reason: "Ready for a new best."
                    )
                    Divider().overlay(Color.white.opacity(0.08))
                    // LONGER AND WITH MORE IN IT THAN THE DEADLIFT ROW, but no progress tile —
                    // only one lift in a session carries the amber, and spending it twice would
                    // say the app asks for a new best on everything at once.
                    SampleSessionRow(
                        icon: "BenchPressIcon",
                        name: "Bench Press",
                        efforts: [.easy, .moderate, .moderate, .moderate, .hard],
                        reason: "Build volume."
                    )
                    Divider().overlay(Color.white.opacity(0.08))
                    // THREE LIFTS, WHICH IS A REAL SESSION. The contract says `session.items` is
                    // "one to five entries, one per lift, never repeats a lift", so three sits in
                    // the middle of what the generator actually returns — two looked like a
                    // sample and five would not fit.
                    //
                    // A vertical press, after a hinge and a horizontal press: three patterns, no
                    // overlap, which is the shape a sensible day takes. And the reason NAMES A
                    // CAUSE rather than describing the work, matching the contract's own example
                    // ("Five days since your last pull") — that is the thing being sold here.
                    SampleSessionRow(
                        icon: "OverheadPressIcon",
                        name: "Overhead Press",
                        efforts: [.easy, .moderate, .moderate],
                        reason: "Five days since you pressed."
                    )
                }
                // NO VERTICAL PADDING HERE, AND THAT IS THE FIX. Each row already pads itself
                // by 11; this added 10 more to the FIRST row's top and the LAST row's bottom and
                // nothing in between, so the outer edges got 21 while the divider got 11. The
                // result was two blocks each shoved toward the divider — too much air above
                // "Deadlifts", too little under it, and the mirror of that on "Bench Press".
                //
                // At zero the rows own their spacing entirely: 11 above and below each, so each
                // is centred in its own band and the divider sits midway between them.
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(white: 0.10))
                )
                // Amber, and faint. The card is an illustration of the thing being sold, so it
                // takes the accent — but at full strength the border would outrank the set tiles
                // inside it, which are the part doing the explaining.
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.appAccent.opacity(0.30), lineWidth: 1)
                )
                // On top of the stack's own 5pt, so the card reads as an illustration BELOW the
                // title rather than as the title's own background.
                .padding(.top, 8)
            }
        }
    }

    // MARK: Rail

    private var filledDot: some View {
        Circle()
            .fill(Color.appAccent)
            .frame(width: Self.markerSize, height: Self.markerSize)
    }

    /// Hollow, because this step has not happened yet and will not happen once — it is the
    /// state the app settles into. A second filled dot would read as a second event.
    private var hollowRing: some View {
        Circle()
            .strokeBorder(Color.appAccent, lineWidth: 1.5)
            .frame(width: Self.markerSize, height: Self.markerSize)
    }

    @ViewBuilder
    private func step<Marker: View, Content: View>(
        marker: Marker,
        label: String,
        title: String,
        bridgesToNext: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            marker
                .frame(width: Self.railWidth, alignment: .center)
                // Centres the marker on the label's cap height rather than its line box, so the
                // dot reads as level with the text beside it.
                .padding(.top, 3)

            // 8, UP FROM 5. Label, title, content — three things at three sizes, and at 5 they
            // read as one paragraph with the first line in caps. The card has the room: this slot
            // sits between two flexible spacers that were absorbing it anyway.
            VStack(alignment: .leading, spacing: 8) {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.6)
                    .foregroundStyle(Color.appAccent)

                Text(title)
                    .font(.interSemiBold(size: 17))
                    .foregroundStyle(.white)

                content()
            }

            Spacer(minLength: 0)
        }
        .padding(.bottom, bridgesToNext ? Self.stepGap : 0)
        // THE RAIL IS A BACKGROUND, NOT A STACK SIBLING. Drawn behind the row it belongs to, it
        // takes that row's height automatically — including the bottom padding above, which is
        // what carries the line across the gap and into the next marker. A `Rectangle` in a
        // `VStack` beside the marker would have to be told a height nobody knows at build time.
        .background(alignment: .topLeading) {
            if bridgesToNext {
                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 1)
                    .padding(.leading, (Self.railWidth - 1) / 2)
                    .padding(.top, Self.markerSize + 5)
            }
        }
    }
}

/// A fundamental in a gold ring. Lifted from the retired "Find Your Starting Strength" step, at
/// about two-thirds the size and without its label or checkmark — here the five are one statement
/// ("a set of each"), not five things to be completed individually.
/// INTERNAL, NOT PRIVATE, since `ActiveSetPlanDetailView` draws the same ringed icons. Worth
/// sharing rather than copying for `glyphOverrides` alone — the overhead-press artwork carries
/// more internal margin than the others and needs a correction a second copy would forget.
struct LiftRingIcon: View {
    let icon: String

    private static let ringSize: CGFloat = 50
    private static let glyphSize: CGFloat = 26

    /// Glyphs that draw visually smaller than the rest at the same frame, and the size that
    /// evens them up.
    ///
    /// THE FRAME IS NOT THE PICTURE. `scaledToFit` matches bounding boxes, and the overhead press
    /// artwork carries more empty margin inside its own than the other four — so at an identical
    /// frame it renders noticeably smaller. The same correction `OnboardingFiveLiftsConcept`
    /// makes for the opposite case, where three glyphs are shrunk to match.
    private static let glyphOverrides: [String: CGFloat] = [
        "OverheadPressIcon": 30
    ]

    var body: some View {
        ZStack {
            Circle().fill(Color.appAccent.opacity(0.18))
            Circle().strokeBorder(Color.appAccent, lineWidth: 1.5)
            Image(exerciseIcon: icon)
                .resizable()
                .scaledToFit()
                .frame(width: glyph, height: glyph)
                .foregroundStyle(Color.appAccent)
        }
        .frame(width: Self.ringSize, height: Self.ringSize)
    }

    private var glyph: CGFloat {
        Self.glyphOverrides[icon] ?? Self.glyphSize
    }
}

/// One lift in the sample Smart Session. A compact form of the paywall's demo row: icon, name,
/// set tiles and the reason — without the tier label or the progress bar, which need a history
/// this reader does not have yet.
private struct SampleSessionRow: View {
    let icon: String
    let name: String
    let efforts: [EffortMode]
    let reason: String

    private static let glyphSize: CGFloat = 26
    /// Same correction `LiftRingIcon` makes, for the same asset and the same reason: the overhead
    /// press artwork carries more empty margin inside its bounding box than the others, so at an
    /// equal frame it draws visibly smaller.
    private static let glyphOverrides: [String: CGFloat] = ["OverheadPressIcon": 30]

    private var glyph: CGFloat { Self.glyphOverrides[icon] ?? Self.glyphSize }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(icon)
                .resizable()
                .scaledToFit()
                .frame(width: glyph, height: glyph)
                .foregroundStyle(Color.appAccent)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 8) {
                    Text(name)
                        .font(.interSemiBold(size: 15))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    HStack(spacing: 3) {
                        ForEach(Array(efforts.enumerated()), id: \.offset) { _, effort in
                            RoundedRectangle(cornerRadius: 2)
                                // `EffortMode.tileColor`, so these cannot drift from the tiles the
                                // Lift tab draws for a real set.
                                .fill(effort.tileColor)
                                .frame(width: 11, height: 11)
                        }
                    }
                }

                Text(reason)
                    .font(.inter(size: 13))
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // 11, UP FROM 7. This is half the gap on each side of the divider, so it is what decides
        // whether two lifts read as two entries or as one block with a line through it.
        .padding(.vertical, 11)
    }
}

// MARK: - Shared chrome

/// The onboarding flow's control-block geometry, in one place.
///
/// SIX STEPS DRAW THEIR OWN CTA and they were each carrying their own copy of these numbers. Two
/// had drifted — one gap of 24 where the rest used 20, one of 16 — and the result was a button that
/// moved between screens whose only job is to be tapped in sequence. Six literals cannot be kept
/// equal by inspection; one constant cannot drift.
///
/// If the CTA ever needs to move — to line up with the paywall's own, say — this is the single edit.
enum OnboardingLayout {
    /// Distance from the primary CTA's lower edge to the bottom of the safe area.
    static let ctaBottomInset: CGFloat = 50

    /// For the one step with a quieter button UNDER its primary — the reminder's "No thanks".
    ///
    /// DERIVED, NOT CHOSEN. The primary still has to land on `ctaBottomInset` like every other
    /// step, so what goes under it is that inset minus everything below the primary: the secondary
    /// button's own height and the gap between them. Writing a second literal here is how the
    /// reminder step ended up 36pt out in the first place.
    static let secondaryCtaGap: CGFloat = 14
    static let secondaryCtaHeight: CGFloat = 26
    static var secondaryCtaBottomInset: CGFloat {
        ctaBottomInset - secondaryCtaGap - secondaryCtaHeight
    }

    /// Gap between the page dots and the primary CTA.
    static let dotsToCtaGap: CGFloat = 20
}

/// The progress dots the later onboarding steps each render for themselves.
struct OnboardingStepDots: View {
    let pageIndex: Int
    let totalPages: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<totalPages, id: \.self) { index in
                Circle()
                    .fill(index == pageIndex ? Color.appAccent : Color.white.opacity(0.3))
                    .frame(width: 8, height: 8)
            }
        }
    }
}

// MARK: - Option card

/// Selected state uses an amber border plus a faint amber wash rather than a solid
/// amber fill, so it can't compete with the amber Continue button for primacy — on a
/// screen whose point is that tapping through lands on a good default, the CTA has to
/// stay the loudest element.
private struct SessionOptionCard: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.inter(size: 17))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.75))
                Spacer()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? Color.appAccent : .white.opacity(0.2))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(isSelected ? Color.appAccent.opacity(0.12) : Color(white: 0.16))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isSelected ? Color.appAccent : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Faux iOS notification banner

/// A drawn replica of a delivered iOS notification, showing the exact copy the user
/// would receive. Uses iOS banner styling, not app styling — it represents something
/// the system renders, not something we draw.
/// NO LONGER ON THE REMINDER STEP — the timeline replaced it on 2026-12-04. Still built, still
/// used by `SessionIntentMockFlow`, and the only rendering of what the notification actually looks
/// like, so it is kept rather than deleted.
private struct NotificationPreviewBanner: View {
    let timeLabel: String
    /// Named `message`, not `body` — the latter collides with SwiftUI's `var body`.
    let message: String

    /// The real app icon, pulled from the built bundle. Xcode synthesizes
    /// `CFBundleIcons` into the compiled Info.plist from the asset catalog, so the
    /// last entry in `CFBundleIconFiles` is loadable by name even though the source
    /// Info.plist has no such key. Falls back to the bull mark if that ever changes.
    private static let appIcon: UIImage? = {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let name = files.last
        else { return nil }
        return UIImage(named: name)
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let icon = Self.appIcon {
                    Image(uiImage: icon).resizable()
                } else {
                    // Fallback only — the previous stand-in inverted the real icon's
                    // colours, which is exactly what we're fixing.
                    Image("LiftTheBullIcon").resizable().renderingMode(.original)
                }
            }
            .scaledToFill()
            .frame(width: 38, height: 38)
            .clipShape(RoundedRectangle(cornerRadius: 9))

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text("LIFT THE BULL")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .tracking(0.4)
                    Spacer()
                    Text(timeLabel)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.5))
                }
                Text(message)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(12)
        .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
}

// MARK: - Mock iOS permission alert

/// Drawn replica of the iOS notification-permission dialog, so the flow can be walked
/// end to end without consuming the real one-shot system prompt. Intentionally uses
/// system blue and SF sizing rather than app styling — it should NOT look like our UI.
private struct MockSystemPermissionAlert: View {
    let onAllow: () -> Void
    let onDeny: () -> Void

    private let systemBlue = Color(red: 0.04, green: 0.52, blue: 1.0)

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()

            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    Text("“Lift the Bull” Would Like to Send You Notifications")
                        .font(.system(size: 17, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)

                    Text("Notifications may include alerts, sounds and icon badges. These can be configured in Settings.")
                        .font(.system(size: 13))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 16)
                .padding(.top, 19)
                .padding(.bottom, 16)

                Rectangle().fill(.white.opacity(0.18)).frame(height: 0.5)

                HStack(spacing: 0) {
                    Button(action: onDeny) {
                        Text("Don't Allow")
                            .font(.system(size: 17))
                            .foregroundStyle(systemBlue)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    Rectangle().fill(.white.opacity(0.18)).frame(width: 0.5, height: 44)
                    Button(action: onAllow) {
                        Text("Allow")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(systemBlue)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                .buttonStyle(.plain)
            }
            .frame(width: 270)
            .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
        }
    }
}

// MARK: - Standalone dev preview

/// Just these two screens, for fast iteration without clicking through all seven
/// onboarding pages. Composes the SAME step views the real flow uses, then shows a
/// debrief of what would have been stored.
struct SessionIntentMockFlow: View {
    @Environment(\.dismiss) private var dismiss

    @State private var page = 0
    @State private var intent: NextSessionIntent = .tomorrow
    @State private var outcome: PermissionOutcome = .notAsked
    @State private var now = Date()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer().frame(height: 60)

                Group {
                    switch page {
                    case 0:
                        OnboardingSessionIntentStep(pageIndex: 0, totalPages: 3, intent: $intent) { _ in
                            // Every answer now reaches the reminder screen; "Not sure yet"
                            // gets its own open-ended state there rather than skipping.
                            outcome = .notAsked
                            withAnimation { page = 1 }
                        }
                    case 1:
                        // Mock prompt here so iterating on this screen doesn't consume
                        // the install's one real system dialog.
                        OnboardingReminderStep(
                            pageIndex: 1,
                            totalPages: 3,
                            intent: intent,
                            usesMockPermissionPrompt: true
                        ) { resolved in
                            outcome = resolved
                            withAnimation { page = 2 }
                        }
                    default:
                        debriefScreen
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: page)
        .onAppear { now = Date() }
    }

    private var debriefScreen: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                Text("WHAT WOULD BE STORED")
                    .font(.bebasNeue(size: 34))
                    .foregroundStyle(.white)
                Text("Mock only — nothing was saved.")
                    .font(.inter(size: 15))
                    .foregroundStyle(.white.opacity(0.5))
            }

            Spacer().frame(height: 32)

            VStack(alignment: .leading, spacing: 16) {
                MockDebriefRow(label: "nextSessionIntent", value: "\"\(intent.rawValue)\"")
                MockDebriefRow(
                    label: "targetTimestamp",
                    value: Self.debugFormatter.string(from: intent.targetDate(from: now))
                )
                MockDebriefRow(label: "permission", value: outcome.rawValue)
            }
            .padding(.vertical, 24)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 24)

            Spacer()

            Button { dismiss() } label: {
                Text("Done")
                    .font(.interSemiBold(size: 16))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color.appAccent, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 32)
            .padding(.bottom, OnboardingLayout.ctaBottomInset)
        }
    }

    private static let debugFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d, h:mm a"
        return f
    }()
}

private struct MockDebriefRow: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.interSemiBold(size: 10))
                .foregroundStyle(Color(white: 0.5))
            Text(value)
                .font(.system(size: 15, design: .monospaced))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
