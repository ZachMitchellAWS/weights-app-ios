import SwiftUI
import SceneKit

public struct BullRegion: Decodable, Identifiable {
    public let id, family, name: String
    public let angle, squat: Int
    /// Hex, e.g. "#eaa25b". The asset ships a distinct hue per region — used by the anatomy
    /// reading, which colours every group at once rather than lighting a subset of them.
    public let color: String
}

private let assetBundle: Bundle = .module
public enum BullHighlight: Equatable {
    case all, region(String), weights([String: Float])
    /// Every vertex at `intensity`, mask or no mask.
    ///
    /// THE ONLY MODE THAT REACHES THE HEAD AND HORNS. The other three resolve a strength per
    /// REGION and look it up through `part0`'s per-vertex mask — but parts 1-3 (the skull and the
    /// two horns, 83,266 vertices) carry no mask at all, and 88,354 of part0's own vertices sit
    /// in region 0. That is 60% of the figure that `.all` cannot touch, and on a tight crop of
    /// the head it is most of what you can see.
    ///
    /// Ported from the v17 vendor drop, which is otherwise a vanilla base — see the file header.
    case wholeFigure(intensity: Float = 1)

    /// Non-nil only for `.wholeFigure`, which is what `Part.geometry` branches on.
    fileprivate var wholeFigureStrength: Float? {
        guard case let .wholeFigure(intensity) = self else { return nil }
        return intensity.isNaN ? 0 : min(1, max(0, intensity))
    }
}
public enum BullAsset {
    public static let regions: [BullRegion] = {
        guard let url = assetBundle.url(forResource: "groups", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let groups = try? JSONDecoder().decode([BullRegion].self, from: data) else { return [] }
        return groups
    }()
    /// `BullRegion.color` parsed, keyed by region id.
    public static var colors: [String: UIColor] {
        Dictionary(uniqueKeysWithValues: regions.compactMap { region in
            var hex = region.color
            if hex.hasPrefix("#") { hex.removeFirst() }
            guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
            return (region.id, UIColor(red: CGFloat((value >> 16) & 0xff) / 255,
                                       green: CGFloat((value >> 8) & 0xff) / 255,
                                       blue: CGFloat(value & 0xff) / 255, alpha: 1))
        })
    }

    public static var squat: [String: Float] {
        Dictionary(uniqueKeysWithValues: regions.map { ($0.id, Float($0.squat) / 3) })
    }

    /// Decodes the mesh ahead of anything asking to draw it.
    ///
    /// WHY IT IS WORTH CALLING. The four part files are 14.6MB and decoding them is the long pole
    /// in the first frame a map ever renders — until now that happened lazily, on the first
    /// `apply`, which means it happened while the user was looking at the view that triggered it.
    /// Called during a splash or any other covered moment, the same work lands before anything is
    /// on screen and the first draw has nothing left to wait for.
    ///
    /// SAFE TO CALL ANY NUMBER OF TIMES, from anywhere. It runs on the same serial queue every
    /// draw uses and returns immediately if the cache is already populated, so a second call
    /// cannot duplicate the work or race the first.
    ///
    /// It allocates roughly 15MB that stays for the life of the process — the same memory the
    /// first map would have allocated anyway, moved earlier. Do not call it in a process that
    /// will never show a figure.
    public static func prewarm() {
        SculptController.prewarmMesh()
    }
}

private struct Part {
    let positions, normals: SCNGeometrySource
    let triangles: SCNGeometryElement
    let gray, regions, edges: [UInt8]
    /// Per-vertex: is this one of the hands? Part 0 only; empty elsewhere.
    ///
    /// WHY A BOX AND NOT A REGION. The hands belong to no muscle group — they are region 0, the
    /// same bucket as the groin and every gap between muscles — so there is no id to ask for. They
    /// are separable only by where they sit, and they do separate cleanly: the 8,636 vertices
    /// inside this box run |x| 0.386..0.503 and y 0.817..1.054, while the nearest region-0
    /// geometry at the same height is the groin at |x| <= 0.134. The bounds below sit in that gap
    /// with room on every side.
    ///
    /// IT IS A COORDINATE HACK AND WILL NOT SURVIVE A NEW SCULPT. If the model is replaced, re-run
    /// the measurement rather than trusting these six numbers.
    let isHand: [Bool]
    /// Triangle indices, retained because `SCNHitTestResult` reports a FACE index and the only way
    /// back to a region is face -> vertex -> `regions[vertex]`. `SCNGeometryElement` does not hand
    /// its data back, so it is kept here rather than re-read from disk on every tap.
    let indices: [UInt32]
    init(_ index: Int) throws {
        guard let url = assetBundle.url(forResource: "part\(index)", withExtension: "bin") else { throw CocoaError(.fileNoSuchFile) }
        let data = try Data(contentsOf: url)
        func word(_ offset: Int) -> Int {
            (0..<4).reduce(0) { $0 | (Int(data[offset+$1]) << (8*$1)) }
        }
        guard data.count >= 8 else { throw CocoaError(.fileReadCorruptFile) }
        let count = word(0), indices = word(4)
        guard count > 0, indices % 3 == 0,
              data.count == 8 + count * (index == 0 ? 36 : 25) + indices*4 else { throw CocoaError(.fileReadCorruptFile) }
        var off = 8
        func take(_ size: Int) -> Data {
            defer { off += size }
            return data.subdata(in: off..<(off+size))
        }
        func vectors(_ semantic: SCNGeometrySource.Semantic) -> SCNGeometrySource {
            SCNGeometrySource(data: take(count*12), semantic: semantic, vectorCount: count,
                              usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                              dataOffset: 0, dataStride: 12)
        }
        let positionData = take(count*12)
        positions = SCNGeometrySource(data: positionData, semantic: .vertex, vectorCount: count,
                                      usesFloatComponents: true, componentsPerVector: 3,
                                      bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        normals = vectors(.normal)
        isHand = index == 0 ? positionData.withUnsafeBytes { raw -> [Bool] in
            let xyz = raw.bindMemory(to: Float.self)
            return (0..<count).map { i in
                let x = abs(xyz[i*3]), y = xyz[i*3 + 1]
                return x > 0.30 && y >= 0.78 && y <= 1.12
            }
        } : []
        gray = Array(take(count))
        let indexData = take(indices*4)
        triangles = SCNGeometryElement(data: indexData, primitiveType: .triangles, primitiveCount: indices/3, bytesPerIndex: 4)
        self.indices = indexData.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        regions = index == 0 ? Array(take(count)) : []
        edges = index == 0 ? Array(take(count*10)) : []
    }

    /// `shade` scales the baked greyscale that unworked muscle renders as. Amber is NOT scaled,
    /// so lowering this darkens the resting figure while a fully-worked muscle still reaches the
    /// same colour — it widens the gap between "worked" and "not" rather than dimming everything.
    /// `tint` is the colour a fully-worked region reaches. Parameterised so the same mesh can
    /// carry two different readings without the viewer confusing them — amber for what has been
    /// trained, a different hue for what a selection of exercises merely covers.
    /// `tints` is parallel to `strengths` — one colour per region, leading entry unused. Passing
    /// the same colour in every slot gives the single-hue readings; passing the asset's own
    /// palette gives the anatomy reading.
    /// sRGB component -> linear light.
    ///
    /// REQUIRED BECAUSE VERTEX COLOURS BYPASS SceneKit's COLOUR MANAGEMENT. SceneKit renders in
    /// linear space by default on iOS, and it converts colours handed to it as `UIColor`
    /// automatically — but raw float data in an `SCNGeometrySource` is taken verbatim and treated
    /// as already-linear. `UIColor.getRed` returns sRGB-ENCODED components, so writing them
    /// straight into the buffer feeds sRGB numbers to a linear pipeline.
    ///
    /// The error is not a uniform brightening; the sRGB curve lifts dark components far more than
    /// bright ones, so it desaturates. The app's amber (255, 200, 80) was rendering at its very
    /// brightest as (255, 229, 152) — blue nearly doubled — a pale sand yellow that could never
    /// match the flat SwiftUI swatch in the legend beside it. The same error applied to the baked
    /// greyscale, which is why the unlit figure also read lighter and flatter than intended.
    ///
    /// With this applied, a region at full strength under lighting of 1.0 renders as EXACTLY the
    /// tint, and everything less well lit is a correctly-shaded version of the same hue rather than
    /// a different colour.
    static func linear(_ component: Float) -> Float {
        component <= 0.04045
            ? component / 12.92
            : pow((component + 0.055) / 1.055, 2.4)
    }

    static func linear(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(linear(rgb.x), linear(rgb.y), linear(rgb.z))
    }

    /// `linear(gray / 255)` for all 256 possible bytes.
    ///
    /// EXACT, NOT AN APPROXIMATION. The baked greyscale is `[UInt8]`, so the conversion has only
    /// 256 distinct inputs — and it was being recomputed per vertex, which is 288,368 calls to
    /// `pow(_, 2.4)` on every rebuild of the figure. A table of every answer is the same number,
    /// read instead of computed.
    static let grayToLinear: [Float] = (0...255).map { linear(Float($0) / 255) }

    func geometry(_ strengths: [Float], softness: Float, shade: Float,
                  tints: [SIMD3<Float>], wholeFigure: Float?) -> SCNGeometry {
        let width = max(0,min(1,softness))*55
        // HOISTED. All three were recomputed on every vertex and none of them vary with `i`.
        let shadeClamped = max(0, min(1, shade))
        let fallbackTint = tints.count > 1 ? tints[1] : Part.linear(SIMD3<Float>(1, 0.69, 0.16))
        let lut = Part.grayToLinear

        // Bound locally so the parallel body reads plain arrays rather than reaching through
        // `self` on every access from several threads at once.
        let gray = self.gray, regions = self.regions, edges = self.edges, isHand = self.isHand
        let count = gray.count
        var colors = [SIMD4<Float>](repeating: SIMD4<Float>(repeating: 0), count: count)

        // SPLIT ACROSS CORES. Every iteration reads `regions[i]`, `edges[i*10...]`, `gray[i]` and
        // `isHand[i]` and writes `colors[i]` — there is no carry between them, which is what makes
        // this safe to divide. Each thread owns a disjoint span of the output buffer.
        //
        // This is the dominant cost of showing a figure: part 0 alone is 205,102 vertices, each
        // running a five-neighbour blend, and it is on the path of the first frame.
        colors.withUnsafeMutableBufferPointer { out in
            let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
            // Floor of 4096 so the small parts — the horns are 5,890 vertices — are not carved
            // into slices whose dispatch costs more than the work.
            let span = max(4096, (count + cores - 1) / cores)
            let chunks = (count + span - 1) / span

            DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                let lo = chunk * span
                let hi = min(count, lo + span)
                guard lo < hi else { return }

                for i in lo..<hi {
                    // FLAT, AND BEFORE THE MASK LOOKUP. `.wholeFigure` deliberately skips the
                    // per-region blend below: there is nothing to blend between when every vertex
                    // gets the same value, and the parts that most need it have no mask.
                    var strength: Float = wholeFigure ?? 0
                    // Linear, like everything else in `tints` — the asset's amber from sRGB.
                    var tint = fallbackTint
                    if wholeFigure == nil, !regions.isEmpty {
                        let id = Int(regions[i])
                        var own: Float = 1, other: Float = 0, sum: Float = 0
                        // Colour is blended by the SAME weights as strength, so a boundary fades
                        // between two hues rather than snapping. At the low softness these
                        // readings use it barely shows, but it is what keeps the anatomy view
                        // from looking like flat decals.
                        var colorSum = SIMD3<Float>(repeating: 0)
                        if width > 0 {
                            for k in 0..<5 {
                                let j = i*10+k*2, distance = Float(edges[j+1])*0.5
                                if distance >= width { break }
                                let t = 1-distance/width, w = 0.5*t*t*(3-2*t)
                                let neighbor = Int(edges[j])
                                if neighbor == id { own = 1-w }
                                else {
                                    other += w
                                    sum += w*strengths[neighbor]
                                    colorSum += w*tints[neighbor]
                                }
                            }
                        }
                        strength = (own*strengths[id]+sum)/(own+other)
                        tint = (own*tints[id]+colorSum)/(own+other)
                        // THE HANDS SIT OUT. They are region 0, so an unmapped fill would paint
                        // them — but a hand rendered as one solid tone reads as a mitten, and
                        // unlike the groin it is a shape the eye expects detail in. Dropping to 0
                        // returns them to the bare greyscale the unlit geometry uses.
                        if id == 0, !isHand.isEmpty, isHand[i] { strength = 0 }
                    }
                    // `shade` is applied in LINEAR space, after conversion — it scales light, not
                    // an encoded value, so halving it halves the light the way the lamps do.
                    let base = SIMD3<Float>(repeating: lut[Int(gray[i])] * shadeClamped)
                    let rgb = base + (tint-base)*strength
                    out[i] = SIMD4<Float>(rgb, 1)
                }
            }
        }
        let source = SCNGeometrySource(data: colors.withUnsafeBytes { Data($0) }, semantic: .color,
            vectorCount: colors.count, usesFloatComponents: true, componentsPerVector: 4,
            bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        let geo = SCNGeometry(sources: [positions,normals,source], elements: [triangles])
        let mat = SCNMaterial()
        mat.diffuse.contents = UIColor.white
        mat.lightingModel = .lambert
        geo.materials = [mat]
        return geo
    }
}

// Serializes expensive color updates. Only the newest pending state is rendered.
//
// SHARED ACROSS EVERY MAP IN THE APP — see `SculptController.cache`.
private final class MeshCache {
    var parts = [Part]()
    /// Last `wholeFigure` strength baked, so a switch into or out of that mode rebuilds parts
    /// 1-3 as well. Without it the head and horns keep whichever colour they were last given.
    var previousWholeFigure: Float?
}

/// An `SCNView` that tells its owner when it has been resized.
///
/// NEEDED BECAUSE THE CAMERA IS ORTHOGRAPHIC. `orthographicScale` fixes the world HEIGHT mapped to
/// the viewport, so the horizontal extent on screen is `2 * scale * aspect`. A tall narrow frame
/// therefore shows LESS of the figure's width the taller it gets — which is how a figure that fit
/// at two grid rows had its hands clipped at five. SceneKit offers no "fit" mode, so the scale has
/// to be recomputed whenever the bounds change, and nothing else reports that.
@MainActor fileprivate final class FittingSCNView: SCNView {
    var onLayout: ((CGSize) -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(bounds.size)
    }
}

@MainActor fileprivate final class SculptController: NSObject, UIGestureRecognizerDelegate {
    /// How many entries `groups.json` must contain for the bundled mask to be addressable.
    ///
    /// THE ONE NUMBER A NEW MODEL DROP CAN INVALIDATE. See the guard in `apply` for why a
    /// mismatch is refused rather than tolerated. Map v3 (sculpt v15) raised it from 34.
    static let expectedRegionCount = 37

    let view = FittingSCNView()
    let figure = SCNNode()
    // STATIC, NOT PER-INSTANCE, and this is the difference between one muscle map and several.
    //
    // Both of these used to be instance properties, which was correct while exactly one
    // `BullMuscleMapView` existed. A second one anywhere — a second tab, a second widget — meant a
    // second decode of `part0.bin` (11.7 MB of raw buffers) and a second copy held for the life of
    // the view, with neither instance able to see that the other had already done the work. Views
    // in a `TabView` or a `LazyVStack` are never torn down once realised, so that cost is paid
    // once and then kept.
    //
    // Sharing the cache REQUIRES sharing the queue. The cache is plain mutable state touched only
    // from this queue, so serialising every instance through one queue is what keeps that true;
    // two queues over one cache would be a data race. The cost is that two visible maps update one
    // after the other rather than at once, which after the first decode is a few milliseconds and
    // strictly cheaper than decoding the mesh twice.
    private static let work = DispatchQueue(label: "LiftTheBull.mesh", qos: .userInitiated)
    private static let cache = MeshCache() // accessed exclusively on `work`

    /// Behind `BullAsset.prewarm()`. `nonisolated` because there is no controller yet and nothing
    /// here touches the main actor — it only fills the shared cache that every controller draws
    /// from, on the one queue allowed to touch it.
    nonisolated static func prewarmMesh() {
        work.async {
            guard cache.parts.isEmpty else { return }
            // Silent on failure, deliberately: a draw will retry and has somewhere to report it.
            // Prewarming is an optimisation and must never be the thing that surfaces an error.
            cache.parts = (try? (0..<4).map(Part.init)) ?? []
        }
    }
    /// Whether THIS controller's four nodes still need geometry.
    ///
    /// SEPARATE FROM "the cache is empty", and conflating the two was a real bug. The mesh is now
    /// shared across every map in the app, so the second controller to run finds the cache already
    /// populated — and the old single `firstLoad` flag therefore told it to rebuild part 0 only,
    /// leaving its other three nodes with no geometry at all. That is a figure with no head and no
    /// horns, on whichever map happened to load second.
    ///
    /// Decoding is a property of the CACHE; assigning geometry to nodes is a property of the
    /// CONTROLLER. One flag could not answer both.
    private var needsAllParts = true
    /// Set the first time geometry reaches the scene — see `onFirstDraw`.
    private var hasDrawn = false
    var onFirstDraw: (() -> Void)?
    private var pending: (BullHighlight,Float)?
    private var busy = false
    private var previous: (BullHighlight,Float)?
    private var lastAngle: Double?
    private var yaw: Float = 0, pitch: Float = 0
    /// When true the figure turns on its vertical axis only, as if standing on a turntable, and
    /// the pan recogniser below declines vertical gestures so an enclosing scroll view gets them.
    var lockTilt = true
    /// Multiplies the unlit greyscale. 1 is the asset's own value.
    var shade: Float = 1
    /// Colour a fully-worked region reaches, IN LINEAR SPACE — see `Part.linear`. The asset's own
    /// amber by default, converted from its sRGB (1, 0.69, 0.16).
    var tint = Part.linear(SIMD3<Float>(1, 0.69, 0.16))
    /// Per-region override, keyed by region id. Empty means "use `tint` everywhere".
    var regionTints: [String: UIColor] = [:]
    /// Colour for everything the region mask does not cover — see `BullMuscleMapView.unmappedFill`.
    var unmappedFill: UIColor?
    /// Fired with the tapped region's id, or nil for a tap that missed the figure.
    var onRegionTap: ((String?) -> Void)?
    /// Every lamp with the intensity it was built at, so `lightScale` is applied against the
    /// original rather than compounding each time it is set.
    private var lamps: [(SCNLight, CGFloat)] = []
    private let camera = SCNCamera()
    private let nodes = (0..<4).map { _ in SCNNode() }

    /// The user's pinch, as a multiplier. HELD SEPARATELY from the fitted scale so a resize does
    /// not silently undo a zoom, and a zoom does not get wiped by the next layout pass. Writing
    /// both into `orthographicScale` directly — which is what the pinch handler used to do — meant
    /// whichever happened last won.
    /// Idle turntable spin. SCENEKIT ACTION, NOT A DRIVEN ANGLE — the alternative was ticking
    /// `restingAngle` from SwiftUI, which would re-enter `apply` on every frame; `apply` ends by
    /// comparing mode, softness, shade and tints and would early-out, but it would still run the
    /// comparison and the light loop 60 times a second for a rotation SceneKit can do by itself
    /// for free. The action animates `eulerAngles` inside the render loop and touches no geometry.
    var autoRotate = false
    /// Turntable direction. Default is the original: counter-clockwise seen from above.
    ///
    /// ADDED AS A PARAMETER RATHER THAN FLIPPED IN PLACE, because three other screens draw this
    /// figure and all of them were built against the original direction. A global flip would have
    /// silently reversed the Body tab and onboarding too.
    var spinReversed = false
    private var isSpinning = false
    /// Set when the user turns the figure by hand. Stops `apply` from resurrecting a spin the user
    /// has already overridden — without it, the next unrelated state change would start it again
    /// mid-drag.
    ///
    /// CLEARED WHEN `autoRotate` IS ASKED FOR AGAIN. It used to latch for the life of the view,
    /// which was right while the spin was a one-shot on first appearance; now that a new subject
    /// restarts it, a latch would mean one drag silenced every subsequent exercise.
    private var spinCancelled = false

    /// Fired when the user turns the figure by hand, so the caller can drop its own auto-rotate
    /// flag. Without it the caller would still believe rotation is wanted and the next unrelated
    /// `apply` would argue with the drag.
    var onUserTurn: (() -> Void)?
    private static let spinActionKey = "idleTurntable"

    private var zoom: Double = 1
    /// Half-height of the world the viewport must show to fit the figure at its current aspect.
    private var fittedScale: Double = 1.15
    private var lastViewSize: CGSize = .zero

    override init() {
        super.init()
        let scene = SCNScene()
        view.scene = scene
        view.backgroundColor = UIColor(white: 0.09, alpha: 1)
        scene.rootNode.addChildNode(figure)
        for node in nodes { figure.addChildNode(node) }
        figure.pivot = SCNMatrix4MakeTranslation(0,1,0)
        view.onLayout = { [weak self] size in self?.refit(size) }
        let eye = SCNNode()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = fittedScale
        camera.zNear = 0.1
        camera.zFar = 12
        eye.camera = camera
        eye.position = SCNVector3(0,0,4)
        scene.rootNode.addChildNode(eye)
        view.pointOfView = eye
        func light(_ type: SCNLight.LightType, _ strength: CGFloat, _ position: SCNVector3) {
            let node = SCNNode(), lamp = SCNLight()
            lamp.type = type
            lamp.intensity = strength
            node.light = lamp
            node.position = position
            if type != .ambient { node.look(at: SCNVector3Zero) }
            scene.rootNode.addChildNode(node)
            lamps.append((lamp, strength))
        }
        light(.ambient, 370, SCNVector3Zero)
        light(.directional, 780, SCNVector3(-2,3,4))
        light(.directional, 220, SCNVector3(2,1,1))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(orbit(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
    }
    @objc private func orbit(_ gesture: UIPanGestureRecognizer) {
        // A drag has to win outright: the action keeps writing `eulerAngles` every frame, so the
        // two would fight and the figure would judder rather than follow the finger.
        if isSpinning {
            spinCancelled = true
            stopSpin(returnToFront: false)
            onUserTurn?()
        }
        let move = gesture.translation(in: view)
        gesture.setTranslation(.zero, in: view)
        yaw += Float(move.x)*0.009
        if lockTilt {
            // Vertical drag contributes nothing. The figure stays upright and only spins.
            figure.eulerAngles = SCNVector3(0,yaw,0)
        } else {
            pitch = max(-1,min(1,pitch+Float(move.y)*0.006))
            figure.eulerAngles = SCNVector3(pitch,yaw,0)
        }
    }
    /// With tilt locked, a vertical drag has nothing to do here — so decline it and let whatever
    /// is behind (a scroll view, typically) take the gesture instead. Judged on `velocity` because
    /// `translation` is still zero when a pan begins.
    ///
    /// Strictly greater, so a perfect diagonal goes to the scroll view: losing a scroll in a feed
    /// is the more annoying failure of the two.
    nonisolated func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
        return MainActor.assumeIsolated {
            guard lockTilt else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }

    /// Maps a tap to the muscle region under it.
    ///
    /// `SCNHitTestResult` reports a FACE index, not a vertex, so the walk is face -> first vertex
    /// of that triangle -> `regions[vertex]` -> `BullAsset.regions[id-1]`. Taking the first vertex
    /// rather than interpolating is deliberate: a triangle spanning two regions is a boundary
    /// triangle, and at that scale either answer is defensible while the extra arithmetic is not.
    ///
    /// Only part 0 carries region data — the other three meshes return nil, which is reported as a
    /// miss and reads as "tap the body, not the air".
    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        guard let handler = onRegionTap else { return }
        let point = gesture.location(in: view)
        let hits = view.hitTest(point, options: [.boundingBoxOnly: false,
                                                 .searchMode: SCNHitTestSearchMode.closest.rawValue])
        guard let hit = hits.first,
              let partIndex = nodes.firstIndex(of: hit.node),
              partIndex == 0,
              let part = cachedPart0,
              hit.faceIndex >= 0 else { handler(nil); return }

        let firstIndex = hit.faceIndex * 3
        guard firstIndex < part.indices.count else { handler(nil); return }
        let vertex = Int(part.indices[firstIndex])
        guard vertex < part.regions.count else { handler(nil); return }

        // `regions` is 1-based with 0 meaning "no region" — matching the leading zero that
        // `start()` prepends to the strengths array.
        let regionIndex = Int(part.regions[vertex])
        guard regionIndex > 0, regionIndex <= BullAsset.regions.count else { handler(nil); return }
        handler(BullAsset.regions[regionIndex - 1].id)
    }

    /// Part 0 only, published from the work queue once decoded, so `tap` does not touch the cache
    /// off its own queue.
    private var cachedPart0: Part?

    /// One revolution every 22 seconds — slow enough to read as a figure turning rather than
    /// something spinning, and slow enough that the muscles stay legible while it moves.
    private func startSpin() {
        guard !isSpinning, !spinCancelled else { return }
        isSpinning = true
        // REQUIRED, AND NOT OPTIONAL POLISH. `SCNView.isPlaying` defaults to false, which pauses
        // the scene's clock — an `SCNAction` added to a paused scene simply never advances, with no
        // error and no warning. `SCNTransaction` animations are Core Animation driven and run
        // regardless, which is why the flip and the return-to-front worked while the idle spin sat
        // perfectly still.
        //
        // It is also the render loop, so it is switched OFF again in `stopSpin` rather than left
        // on: a continuously rendering SceneKit view on the app's busiest tab is exactly the cost
        // this feature was supposed to bound to a few seconds.
        view.isPlaying = true
        let turn = SCNAction.rotateBy(x: 0, y: spinReversed ? -.pi * 2 : .pi * 2, z: 0, duration: 22)
        turn.timingMode = .linear
        figure.runAction(.repeatForever(turn), forKey: Self.spinActionKey)
    }

    /// Stops the spin and, optionally, brings the figure back to front-on.
    ///
    /// `presentation` rather than the model node: mid-animation the model's `eulerAngles` is
    /// already at the action's END state, so reading it would snap the figure forward before the
    /// return animation even began. The presentation node is where it actually appears to be.
    private func stopSpin(returnToFront: Bool) {
        guard isSpinning else { return }
        isSpinning = false

        let shown = figure.presentation.eulerAngles.y
        figure.removeAction(forKey: Self.spinActionKey)
        figure.eulerAngles = SCNVector3(0, shown, 0)
        yaw = shown

        guard returnToFront else {
            view.isPlaying = false
            return
        }

        // Unwind to the nearest front-on, not to a raw 0 — after several revolutions `shown` is
        // some large multiple of 2 pi, and animating to 0 would rewind every turn it has made.
        let turn = Float.pi * 2
        var target: Float = 0
        while target - yaw > .pi { target -= turn }
        while target - yaw < -.pi { target += turn }

        yaw = target
        lastAngle = 0
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.5
        // Held open until the unwind finishes. Cutting the clock at the same instant risks the
        // half-second settle being the thing that gets frozen.
        SCNTransaction.completionBlock = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isSpinning else { return }
                self.view.isPlaying = false
            }
        }
        figure.eulerAngles = SCNVector3(0, yaw, 0)
        SCNTransaction.commit()
    }

    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        if isSpinning {
            spinCancelled = true
            stopSpin(returnToFront: false)
            onUserTurn?()
        }
        zoom = max(0.4, min(1.8, zoom / Double(gesture.scale)))
        gesture.scale = 1
        applyScale()
    }

    /// Recompute the fitted scale for a viewport of `size`, measuring the figure rather than
    /// assuming its proportions.
    ///
    /// FITS WHICHEVER DIMENSION IS LIMITING. To fit the height, the half-height must be at least
    /// half the figure's height; to fit the WIDTH at this aspect, it must be at least half the
    /// figure's width divided by the aspect. Taking the larger is what stops a narrow frame
    /// cropping the arms and a wide one cropping the horns.
    ///
    /// Read off `figure.boundingBox` rather than a tuned constant, so it stays correct if the asset
    /// is ever replaced — and so the one number that used to encode the framing (1.15) cannot drift
    /// out of agreement with the mesh.
    private func refit(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        lastViewSize = size

        let box = figure.boundingBox
        let width = Double(box.max.x - box.min.x)
        let height = Double(box.max.y - box.min.y)
        // Before the mesh decodes the box is empty; the next layout or load applies the real fit.
        guard width > 0, height > 0 else { return }

        let aspect = Double(size.width / size.height)
        // 1.02 leaves the thinnest margin that keeps the silhouette off the frame's edge. It was
        // 1.06, which cost about 4% of the figure in every direction for no reason anyone could
        // see — and in a 133pt-wide column that is visible.
        fittedScale = max(height / 2, (width / 2) / aspect) * 1.02
        applyScale()
    }

    private func applyScale() {
        camera.orthographicScale = fittedScale * zoom
    }
    func apply(_ mode: BullHighlight, _ softness: Float, _ angle: Double,
               _ lockTilt: Bool, _ shade: Float, _ background: UIColor, _ tint: UIColor,
               _ regionTints: [String: UIColor], _ autoRotate: Bool, _ spinReversed: Bool,
               _ lightScale: CGFloat,
               _ onRegionTap: ((String?) -> Void)?,
               _ unmappedFill: UIColor?,
               _ animatesAngle: Bool) {
        self.lockTilt = lockTilt
        self.onRegionTap = onRegionTap
        // Default 1 leaves the scene exactly as built. Applied against each lamp's original
        // intensity rather than its current one, so repeated `updateUIView` passes do not compound.
        for (lamp, original) in lamps { lamp.intensity = original * lightScale }
        view.backgroundColor = background
        // TRANSPARENCY NEEDS BOTH. `backgroundColor` alone is not enough — an `SCNView` draws an
        // opaque surface regardless unless `isOpaque` is cleared, so a clear background rendered
        // black and there was no way to float the figure over anything. Derived from the colour
        // rather than exposed as a parameter, so a caller passing a translucent background gets
        // what it asked for without a second flag to keep in sync.
        var backgroundAlpha: CGFloat = 1
        background.getRed(nil, green: nil, blue: nil, alpha: &backgroundAlpha)
        view.isOpaque = backgroundAlpha >= 1
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        tint.getRed(&r, green: &g, blue: &b, alpha: &a)
        let newTint = Part.linear(SIMD3<Float>(Float(r), Float(g), Float(b)))
        if lastAngle != angle {
            // FIRST CALL IS NOT THE USER TAKING THE WHEEL, and treating it as one is why the idle
            // spin never ran. `lastAngle` starts nil and `angle` starts 0, so this branch fires on
            // the very first `apply` — which, with the auto-rotate block above it, meant the spin
            // was started and then cancelled one line later, latching `spinCancelled` for the life
            // of the view. The initial placement is positioning, not a gesture.
            let first = lastAngle == nil
            if !first, isSpinning { spinCancelled = true; stopSpin(returnToFront: false) }
            // ANIMATED, not snapped. `angle` used to be a one-shot "where does this start"; it is
            // now also how the caller turns the figure (front <-> back from the viewport button),
            // and an instant 180 degree jump reads as a glitch rather than as a rotation.
            //
            // Turns the SHORT way: adding or subtracting a full turn so the delta never exceeds
            // 180 degrees, otherwise going from 350 to 10 spins almost all the way round.
            let target = Float(angle * .pi / 180)
            let turn = Float.pi * 2
            var shortest = target
            while shortest - yaw > .pi { shortest -= turn }
            while shortest - yaw < -.pi { shortest += turn }

            lastAngle = angle
            yaw = shortest; pitch = 0
            // ZERO WHILE A CALLER IS DRIVING THE ANGLE FROM A GESTURE. The 0.45s is right for a
            // button that flips the figure and wrong for a finger: every frame of a drag would
            // start a fresh 0.45s ease toward a target the finger had already left, so the figure
            // trails instead of following. See `animatesAngle` on `BullMuscleMapView`.
            SCNTransaction.begin()
            SCNTransaction.animationDuration = (first || !animatesAngle) ? 0 : 0.45
            figure.eulerAngles = SCNVector3(0,yaw,0)
            SCNTransaction.commit()
        }

        // AUTO-ROTATE AFTER THE ANGLE BRANCH, so the initial placement lands before the spin
        // begins rather than fighting it on the first frame.
        // Set before the spin is started or restarted below, so a direction change takes effect
        // on the next spin rather than the one after it.
        self.spinReversed = spinReversed

        if autoRotate != self.autoRotate {
            self.autoRotate = autoRotate
            if autoRotate {
                // An explicit request outranks a previous override — a new subject gets a new spin.
                spinCancelled = false
                startSpin()
            } else {
                // STOPS WHERE IT IS, not front-on. It returned to front while the spin was a
                // one-shot that ended on selection; now it ends because the user took hold of the
                // figure, and snapping it away from the angle they just chose is the opposite of
                // what they asked for. The flip button sets an angle of its own, so that path
                // animates regardless.
                stopSpin(returnToFront: false)
            }
        } else if autoRotate, !isSpinning, !spinCancelled {
            // Wanted, not running, not overridden — e.g. the first `apply` after a reload.
            startSpin()
        }
        // `shade` and `tint` join the equality test because both change baked vertex colours —
        // without them a colour change would be silently dropped as "nothing to redraw". This is
        // what makes switching between the training and coverage readings actually repaint.
        let tintsChanged = self.regionTints.count != regionTints.count
            || self.regionTints.contains { regionTints[$0.key] != $0.value }
        if let old = previous, old.0 == mode && old.1 == softness,
           self.shade == shade, self.tint == newTint, !tintsChanged,
           self.unmappedFill == unmappedFill { return }
        self.shade = shade
        self.tint = newTint
        self.regionTints = regionTints
        self.unmappedFill = unmappedFill
        previous = (mode,softness); pending = previous
        start()
    }
    private func start() {
        guard !busy, let (mode,softness) = pending else { return }
        pending = nil; busy = true
        // Captured explicitly, as before, so the closure touches the cache through a local rather
        // than reaching back through a `@MainActor` type from the work queue.
        let cache = Self.cache
        // Read on the main actor, before the hop, for the same reason the cache is captured.
        let needsAllParts = self.needsAllParts
        Self.work.async { [self, cache, needsAllParts] in
            do {
                let groups = BullAsset.regions
                // MUST MATCH THE HIGHEST REGION INDEX IN `part0.bin`'s per-vertex mask, because
                // `strengths` below is built as [0] + one entry per region and then indexed BY
                // that mask value. A groups.json with fewer entries than the mask uses would read
                // past the end of the array; more, and regions silently never light.
                //
                // Bump this whenever the sculpt is updated — it is the one number in this file
                // that a new model drop can invalidate. Map v3 (sculpt v15) moved it from 34 to
                // 37: `midLowerTraps` split into `midTraps` and `lowerTraps`, plus `hipFlexors`
                // and `rotatorCuff` were added.
                guard groups.count == Self.expectedRegionCount else { throw CocoaError(.fileReadCorruptFile) }
                // Decode only if nobody has yet. Unrelated to whether THIS controller has drawn.
                if cache.parts.isEmpty { cache.parts = try (0..<4).map(Part.init) }
                // SLOT 0 IS NO LONGER ALWAYS A PLACEHOLDER.
                //
                // Index 0 means "this vertex belongs to no region" — 88,354 of part0's vertices,
                // which is every gap between muscles plus the groin. It has always been pinned to
                // strength 0, so those vertices fell through to the bare greyscale.
                //
                // Giving it a real strength and colour fills them, and the neighbour loop in
                // `Part.geometry` already reads index 0 like any other region, so the boundaries
                // blend instead of snapping. Nothing else has to change for the body.
                let shade = self.shade, tint = self.tint, overrides = self.regionTints
                func rgb(_ color: UIColor) -> SIMD3<Float> {
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                    color.getRed(&r, green: &g, blue: &b, alpha: &a)
                    return Part.linear(SIMD3<Float>(Float(r), Float(g), Float(b)))
                }
                // ALPHA IS THE BLEND STRENGTH, not transparency. At 1 the fill replaces the
                // shaded base outright and those areas go flat; below 1 the baked shading shows
                // through, which is what lets the fill sit back instead of reading as a decal.
                let fill = self.unmappedFill
                var fillStrength: Float = 0
                var fillRGB: SIMD3<Float>?
                if let fill {
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                    fill.getRed(&r, green: &g, blue: &b, alpha: &a)
                    fillStrength = Float(a)
                    fillRGB = Part.linear(SIMD3<Float>(Float(r), Float(g), Float(b)))
                }
                let strengths: [Float] = [fillStrength] + groups.map { group in
                    switch mode {
                    // Unused in this mode — `Part.geometry` never reads the array — but the
                    // switch has to stay exhaustive.
                    case .wholeFigure: return 0
                    case .all: return 1
                    case .region(let id): return id == group.id ? 1 : 0
                    case .weights(let values): return min(1,max(0,values[group.id] ?? 0))
                    }
                }
                // Parallel to `strengths`; the leading entry is the unmapped fill when there is
                // one, and an unused placeholder when there is not.
                let tints: [SIMD3<Float>] = [fillRGB ?? tint] + groups.map { overrides[$0.id].map(rgb) ?? tint }
                // All four parts the first time this controller draws; part 0 alone after that,
                // since parts 1-3 are the static head and horns and never change with strength.
                //
                // EXCEPT IN `.wholeFigure`, WHERE THEY DO. That mode is the only one that gives
                // the head and horns a strength, so entering or leaving it has to rebuild them —
                // hence the comparison against what was last baked rather than a plain first-draw
                // check. Miss this and the horns keep the colour they had before the switch.
                let wholeFigure = mode.wholeFigureStrength

                // HEAD AND HORNS ARE LEFT ALONE. `unmappedFill` was briefly handed to parts 1-3 as
                // well, which does work — they have no mask, so a flat tone is the only thing they
                // can take — but painted gold they read as part of the silhouette rather than as
                // the animal, and the figure lost its head. They keep the default greyscale, which
                // is what `wholeFigure` being nil here means.
                let rebuildAll = needsAllParts || wholeFigure != cache.previousWholeFigure
                let updated = (rebuildAll ? Array(cache.parts.indices) : [0])
                    .map { ($0, cache.parts[$0].geometry(strengths, softness: softness, shade: shade,
                                                         tints: tints, wholeFigure: wholeFigure)) }
                cache.previousWholeFigure = wholeFigure
                let part0 = cache.parts.first
                DispatchQueue.main.async { [self] in
                    for (index,geo) in updated { nodes[index].geometry = geo }
                    cachedPart0 = part0
                    // FIRST DRAW ONLY. Callers use this to tell "arrived instantly" from "arrived
                    // late"; firing it on every subsequent recolour would make that meaningless.
                    if !hasDrawn {
                        hasDrawn = true
                        onFirstDraw?()
                    }
                    // Only now — a throw above must leave this true so the next attempt still
                    // builds every part.
                    self.needsAllParts = false
                    // The bounding box was empty when the view first laid out, so the fit computed
                    // then was a no-op. This is the first moment it can be measured.
                    self.refit(self.lastViewSize)
                    busy = false; start()
                }
            } catch {
                DispatchQueue.main.async { [self] in
                    let label = UILabel(frame: view.bounds)
                    label.autoresizingMask = [.flexibleWidth,.flexibleHeight]
                    label.text = "Couldn’t load the muscle map."; label.textAlignment = .center; label.textColor = .white
                    view.addSubview(label); busy = false
                }
            }
        }
    }
}

public struct BullMuscleMapView: UIViewRepresentable {
    public let highlight: BullHighlight
    public let softness: Float
    public let angle: Double
    /// Turntable rotation only — no tilting, and vertical drags pass through to whatever is
    /// behind. Defaults on: inside a scroll view it is almost always what you want.
    public let lockTilt: Bool
    /// Scales the unlit greyscale. Amber is unaffected, so lower values darken the resting
    /// figure without dulling worked muscle.
    public let shade: Float
    public let background: UIColor
    /// Colour a fully-worked region reaches. The asset's amber by default.
    public let tint: UIColor
    /// Per-region colours, keyed by region id. Empty uses `tint` everywhere.
    public let regionTints: [String: UIColor]
    /// Spins the figure slowly on its vertical axis while true, and stops where it is when false.
    ///
    /// Any hand gesture — a drag or a pinch — stops it and calls `onUserTurn`, so the caller can
    /// set this back to false. Setting it true again starts a fresh spin; it is a request, not a
    /// one-shot.
    public let autoRotate: Bool
    /// Reverses the turntable. Ignored unless `autoRotate` is true.
    public let spinReversed: Bool
    /// Fires once, on the main actor, when geometry first reaches the scene — the moment the
    /// figure stops being empty. Use it to tell an instant first draw from a slow one; see
    /// `BullAsset.prewarm()`, which is what usually makes it instant.
    public let onFirstDraw: (() -> Void)?
    /// Colour for every part of the figure the region mask does not cover, or nil to leave those
    /// areas as bare greyscale — which is the behaviour every caller had before this existed.
    ///
    /// That uncovered area is most of the bull: parts 1-3 (the skull and both horns, 83,266
    /// vertices) carry no mask at all, and another 88,354 of part 0's vertices sit in region 0 —
    /// the gaps between muscles, and the groin. Roughly 60% of the figure.
    ///
    /// ITS ALPHA IS A BLEND STRENGTH, NOT TRANSPARENCY. At alpha 1 the colour replaces the baked
    /// shading entirely and the filled areas go flat; lower values let that shading through, so
    /// the fill recedes instead of reading as a flat decal laid over the figure.
    ///
    /// STYLING, NOT A READING. With a fill set, those areas no longer mean "untrained" — they are
    /// simply painted. Use it where the figure is decorative; leave it nil anywhere the viewer is
    /// meant to interpret what is lit, or the anatomy view starts lying.
    ///
    /// The hands are excluded regardless — see `Part.isHand`.
    public let unmappedFill: UIColor?

    /// Called when a drag or pinch stops the spin. Pair it with setting `autoRotate` false.
    public let onUserTurn: (() -> Void)?

    /// Multiplies every lamp. The only lever on how bright a LIT muscle looks: a region at full
    /// strength renders as exactly `tint` before lighting, and useful tints are already at maximum
    /// HSB brightness, so there is no headroom left in the colour itself.
    ///
    /// TRIED AND REJECTED AT 1.55 (paired with `shade` 0.40 to hold the resting figure): too bright
    /// on device. Left here as a tunable rather than deleted, so the next attempt starts from the
    /// knowledge that this is the lever and that 1.55 is past the top of the useful range.
    public let lightScale: CGFloat
    /// Tapped region id, or nil when the tap missed the figure.
    public let onRegionTap: ((String?) -> Void)?
    /// Whether a change to `angle` eases into place.
    ///
    /// TRUE FOR A BUTTON, FALSE FOR A FINGER. `angle` began as "where does this figure start",
    /// became "and how does the caller turn it", and is now also how a caller drives TWO figures
    /// from one gesture — see `ActiveSetPlanDetailView`. The 0.45s ease that makes a front/back flip
    /// read as a rotation makes a drag read as lag, because each frame restarts the ease toward a
    /// target the finger has already moved past.
    ///
    /// DEFAULTS TRUE, so every existing caller keeps the behaviour it was written against.
    public let animatesAngle: Bool
    public init(highlight: BullHighlight, softness: Float = 0.45, angle: Double = 0,
                lockTilt: Bool = true, shade: Float = 1,
                background: UIColor = UIColor(white: 0.09, alpha: 1),
                tint: UIColor = UIColor(red: 1, green: 0.69, blue: 0.16, alpha: 1),
                regionTints: [String: UIColor] = [:],
                autoRotate: Bool = false,
                spinReversed: Bool = false,
                unmappedFill: UIColor? = nil,
                onFirstDraw: (() -> Void)? = nil,
                onUserTurn: (() -> Void)? = nil,
                lightScale: CGFloat = 1,
                onRegionTap: ((String?) -> Void)? = nil,
                animatesAngle: Bool = true) {
        self.regionTints = regionTints; self.autoRotate = autoRotate
        self.spinReversed = spinReversed
        self.unmappedFill = unmappedFill
        self.onFirstDraw = onFirstDraw
        self.onUserTurn = onUserTurn
        self.lightScale = lightScale
        self.onRegionTap = onRegionTap
        self.animatesAngle = animatesAngle
        self.highlight = highlight; self.softness = softness; self.angle = angle
        self.lockTilt = lockTilt; self.shade = shade; self.background = background
        self.tint = tint
    }
    @MainActor public final class Coordinator { fileprivate let controller = SculptController() }
    public func makeCoordinator() -> Coordinator { Coordinator() }
    public func makeUIView(context: Context) -> SCNView { context.coordinator.controller.view }
    public func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.controller.onUserTurn = onUserTurn
        context.coordinator.controller.onFirstDraw = onFirstDraw
        context.coordinator.controller.apply(highlight,softness,angle,lockTilt,shade,background,tint,regionTints,autoRotate,spinReversed,lightScale,onRegionTap,unmappedFill,animatesAngle)
    }
}
