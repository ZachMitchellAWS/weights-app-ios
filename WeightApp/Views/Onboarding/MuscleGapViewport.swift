//
//  MuscleGapViewport.swift
//  WeightApp
//
//  A fixed, non-interactive window onto one muscle of the 3D figure, lit magenta.
//
//  WHAT IT IS FOR. The post-onboarding paywall's first panel can name the muscles a new account's
//  lifts do not reach. Naming them in words asks the reader to know where "tibialis" is; showing
//  the body with that one muscle lit does not.
//
//  WHY A CROPPED FULL FIGURE RATHER THAN A CAMERA MOVE. The package fits the whole mesh to its
//  frame and exposes no camera controls — adding them would mean teaching `refit` about arbitrary
//  targets, which is a lot of new surface for a decorative inset. Rendering the figure into a
//  frame several times the size of the window and sliding it until the muscle lands in the middle
//  gets the same picture out of machinery that already exists. Same trick the lift-selection step
//  uses to crop the figure at the shins.
//
//  THE COORDINATES ARE MEASURED, NOT EYEBALLED. Each region's centre comes from `part0.bin` — the
//  per-vertex region mask, averaged over one side of the body. One side matters: these muscles come
//  in pairs, so their true centroid sits on the midline BETWEEN the two, and a viewport aimed there
//  would frame the gap between a lifter's forearms rather than a forearm.
//

import SwiftUI
import BullMuscleMap

/// A gap worth naming, and when to name it.
///
/// EDITORIAL, NOT DERIVED — and that is the point. Twenty regions sit under 0.80 even for a reader
/// who took every lift onboarding offered, so "below a threshold" on its own produces a list
/// nobody would read. These are the ones worth saying, in the order worth saying them, with the
/// level each has to fall below before it is true.
///
/// DECLARATION ORDER IS PRIORITY. The consequences of the reader's own choices come first — they
/// skipped Sit Ups, so their abs are untouched — and the permanent gaps the five fundamentals
/// leave come after. That ordering is what makes the panel feel like it is about them rather than
/// about the app.
///
/// PER-GAP THRESHOLDS, because the regions are not comparable. Calves go from 1.00 to 0.00 on one
/// lift, so anything under 0.50 means "not trained at all". The long head of the triceps never
/// gets above 0.62 even WITH Dips, so 0.80 is what separates "worked" from "brushed".
enum MuscleGap: String, CaseIterable, Identifiable {
    // Consequences of what the reader did not take.
    case calves
    case abs
    case triceps
    case upperTraps
    // Permanent — the five fundamentals never reach these.
    case forearms
    case rearDelts
    case lowerTraps
    case shins
    case sideDelts

    var id: String { rawValue }

    /// Regions this gap covers. The BEST of them decides whether it fires: calves count as
    /// trained if any head is, not only if all three are.
    var regions: [String] {
        switch self {
        case .calves:     return ["innerCalf", "outerCalf", "soleus"]
        case .abs:        return ["upperAbs", "lowerAbs", "obliques"]
        case .triceps:    return ["tricepsLong", "tricepsLateral"]
        case .upperTraps: return ["upperTraps"]
        case .forearms:   return ["forearmExtensors"]
        case .rearDelts:  return ["rearDelts"]
        case .lowerTraps: return ["lowerTraps"]
        case .shins:      return ["tibialis"]
        case .sideDelts:  return ["sideDelts"]
        }
    }

    /// Perceptual coverage below which this counts as a gap.
    var threshold: Double {
        switch self {
        case .calves, .abs, .forearms, .shins: return 0.50
        case .triceps, .upperTraps, .rearDelts, .lowerTraps, .sideDelts: return 0.80
        }
    }

    /// What to call it.
    ///
    /// THE ASSET'S NAMES ARE TOO LONG FOR THIS. They are written for the Body tab, where a reader
    /// is studying one muscle — "Hip flexors · TFL / iliopsoas", "Tibialis · front shin". A panel
    /// on screen for five seconds needs the word, not the definition.
    var shortName: String {
        switch self {
        case .calves:     return "Calves"
        case .abs:        return "Abs"
        case .triceps:    return "Triceps"
        case .upperTraps: return "Upper traps"
        case .forearms:   return "Forearms"
        case .rearDelts:  return "Rear delts"
        case .lowerTraps: return "Lower traps"
        case .shins:      return "Shins"
        case .sideDelts:  return "Side delts"
        }
    }

    /// Centre of one side of the leading region, in mesh coordinates — only the viewport needs it.
    var centre: (x: CGFloat, y: CGFloat) {
        switch self {
        case .calves:     return (0.134, 0.463)
        case .abs:        return (0.054, 1.327)
        case .triceps:    return (0.301, 1.319)
        case .upperTraps: return (0.129, 1.597)
        case .forearms:   return (0.407, 1.109)
        case .rearDelts:  return (0.252, 1.492)
        case .lowerTraps: return (0.061, 1.400)
        case .shins:      return (0.199, 0.449)
        case .sideDelts:  return (0.289, 1.495)
        }
    }

    /// Which way the figure has to face for it to be visible.
    var facesBack: Bool {
        switch self {
        case .abs, .shins: return false
        default:           return true
        }
    }

    /// Magenta, which is not a colour this app uses for anything else.
    ///
    /// Every other reading on the figure means a QUANTITY — amber for coverage, red-orange for
    /// recency. A gap is not a low amount of something, it is an absence, and borrowing either
    /// ramp's colour would put it on a scale it is not on.
    /// The colour a gap is drawn in, on the figure and on the dot beside its name.
    ///
    /// `setModerate` — the app's own teal, #21B7C9. It went magenta first, then violet, chasing a
    /// hue that was not pink and not red; taking one the app already owns settles it, and means a
    /// palette change moves this with it instead of leaving it behind.
    ///
    /// IT IS NOT ON THE FIGURE'S OTHER SCALES. Amber is coverage, red-orange is recency — both
    /// mean a QUANTITY. A gap is an absence, not a low amount, so it has to sit outside both, and
    /// teal does. (A comment in `LiftListSection` still claims teal IS the coverage colour; that
    /// has been amber since `coverage.tint` became `.appAccent`, and the comment is stale.)
    ///
    /// The one overlap worth knowing: teal is also "moderate" on the set-difficulty tiles, which
    /// appear on the hero's third panel. Different panel, different object, but the same loop.
    static let gapTint = Color.setModerate

    /// The gaps worth naming for this selection, highest priority first.
    static func ranked(coverage: [String: Float], limit: Int = 3) -> [MuscleGap] {
        allCases.filter { gap in
            let best = gap.regions.map { coverage[$0] ?? 0 }.max() ?? 0
            return best < BMLinear.value(gap.threshold)
        }
        .prefix(limit)
        .map { $0 }
    }
}

/// sRGB to linear, matching what `coverageWeights` returns and what the package blends in.
///
/// Duplicated from the paywall's `BMSpec.linear` rather than imported: that type is private to
/// its file, and a gap definition should not have to reach into a paywall to evaluate itself.
enum BMLinear {
    static func value(_ perceptual: Double) -> Float {
        let c = min(max(perceptual, 0), 1)
        return Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4))
    }
}

struct MuscleGapViewport: View {
    let gap: MuscleGap
    var side: CGFloat = 112

    var body: some View {
        MuscleRegionViewport(
            // The gap's LEADING region. A gap can span three (calves), but a viewport can only
            // frame one — and the first is the one `centre` was measured from.
            regions: [gap.regions[0]],
            centre: gap.centre,
            facesBack: gap.facesBack,
            tint: MuscleGap.gapTint,
            side: side,
            accessibilityName: "\(gap.shortName), not covered by your lifts"
        )
    }
}

/// A fixed window onto any one region of the figure, lit in any colour.
///
/// THE GENERAL FORM OF `MuscleGapViewport`, which now wraps it. Split out when the paywall's
/// "what's due" panel wanted the same window onto muscles that are not gaps — glutes and mid-back
/// — in a colour that is not the gap colour. The framing maths is unchanged; only the region,
/// its measured centre and the tint became parameters.
///
/// CENTRES ARE MEASURED, NOT GUESSED — `WeightApp/scripts/measure_region_centres.py` prints them
/// from the mesh itself.
struct MuscleRegionViewport: View {
    /// Lit together. One for most muscles; several when a name covers more than one region —
    /// "Quads" is three, and lighting one would show a stripe while the label claims the muscle.
    let regions: [String]
    /// One side of the region's centre, in mesh coordinates. See the script above.
    let centre: (x: CGFloat, y: CGFloat)
    let facesBack: Bool
    let tint: Color
    var side: CGFloat = 112
    var cornerRadius: CGFloat = 14
    /// How much larger than the window the figure is rendered.
    ///
    /// ONE VALUE PER SET OF VIEWPORTS, deliberately. Sizing each viewport so its muscle filled the
    /// frame would draw them all the same size and quietly lie about proportion — the hip flexors
    /// really are smaller than the calf. A shared zoom keeps the body at one scale across the set,
    /// which is also what makes them read as views of one figure. 4.5 frames one side of one
    /// muscle (the gaps); the paywall's "due" pair uses less, to take in both sides of the body.
    var zoom: CGFloat = 4.5
    let accessibilityName: String

    /// `refit`'s result for a square frame: `max(meshH/2, (meshW/2)/aspect) * 1.02` with the mesh
    /// at 1.0057 x 1.9954 and aspect 1. Hardcoded because this view always renders square — if
    /// that ever changes, this has to be recomputed rather than scaled.
    private static let fittedScale: CGFloat = 1.0176

    /// The mesh y that sits at the centre of the frame — `figure.pivot` is translated (0, 1, 0),
    /// so the camera looks at y = 1, not at the bounding box's middle.
    private static let pivotY: CGFloat = 1.0

    var body: some View {
        let render = side * zoom

        BullMuscleMapView(
            highlight: .weights(Dictionary(uniqueKeysWithValues: regions.map { ($0, Float(1)) })),
            // Low, so the lit region reads as a clean shape rather than bleeding into its
            // neighbours at this magnification.
            softness: 0.08,
            angle: facesBack ? 180 : 0,
            lockTilt: true,
            // Darker than the app's usual 0.6: at this crop the unlit body is most of the frame,
            // and it is background, not subject.
            shade: 0.42,
            background: .clear,
            tint: UIColor(tint),
            autoRotate: false
        )
        .frame(width: render, height: render)
        .offset(x: offset.x, y: offset.y)
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
        // A picture, not a control. The package attaches pan, pinch and tap recognisers to its
        // view unconditionally, so this is the only way to refuse them.
        .allowsHitTesting(false)
        .accessibilityLabel(accessibilityName)
    }

    /// How far to slide the oversized render so the muscle lands in the middle of the window.
    ///
    /// The camera is orthographic, so this is linear: a world offset from the look-at point maps
    /// to a fixed fraction of the frame, with no perspective to account for.
    private var offset: CGPoint {
        let render = side * zoom
        let (cx, cy) = centre

        // Turning the figure around mirrors x — the muscle on the body's right appears on the
        // viewer's left. Miss this and every back-facing viewport frames the wrong arm.
        let x = facesBack ? -cx : cx

        // Normalised against the camera: the orthographic scale IS the world half-height on
        // screen, so dividing by it gives -1...1 across the render frame. The frame is square, so
        // aspect is 1 and x uses the same divisor.
        let nx = x / Self.fittedScale
        let ny = (cy - Self.pivotY) / Self.fittedScale

        // MEASURED FROM THE RENDER FRAME'S CENTRE, NOT THE WINDOW'S CORNER. `.frame(width: side,
        // height: side)` CENTRES the oversized child rather than pinning its top-left, so the
        // muscle already starts at the middle of the window and the offset only has to undo its
        // distance from the middle of the render. Treating the window's corner as the origin added
        // half a window of error in both axes, which at this magnification puts the target outside
        // the frame entirely.
        //
        // y is positive-down in SwiftUI and positive-up in the scene, hence the sign flip.
        return CGPoint(x: -render / 2 * nx, y: render / 2 * ny)
    }
}

// MARK: - Developer preview

/// All four viewports at once, for judging the framing without finishing onboarding.
///
/// THE WHOLE SET MATTERS, not one at a time: the shared zoom means these are only right if the
/// body reads at the same scale across every window, and that is a comparison.
struct MuscleGapViewportGallery: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color(white: 0.07).ignoresSafeArea()

            VStack(spacing: 18) {
                Text("GAP VIEWPORTS")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.6)
                    .foregroundStyle(.white.opacity(0.5))

                // Every gap, three up — the shared zoom is only right if the body reads at one
                // scale across the whole set, and that is a comparison.
                ForEach(Array(stride(from: 0, to: MuscleGap.allCases.count, by: 3)), id: \.self) { start in
                    HStack(spacing: 14) {
                        ForEach(Array(MuscleGap.allCases[start..<min(start + 3, MuscleGap.allCases.count)])) { gap in
                            VStack(spacing: 9) {
                                MuscleGapViewport(gap: gap, side: 92)
                                Text(gap.shortName)
                                    .font(.inter(size: 12))
                                    .foregroundStyle(.white.opacity(0.75))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(width: 92)
                            }
                        }
                    }
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 44, height: 44)
            }
        }
        .preferredColorScheme(.dark)
    }
}
