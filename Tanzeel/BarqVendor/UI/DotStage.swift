import Metal
import QuartzCore
import SwiftUI
import UIKit

/// Where the picture sits on the transfer screen. The layout writes it and the drawing reads it for every
/// frame. (Asking SwiftUI for the frame goes wrong while the screen slides in.)
final class PictureSpot {
    var rect = CGRect.zero
}

/// Tells the screen around the dots how far they are.
@MainActor
final class StageModel: ObservableObject {
    @Published fileprivate(set) var percent = 0
    /// The last dot is home: time for the colours, or for the check mark on the sender.
    @Published fileprivate(set) var revealed = false
}

/// The dots that carry a picture from phone to phone. The graphics chip does all the work, so the
/// processor stays free for the transfer itself.
struct DotStage: UIViewRepresentable {
    struct Scene: Equatable {
        var poster: Poster?
        /// Height of the status bar: the stage starts above the layout that places the picture.
        var top: CGFloat
        var dark: Bool
        var sending: Bool
        /// The other person has said yes, so dots may leave.
        var running: Bool
        /// Skip what has already happened: this screen appeared in the middle of a transfer.
        var late: Bool
        var done: Bool
        /// The link dropped. Dots hang in the air until it is back.
        var held: Bool
        /// Reduce Motion: dots fade where they are and nothing flies.
        var calm: Bool
    }

    let scene: Scene
    let spot: PictureSpot
    let model: StageModel
    let progress: @MainActor () -> Double

    func makeUIView(context: Context) -> DotStageView { DotStageView(spot: spot, model: model, progress: progress) }
    func updateUIView(_ view: DotStageView, context: Context) { view.show(scene) }
    static func dismantleUIView(_ view: DotStageView, coordinator: ()) { view.stop() }
}

/// The part that is the same for every transfer. Prepared once, in the background, when the app starts.
/// Nothing ever waits for it: a transfer that starts earlier shows the plain ring.
final class DotPipeline {
    @MainActor private(set) static var shared: DotPipeline?
    @MainActor static var isReady: Bool {
        #if DEBUG
        if isOff { return false }
        #endif
        return shared != nil
    }
    #if DEBUG
    /// To measure what the dots cost.
    @MainActor static var isOff = false
    #endif

    static func prepare() {
        DispatchQueue.global(qos: .userInitiated).async {
            let made = DotPipeline()
            DispatchQueue.main.async { MainActor.assumeIsolated { shared = made } }
        }
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let state: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: Self.source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "dotVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "dotFragment")
            let target = descriptor.colorAttachments[0]!
            target.pixelFormat = .bgra8Unorm
            target.isBlendingEnabled = true
            target.sourceRGBBlendFactor = .one
            target.sourceAlphaBlendFactor = .one
            target.destinationRGBBlendFactor = .oneMinusSourceAlpha
            target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            state = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            #if DEBUG
            print("Barq dots: \(error)")
            #endif
            return nil
        }
        self.device = device
        self.queue = queue
    }

    /// Kept as text and built on the phone (once; iOS remembers the result).
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Dot { float4 place; float4 order; float4 color; };
    struct Frame {
        float4 picture;     // x, y, width, height in points
        float4 ink;
        float4 a;           // view width, view height, clock, real time
        float4 b;           // reveal start (or -1), dark, sending, strength of the empty places
        float4 c;           // calm, held, fade, pixels per point
        float4 d;           // waiting, flight time, spare, spare
    };
    struct Spot { float4 position [[position]]; float2 at; float radius [[flat]]; float4 color [[flat]]; };

    static float ease(float t) { t = saturate(t); return t * t * (3.0 - 2.0 * t); }

    // The path between the picture and the top edge has the shape of a lightning bolt.
    static float bolt(float y, float top) {
        float v = saturate(y / top);
        if (v < 0.44) return mix(0.0, -20.0, v / 0.44);
        if (v < 0.50) return mix(-20.0, 24.0, (v - 0.44) / 0.06);
        return mix(24.0, -32.0, (v - 0.50) / 0.50);
    }

    vertex Spot dotVertex(uint corner [[vertex_id]], uint index [[instance_id]],
                          constant Dot *dots [[buffer(0)]], constant float *launch [[buffer(1)]],
                          constant Frame &f [[buffer(2)]], constant float &ghost [[buffer(3)]]) {
        Dot dot = dots[index];
        float clock = f.a.z, real = f.a.w, top = f.picture.y, cell = f.picture.z / 36.0, zoom = f.a.x / 390.0;
        bool sending = f.b.z > 0.5;
        float2 home = f.picture.xy + dot.place.xy * f.picture.zw;
        float size = max(0.7 * zoom, sqrt(f.b.y > 0.5 ? dot.place.z : 1.0 - dot.place.z) * cell * 0.62);
        float speck = (1.5 + dot.order.y * 2.6) * zoom;
        float k = (clock - launch[index]) / f.d.y;
        bool away = sending ? k > 0.0 : k < 1.0;

        float2 at = home;
        float radius = 0.0, alpha = 1.0;
        float4 color = f.ink;

        if (ghost > 0.5) {
            radius = away ? 0.9 * zoom : 0.0;
            alpha = 0.22 * f.b.w;
        } else if (f.c.x > 0.5) {
            // Calm: dots shrink or grow in place.
            radius = size * (sending ? 1.0 - ease(k) : ease(k));
        } else if (k <= 0.0) {
            radius = sending ? size * (1.0 + 0.17 * f.d.x * sin(6.2832 * (real * 0.55 + dot.place.y * 1.1))) : 0.0;
        } else if (k >= 1.0) {
            radius = sending ? 0.0 : size;
        } else {
            float above = -14.0;
            float y = sending ? mix(home.y, above, k * k) : mix(above, home.y, 1.0 - pow(1.0 - k, 3.0));
            float path = f.a.x / 2.0 + bolt(y, top) * zoom + (dot.order.x - 0.5) * mix(20.0, 54.0, saturate(y / top)) * zoom;
            float x = sending ? mix(home.x, path, ease(k * 1.7)) : mix(path, home.x, ease((k - 0.25) / 0.75));
            at = float2(x, y) + f.c.y * float2(sin(real * 2.1 + dot.order.y * 40.0) * 5.0, cos(real * 1.7 + dot.order.y * 31.0) * 4.0);
            radius = sending ? mix(size, speck, ease(k)) : mix(speck, size, ease(k));
            alpha = 1.0 - 0.45 * f.c.y;
        }

        // Arrived: colour spreads from the middle and the dots grow until they touch.
        if (!sending && f.b.x >= 0.0 && ghost < 0.5) {
            float spread = ease((clock - f.b.x) / 0.95 * 2.0 - dot.place.w * 1.35);
            radius = mix(radius, cell * 0.8, spread);
            color = mix(color, dot.color, saturate(spread * 4.0));
        }
        alpha *= 1.0 - f.c.z;

        float reach = radius > 0.0 ? radius + 1.0 : 0.0;
        float2 side = float2(corner & 1, corner >> 1) * 2.0 - 1.0;
        float2 spot = at + side * reach;
        Spot out;
        out.position = float4(spot.x / f.a.x * 2.0 - 1.0, 1.0 - spot.y / f.a.y * 2.0, 0.0, 1.0);
        out.at = side * reach * f.c.w;
        out.radius = radius * f.c.w;
        out.color = float4(color.rgb, 1.0) * alpha;
        return out;
    }

    fragment float4 dotFragment(Spot in [[stage_in]]) {
        return in.color * saturate(in.radius - length(in.at) + 0.5);
    }
    """
}

final class DotStageView: UIView {
    private struct Frame {
        var picture = SIMD4<Float>()
        var ink = SIMD4<Float>()
        var a = SIMD4<Float>()
        var b = SIMD4<Float>()
        var c = SIMD4<Float>()
        var d = SIMD4<Float>()
    }

    /// Between the strike and the first dot.
    private static let headStart = 0.3
    private static let flight = 0.475
    /// Even the smallest file takes this long to cross on screen. The file itself never waits for it.
    private static let quickest = 0.7

    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metal: CAMetalLayer { layer as! CAMetalLayer }

    private let spot: PictureSpot
    private let model: StageModel
    private let progress: @MainActor () -> Double
    private var scene: DotStage.Scene?
    private var poster: Poster?
    private var dots: MTLBuffer?
    private var launches: MTLBuffer?
    private var link: CADisplayLink?
    private var lastStep: CFTimeInterval = 0

    private var clock = 0.0             // stands still while the link is down
    private var real = 0.0
    private var runningSince: Double?
    private var shown = 0.0             // the part of the batch that has left (or arrived) on screen
    private var launched = 0
    private var lastLaunch = 0.0
    private var finishedAt: Double?
    private var held = 0.0
    private var missedSome = false
    private var usualGap = 1 / 60.0
    private var busy = false
    private var frozen = false
    private var picture: SIMD4<Double>?

    init(spot: PictureSpot, model: StageModel, progress: @escaping @MainActor () -> Double) {
        self.spot = spot
        self.model = model
        self.progress = progress
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        metal.device = DotPipeline.shared?.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.framebufferOnly = true
        metal.isOpaque = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.nativeScale ?? traitCollection.displayScale
        metal.contentsScale = scale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if size.width >= 1, size.height >= 1, metal.drawableSize != size { metal.drawableSize = size }
        wake()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() } else { setNeedsLayout(); wake() }
    }

    func show(_ next: DotStage.Scene) {
        guard next != scene else { return }
        scene = next
        if let new = next.poster, new != poster { load(new) }
        if next.running, runningSince == nil {
            runningSince = clock
            missedSome = next.late
        }
        wake()
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    private func wake() {
        guard link == nil, window != nil, scene != nil, DotPipeline.shared != nil else { return }
        lastStep = 0
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func load(_ new: Poster) {
        guard let device = DotPipeline.shared?.device else { return }
        poster = new
        dots = new.dots.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        let never = [Float](repeating: 1e9, count: new.dots.count)
        launches = never.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        // The picture came after the first dots should have left: those are gone already.
        launched = 0
        release(upTo: shown, at: { _ in self.clock - 10 })
    }

    /// Lets the next dots go.
    private func release(upTo fraction: Double, at time: (Int) -> Double) {
        guard let poster, let launches, let scene else { return }
        let order = scene.sending ? poster.leaving : poster.landing
        let count = min(order.count, Int((fraction * Double(order.count)).rounded(.down)))
        guard count > launched else { return }
        let buffer = launches.contents().bindMemory(to: Float.self, capacity: order.count)
        for index in launched..<count { buffer[order[index]] = Float(time(index)) }
        launched = count
        lastLaunch = clock
    }

    /// Shows how things stand without playing what was missed.
    private func catchUp() {
        missedSome = false
        shown = min(1, max(0, progress()))
        runningSince = clock - Self.headStart
        release(upTo: shown, at: { _ in self.clock - 10 })
        lastLaunch = clock - 10
        model.percent = Int(shown * 100)
    }

    // MARK: Every frame

    @objc private func step(_ link: CADisplayLink) {
        #if DEBUG
        if let stop = Demo.clock {
            freeze(at: stop)
            return
        }
        #endif
        let now = link.timestamp
        let gap = lastStep == 0 ? 0 : now - lastStep
        lastStep = now
        if gap > 0.1 { MotionLog.add(String(format: "%.2f s without a picture at %d%%", gap, model.percent)) }
        // The app was away. Files kept moving, the screen did not.
        if missedSome || (gap > 0.7 && scene?.running == true) { catchUp() }
        advance(min(gap, 0.05), toward: progress())
        draw()

        // Smooth while things move, thrifty when they don't, and gentle with a hot or busy phone: files come first.
        if gap > 0.001, gap < 0.2, scene?.running == true {
            usualGap += (gap - usualGap) * 0.05
            if usualGap > 0.024 { busy = true }
        }
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let wanted: Float = hot || busy || scene?.running != true ? 30 : 60
        if link.preferredFrameRateRange.preferred != wanted {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: wanted, preferred: wanted)
        }
        if let finishedAt, clock - finishedAt > 1.2 { stop() }
    }

    private func advance(_ dt: Double, toward target: Double) {
        guard let scene else { return }
        let hold = scene.held && !frozen
        real += dt
        held += ((hold ? 1 : 0) - held) * (1 - exp(-8 * dt))
        if !hold { clock += dt }

        let place = spot.rect.offsetBy(dx: 0, dy: scene.top)
        let goal = SIMD4<Double>(place.minX, place.minY, place.width, place.height)
        if place.width > 1 {
            picture = picture.map { $0 + (goal - $0) * (dt == 0 ? 0 : 1 - exp(-12 * dt)) } ?? goal
        }

        guard let runningSince, !hold, clock - runningSince >= (scene.calm ? 0 : Self.headStart) else { return }
        let left = max(0, target - shown)
        // Follows the real number closely, but never faster than the eye can.
        shown = min(target > shown ? target : shown, shown + min(max(left * (1 - exp(-6 * dt)), dt * 0.12), dt / Self.quickest))
        if target >= 1, shown > 0.999 { shown = 1 }
        release(upTo: shown, at: { _ in self.clock - Double.random(in: 0...max(dt, 0.0001)) })
        let percent = Int(shown * 100)
        if percent != model.percent { model.percent = percent }

        if scene.done, finishedAt == nil, shown >= 1, poster == nil || clock - lastLaunch >= Self.flight {
            finishedAt = clock
            model.revealed = true
        }
    }

    private func draw() {
        guard let scene, let picture, let dots, let launches, let count = poster?.dots.count, bounds.width > 1,
              UIApplication.shared.applicationState != .background,
              let pipeline = DotPipeline.shared, let drawable = MotionLog.time("next drawable", { metal.nextDrawable() }),
              let commands = pipeline.queue.makeCommandBuffer() else { return }
        let page: Double = scene.dark ? 0 : 1
        let ink = Float(1 - page)
        let sinceEnd = finishedAt.map { clock - $0 } ?? -1

        var frame = Frame()
        frame.picture = SIMD4<Float>(picture)
        frame.ink = SIMD4(ink, ink, ink, 1)
        frame.a = SIMD4(Float(bounds.width), Float(bounds.height), Float(clock), Float(real.truncatingRemainder(dividingBy: 1000)))
        frame.b = SIMD4(Float(finishedAt ?? -1), scene.dark ? 1 : 0, scene.sending ? 1 : 0, Float(max(0, 1 - max(0, sinceEnd) / 0.35)))
        frame.c = SIMD4(scene.calm ? 1 : 0, Float(held), scene.sending ? 0 : Float(min(1, max(0, (sinceEnd - 0.75) / 0.4))), Float(metal.contentsScale))
        frame.d = SIMD4(scene.running || scene.calm ? 0 : 1, Float(Self.flight), 0, 0)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: page, green: page, blue: page, alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline.state)
        encoder.setVertexBuffer(dots, offset: 0, index: 0)
        encoder.setVertexBuffer(launches, offset: 0, index: 1)
        encoder.setVertexBytes(&frame, length: MemoryLayout<Frame>.stride, index: 2)
        for pass in 0..<2 {
            var ghost: Float = pass == 0 ? 1 : 0
            encoder.setVertexBytes(&ghost, length: MemoryLayout<Float>.stride, index: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    #if DEBUG
    /// Plays a made-up transfer of five seconds up to a moment and stops there, for screenshots.
    private func freeze(at stop: Double) {
        guard scene != nil, poster != nil, bounds.width > 1, spot.rect.width > 1 else { return }
        frozen = true
        missedSome = false
        runningSince = scene?.running == true ? 0 : nil
        picture = nil
        clock = 0; real = 0; shown = 0; launched = 0; lastLaunch = 0; finishedAt = nil
        if let poster { load(poster) }
        let dt = 1.0 / 60
        while real < stop { advance(dt, toward: min(1, max(0, (real - Self.headStart) / 5))) }
        if scene?.held == true { held = 1 }
        draw()
    }
    #endif
}

/// Notes everything that takes long enough to be seen, in debug builds. scripts/screenshots.sh reads it.
@MainActor
enum MotionLog {
    static func add(_ text: String) {
        #if DEBUG
        let url = FileStore.documents.appendingPathComponent("motion.log")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + text + "\n").write(to: url, atomically: true, encoding: .utf8)
        #endif
    }

    static func time<T>(_ name: String, _ work: () -> T) -> T {
        #if DEBUG
        let start = CACurrentMediaTime()
        defer {
            let took = CACurrentMediaTime() - start
            if took > 0.03 { add(String(format: "%@ took %.2f s", name, took)) }
        }
        #endif
        return work()
    }
}
