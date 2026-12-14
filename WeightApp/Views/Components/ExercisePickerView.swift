//
//  ExercisePickerView.swift
//  WeightApp
//
//  Choosing which exercises are yours.
//
//  WHAT IT REPLACES. The "+" on Your Lifts opened `GroupFormSheet`, titled "Edit Group" — a name
//  field over a flat alphabetical `ForEach` of all 137 exercises with no search. Finding Cable Hip
//  Flexions meant scrolling past a hundred and thirty others, and the screen framed the task as
//  editing a GROUP, which is a concept a new account cannot even reach: group creation, switching
//  and deletion are all locked, so the only group anyone edits is Your Lifts.
//
//  SO IT IS NOT A GROUP EDITOR. No name field, no group vocabulary, no mention of membership as a
//  set-operation. It is a catalogue you search and tick.
//
//  THREE THINGS THE OLD SHEET HAD NO ANSWER FOR:
//
//    1. FINDING ONE. A search field that matches on name, and the sections collapse to just the
//       matches as you type.
//    2. BROWSING BY KIND, TWO WAYS. Sections cut either by movement pattern — Push, Pull, Hinge,
//       Squat, Core — or by muscle group, on a toggle. "I need another pull" and "I need something
//       for calves" are both real questions and neither is answerable from an alphabetical list.
//       The muscle cut matters particularly because the Body Map's gap panel names families, so a
//       reader arrives here already thinking in them.
//    3. KNOWING WHAT IT DOES. Each row carries the muscle families it trains, and tapping one
//       opens the figure with that exercise's involvement lit. The anatomy data has existed for
//       every one of the 137 since the body map shipped; this screen is the first place it is used
//       to help someone CHOOSE.
//
//  PICK ONLY. No creating, renaming or deleting exercises — the old sheet carried all three and
//  they are deliberately not here. Custom exercises already in Your Lifts still show and still log;
//  only managing them has moved out, to a later pass.
//
//  YOUR LIFTS COME FIRST AND CANNOT BE LOST. The five fundamentals are pinned in their own section
//  at the top and are not removable — `ExerciseGroup`'s own floor, surfaced here rather than
//  enforced by a silent failure when a tap does nothing.
//
//  NOT A DRAG-TO-REORDER SURFACE. Ordering stays where it already works, on the Your Lifts tray's
//  long-press. Two places to reorder the same list would be two places for it to disagree.
//

import SwiftUI
import SwiftData
import BullMuscleMap

struct ExercisePickerView: View {
    /// Everything in the catalogue, already filtered to non-deleted by the caller.
    let exercises: [Exercise]
    /// Currently in Your Lifts. The picker edits this and hands it back.
    @Binding var selectedIds: Set<UUID>
    /// Cannot be removed — the five fundamentals.
    let lockedIds: Set<UUID>

    @Environment(\.dismiss) private var dismiss
    @Query private var entitlementRecords: [EntitlementGrant]

    @State private var query = ""
    @State private var detail: Exercise?
    @State private var grouping: Grouping = .pattern
    /// The confirmation showing, or nil. Says which lift and which way it went.
    @State private var toast: Toast?
    /// Lifts added since the sheet opened, NEWEST FIRST. They sit above everything else in the
    /// Your Lifts pane so an addition is seen to land at the top.
    @State private var recentlyAdded: [UUID] = []

    struct Toast: Hashable {
        let name: String
        let kind: Kind

        enum Kind: Hashable {
            case added, removed
            /// A tap on a strength-tier lift's lock: says why it cannot be removed, without an
            /// alert to dismiss.
            case locked
        }
    }

    /// Width of each row's trailing tap region — the plus, the check or the lock. Far wider than
    /// the 20pt glyph and the full row tall, so the control is hit by a thumb rather than aimed
    /// at. Everything left of it opens the detail.
    private static let controlWidth: CGFloat = 56

    /// Height of one exercise row, fixed so the Your Lifts pane can be sized to show exactly five.
    private static let rowHeight: CGFloat = 52
    /// Rows the Your Lifts pane shows before it scrolls — the five fundamentals exactly.
    private static let paneRows = 5
    @State private var toastTask: Task<Void, Never>?
    /// The lift most recently added, so the Your Lifts pane can scroll it into view.
    @State private var lastAddedId: UUID?
    /// What the top pane shows. See `TopPane`.
    @State private var topPane: TopPane = .lifts
    /// A muscle tapped on the Coverage figure; filters the catalogue. Survives switching the top
    /// pane back to the list — the pill below says it is on, and the pill is how it is cleared.
    @State private var regionFilter: String?
    /// The brief white acknowledgement of a tap, as on the Body tab. Coverage does not lock a
    /// tapped muscle (the brightness IS the reading), so this is what says the tap landed.
    @State private var flashRegion: String?
    /// Holds the figure invisible until its first bake, so it fades in rather than popping.
    @State private var figureReady = false
    @State private var showPaywall = false

    /// Same expression as every other gated surface, overrides included — see `BodyTabView`.
    ///
    /// COVERAGE IS PREMIUM; the Your Lifts list is not. Choosing lifts is the free app. Seeing
    /// what they cover, and filtering the catalogue by a gap, is the Body Map's feature, and it is
    /// gated here for the same reason it is gated there.
    private var isPremium: Bool {
        if FreeOverride.isEnabled { return false }
        return PremiumOverride.isEnabled || EntitlementGrant.isPremium(entitlementRecords)
    }

    /// The top pane's two faces: what you have as a list, or what it covers as a body.
    ///
    /// THE COVERAGE FACE IS ALSO A FILTER. The figure lights what Your Lifts already trains, so the
    /// dark muscles are the gaps — and tapping one narrows the catalogue to lifts that train it.
    /// "What am I missing" and "what would fill it" become one gesture.
    enum TopPane: String, CaseIterable, Identifiable {
        case lifts, coverage
        var id: String { rawValue }
    }
    /// Section titles the reader has folded. See `isCollapsed`.
    @State private var collapsedSections: Set<String> = []

    /// How the sections are cut.
    ///
    /// TWO WAYS OF ASKING THE SAME QUESTION, and both get asked. "I need another pull" is a
    /// movement-pattern question; "I need something for calves" is a muscle question, and it is the
    /// one the Body Map's gaps put in the reader's head — a gap panel naming Lower legs leads
    /// straight here, and Pattern sections cannot answer it.
    enum Grouping: String, CaseIterable, Identifiable {
        case pattern, muscle
        var id: String { rawValue }
        /// "MOVEMENT", not "PATTERN". The data behind it is `ExerciseMovementType` and the app says
        /// "movement" everywhere else it refers to this — the exercise form's own field, the session
        /// generator's payload. "Pattern" was a word only this screen used.
        var label: String { self == .pattern ? "MOVEMENT" : "MUSCLE" }
    }

    // MARK: Grouping

    /// Name match only, case- and diacritic-insensitive.
    ///
    /// NOT MATCHING ON MUSCLE, deliberately — "chest" would return thirty exercises and the row's
    /// muscle line would then be the only thing explaining why, which is a worse answer than no
    /// answer. The sections already provide the by-kind route.
    private var matches: [Exercise] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var result = exercises
        if !q.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(q) }
        }
        if let regionFilter {
            result = result.filter { Self.trains($0.id, regionFilter) }
        }
        return result
    }

    /// Whether a lift genuinely trains a muscle: primary, secondary or tertiary.
    ///
    /// STABILISERS DO NOT COUNT, the same exclusion `muscleSummary` makes and for the same reason —
    /// everything braces with the core, so a filter that admitted stabilisers would answer "Abs"
    /// with most of the catalogue. It also keeps the filter honest against each row's own muscle
    /// line: a lift that appears under a muscle names that muscle's family.
    static func trains(_ exerciseId: UUID, _ regionId: String) -> Bool {
        guard let involvement = MuscleActivation.involvement(exerciseId: exerciseId, regionId: regionId)
        else { return false }
        return involvement.tier != .stabilizer
    }

    /// Search or a muscle filter is narrowing the catalogue. Either one forces every section open,
    /// because a match inside a folded section reads as no match at all.
    private var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty || regionFilter != nil
    }

    /// Your Lifts, whole and unsearched. Lives in its own pane — see `topPaneCard`.
    private var mine: [Exercise] {
        let members = exercises.filter { selectedIds.contains($0.id) }
        // THE TRAY'S ORDER, left to right — the five strength-tier lifts first, exactly as row one
        // of the Lift tab reads, then whatever the user has dragged the rest into.
        let trayOrder = YourLiftsOrder.shared.resolvedIds(
            groupId: ExerciseGroup.yourLiftsId,
            members: members,
            fundamentalIds: TrendsCalculator.fundamentalExercises.map(\.id)
        )
        // Then this visit's additions lifted to the top, newest first, so a lift you just added
        // is the first thing in the pane rather than wherever the tray would file it.
        let fresh = recentlyAdded.filter { selectedIds.contains($0) }
        let ordered = fresh + trayOrder.filter { !fresh.contains($0) }
        return ordered.compactMap { id in members.first { $0.id == id } }
    }

    /// The catalogue: everything NOT yet in Your Lifts, one section per group, each alphabetical.
    ///
    /// YOUR LIFTS IS NOT A SECTION HERE. It used to be the first one, which made what you have and
    /// what you could add one scrolling list — the painting and the palette mixed together. It is
    /// now its own pane above, so this list is purely the palette, and search and the grouping
    /// toggle act on it alone.
    ///
    /// EMPTY SECTIONS ARE DROPPED, which is what makes search feel like filtering rather than like
    /// a list that has gone quiet — type "row" and only Pull survives.
    private var sections: [(title: String, items: [Exercise])] {
        var out: [(String, [Exercise])] = []

        let rest = matches.filter { !selectedIds.contains($0.id) }

        switch grouping {
        case .pattern:
            for kind in ExerciseMovementType.allCases {
                let items = rest.filter { $0.exerciseMovementType == kind }
                    .sorted { $0.name < $1.name }
                if !items.isEmpty { out.append((kind.rawValue.uppercased(), items)) }
            }

        case .muscle:
            // Bucketed by the family of the exercise's STRONGEST primary — see `primaryFamily`.
            var buckets: [String: [Exercise]] = [:]
            for exercise in rest {
                buckets[Self.primaryFamily(for: exercise.id) ?? "OTHER", default: []].append(exercise)
            }
            // Families in the asset's own declaration order, so Chest/Back/Shoulders read the same
            // here as they do on the Body Map's lift list. "OTHER" last, whatever it holds.
            var seen = Set<String>()
            var ordered = BullAsset.regions.map(\.family).filter { seen.insert($0).inserted }
            ordered.append("OTHER")
            for family in ordered {
                guard let items = buckets[family], !items.isEmpty else { continue }
                out.append((family.uppercased(), items.sorted { $0.name < $1.name }))
            }
        }
        return out
    }

    /// The family an exercise belongs to under Muscle grouping.
    ///
    /// THE STRONGEST PRIMARY WINS, AND TIES GO ALPHABETICALLY. An exercise can have two primaries —
    /// a deadlift drives glute max and the spinal erectors both — and a section list has to put it
    /// in exactly one place. Highest involvement value is the honest choice: it is the muscle the
    /// lift is most FOR. The alphabetical tiebreak exists because `sorted` is not stable in Swift,
    /// so without it an exercise with two equal primaries would move between redraws.
    ///
    /// Nil only for an exercise with no primary at all, which the anatomy data does not currently
    /// contain — handled rather than trusted.
    static func primaryFamily(for exerciseId: UUID) -> String? {
        guard let involvement = MuscleActivation.byExercise[exerciseId] else { return nil }

        let primaries = involvement
            .filter { $0.value.tier == .primary }
            .compactMap { entry -> (family: String, value: Double)? in
                guard let family = BullAsset.regions.first(where: { $0.id == entry.key })?.family
                else { return nil }
                return (family, entry.value.value)
            }
        guard !primaries.isEmpty else { return nil }

        return primaries
            .sorted { $0.value == $1.value ? $0.family < $1.family : $0.value > $1.value }
            .first?.family
    }

    // MARK: Body

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                // TWO PANES: what you have above, what you could add below.
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        // FIVE ROWS, EXACTLY — the five fundamentals fill it at rest, and anything
                        // more scrolls. A share of the screen left the fifth row cut through
                        // on smaller phones. Fixed across both faces, so switching between the
                        // list and the figure never moves the catalogue.
                        topPaneCard
                            .frame(height: Self.rowHeight * CGFloat(Self.paneRows) + 12)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)

                        // THE SEPARATION IS A HEADING, NOT A HAIRLINE. A rule between two lists of
                        // identical rows says "more of the same"; naming the lower one says what
                        // it is FOR.
                        Text("ADD TO YOUR LIFTS")
                            .font(.system(size: 11, weight: .heavy))
                            .tracking(1.2)
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.top, 18)
                            .padding(.bottom, 8)

                        searchField
                            .padding(.horizontal, 16)
                            .padding(.bottom, 10)

                        HStack(spacing: 8) {
                            groupingToggle
                            if let regionFilter { regionPill(regionFilter) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 4)

                        if sections.isEmpty {
                            emptyState
                        } else {
                            list
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // THE SWITCH TAKES THE TITLE'S PLACE. "Your Lifts" as a title sat directly over a
                // pane labelled the same thing; the bar's middle is better spent choosing what the
                // pane shows.
                ToolbarItem(placement: .principal) { topPaneSwitch }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(.interSemiBold(size: 15))
                        .foregroundStyle(Color.appAccent)
                }
            }
            .overlay(alignment: .bottom) { confirmation }
            .sheet(item: $detail) { exercise in
                ExerciseDetailSheet(
                    exercise: exercise,
                    selectedIds: $selectedIds,
                    isLocked: lockedIds.contains(exercise.id),
                    onToggle: { toggleMembership(exercise) }
                )
            }
            .onDisappear { toastTask?.cancel() }
            .fullScreenCover(isPresented: $showPaywall) {
                PremiumPaywall(source: .lockedPickerCoverage) { _ in showPaywall = false }
            }
        }
        // NO DISMISS RULE HERE. How this closes belongs to whoever presents it: the Lift tab uses a
        // full-screen cover (Done is the only way out), and the Hub embeds it in its own sheet,
        // which keeps the Hub's behaviour. A modifier here would reach up and change the Hub's.
        .preferredColorScheme(.dark)
    }

    /// YOUR LIFTS · n | COVERAGE, in the same capsule style as the grouping toggle below.
    private var topPaneSwitch: some View {
        HStack(spacing: 4) {
            ForEach(TopPane.allCases) { pane in
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { topPane = pane }
                } label: {
                    Text(pane == .lifts ? "YOUR LIFTS · \(mine.count)" : "COVERAGE")
                        .font(.system(size: 10, weight: .heavy))
                        .tracking(0.9)
                        .foregroundStyle(topPane == pane ? Color.black : .white.opacity(0.6))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(topPane == pane ? Color.appAccent : Color.white.opacity(0.08))
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// The top pane, as a card — its own surface, so it reads as a separate place from the
    /// catalogue below rather than as the first few rows of it.
    private var topPaneCard: some View {
        ZStack {
            switch topPane {
            case .lifts: yourLiftsList
            case .coverage:
                if isPremium {
                    coverageFigure
                } else {
                    lockedCoverage
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.appAccent.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    /// Your Lifts as rows.
    ///
    /// NOT FILTERED BY SEARCH OR BY MUSCLE, and not cut by the grouping toggle. Those all act on
    /// the catalogue; this is always the whole of what you have.
    ///
    /// SCROLLS TO WHATEVER WAS JUST ADDED, which is the top — see `mine` — so the lift you tapped
    /// below is seen to arrive here even if the pane was scrolled down.
    private var yourLiftsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(mine, id: \.id) { exercise in
                        row(exercise)
                            .id(exercise.id)
                        if exercise.id != mine.last?.id {
                            Divider()
                                .overlay(Color.white.opacity(0.06))
                                .padding(.leading, 60)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
            // To the TOP, where an addition now lands.
            .onChange(of: lastAddedId) { _, id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(id, anchor: .top)
                }
            }
        }
    }

    /// Your Lifts as a body: the Body tab's Coverage reading of exactly these lifts.
    ///
    /// LIVE. Adding a lift below re-lights the figure immediately, so the picture fills in as you
    /// pick — the painting, while you are painting it.
    ///
    /// DOES NOT LOCK A TAPPED MUSCLE, matching Coverage on the Body tab: the muscle's brightness is
    /// the answer, and isolating it at full strength would erase that. The tap filters the list
    /// and gets a white flash instead.
    private var coverageFigure: some View {
        ZStack(alignment: .bottomLeading) {
            MuscleMapPanel(
                reading: .coverage,
                weights: MuscleActivation.coverageWeights(exerciseIds: Array(selectedIds)),
                selectedRegion: $regionFilter,
                background: Color(white: 0.08),
                locksSelection: false,
                flashRegion: flashRegion,
                onFirstDraw: { figureReady = true }
            )
            .opacity(figureReady ? 1 : 0)
            .animation(.easeOut(duration: 0.25), value: figureReady)
            // The figure is rebuilt each time this face is shown, and re-bakes, so it fades in again.
            .onDisappear { figureReady = false }
            .onChange(of: regionFilter) { _, region in
                flashRegion = region
            }
            // Keyed on the region, so a second tap before the first fades restarts the timer
            // rather than letting the old one clear the new flash.
            .task(id: flashRegion) {
                guard flashRegion != nil else { return }
                try? await Task.sleep(for: .milliseconds(520))
                guard !Task.isCancelled else { return }
                flashRegion = nil
            }

            // TWO SHORT LINES, bottom-left. One long line across the top ran into the figure's
            // head; down here it sits beside the legs, which are narrower and leave the corner free.
            Text(regionFilter == nil ? "TAP A MUSCLE\nTO FIND LIFTS" : "TAP AGAIN\nTO CLEAR")
                .font(.system(size: 9, weight: .bold))
                .tracking(0.9)
                .lineSpacing(2)
                .foregroundStyle(.white.opacity(0.4))
                .padding(12)
                .allowsHitTesting(false)
        }
    }

    /// Coverage for a free reader: the real figure, lit by their own lifts and turning, under the
    /// house lock.
    ///
    /// THE REAL THING, BLURRED, NOT A PLACEHOLDER. It is their own coverage — the lifts in the
    /// pane they just switched away from — so what is behind the glass is something they already
    /// half-recognise, which is the point of a teaser. TURNING, so it reads as live rather than
    /// as a picture of a feature; the idle spin is safe here because nothing can be tapped on it.
    ///
    /// `premiumLocked` brings the blur, lock, copy, CTA and tap-anywhere — the same lock as the
    /// Body tab and the Analytics widgets, so it is recognisably the same offer.
    private var lockedCoverage: some View {
        MuscleMapPanel(
            reading: .coverage,
            weights: MuscleActivation.coverageWeights(exerciseIds: Array(selectedIds)),
            selectedRegion: .constant(nil),
            background: Color(white: 0.08),
            locksSelection: false,
            autoRotate: true,
            onFirstDraw: { figureReady = true }
        )
        .opacity(figureReady ? 1 : 0)
        .animation(.easeOut(duration: 0.25), value: figureReady)
        .onDisappear { figureReady = false }
        .premiumLocked(
            title: "Unlock Coverage",
            // The two things the face does, in the reader's terms: see the gaps, then fill them.
            subtitle: "See what your lifts miss, and find lifts that fill the gaps",
            // The Body tab's figure value — see `BodyMapLockModifier` for why 5 and not 6.
            blurRadius: 5,
            feature: "picker_coverage",
            showUpsell: $showPaywall
        )
    }

    /// The active muscle filter, named, with its own way out. Sits beside the grouping toggle so it
    /// reads as one more thing narrowing the list below — which is what it is.
    private func regionPill(_ regionId: String) -> some View {
        let name = BullAsset.regions.first { $0.id == regionId }?.name ?? regionId
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { regionFilter = nil }
        } label: {
            HStack(spacing: 5) {
                Text(name.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.8)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(Color.appAccent)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.appAccent.opacity(0.14)))
            .overlay(Capsule().strokeBorder(Color.appAccent.opacity(0.5), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filtered to \(name). Clear")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))

            // EVERY CORRECTION BEHAVIOUR OFF, because exercise names are not dictionary words and
            // the keyboard fights them: "Pendlay" becomes "Pendley", "Zercher" becomes "Archer",
            // and a half-typed "incl" gets completed to something that matches nothing.
            //
            // THREE SEPARATE SWITCHES, and they are not the same one:
            //   `autocorrectionDisabled`  stops the silent substitution on space or return
            //   `textInputAutocapitalization(.never)` stops a leading capital that search ignores
            //       anyway but which makes the field look like it edited you
            //   `keyboardType(.asciiCapable)` is what removes the PREDICTIVE strip — the row of
            //       suggestions above the keys. Disabling autocorrection alone leaves it there,
            //       still offering to replace the word.
            TextField("Search exercises", text: $query)
                .font(.inter(size: 15))
                .foregroundStyle(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                .submitLabel(.search)

            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.3))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.12))
        )
    }

    /// SEGMENTED, NOT A MENU. Two options that the reader will flip between while scanning the
    /// same list — a menu would hide the alternative behind a tap and give no hint that the other
    /// cut exists.
    private var groupingToggle: some View {
        HStack(spacing: 4) {
            ForEach(Grouping.allCases) { option in
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { grouping = option }
                } label: {
                    Text(option.label)
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(grouping == option ? Color.black : .white.opacity(0.5))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule().fill(grouping == option ? Color.appAccent : Color.white.opacity(0.07))
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }

    /// The catalogue.
    ///
    /// PINNED HEADERS. Whichever section you are scrolling through keeps its name at the top, so
    /// a reader halfway down 137 rows always knows which kind they are looking at — the foothold
    /// the sections exist to give.
    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(sections, id: \.title) { section in
                    Section {
                        if !isCollapsed(section.title) {
                            ForEach(section.items, id: \.id) { exercise in
                                row(exercise)
                                if exercise.id != section.items.last?.id {
                                    Divider()
                                        .overlay(Color.white.opacity(0.06))
                                        .padding(.leading, 60)
                                }
                            }
                        }
                    } header: {
                        sectionHeader(section.title, count: section.items.count)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
    }

    /// Whether a section's rows are folded away.
    ///
    /// EVERYTHING STARTS OPEN. Folding is the reader's tool for clearing away kinds they are not
    /// interested in, not a default that hides the catalogue behind a row of headers.
    ///
    /// SEARCHING OVERRIDES IT. While there is a query every surviving section is open — a match
    /// hidden inside a folded section would read as no match at all.
    ///
    /// Keyed by title so each grouping remembers its own sections while the sheet is open.
    /// Session-only: the sheet opens with everything showing every time.
    private func isCollapsed(_ title: String) -> Bool {
        guard !isFiltering else { return false }
        return collapsedSections.contains(title)
    }

    private func toggleSection(_ title: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if collapsedSections.contains(title) {
                collapsedSections.remove(title)
            } else {
                collapsedSections.insert(title)
            }
        }
    }

    /// A BAND, NOT A LINE OF SMALL CAPS. The header was 9pt grey text with air around it, which
    /// read as a caption between rows rather than as the start of a group, and once it could fold
    /// it also had to read as something to press. A filled band does both: it is a shape, so it
    /// has edges to tap, and it breaks the list into blocks you can see at a glance.
    ///
    /// THE WHOLE BAND IS THE BUTTON — the title alone would be a small target.
    ///
    /// OPAQUE BEHIND THE BAND, because the header pins: rows scroll underneath it, and the black
    /// strip above the band stops them showing through the gap.
    private func sectionHeader(_ title: String, count: Int) -> some View {
        let collapsed = isCollapsed(title)
        let searching = isFiltering

        return Button { toggleSection(title) } label: {
            headerBand(
                title: title,
                count: count,
                isMine: false,
                // Hidden while searching, when the sections cannot be folded.
                chevron: searching ? nil : collapsed
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A no-op while searching rather than `.disabled`, which would also dim the band.
        .allowsHitTesting(!searching)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .background(Color.black)
        .accessibilityLabel("\(title.capitalized), \(count) exercises")
        .accessibilityValue(collapsed ? "collapsed" : "expanded")
    }

    /// The band itself, shared by the catalogue's section headers and the Your Lifts pane.
    /// `chevron` is nil for no chevron, otherwise whether the section is folded.
    private func headerBand(title: String, count: Int, isMine: Bool, chevron collapsed: Bool?) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .heavy))
                .tracking(1.2)
                .foregroundStyle(isMine ? Color.appAccent : .white.opacity(0.85))
            Spacer()
            Text("\(count)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(0.35))
            if let collapsed {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.4))
                    // Rotated rather than swapped, so the glyph turns instead of cutting.
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isMine ? Color.appAccent.opacity(0.10) : Color(white: 0.11))
        )
    }

    /// Icon, name, what it trains, and a membership control.
    ///
    /// THE WHOLE ROW IS NOT THE TOGGLE. Tapping the row opens the detail; only the trailing control
    /// adds or removes. The old sheet toggled on row tap, which meant there was nowhere to put
    /// "tell me about this exercise" — and for a catalogue of 137, most of which a reader has never
    /// done, that is the more common intent.
    private func row(_ exercise: Exercise) -> some View {
        let isSelected = selectedIds.contains(exercise.id)
        let isLocked = lockedIds.contains(exercise.id)

        // NO GAP between the two halves: the detail button runs right up to the control's region,
        // so there is no dead strip in the row that does nothing.
        return HStack(spacing: 0) {
            Button { detail = exercise } label: {
                HStack(spacing: 12) {
                    Image(exercise.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 32, height: 32)
                        .foregroundStyle(isSelected ? Color.appAccent : .white.opacity(0.55))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(exercise.name)
                            .font(.inter(size: 14))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)

                        Text(Self.muscleSummary(for: exercise.id))
                            .font(.inter(size: 11))
                            .foregroundStyle(.white.opacity(0.42))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
                // The full row height, not just the text's — otherwise the strips above and
                // below the name are dead.
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            membershipControl(
                isSelected: isSelected, isLocked: isLocked,
                id: exercise.id, name: exercise.name
            )
        }
        // Fixed rather than padded, so the pane above can be sized to a whole number of rows.
        .frame(height: Self.rowHeight)
    }

    /// A LOCK, NOT A DISABLED TICK. The five fundamentals cannot leave Your Lifts, and a greyed
    /// checkmark would read as a bug the first time someone tapped it. The glyph says why.
    @ViewBuilder
    private func membershipControl(isSelected: Bool, isLocked: Bool, id: UUID, name: String) -> some View {
        Button {
            if isLocked {
                // Says why, in the same card as add and remove — not an alert to dismiss.
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                confirm(name, kind: .locked)
            } else if let exercise = exercises.first(where: { $0.id == id }) {
                toggleMembership(exercise)
            }
        } label: {
            Group {
                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.appAccent.opacity(0.45))
                } else {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(isSelected ? Color.appAccent : .white.opacity(0.3))
                }
            }
            // Glyph stays where it always was, centred in a 30pt slot at the trailing edge; the
            // region grows LEFTWARD and to the full row height around it.
            .frame(width: 30)
            .frame(width: Self.controlWidth, alignment: .trailing)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            isLocked ? "Strength tier lift. Can't be removed"
                : isSelected ? "Remove from Your Lifts" : "Add to Your Lifts"
        )
    }

    /// Adds or removes one lift. The single path for both the row's control and the detail sheet's
    /// button, so the two cannot disagree about what adding does. Locked lifts are refused here
    /// as well as hidden in the UI.
    private func toggleMembership(_ exercise: Exercise) {
        guard !lockedIds.contains(exercise.id) else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            if selectedIds.contains(exercise.id) {
                selectedIds.remove(exercise.id)
                recentlyAdded.removeAll { $0 == exercise.id }
                confirm(exercise.name, kind: .removed)
            } else {
                selectedIds.insert(exercise.id)
                recentlyAdded.removeAll { $0 == exercise.id }
                recentlyAdded.insert(exercise.id, at: 0)
                lastAddedId = exercise.id
                confirm(exercise.name, kind: .added)
            }
        }
    }

    /// ON ADD AND ON REMOVE. Removal was once left unannounced as self-evident, but with Your Lifts
    /// in its own pane a removal tapped there makes the row vanish from one list and reappear in
    /// another that may be scrolled elsewhere — so both directions are said.
    ///
    /// REPLACES RATHER THAN QUEUES. Tapping four exercises quickly should leave one confirmation
    /// naming the fourth, not four waiting their turn — so each change cancels the last timer.
    private func confirm(_ name: String, kind: Toast.Kind) {
        toastTask?.cancel()
        toast = Toast(name: name, kind: kind)
        toastTask = Task {
            // 3.2s. 1.9 was gone before a reader who had looked back at the list noticed it.
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.25)) { toast = nil }
            }
        }
    }

    /// The confirmation.
    ///
    /// A CARD, NOT A SYSTEM ALERT. An alert would need dismissing, which is a tap charged for
    /// information the reader did not ask for. This states the fact and leaves.
    ///
    /// NAMES THE LIFT, which is the whole point — "Added to Your Lifts" after four quick taps does
    /// not tell you WHICH four, and the sections have already moved underneath you.
    @ViewBuilder
    private var confirmation: some View {
        if let toast {
            // REMOVAL IS NEUTRAL, NOT RED. Taking a lift out is an ordinary edit, not an error,
            // and red would read as one. It differs from an addition in icon and border only.
            // GOLD ONLY FOR AN ADDITION, the one piece of good news. Removal and the lock are both
            // plain statements of fact, so they share the neutral palette.
            let tint: Color = toast.kind == .added ? Color.appAccent : .white.opacity(0.7)
            let icon: String = {
                switch toast.kind {
                case .added: return "checkmark.circle.fill"
                case .removed: return "minus.circle.fill"
                case .locked: return "lock.circle.fill"
                }
            }()
            let caption: String = {
                switch toast.kind {
                case .added: return "Added to Your Lifts"
                case .removed: return "Removed from Your Lifts"
                case .locked: return "Strength tier lifts can't be removed"
                }
            }()

            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(tint)

                VStack(alignment: .leading, spacing: 2) {
                    Text(toast.name)
                        .font(.interSemiBold(size: 15))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(caption)
                        .font(.inter(size: 12))
                        .foregroundStyle(.white.opacity(0.65))
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(white: 0.18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(tint.opacity(0.75), lineWidth: 1.5)
                    )
                    // Lifts it off the list rather than letting it sit flat on the rows behind.
                    .shadow(color: .black.opacity(0.6), radius: 18, y: 8)
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
            // Keyed so a second toast replacing the first animates in, rather than the text
            // swapping silently inside a card that never moved.
            .id(toast)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Either a search with no matches, or — without a query — nothing left that is not already
    /// in Your Lifts.
    private var emptyState: some View {
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let regionName = regionFilter.flatMap { id in BullAsset.regions.first { $0.id == id }?.name }
        let message: String = {
            if searching { return "No exercises match “\(query)”" }
            if let regionName { return "Everything that trains \(regionName.lowercased()) is already yours" }
            return "Everything is already in Your Lifts"
        }()
        return VStack(spacing: 8) {
            Image(systemName: searching ? "magnifyingglass" : "checkmark.circle")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.white.opacity(0.25))
            Text(message)
                .font(.inter(size: 13))
                .foregroundStyle(.white.opacity(0.5))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Muscles

    /// The families an exercise trains, strongest first, as one line.
    ///
    /// FAMILIES RATHER THAN REGIONS, and stabilisers excluded — the same two rules
    /// `LiftDetailView.muscleFamilies` uses, for the same reasons: the asset's 37 region names are
    /// unreadable as a row of tags, and everything braces in everything, so admitting stabilisers
    /// would make most rows say "Back, Core" regardless of the lift.
    static func muscleSummary(for exerciseId: UUID) -> String {
        guard let involvement = MuscleActivation.byExercise[exerciseId] else { return "—" }

        var best: [String: MuscleActivation.Tier] = [:]
        for (regionId, value) in involvement where value.tier != .stabilizer {
            guard let family = BullAsset.regions.first(where: { $0.id == regionId })?.family
            else { continue }
            if let existing = best[family] {
                best[family] = min(existing, value.tier)
            } else {
                best[family] = value.tier
            }
        }
        guard !best.isEmpty else { return "—" }

        return best
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }
            .map(\.key)
            .joined(separator: " · ")
    }
}

// MARK: - Detail

/// One exercise, with the figure showing what it works.
///
/// THE FIGURE IS THE POINT OF OPENING THIS. A name and a muscle list are already on the row; what
/// the row cannot do is show WHERE. `MuscleMapPanel` with this exercise's coverage is the same
/// reading the Body tab gives for a focused lift, so it is a view of the product rather than an
/// illustration made for a picker.
///
/// NO "DONE" BUTTON. It sat top-right where an add button would be, and people watched using the
/// app pressed it repeatedly expecting it to add the lift. So the two jobs are now two labelled
/// buttons under the muscle list: one that adds or removes, saying which state the lift is in,
/// and one that only closes.
private struct ExerciseDetailSheet: View {
    let exercise: Exercise
    /// Read live, so the button flips the moment the tap lands.
    @Binding var selectedIds: Set<UUID>
    /// A strength-tier lift: always in Your Lifts, so there is nothing to toggle.
    let isLocked: Bool
    /// The picker's own add/remove path — see `ExercisePickerView.toggleMembership`.
    let onToggle: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var ready = false
    @State private var idle = true

    private var weights: [String: Float] {
        MuscleActivation.coverageWeights(exerciseIds: [exercise.id])
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    Image(exercise.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 38, height: 38)
                        .foregroundStyle(Color.appAccent)

                    Text(exercise.name.uppercased())
                        .font(.bebasNeue(size: 30))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                    Spacer(minLength: 0)
                }

                MuscleMapPanel(
                    reading: .coverage,
                    weights: weights,
                    selectedRegion: .constant(nil),
                    background: Color(white: 0.12),
                    locksSelection: false,
                    autoRotate: idle,
                    onUserTurn: { idle = false },
                    onFirstDraw: { ready = true }
                )
                .frame(maxWidth: .infinity)
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .opacity(ready ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: ready)

                VStack(alignment: .leading, spacing: 6) {
                    Text("MUSCLES WORKED")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.42))

                    Text(ExercisePickerView.muscleSummary(for: exercise.id))
                        .font(.inter(size: 13))
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 10) {
                    membershipButton
                    closeButton
                }
                .padding(.top, 6)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
        }
        .preferredColorScheme(.dark)
    }

    private var isSelected: Bool { selectedIds.contains(exercise.id) }

    /// Add, or — once added — a clearly different state that also removes.
    ///
    /// THE TWO STATES MUST NOT LOOK ALIKE. Not added: a solid gold button with a plus, the one
    /// loud thing on the sheet. Added: an outlined, tinted button with a checkmark that says it is
    /// in, and "Remove" at the trailing edge so a second tap is not a surprise.
    ///
    /// STRENGTH-TIER LIFTS get a statement instead of a button: they cannot leave Your Lifts, and a
    /// disabled button would read as broken.
    @ViewBuilder
    private var membershipButton: some View {
        if isLocked {
            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 12, weight: .semibold))
                Text("Strength tier lifts can't be removed")
                    .font(.interSemiBold(size: 14))
            }
            // Neutral, like the lock's toast: a fact, not an offer.
            .foregroundStyle(.white.opacity(0.6))
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(white: 0.12))
            )
            .accessibilityElement(children: .combine)
        } else {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onToggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "plus")
                        .font(.system(size: 15, weight: .bold))
                    Text(isSelected ? "In Your Lifts" : "Add to Your Lifts")
                        .font(.interSemiBold(size: 15))
                    if isSelected {
                        Spacer(minLength: 0)
                        Text("Remove")
                            .font(.inter(size: 13))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
                .foregroundStyle(isSelected ? Color.appAccent : Color.black)
                .padding(.horizontal, isSelected ? 18 : 0)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(isSelected ? Color.appAccent.opacity(0.12) : Color.appAccent)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(Color.appAccent.opacity(isSelected ? 0.6 : 0), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 14))
                .animation(.easeOut(duration: 0.15), value: isSelected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "In Your Lifts. Remove" : "Add to Your Lifts")
        }
    }

    /// Only closes. Quiet and neutral so it cannot be mistaken for the add button above it.
    private var closeButton: some View {
        Button { dismiss() } label: {
            Text("Close")
                .font(.interSemiBold(size: 15))
                .foregroundStyle(.white.opacity(0.75))
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color(white: 0.12))
                )
                .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}
