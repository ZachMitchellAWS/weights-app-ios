//
//  TierProgressionChart.swift
//  WeightApp
//
//  e1RM over time, drawn against the strength-tier bands it is climbing through.
//
//  EXTRACTED FROM `TierProgressionWidget`, which is where it was written and where it was private.
//  `LiftDetailView` needs the same chart for one lift, and the alternative was a second copy of
//  the band maths — thresholds resolved per sex, bodyweight multiplied in, the unbounded top tier
//  capped to the y domain. That is a lot of arithmetic to keep in step by hand, and a band drawn
//  at the wrong height is wrong in a way nobody would spot by looking.
//
//  THE WIDGET STILL OWNS ITS CHROME. Exercise picker, premium gate, locked state and fake data all
//  stayed behind — only the chart moved.
//

import SwiftUI
import Charts

struct TierProgressionChart: View {
    let dataPoints: [TrendsCalculator.OneRMDataPoint]
    let exerciseName: String
    let bodyweight: Double
    let sex: BiologicalSex
    /// Which tier to draw brighter than the rest. The reader's current one, normally.
    let currentTier: StrengthTier

    /// Every tier rather than novice-to-one-above-current. The locked state uses it to show the
    /// whole ladder at once.
    var showAllTiers: Bool = false
    /// Flattens every band to one opacity — the locked state again, where no tier is "yours".
    var fakeBandOpacity: Double? = nil
    var lineColor: Color? = nil
    var height: CGFloat = 180

    /// Marks every PR along the line.
    ///
    /// ON BY DEFAULT ONLY TO LEAVE THE ANALYTICS TAB ALONE. A PR dot on running-max data is close
    /// to noise: stored e1RM only ever steps up, so "new best" is true at every step — 38 dots on
    /// 120 points over a year, which reads as a scatter plot with a line behind it when the steps
    /// are already visible as steps. `LiftDetailView` turns it off for that reason. The same
    /// argument applies to the Analytics widget, but changing that is a decision about a shipping
    /// screen rather than a default worth flipping quietly.
    var showsPRMarks: Bool = true
    /// Dots the most recent point, as the end of the line rather than a highlighted datum.
    var marksLatestPoint: Bool = false

    /// Scales y to the plotted series instead of to the whole band ladder.
    ///
    /// THE LADDER IS THE WRONG SCALE FOR ONE PERSON'S YEAR. Sized to the bands, the domain ran from
    /// the bottom of the lowest visible tier to the top of the next one — 100 to 400 for the bench
    /// example — and a series that moved 110lb inside it became a nearly flat line in the middle
    /// third of the plot. Fitting to the data costs the absolute sense of scale, which the dashed
    /// thresholds and their names give back, and buys the shape of the progression, which is the
    /// only thing a progression chart is for.
    var fitsDomainToData: Bool = false
    /// Draws the weight numbers up the y axis.
    var showsYAxisLabels: Bool = true
    /// Points of clear plot to leave after the last data point, so an end marker sits inside the
    /// plot rather than astride its edge.
    var endPadding: CGFloat = 0

    /// Roughly how many date labels to aim for. Swift Charts treats it as a hint and picks round
    /// dates near it, so the real count can come back one either side.
    ///
    /// A COUNT, NOT A STRIDE. This was `.stride(by: .weekOfYear)`, which asks for a label every
    /// week however long the window is — 13 of them across a quarter and 52 across a year, each
    /// about 30pt wide as "Mar 4". They overlapped into a grey smear at every width this chart is
    /// drawn at. A desired count scales with the window instead of fighting it.
    var axisLabelCount: Int = 5
    /// Drops the day from the date labels. A year of "Mar 4" is four more characters per label than
    /// the axis can afford, and the day of the month is noise at that zoom.
    var monthOnlyLabels: Bool = false

    /// ROUNDED AND MONOSPACED-DIGIT. The labels were `.inter(size: 9)` — which, because
    /// `Font.inter` asks for a face the bundle does not carry under that name, was rendering as 9pt
    /// San Francisco anyway. Rounded matches the hero e1RM's face, and monospaced digits stop the
    /// y-axis numbers shifting sideways as the domain changes.
    private static let axisFont: Font = .system(size: 10, weight: .medium, design: .rounded)
        .monospacedDigit()

    /// Gap between a tier name and the right edge of the plot.
    private static let tierNameInset: CGFloat = 8

    private struct TierBand {
        let tier: StrengthTier
        let minLbs: Double
        let maxLbs: Double
    }

    var body: some View {
        let bands = tierBands()
        let domain = yDomain(bands: bands)
        let resolvedLineColor = lineColor ?? currentTier.color
        let activeTier: StrengthTier = showAllTiers ? .advanced : currentTier

        Chart {
            ForEach(dataPoints) { point in
                LineMark(
                    x: .value("Date", point.date),
                    y: .value("e1RM", point.value)
                )
                .foregroundStyle(resolvedLineColor)
                .interpolationMethod(.linear)
                .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))

                if showsPRMarks, point.isPR {
                    PointMark(
                        x: .value("Date", point.date),
                        y: .value("e1RM", point.value)
                    )
                    .foregroundStyle(Color.setPR)
                    .symbolSize(60)
                }
            }

            // WHERE YOU ARE NOW. Filled and small: a ring read as a target or an empty state, and
            // at 9pt it was wider than the line it terminates, which made the end of the series
            // look like an annotation rather than its last point.
            if marksLatestPoint, let latest = dataPoints.last {
                PointMark(
                    x: .value("Date", latest.date),
                    y: .value("e1RM", latest.value)
                )
                .foregroundStyle(resolvedLineColor)
                .symbolSize(50)
                .symbol {
                    Circle()
                        .fill(resolvedLineColor)
                        .frame(width: 7, height: 7)
                }
            }
        }
        .chartYScale(domain: domain)
        // POINTS, NOT A TIME FRACTION. The gap after the last point has to be a fixed visual size
        // whatever the window is, and `.plotDimension` is measured in points — padding the date
        // domain instead would scale with the span and mean something different on 1M than on 1Y.
        .chartXScale(range: .plotDimension(endPadding: endPadding))
        // NO GRIDLINES ON EITHER AXIS. The tier boundaries are the only horizontal lines worth
        // drawing here — they mean something — and a second set of evenly spaced ones behind them
        // turned the plot into a grid with a line lost in it.
        .chartXAxis {
            AxisMarks(values: xAxisValues()) { _ in
                if monthOnlyLabels {
                    AxisValueLabel(format: .dateTime.month(.abbreviated))
                        .font(Self.axisFont)
                        .foregroundStyle(Color.white.opacity(0.55))
                } else {
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                        .font(Self.axisFont)
                        .foregroundStyle(Color.white.opacity(0.55))
                }
            }
        }
        .chartYAxis {
            // LEADING. It was `.trailing`, which put the weight numbers in the same corner as the
            // last date label and left the tier names nowhere to go but on top of the plot.
            //
            // HIDDEN ENTIRELY where the tiers carry the scale: the dashed thresholds are named, so
            // the numbers restated the same information in a gutter the plot could use instead.
            if showsYAxisLabels {
                AxisMarks(position: .leading) { _ in
                    AxisValueLabel()
                        .font(Self.axisFont)
                        .foregroundStyle(Color.white.opacity(0.45))
                }
            } else {
                AxisMarks(position: .leading) { _ in }
            }
        }
        // BANDS BEHIND THE LINE, BOUNDARIES AND LABELS IN FRONT. Two passes over the same geometry:
        // the fill has to sit under the progression or it washes it out, and the dotted boundaries
        // have to sit over it or the band fills cover them.
        .chartBackground { proxy in
            GeometryReader { geo in
                if let frame = proxy.plotFrame {
                    let plotArea = geo[frame]
                    ForEach(bands, id: \.tier) { band in
                        let bandMin = max(band.minLbs, domain.lowerBound)
                        let bandMax = min(band.maxLbs, domain.upperBound)
                        if bandMax > bandMin {
                            let yTop = proxy.position(forY: bandMax) ?? 0
                            let yBot = proxy.position(forY: bandMin) ?? 0
                            let bandHeight = yBot - yTop

                            // SQUARE, NOT ROUNDED. The bands are stacked flush and divided by their
                            // own dotted boundaries now; rounded corners left light notches at every
                            // division and made each band read as a separate floating card.
                            Rectangle()
                                .fill(band.tier.color.opacity(
                                    fakeBandOpacity ?? (band.tier == activeTier ? 0.16 : 0.085)
                                ))
                                .frame(width: plotArea.width, height: bandHeight)
                                .position(x: plotArea.midX, y: yTop + bandHeight / 2)
                        }
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let frame = proxy.plotFrame {
                    let plotArea = geo[frame]

                    // ONE DOTTED RULE PER BOUNDARY, at the tier's own minimum and in its own
                    // colour, with the name sitting on top of it at the right.
                    //
                    // THE LINE IS THE THRESHOLD, which is the thing a reader wants: "advanced
                    // starts here". The names used to float in the vertical middle of each band,
                    // where they labelled a region but pointed at no number — and a band is only
                    // legible as a region because of where it starts.
                    //
                    // The lowest band's floor is skipped: it is the bottom of the plot, not a
                    // threshold anyone crosses within it.
                    ForEach(bands, id: \.tier) { band in
                        let lineInRange = band.minLbs > domain.lowerBound
                            && band.minLbs < domain.upperBound
                        // Its floor is off the bottom, but some of the band is still on screen —
                        // true of whichever tier the domain's lower edge lands inside.
                        let visibleBelowRange = !lineInRange
                            && band.minLbs <= domain.lowerBound
                            && band.maxLbs > domain.lowerBound

                        if lineInRange || visibleBelowRange {
                            // A NAME WITHOUT ITS LINE, for the band the domain cuts through. The
                            // threshold is off-plot so there is nothing to draw it on, but the band
                            // is a visible region of colour and an unlabelled one is just a tint.
                            // Pinned just inside the bottom edge instead.
                            let y = lineInRange
                                ? (proxy.position(forY: band.minLbs) ?? 0)
                                : plotArea.maxY

                            if lineInRange {
                                Path { path in
                                    path.move(to: CGPoint(x: plotArea.minX, y: y))
                                    path.addLine(to: CGPoint(x: plotArea.maxX, y: y))
                                }
                                .stroke(
                                    band.tier.color.opacity(0.8),
                                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                                )
                            }

                            Text(band.tier.title.uppercased())
                                .font(.system(size: 9, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(band.tier.color)
                                // Right-aligned by giving the text a width and letting the frame
                                // push it over, which `.position` alone cannot do. Short of the
                                // plot's full width so the name does not sit flush on the boundary.
                                .frame(width: plotArea.width - Self.tierNameInset, alignment: .trailing)
                                .position(x: plotArea.midX - Self.tierNameInset / 2, y: y - 8)
                        }
                    }

                    // THE CURRENT NUMBER, ON THE END OF THE LINE.
                    //
                    // BELOW THE POINT, NOT ABOVE IT. Above is where the next tier's dotted boundary
                    // and its name are — and the latest point is by definition the closest the
                    // series ever gets to that boundary, so above is exactly where a label would
                    // collide. Below is band interior and empty.
                    if marksLatestPoint, let latest = dataPoints.last {
                        let x = proxy.position(forX: latest.date) ?? 0
                        let y = proxy.position(forY: latest.value) ?? 0

                        // TRUNCATED, NOT ROUNDED — `Int(302.5)` is 302, and so is the hero number
                        // at the top of the sheet. Rounding here would print 303 beside a 302 and
                        // look like two different measurements of the same lift.
                        Text("\(Int(latest.value))")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            // WHITE, NOT THE LINE COLOUR. Amber on an amber line read as part of
                            // the line's own styling; white reads as a value being stated.
                            .foregroundStyle(.white)
                            .fixedSize()
                            // Pulled in from the right edge so a 6-character number does not hang
                            // off the plot; the point itself is normally the last x position.
                            .position(
                                x: min(x, plotArea.maxX - 20),
                                y: min(y + 14, plotArea.maxY - 8)
                            )
                    }
                }
            }
        }
        .frame(height: height)
        // THE AXIS LABELS WERE BEING CUT OFF BY THIS VIEW'S OWN CLIP, not by the plot. It used to be
        // `.clipShape(Rectangle())`, which trims to the frame — and both axes deliberately draw
        // outside the plot area, so the last date label and the bottom weight label each lost their
        // outer half to it. The clip existed to keep the tier bands inside the chart, but the bands
        // are positioned within `proxy.plotFrame` already and cannot escape it, so nothing needed
        // clipping in the first place.
        //
        // The labels now need room to sit in, which is what the padding is for.
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

    // MARK: - X axis

    /// How far along the series the last date label may sit, as a fraction of the span.
    ///
    /// A LABEL IS CENTRED ON ITS TICK, so one placed at the very end of the data hangs half its
    /// width past the plot and gets trimmed — which is what left a sliver of a character at the
    /// right edge. There is nothing to clip against there and no room to grow into, so the fix is
    /// not to ask for that label at all. "Nov" needs less room than "Nov 3", hence two cutoffs.
    private var lastLabelCutoff: Double { monthOnlyLabels ? 0.93 : 0.88 }

    /// The dates to label, chosen rather than left to `.automatic`.
    ///
    /// AUTOMATIC WAS WRONG AT BOTH ENDS. It generated round dates across the whole scale, so the
    /// first one often fell before the series began and was dropped — leaving an obvious empty
    /// stretch at the left — while the last one landed hard against the right edge and was cut off.
    /// Neither is reachable from inside `AxisMarks`, which sees no geometry; both are trivial once
    /// the values are computed here.
    ///
    /// Ticks start at the first calendar boundary INSIDE the data, which is further left than
    /// `.automatic` was reaching, and are thinned to about `axisLabelCount`.
    private func xAxisValues() -> [Date] {
        guard let first = dataPoints.first?.date,
              let last = dataPoints.last?.date,
              last > first else { return [] }

        let calendar = Calendar.current
        let span = last.timeIntervalSince(first)
        // Months over a year; weeks over anything shorter, where months give two or three labels.
        let unit: Calendar.Component = monthOnlyLabels ? .month : .weekOfYear

        var ticks: [Date] = []
        var cursor = calendar.dateInterval(of: unit, for: first)?.end ?? first
        while cursor < last {
            ticks.append(cursor)
            guard let next = calendar.date(byAdding: unit, value: 1, to: cursor) else { break }
            cursor = next
        }
        guard !ticks.isEmpty else { return [] }

        let step = max(1, Int((Double(ticks.count) / Double(axisLabelCount)).rounded()))
        return ticks.enumerated()
            .filter { $0.offset % step == 0 }
            .map(\.element)
            .filter { $0.timeIntervalSince(first) / span <= lastLabelCutoff }
    }

    // MARK: - Bands

    private func tierBands() -> [TierBand] {
        guard let sexThresholds = StrengthTierData.thresholds[exerciseName]?[sex] else { return [] }

        let activeTiers: [StrengthTier]
        if showAllTiers {
            activeTiers = StrengthTier.allCases.filter { $0 != .none }
        } else {
            // Novice through one tier above the current one. Showing the whole ladder would
            // compress the band the reader is actually in to a sliver.
            let ceiling = currentTier.next ?? currentTier
            activeTiers = StrengthTier.allCases.filter { $0 != .none && $0 <= ceiling }
        }

        let resolved: [TierBand] = activeTiers.compactMap { tier in
            guard let threshold = sexThresholds[tier] else { return nil }
            let minLbs = threshold.isAbsolute ? threshold.min : threshold.min * bodyweight
            let maxLbs: Double
            if let maxVal = threshold.max {
                maxLbs = threshold.isAbsolute ? maxVal : maxVal * bodyweight
            } else {
                // Legend has no ceiling — capped to the y domain when drawn.
                maxLbs = .greatestFiniteMagnitude
            }
            return TierBand(tier: tier, minLbs: minLbs, maxLbs: maxLbs)
        }

        // DROP BANDS THE SERIES NEVER ENTERS. The ladder was always drawn from novice up, so a
        // lifter whose history starts in beginner got a novice band with no data in it — dead space
        // at the bottom of the plot that also dragged the y domain down to zero and put a "0" in
        // the corner where the last date label sits.
        //
        // GEOMETRIC, NOT A TIER LOOKUP: a band is kept when its ceiling is above the lowest point
        // plotted. So it generalises — a novice lifter keeps the novice band, because their data is
        // in it — rather than hardcoding a floor that would be wrong for the people who need it.
        guard !showAllTiers, let dataMin = dataPoints.map(\.value).min() else { return resolved }
        let visited = resolved.filter { $0.maxLbs > dataMin }
        // Never return nothing: a single flat series sitting exactly on a boundary could filter
        // everything out, and a banded chart with no bands is just a broken-looking line chart.
        return visited.isEmpty ? resolved : visited
    }

    private func yDomain(bands: [TierBand]) -> ClosedRange<Double> {
        let values = dataPoints.map(\.value)
        let dataMin = values.min() ?? 0
        let dataMax = values.max() ?? 100

        if fitsDomainToData {
            return dataFittedDomain(dataMin: dataMin, dataMax: dataMax, bands: bands)
        }

        let bandMin = bands.map(\.minLbs).min() ?? dataMin
        let bandMax = bands.map { $0.maxLbs == .greatestFiniteMagnitude ? dataMax : $0.maxLbs }.max() ?? dataMax

        let floor = min(dataMin, bandMin) * 0.95
        let ceiling = max(dataMax, bandMax) * 1.05
        // A single flat series would otherwise produce an empty range, which `chartYScale` rejects.
        return floor < ceiling ? floor...ceiling : floor...(floor + 1)
    }

    /// 15% of the series' own range as headroom each side, rounded outward to 25lb, then opened up
    /// if that would hide the threshold being climbed toward.
    ///
    /// ROUNDED TO 25 so the plot's edges land on weights a lifter thinks in, and so the domain stops
    /// twitching every time a set nudges the maximum.
    ///
    /// THE NEXT TIER'S LINE IS NOT OPTIONAL. The whole reading of this chart is "how close am I",
    /// and a data-fitted domain will happily crop the answer off the top the moment someone is more
    /// than a padding's worth below it. If the threshold sits above the ceiling, the ceiling moves —
    /// 10lb past it, so the line is inside the plot rather than drawn on its edge.
    private func dataFittedDomain(dataMin: Double, dataMax: Double,
                                  bands: [TierBand]) -> ClosedRange<Double> {
        // A flat series has no range to take a percentage of, so borrow one.
        let span = dataMax > dataMin ? dataMax - dataMin : max(dataMax * 0.1, 25)
        let pad = span * 0.15
        let step = 25.0

        var lower = ((dataMin - pad) / step).rounded(.down) * step
        var upper = ((dataMax + pad) / step).rounded(.up) * step

        if let nextTier = currentTier.next,
           let nextBand = bands.first(where: { $0.tier == nextTier }),
           nextBand.minLbs > upper {
            upper = nextBand.minLbs + 10
        }

        lower = max(0, lower)
        return lower < upper ? lower...upper : lower...(lower + step)
    }
}
