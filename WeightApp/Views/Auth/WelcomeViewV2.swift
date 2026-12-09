//
//  WelcomeViewV2.swift
//  WeightApp
//
//  The first screen of a fresh install, rebuilt around the muscle map.
//
//  LIVE SINCE 2026-12-04. `WeightAppApp` presents this at the `showWelcome` branch; it replaced
//  `WelcomeView`, which is still in the project, still builds, and is still reachable from
//  More -> Developer -> Flows & Previews. Reverting is swapping the type name back on that one
//  line — the same arrangement `LegacyCheckInView` has.
//
//  WHAT IT REPLACES. The big logo, "Strength Tracker" and four bullets. There is one action,
//  "Get Started", doing exactly what it does today, and no login link. Nothing fades in: the button
//  is on screen in the first frame, which the old screen could not say — it staggered the bullets
//  and the button together over about 0.9s.
//
//  LAID OUT AGAINST A FIXED CANVAS. Every number in the spec is a point measurement on a 402 x 874
//  screen, so that is modelled literally: `canvas` is 402 x 874, each element is placed by its
//  distance from the top, and `scale` maps the whole composition onto the real screen.
//
//  THE SCALE IS ARITHMETIC, NOT `.scaleEffect`, so the artwork is sampled once at its final size
//  rather than rendered and then resampled.
//
//  THE LIVE MODEL, FULLY PAINTED. This went to the flat `BullGoldTall` render for a while, which
//  is cheaper and matched the mock exactly — but the flat art puts the groin front and centre, and
//  a single gold tone gives the eye nothing else to land on.
//
//  The anatomy palette solves that by making the figure read as a diagram: each muscle group its
//  own hue, which is what the Body tab already shows. Only the live view can do it — a PNG has no
//  regions — so the SceneKit view and the slow turn come back with it.
//
//  AND IT NEEDED `unmappedFill`. Per-region colour reaches about 57% of part 0 and none of the
//  head or horns, so every gap between muscles — and the groin — rendered bare grey, which on an
//  otherwise fully coloured figure looks like damage rather than anatomy.
//
//  WHAT IT DELIBERATELY DOES NOT PAINT: the head, the horns and the hands. All three can be
//  filled, and all three look worse for it — the head and horns stop reading as the animal, and a
//  hand in one flat tone reads as a mitten. They keep the default greyscale.
//

import SwiftUI
import BullMuscleMap

struct WelcomeViewV2: View {
    let onContinue: () -> Void

    /// Accepted so the call site matches `WelcomeView`, and deliberately unused: that flag exists
    /// to hold the old screen's entrance animation until the splash is gone, and this screen has
    /// no entrance animation to hold.
    var splashVisible: Bool = false

    /// Renders the figure alone, as large as the screen allows, for capturing reference art.
    ///
    /// NO LONGER THE SCREEN'S OWN FRAMING, which it was at first. Matching the live placement made
    /// sense while the capture was meant to BE the welcome screen minus its chrome; it stopped
    /// making sense once the export became source material for App Store panels, where the figure
    /// is composited at some other size and every pixel it was not given is resolution lost.
    ///
    /// So capture mode deliberately ignores `figureHeight`, `figureFrameTop` and the fade: black
    /// ground, no gradient, no glow, no type, held head-on, and the figure fitted to the whole
    /// screen. That takes it from 571pt tall to about 780 — roughly 37% larger, and the full body
    /// rather than a crop at the shins.
    ///
    /// NO FADE, ON PURPOSE. The live screen dissolves the legs, and baking that into an export
    /// cannot be undone downstream; a complete figure can always be faded by whatever composites
    /// it. Hand over the most material, not the most finished image.
    var captureMode: Bool = false

    /// Opacity of the figure. 0 until geometry reaches the scene — before that the view is an
    /// empty rect anyway, so this costs nothing and prevents a half-built figure being seen.
    @State private var figureOpacity: Double = 0
    /// When the figure's view was created, used only to decide whether its arrival was late
    /// enough to be worth animating. `nil` until the first layout.
    @State private var figureAppearedAt: Date?

    // MARK: Canvas

    /// The screen the spec was measured on. Everything below is in these coordinates.
    private static let canvasW: CGFloat = 402
    private static let canvasH: CGFloat = 874

    // MARK: Figure placement
    //
    // Derived from the mesh itself (`part0..3.bin`), not fitted by eye. It is 1.0057 x 1.9954 with
    // the horn tips at its very top, and the horns span 0.5727 of a unit — so the spec's 164pt of
    // horn fixes the scale at 286.4 pt per mesh unit.
    //
    // That one number reproduces the rest of the spec, which is why it is the right one:
    //
    //   * shoulders come out at 183pt      (spec: "about 185")
    //   * the hands land around 400-410pt  (spec: "about 400 to 440")
    //   * the arms end at 449pt            (spec: fully visible to 450, then fade)

    /// Height of the whole figure on screen, horn tips to feet.
    ///
    /// ZOOMED OUT 10% FROM THE SPEC, which asked for 164pt of horn and put this at 571.4. Smaller
    /// with the tips still pinned at 104 means more of the body sits above the fade, which is the
    /// only way to get the calves in: the fade heights are fixed in screen space, so the figure
    /// has to shrink past them rather than them moving.
    ///
    /// What it buys, measured against the mesh — fully-visible now reaches the knees at 0.660
    /// instead of stopping just under the hands at 0.795, and the fade runs out near the ankles
    /// instead of mid-calf.
    ///
    /// THERE IS A FLOOR AT ABOUT 474 if this is ever lowered further, and it is not taste. The
    /// feet sit at `104 + this` and the fade finishes at 578, so below 474 the feet stop before
    /// the fade does — the figure is cut off while still faintly visible instead of dissolving,
    /// which is the one thing the fade exists to prevent. 478 was tried and reverted.
    private static let figureHeight: CGFloat = 514

    /// The view is taller than the figure it draws.
    ///
    /// `FittingSCNView.refit` fits the mesh with a 1.02 margin, so a height-constrained frame shows
    /// the figure at 98% of its own height, centred. Sizing the frame at 1.02x and offsetting by
    /// half the difference is what puts the horn tips on an exact point rather than near one.
    ///
    /// Height-constrained holds while the frame is wider than 0.504 of its height — the mesh's own
    /// aspect. At full canvas width over 583pt that ratio is 0.69, comfortably clear.
    private static let figureFrameH: CGFloat = figureHeight * 1.02
    private static let hornTipFromTop: CGFloat = 104
    private static var figureFrameTop: CGFloat { hornTipFromTop - (figureFrameH - figureHeight) / 2 }

    /// Where the figure stops being fully drawn, and where it has gone entirely. Just below the
    /// hands to about the shins — a fade, never a cut edge.
    private static let fadeBeginsAt: CGFloat = 450
    private static let fadeEndsAt: CGFloat = 578

    // MARK: Palette

    private static let gold = Color.appAccent                      // #FFC850
    private static let subline = Color(white: 0xC4 / 255)

    /// Takes the whole figure down a stop.
    ///
    /// APPLIED TO THE COLOURS, NOT AS AN OVERLAY. A dark layer over the view would darken the
    /// transparent area too and show up as a rectangle over the gradient, and `.colorMultiply`
    /// would force the SceneKit view to rasterise. Scaling the tints costs neither.
    ///
    /// `shade` is NOT the lever here, which is worth saying because it looks like it. Under
    /// `.all` every region sits at full strength, so the tint replaces the shaded base entirely —
    /// `shade` now only reaches the hands, which are the one thing left at strength 0.
    /// 1.0 — OFF. This was 0.82, a flat multiplier over the whole figure, added when the anatomy
    /// palette read too hot against the gradient behind it. The gradient, the glow and the fade
    /// have all been retuned since, so the dimming is now correcting a problem that was fixed
    /// elsewhere — and it was costing the one screen whose entire job is the figure about a fifth
    /// of its contrast.
    ///
    /// Kept as a constant rather than deleted: it is the single lever if the figure ever reads hot
    /// again, and the multiply is applied in one place.
    private static let figureBrightness: CGFloat = 1.0

    /// Colour for the gaps between muscles and the groin — the figure's connective tissue.
    ///
    /// STAYS IN AMBER. This was tried as a near-neutral grey and that was the wrong fix: with no
    /// colour at all these areas stop belonging to the body and start reading as holes in it,
    /// which draws MORE attention than the thing it was meant to calm. Amber is the right family;
    /// it was only ever the shade that was wrong.
    ///
    /// SOFTER, NOT DIFFERENT. The app gold is saturation 0.69 at full value, which is louder than
    /// any muscle on the figure — so the quietest area was being painted in the loudest colour.
    /// 0.48 and 0.88 keeps the hue and takes out the shout without dulling it.
    ///
    /// ALPHA 0.72 IS A BLEND, NOT TRANSPARENCY — the package reads it as how strongly the fill
    /// overrides the baked shading. At 1 these areas go flat and read as a decal laid on the
    /// figure; below it the form shows through, so they sit behind the coloured muscle rather
    /// than beside it.
    ///
    /// THE ALPHA IS A BRIGHTNESS CONTROL TOO, which is not obvious. The fill blends toward the
    /// baked greyscale, and that base is dark — so lowering it darkens the result as surely as
    /// lowering `brightness` does. Raising both together is what actually lifts these areas.
    ///
    /// Not passed through `dimmed` — it is already the quietest thing on the figure.
    private static let unmappedFill = UIColor(hue: 43 / 360, saturation: 0.48,
                                              brightness: 0.88, alpha: 0.72)

    /// Palette corrections applied over the asset's own colours.
    ///
    /// `innerQuads` SHIPPED 1.8 DEGREES OF HUE FROM `centralQuads` — measurably the same colour,
    /// so the two largest muscles on the front of the thigh read as one undifferentiated mass and
    /// the most visible part of the figure carried no detail.
    ///
    /// 110 degrees is the correction, and it is chosen rather than picked: sweeping every hue
    /// against everything that shares the leg, the green band is the only wide gap left in the
    /// palette — 39 degrees clear of `tibialis` and 45 of `innerCalf`, its nearest neighbours.
    /// Saturation and value are held at the palette's own pastel character so it reads as part of
    /// the set rather than as an annotation.
    ///
    /// LOCAL TO THIS SCREEN. The Body tab's anatomy view reads the same groups.json and has the
    /// identical collision; it is left alone because correcting it there changes a view people
    /// use to interpret their training, which is a bigger decision than a welcome screen.
    private static let paletteFixes: [String: UIColor] = [
        "innerQuads": UIColor(hue: 110 / 360, saturation: 0.44, brightness: 0.93, alpha: 1)
    ]

    private static func dimmed(_ color: UIColor) -> UIColor {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        else { return color }
        return UIColor(hue: hue, saturation: saturation,
                       brightness: brightness * figureBrightness, alpha: alpha)
    }

    var body: some View {
        GeometryReader { geo in
            if captureMode {
                // Its own path, not a variation on the layout below — see `captureMode`. Nothing
                // here is scaled against the 402 x 874 canvas, because nothing here is trying to
                // reproduce the screen.
                ZStack {
                    Color.black
                    figureFillingScreen(geo.size)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            } else {
                // Uniform: the composition is a fixed piece of artwork, so it is never stretched
                // on one axis. On a 402 x 874 phone this is exactly 1 and every number below is
                // literal.
                let scale = min(geo.size.width / Self.canvasW, geo.size.height / Self.canvasH)

                ZStack {
                    background
                    canvas(scale: scale)
                        .frame(width: Self.canvasW * scale, height: Self.canvasH * scale)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .ignoresSafeArea()
    }

    /// The figure at the largest size the frame allows.
    ///
    /// THE PACKAGE DOES THE FITTING, which is why this hands it the whole screen and nothing else.
    /// `refit` shows whichever of width or height binds first — at 402 x 874 that is the width, so
    /// the arms span the frame and the body lands around 780pt tall. Cropping or offsetting here
    /// would only take that back.
    private func figureFillingScreen(_ size: CGSize) -> some View {
        BullMuscleMapView(
            highlight: .all,
            softness: 0.10,
            // Head-on and still: reference art wants the settled pose.
            angle: 0,
            lockTilt: true,
            background: .clear,
            tint: UIColor(Self.gold),
            regionTints: Self.anatomyTints,
            autoRotate: false,
            unmappedFill: Self.unmappedFill,
            onFirstDraw: { figureOpacity = 1 }
        )
        .frame(width: size.width, height: size.height)
        .opacity(figureOpacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Background

    /// Unchanged from the old screen, so the splash hands over to an identical ground.
    private var background: some View {
        LinearGradient(colors: [Color(white: 0x1B / 255), .black],
                       startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }

    // MARK: Composition

    private func canvas(scale: CGFloat) -> some View {
        /// Spec points -> screen points.
        func p(_ value: CGFloat) -> CGFloat { value * scale }

        return ZStack(alignment: .top) {
            // --- glow, behind everything ------------------------------------------------------
            //
            // A pool of light for the figure to stand in rather than on. Drawn as a circle sized to
            // the spec's radius so the stops read as the spec states them: 20% at the centre, 6%
            // just past halfway, nothing at the edge.
            if !captureMode {
                RadialGradient(
                    stops: [
                        .init(color: Self.gold.opacity(0.20), location: 0.00),
                        .init(color: Self.gold.opacity(0.06), location: 0.55),
                        .init(color: Self.gold.opacity(0.00), location: 1.00)
                    ],
                    center: .center,
                    startRadius: 0,
                    endRadius: p(260)
                )
                .frame(width: p(520), height: p(520))
                .offset(y: p(290 - 260))
                .allowsHitTesting(false)
            }

            // --- the bull ---------------------------------------------------------------------
            figure(scale: scale)

            // EVERYTHING BELOW IS CHROME, and capture mode wants none of it — the
            // reference art is the figure on the gradient and nothing else.
            if !captureMode {
                // --- brand line -------------------------------------------------------------------
                HStack(spacing: p(8)) {
                    Image("LiftTheBullIcon")
                        .resizable()
                        .scaledToFit()
                        .frame(width: p(30), height: p(22))
                        .foregroundStyle(Self.gold)

                    Text("LIFT THE BULL")
                        .font(.bebasNeue(size: 24 * scale))
                        .tracking(p(1.2))
                        .foregroundStyle(.white)
                }
                .frame(height: p(24))
                .offset(y: p(62))

                // --- headline ---------------------------------------------------------------------
                //
                // Two fixed-height lines rather than a single `Text` with line spacing: the spec gives
                // a 56pt line height under a 60pt face, which is tighter than the font's own leading,
                // and `lineSpacing` cannot go negative.
                VStack(spacing: 0) {
                    Text("SHOW UP.")
                        .foregroundStyle(.white)
                        .frame(height: p(56))
                    Text("NO GUESSWORK.")
                        .foregroundStyle(Self.gold)
                        .frame(height: p(56))
                }
                .font(.bebasNeue(size: 60 * scale))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .offset(y: p(574))

                // --- subline ----------------------------------------------------------------------
                //
                // The paywall's subheader line, same words and same job: what the product does, in one
                // breath, directly under the claim.
                Text("EVERY MUSCLE MAPPED · EVERY SESSION BUILT")
                    .font(.system(size: 11.5 * scale, weight: .semibold))
                    .tracking(p(1.3))
                    .foregroundStyle(Self.subline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .offset(y: p(694))

                // --- button -----------------------------------------------------------------------
                //
                // Today's button, unchanged, at the height it already sits. Nothing goes below it.
                Button(action: onContinue) {
                    Text("Get Started")
                        .font(.interSemiBold(size: 14 * scale))
                        .frame(width: p(338), height: p(40))
                        .background(Self.gold)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: p(10)))
                }
                .offset(y: p(742))
            }
        }
        .frame(width: Self.canvasW * scale, height: Self.canvasH * scale, alignment: .top)
    }

    // MARK: Figure

    private func figure(scale: CGFloat) -> some View {
        BullMuscleMapView(
            // EVERY REGION AT FULL STRENGTH. This is a diagram, not a reading — nothing here is
            // claiming the user has trained anything, so there is no reason to vary brightness.
            highlight: .all,
            // 0.10, matching the Body tab's anatomy view. Higher values blend neighbouring hues
            // into each other and the muscle boundaries stop being legible.
            softness: 0.10,
            // STARTS A QUARTER TURN LEFT AND ROTATES INTO FRONT-ON.
            //
            // A figure already square to the viewer when the screen appears has nowhere to
            // arrive; it just happens to be turning. Starting off-axis means the first thing it
            // does is settle — and on the first screen of a cold install, that is the whole job.
            //
            // THE SIGN AND THE DIRECTION HAVE TO AGREE, and this screen's direction is the
            // opposite of the paywall's. +45 faces the figure to the viewer's RIGHT; the spin
            // here is the package default, `+2 * .pi`, which walks yaw UP. So a negative start
            // is the one that unwinds toward zero. Flip the sign without flipping
            // `spinReversed` and it starts facing left and immediately turns further away,
            // taking seven eighths of a revolution to come round.
            //
            // 90 IS A DELIBERATE CHOICE, and it is the slow one. The spin is a full turn in 22s,
            // so a quarter lands front-on at about 5.5s; an eighth would arrive at 2.75s. The
            // trade is that the figure spends its first seconds nearer profile, and a body seen
            // edge-on reads as narrow rather than as turning — paid here for the longer, more
            // obvious arrival.
            //
            // CONSTANT, NOT STATE. The package cancels the spin when `angle` CHANGES, reading a
            // change as the user grabbing the figure. The first apply is exempt — it checks
            // `lastAngle == nil` — and the angle branch runs before the auto-rotate block, so a
            // literal here is placement and nothing more. Driving it from `@State` would stop
            // the spin the first time it moved.
            // Head-on and still in capture mode. The live screen starts a quarter turn out and
            // unwinds; reference art wants the pose it settles into, not one on the way there.
            angle: captureMode ? 0 : -90,
            lockTilt: true,
            // Transparent, so the gradient and the glow show through.
            background: .clear,
            tint: UIColor(Self.gold),
            regionTints: Self.anatomyTints,
            // Turns slowly in place, as the paywall hero does.
            autoRotate: !captureMode,
            // The gaps between muscles and the groin — NOT the head, horns or hands, which the
            // package deliberately leaves at the default grey.
            unmappedFill: Self.unmappedFill,
            // NO FADE WHEN IT IS FAST, WHICH IS THE POINT.
            //
            // With `BullAsset.prewarm()` running behind the splash the mesh is already decoded by
            // the time this screen appears, so the figure is there on the first or second frame.
            // Animating that would INVENT a delay — a quarter-second of the bull fading up that
            // the user would otherwise never have waited through.
            //
            // The fade exists only for the case prewarming cannot cover: a device slow enough, or
            // a launch odd enough, that the decode is still running. Then a figure appearing from
            // nothing reads as a glitch, and easing it in reads as loading. Hence the threshold
            // rather than a flag — it animates when there was something to cover, and not when
            // there was not.
            onFirstDraw: {
                let elapsed = Date().timeIntervalSince(figureAppearedAt ?? Date())
                if elapsed > Self.fadeThreshold {
                    withAnimation(.easeOut(duration: 0.35)) { figureOpacity = 1 }
                } else {
                    figureOpacity = 1
                }
            }
        )
        .frame(width: Self.canvasW * scale, height: Self.figureFrameH * scale)
        // The legs do not end, they stop being drawn. Locations are the two spec heights expressed
        // in the figure frame's own coordinates, which is why they are computed rather than typed.
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: Self.fadeLocation(Self.fadeBeginsAt)),
                        .init(color: .clear, location: Self.fadeLocation(Self.fadeEndsAt))
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .offset(y: Self.figureFrameTop * scale)
            .opacity(figureOpacity)
            .onAppear { figureAppearedAt = Date() }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// How late the figure has to be before its arrival is worth easing.
    ///
    /// 150ms is about nine frames — comfortably longer than a prewarmed decode, which has nothing
    /// left to do but hand over geometry, and short enough that anything a viewer would register
    /// as a pause lands on the other side of it.
    private static let fadeThreshold: TimeInterval = 0.15

    /// A distance from the top of the canvas, as a fraction of the asset's own height — the space
    /// the mask gradient is resolved in.
    private static func fadeLocation(_ fromCanvasTop: CGFloat) -> CGFloat {
        ((fromCanvasTop - figureFrameTop) / figureFrameH).clamped(to: 0...1)
    }

    /// The Body tab's anatomy palette, brightened the same way `MuscleMapPanel` brightens it.
    ///
    /// THE LIFT IS NOT OPTIONAL. The asset's own colours are mid-tone — fine on a white page, muddy
    /// against a near-black viewport, which Lambert shading then multiplies down again. Raised in
    /// HSB rather than by scaling RGB, so a colour gets brighter instead of washing toward white
    /// and losing the hue that separates it from the muscle beside it.
    private static let anatomyTints: [String: UIColor] = {
        var result: [String: UIColor] = [:]
        for (id, assetColor) in BullAsset.colors {
            // A correction is already at its final hue, saturation and value — it skips the
            // brightening below, which exists to rescue the asset's mid-tones, and takes only the
            // shared dimming so `figureBrightness` still governs the whole figure.
            if let fixed = WelcomeViewV2.paletteFixes[id] {
                result[id] = WelcomeViewV2.dimmed(fixed)
                continue
            }
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            guard assetColor.getHue(&hue, saturation: &saturation,
                                    brightness: &brightness, alpha: &alpha)
            else { result[id] = assetColor; continue }
            result[id] = WelcomeViewV2.dimmed(UIColor(hue: hue,
                                                      saturation: min(1, saturation * 1.12),
                                                      brightness: min(1, brightness * 1.35),
                                                      alpha: alpha))
        }
        return result
    }()
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
