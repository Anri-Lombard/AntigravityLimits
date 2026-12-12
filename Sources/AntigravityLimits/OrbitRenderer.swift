import MetalKit
import SwiftUI

struct OrbitFrame {
    var level: Double
    var violet: Bool
    var light: Bool
    var yaw: Double = 0
    var pitch: Double = 0
    var time: Double = 0
}

@MainActor
final class OrbitRenderer {
    static let shared = OrbitRenderer()
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    private var thumbnails = [Int: CGImage]()
    func thumbnail(level: Double, violet: Bool, light: Bool) -> CGImage? {
        let key = Int((level * 100).rounded()) + (violet ? 101 : 0) + (light ? 202 : 0)
        if let cached = thumbnails[key] { return cached }
        let frame = OrbitFrame(level: level, violet: violet, light: light, time: 0.42)
        let rendered = image(frame, width: 152, height: 116)
        if thumbnails.count >= 16 { thumbnails.removeAll() }
        thumbnails[key] = rendered
        return rendered
    }

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: OrbitShader.source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            descriptor.vertexFunction = library.makeFunction(name: "vertexMain")
            descriptor.fragmentFunction = library.makeFunction(name: "fragmentMain")
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Orbit rendering unavailable: %@", error.localizedDescription)
            return nil
        }
    }

    @discardableResult
    func render(_ frame: OrbitFrame, to texture: MTLTexture, drawable: CAMetalDrawable? = nil) -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var uniforms = SIMD8<Float>(Float(texture.width), Float(texture.height), Float(frame.time),
                                    Float(frame.level), Float(frame.yaw), Float(frame.pitch),
                                    frame.violet ? 1 : 0, frame.light ? 1 : 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout.size(ofValue: uniforms), index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if let drawable { command.present(drawable) }
        command.commit()
        return command
    }

    func image(_ frame: OrbitFrame, width: Int = 720, height: Int = 530) -> CGImage? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                                   height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor),
              let command = render(frame, to: texture) else { return nil }
        command.waitUntilCompleted()
        guard command.status == .completed else { return nil }
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { raw in
            texture.getBytes(raw.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

struct OrbitSurface: NSViewRepresentable {
    var frame: OrbitFrame
    var moving: Bool

    func makeNSView(context: Context) -> LiveOrbit {
        LiveOrbit(frame: .zero, device: OrbitRenderer.shared?.device)
    }
    func updateNSView(_ view: LiveOrbit, context: Context) {
        view.configure(frame, moving: moving)
    }
    static func dismantleNSView(_ view: LiveOrbit, coordinator: ()) { view.isPaused = true }
}

final class LiveOrbit: MTKView {
    private var lastRender: CFTimeInterval?
    private var goal = OrbitFrame(level: 0, violet: false, light: false)
    private var phase = 0.0
    private var current: OrbitFrame?
    private var animating = false

    override init(frame frameRect: NSRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        colorPixelFormat = .bgra8Unorm
        preferredFramesPerSecond = 30
        isPaused = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    }
    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    func configure(_ frame: OrbitFrame, moving: Bool) {
        goal = frame
        animating = moving
        if current == nil || !moving { current = frame }
        updatePlayback()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(updatePlayback),
                                                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        updatePlayback()
    }
    @objc private func updatePlayback() {
        let visible = window?.occlusionState.contains(.visible) == true
        isPaused = !visible || !animating
        enableSetNeedsDisplay = isPaused
        if isPaused { lastRender = nil }
        if visible && !animating { needsDisplay = true }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let drawable = currentDrawable, var state = current else { return }
        let clock = CACurrentMediaTime()
        let dt = min(0.075, max(0, clock - (lastRender ?? clock)))
        lastRender = clock
        if animating { phase += dt }
        let response = 1 - exp(-14 * dt)
        state.level += (goal.level - state.level) * response
        state.yaw += (goal.yaw - state.yaw) * response
        state.pitch += (goal.pitch - state.pitch) * response
        state.violet = goal.violet
        state.light = goal.light
        state.time = phase
        current = state
        OrbitRenderer.shared?.render(state, to: drawable.texture, drawable: drawable)
    }
}
