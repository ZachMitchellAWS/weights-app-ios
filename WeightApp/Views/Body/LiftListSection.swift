//
//  LiftListSection.swift
//  WeightApp
//
//  The scrolling lift list below the figure and its filter pills.
//
//  THE DUE/WORKED KEY USED TO LIVE HERE and now sits under the reading tabs, in
//  `MuscleMapScaleKey`. Under the list it labelled five row icons; under the tabs it labels 34 lit
//  muscle regions and changes with the reading, which is where the colour is doing the work. The
//  rows lost nothing: each states its recency in words, so none of them ever needed a key.
//
//  FUNCTIONALLY DECOUPLED FROM THE FIGURE'S READING. Which lifts the list shows is decided by the
//  pills alone — switching Full / Trained / Coverage changes the figure and leaves the list exactly
//  where it was. They sit on one surface and look like one thing, which is the point; they are not
//  wired to each other, which is also the point. The list's own controls are the only thing that
//  moves it, so nothing changes under the user as a side effect of looking at the body differently.
//
//  ONE ROW PER LIFT, NOT FIVE ACROSS. The five-across strip could not survive the basket: it has
//  room for a short name under a 40pt icon and no room for a seventh item, and the catalogue it is
//  growing toward contains "One-Arm Overhead Dumbbell Tricep Extensions". A row gives the full name
//  one line, a recency reading, and a membership control, and the list scrolls instead of wrapping.
//
//  ONE SORT HERE, ONE FILTER ELSEWHERE — and the split is the point.
//
//  "Your Lifts" began as a filter pill above the list, which cost a 30pt band of chrome to say
//  something each row already says for itself. It is now a SORT: a column header in the Lift tab's
//  own idiom, labelling the membership column it controls, lifting basket members to the top rather
//  than hiding everything else. Sorting is the more honest verb — the question is "where are mine
//  in this list", and a filter answered it by throwing the list away.
//
//  The MUSCLE filter is still a filter, and it rides along on the header's left half. It had its
//  own pill band once, then a spell in the key slot under the reading tabs — which worked but hid
//  the Trained and Coverage ramps exactly when a muscle was being read. Only one muscle can be
//  selected at a time and the header's left side was empty, so the chip costs nothing here and the
//  ramps stay up.
//

import SwiftUI
import BullMuscleMap

// MARK: - Section

struct LiftListSection: View {
    /// Already filtered and sorted by the caller — this renders, it does not decide.
    let lifts: [MuscleActivation.MappedLift]
    /// Which reading the figure above is showing. The rows' icons follow it — see `LiftRow`.
    let reading: MuscleMapReading
    let heat: [UUID: Double]
    let daysSince: [UUID: Int]

    /// Height of the strip hidden behind the tab bar. The window grows by it so rows are visible
    /// passing behind the bar, and the scroll content is padded by it so the last row can still be
    /// scrolled clear. BOTH, or the list either stops short of the screen edge or ends in a row
    /// that can never be read.
    var bottomInset: CGFloat = 0

    /// Sort direction for the membership column: basket members to the top when true, to the
    /// bottom when false. ALWAYS SORTED — there is no third "off" state. With one column there is
    /// nothing for "off" to mean except an arbitrary third order, and the chevron has to point
    /// somewhere regardless. NOT a filter: nothing is hidden either way.
    @Binding var basketFirst: Bool

    /// The lift whose muscles the figure is showing, or nil. Owned by the caller so the row's
    /// selected state and the figure cannot disagree.
    @Binding var selectedLift: UUID?

    /// The active muscle filter, or nil. Its chip shares the header row with the sort control —
    /// the left half was empty, only one muscle can be selected at a time, so it costs no height.
    let selectedRegion: String?
    let onClearRegion: () -> Void

    private var region: BullRegion? {
        selectedRegion.flatMap { id in BullAsset.regions.first { $0.id == id } }
    }

    @ObservedObject private var basket = BodyLiftBasket.shared

    /// The one row currently showing its "this cannot be removed" lock, if any.
    ///
    /// TRANSIENT, AND ONLY AFTER THE TAP THAT EARNED IT. A lock shown permanently on all five
    /// strength-tier rows is chrome: it is on screen constantly, says nothing most of the time,
    /// and still does not explain itself at the moment the user actually tries to remove one.
    /// Shown for a couple of seconds in answer to that tap, it is the only time the information
    /// is wanted and the only time it is new.
    ///
    /// HELD HERE, NOT IN THE ROW, so only one can ever be visible and so the timer lives beside
    /// the state it clears. Same shape as `BodyMapWidget.flashRegion`, deliberately.
    @State private var lockHintId: UUID?

    /// The selected row's marker colour. NOT the reading's — a selected row IS a focused lift, and
    /// a focused lift is drawn in `liftFocus` on the figure, so the row and the figure match.
    private var tint: Color { MuscleMapReading.liftFocus }

    var body: some View {
        // NO TITLE. "Training Status" named the five-icon strip this replaced, and it no longer
        // describes what is here — the list is a browsable catalogue with its own filters, not a
        // status readout. The pills are self-describing, so the title was a row of type that
        // told you nothing you could not already see.
        VStack(alignment: .leading, spacing: 8) {
            header

            list
        }
        .padding(.top, 16)
        // NO BOTTOM PADDING. The list runs to the physical bottom of the screen and is cut off by
        // the tab bar; padding here would put a band of empty card between the last visible row
        // and the bar, which is the gap this change exists to remove.
    }

    // MARK: Column header

    /// ONE COLUMN, LABELLED. Matches `CheckInView.progressColumnButton` exactly — 10pt bold,
    /// `Color.appLabel` until active and `appAccent` after, with an 8pt chevron shown only while
    /// the column is the sort key. The user has met this control on the Lift tab, and reproducing
    /// it rather than inventing a header style is most of why it reads as low-profile.
    ///
    /// Right-aligned because it labels the membership control at the end of each row. A header that
    /// does not sit over its own column is just a button.
    private var header: some View {
        HStack(spacing: 8) {
            if let region {
                Button(action: onClearRegion) {
                    HStack(spacing: 5) {
                        Text(region.name)
                            .font(.bebasNeue(size: 14))
                            .tracking(0.8)
                            .lineLimit(1)

                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 10)
                    .frame(height: 20)
                    // ALWAYS ACCENT, never the active reading's colour.
                    //
                    // It took `reading.tint` on the theory that the chip and the lit muscle should
                    // agree — which was never actually true: on Full the tapped muscle renders in
                    // its own anatomy hue, and on Trained and Coverage it flashes white. Worse, it
                    // implied the filter belonged to the reading. It does not; it belongs to the
                    // list, and the list is decoupled from the reading on purpose. Accent also
                    // pairs it with the sort control at the other end of the same row.
                    .background(Capsule().fill(Color.appAccent))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Filtering by \(region.name). Tap to clear.")
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }

            Spacer(minLength: 0)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.easeOut(duration: 0.18)) { basketFirst.toggle() }
            } label: {
                HStack(spacing: 3) {
                    // FULL ACCENT, not the Lift tab's dimmed `appLabel`. That dimming exists
                    // there to separate three inactive columns from the one being sorted by;
                    // there is only one column here and it is always the sort key, so the dim
                    // state had nothing to contrast with and just made the header look disabled.
                    Text("YOUR LIFTS")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.appAccent)

                    // ALWAYS POINTING SOMEWHERE, and down is genuinely useful rather than
                    // symmetry for its own sake: it puts the lifts that are NOT yours at the top,
                    // which is the order you want when the question is what to add.
                    Image(systemName: basketFirst ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.appAccent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sort by your lifts")
            .accessibilityValue(basketFirst ? "yours first" : "yours last")
        }
        .padding(.horizontal, 16)
        // Fixed, so the row does not grow when the chip appears.
        .frame(height: 20)
        .animation(.easeOut(duration: 0.2), value: selectedRegion)
    }

    // MARK: List

    @ViewBuilder
    private var list: some View {
        if lifts.isEmpty {
            emptyState
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(lifts) { lift in
                        LiftRow(
                            lift: lift,
                            heat: heat[lift.id] ?? 0,
                            // Beside `heat` because the two together decide the icon's colour, and
                            // because that is where `LiftRow` declares it — Swift takes arguments
                            // in declaration order.
                            reading: reading,
                            daysSince: daysSince[lift.id],
                            inBasket: basket.contains(lift.id),
                            // The five strength-tier lifts are Your Lifts' floor. Carried only
                            // for the accessibility label — nothing in the row's normal
                            // appearance depends on it.
                            isLocked: !basket.canRemove(lift.id),
                            showsLockHint: lockHintId == lift.id,
                            isSelected: selectedLift == lift.id,
                            tint: tint,
                            // Only non-nil while a muscle is selected, which is the only time
                            // "what is this lift's role" has an answer to show.
                            involvement: selectedRegion.flatMap {
                                MuscleActivation.involvement(exerciseId: lift.id, regionId: $0)
                            },
                            onSelect: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.easeOut(duration: 0.18)) {
                                    // Tapping the selected row again clears it, matching how
                                    // tapping the same muscle twice clears the region.
                                    selectedLift = selectedLift == lift.id ? nil : lift.id
                                }
                            },
                            onToggleBasket: {
                                // THE TAP IS NOT SWALLOWED, which is why the button is no longer
                                // `.disabled`. A disabled control cannot be tapped at all, so
                                // there was no moment at which to explain itself — and SwiftUI
                                // renders disabled content at reduced opacity, which is where the
                                // dimmed checkmark was actually coming from.
                                guard basket.canRemove(lift.id) else {
                                    // Firmer than the light tap used for a real change: the
                                    // gesture registered and was declined, and those should not
                                    // feel identical.
                                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        lockHintId = lift.id
                                    }
                                    return
                                }

                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.easeOut(duration: 0.18)) { basket.toggle(lift.id) }
                            }
                        )

                        if lift.id != lifts.last?.id {
                            Rectangle()
                                .fill(Color.white.opacity(0.05))
                                .frame(height: 1)
                                .padding(.leading, 60)
                        }
                    }

                    // THE LAST ROW HAS TO CLEAR THE TAB BAR. Without this, scrolling to the end
                    // parks the final lift in the strip behind the bar — permanently unreadable,
                    // and a bug that only appears once the list is long enough to scroll.
                    Spacer(minLength: bottomInset)
                }
            }
            // DELIBERATELY NOT A WHOLE NUMBER OF ROWS. 4.5 of them, so the window always cuts a
            // row in half at the bottom edge — which is what the gradient was there to fake.
            //
            // A HALF ROW BEATS A FADE, which is why the fade is gone. A fade says "something
            // continues"; half a row with a readable name and a visible icon says "there are more
            // lifts, and here is the next one". The fade also had to match the card colour exactly
            // or show as a band, and it dimmed the one row most likely to be the one being reached
            // for.
            //
            // Rows are 46 plus a 1pt rule: 4 × 47 + 23 = 211. Plus the strip behind the tab
            // bar, which is real scrolling space even though it is covered — a row moving through
            // it is what signals that the list continues.
            .frame(height: 211 + bottomInset)
            .scrollIndicators(.hidden)
            // Keyed on the row, so tapping a second locked lift before the first has faded
            // cancels and restarts rather than letting the old timer clear the new hint.
            .task(id: lockHintId) {
                guard lockHintId != nil else { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { lockHintId = nil }
            }
        }
    }

    /// Reached only through filtering, so it names the filter that emptied the list rather than
    /// giving one message for two quite different situations.
    private var emptyState: some View {
        VStack(spacing: 4) {
            Text(selectedRegion != nil ? "No lifts train this" : "No lifts")
                .font(.inter(size: 13))
                .foregroundStyle(.white.opacity(0.6))

            if selectedRegion != nil {
                Text("Nothing mapped to this muscle group yet")
                    .font(.inter(size: 11))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .frame(maxWidth: .infinity)
        // Centred in the VISIBLE part only, not in the window including the hidden strip —
        // otherwise the message sits half behind the tab bar.
        .frame(height: 211)
        .padding(.bottom, bottomInset)
    }
}

// MARK: - Row

private struct LiftRow: View {
    let lift: MuscleActivation.MappedLift
    let heat: Double
    /// Set by `LiftListSection` from the figure's current reading.
    var reading: MuscleMapReading = .coverage
    /// Nil means never trained, which is NOT the same as zero days ago.
    let daysSince: Int?
    let inBasket: Bool

    /// True for the five strength-tier lifts, which cannot leave Your Lifts.
    ///
    /// `GroupFormView` refuses to deselect them and `SeedService.restoreFloor` puts them back, so
    /// a removal offered here could not have held: the row would empty and silently refill on the
    /// next cold start, which reads as the app forgetting what it was told.
    ///
    /// AFFECTS THE ACCESSIBILITY LABEL ONLY. Visually a locked row is identical to any other
    /// member — see `showsLockHint`.
    let isLocked: Bool

    /// Briefly true after the user taps this row's check and the removal is declined.
    let showsLockHint: Bool
    /// True while this lift is what the figure is showing.
    let isSelected: Bool
    let tint: Color
    /// This lift's role in the SELECTED MUSCLE, or nil when no muscle is selected.
    ///
    /// The list is already filtered to lifts that touch the selected muscle and already ranked
    /// by how much — so by the time a row is drawn, the ordering has silently encoded this.
    /// The pill just says out loud what the sort order already knew, which is the difference
    /// between "these are the ones" and "this one is a primary and that one barely counts".
    let involvement: MuscleActivation.Involvement?
    let onSelect: () -> Void
    let onToggleBasket: () -> Void

    private var recency: String {
        guard let daysSince else { return "Never" }
        switch daysSince {
        case 0:  return "Today"
        case 1:  return "Yesterday"
        default: return "\(daysSince)d ago"
        }
    }

    /// Amber everywhere except Trained — see the note at the icon.
    private var iconColor: Color {
        reading == .training ? LiftMomentum.tint(heat) : Color.appAccent
    }

    var body: some View {
        HStack(spacing: 0) {
            // TWO TARGETS IN ONE ROW, which is why this is a Button rather than a tap gesture on
            // the whole row: the body selects the lift, the trailing control changes membership,
            // and a gesture on the HStack would swallow the second. The Spacer is inside the
            // button so the empty middle of the row is tappable too — the alternative is a row
            // with a dead zone in the widest part of it.
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    // THE ICON FOLLOWS THE READING ABOVE IT.
                    //
                    // Heat-tinted ONLY on Trained, where recency is the subject and the row's own
                    // tint is then the same function as the figure and the key beside it. On
                    // Coverage and Full it is flat amber, because on those readings a red icon is
                    // answering a question the figure is not being asked — it had the list quietly
                    // reporting recency while the figure showed what a basket of lifts can reach,
                    // two scales in one viewport with nothing saying so.
                    //
                    // The row still states recency in words in every reading, so nothing is lost by
                    // dropping the colour: brightness only ever answered "roughly how fresh", and
                    // "4d ago" answers it exactly.
                    Image(lift.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 32, height: 32)
                        .foregroundStyle(iconColor)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(lift.name)
                            .font(.inter(size: 13))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        Text(recency)
                            .font(.inter(size: 10))
                            .foregroundStyle(.white.opacity(0.42))
                    }

                    Spacer(minLength: 8)

                    if let involvement {
                        Text(involvement.tier.label)
                            .font(.interSemiBold(size: 8.5))
                            .tracking(0.5)
                            .foregroundStyle(involvement.tier.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                involvement.tier.color.opacity(0.16),
                                in: Capsule()
                            )
                            // CLEARANCE FROM THE MEMBERSHIP CONTROL. The `Spacer` above only
                            // guarantees a gap between the NAME and this pill; with a short lift
                            // name the spacer expands and pushes the pill flat against the "Add
                            // Lift" capsule beside it, so two capsules of different colours end
                            // up touching and read as one malformed control.
                            .padding(.trailing, 12)
                    }
                }
                .padding(.leading, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(lift.name), \(recency)")
            .accessibilityHint("Shows the muscles this lift works")

            // MEMBERSHIP, AS ONE CONTROL IN TWO STATES — but the two states are now shaped
            // differently, because they are not equally in need of explanation. A bare plus is a
            // glyph you have to guess at; "Add Lift" says what it does and is the only thing on
            // this row a first-time user needs told. Membership, once it exists, needs no words:
            // the check is a confirmation, not an invitation.
            //
            // TEAL, NOT AMBER — `MuscleMapReading.coverage.tint`, read from the enum rather than
            // written out again. Coverage is literally derived from the basket, so the colour that
            // means "reachable by your lifts" on the figure is the right colour for "in your
            // lifts" on a row. Amber would have tied membership to Trained, which is the one
            // reading it has nothing to do with.
            Button(action: onToggleBasket) {
                if inBasket {
                    // THE CHECK IS NEVER MODIFIED. Full teal, same size, same place, whether the
                    // lift is removable or not. Dimming it made the mark carry two meanings at
                    // once and read as a weaker membership rather than a firmer one; a permanent
                    // lock beside it made the five tier rows carry a glyph that said nothing
                    // until the one moment it mattered.
                    //
                    // THE LOCK IS AN ANSWER TO A TAP, tucked into the check's bottom-right
                    // corner. As an OVERLAY with an offset, not a sibling in the stack, so it
                    // costs no layout: the check does not shift, the column does not jog between
                    // rows, and the badge clearance to its left is untouched. The 44pt hit frame
                    // is applied after, so the offset glyph has room inside it and cannot clip.
                    //
                    // AMBER, the app's own accent, because that is the strength-tier colour
                    // everywhere else — so it says WHICH lifts these are, not merely that
                    // something is forbidden.
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(MuscleMapReading.coverage.tint)
                        .overlay(alignment: .bottomTrailing) {
                            if showsLockHint {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(Color.appAccent)
                                    // Diagonally clear of the circle's edge rather than sitting
                                    // on it — overlapping the glyph would read as a badge on the
                                    // check, which is a state, and this is a reply.
                                    .offset(x: 7, y: 4)
                                    .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .bottomTrailing)))
                            }
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                        Text("Add Lift")
                            .font(.bebasNeue(size: 13))
                            .tracking(0.6)
                    }
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 1))
                    .padding(.trailing, 10)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                isLocked ? "Always in your lifts"
                         : (inBasket ? "Remove from your lifts" : "Add to your lifts")
            )
            .accessibilityHint(isLocked ? "Strength tier lifts cannot be removed" : "")
        }
        .padding(.trailing, 2)
        .frame(height: 46)
        // SELECTED STATE AS A BAR, NOT A FILL ALONE. A fill this subtle is hard to see against the
        // card at a glance, and anything stronger competes with the heat tint that is the row's
        // actual content. The bar reads instantly at the edge and takes the reading's colour, so a
        // selection made here is visibly the same selection driving the figure.
        .background(alignment: .leading) {
            if isSelected {
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(tint)
                        .frame(width: 3)
                    Color.white.opacity(0.05)
                }
            }
        }
    }
}
