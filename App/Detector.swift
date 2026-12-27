import CoreImage
import CoreVideo
import MediaPipeTasksVision

/// The same person detector as on the web page (EfficientDet-Lite0), run by the phone's graphics chip
final class Detector {
    private let kit: ObjectDetector
    private var stamp = 0
    let name: String
    init(gpu: Bool) throws {
        guard let path = Bundle.main.path(forResource: "efficientdet_lite0", ofType: "tflite") else { throw NSError(domain: "RiderTracker", code: 1, userInfo: [NSLocalizedDescriptionKey: "The detection model is missing"]) }
        let o = ObjectDetectorOptions(); o.baseOptions.modelAssetPath = path; o.baseOptions.delegate = gpu ? .GPU : .CPU
        o.runningMode = .video; o.scoreThreshold = 0.12; o.maxResults = 25; o.categoryAllowlist = ["person"]
        kit = try ObjectDetector(options: o); name = gpu ? "GPU" : "CPU"
    }
    func find(_ pb: CVPixelBuffer) throws -> [RawBox] {
        stamp = max(stamp + 1, Int(CACurrentMediaTime() * 1000)); let w = Double(CVPixelBufferGetWidth(pb)), h = Double(CVPixelBufferGetHeight(pb))
        return try kit.detect(videoFrame: MPImage(pixelBuffer: pb), timestampInMilliseconds: stamp).detections.map { d in
            let b = d.boundingBox; return RawBox(x: b.minX / w, y: b.minY / h, w: b.width / w, h: b.height / h, score: Double(d.categories.first?.score ?? 0)) }
    }
}

/// Cuts a part out of the camera picture, turns it upright and shrinks it for the detector.
/// quarter: how many quarter turns clockwise the world is rotated in the camera picture
final class CameraEye: Eye {
    private let ci = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull(), .name: "eye"])
    let small: CVPixelBuffer
    private var image = CIImage.empty(), rawW = 1.0, rawH = 1.0
    private(set) var quarter = 0
    var find: ((CVPixelBuffer) throws -> [RawBox])?, onError: ((Error) -> Void)?
    var width: Double { quarter & 1 == 1 ? rawH : rawW }
    var height: Double { quarter & 1 == 1 ? rawW : rawH }
    init() {
        var pb: CVPixelBuffer?; let a = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
        CVPixelBufferCreate(nil, lookSize, lookSize, kCVPixelFormatType_32BGRA, a, &pb); small = pb!
    }
    func set(_ pb: CVPixelBuffer, quarter q: Int) { image = CIImage(cvPixelBuffer: pb); rawW = Double(CVPixelBufferGetWidth(pb)); rawH = Double(CVPixelBufferGetHeight(pb)); quarter = q }
    func clear() { image = CIImage.empty() }
    /// Draws the upright region into `small`
    func draw(x: Double, y: Double, w: Double, h: Double) {
        let W = width, H = height, odd = quarter & 1 == 1, sw = odd ? h : w, sh = odd ? w : h
        let (sx, sy): (Double, Double) = switch quarter { case 0: (x, y); case 1: (H - y - h, x); case 2: (W - x - w, H - y - h); default: (y, W - x - w) }
        let r = CGRect(x: sx, y: rawH - sy - sh, width: sw, height: sh), L = Double(lookSize)
        let t = CGAffineTransform(translationX: -r.midX, y: -r.midY).concatenating(CGAffineTransform(rotationAngle: Double(quarter) * .pi / 2)).concatenating(CGAffineTransform(scaleX: L / w, y: L / h)).concatenating(CGAffineTransform(translationX: L / 2, y: L / 2))
        ci.render(image.cropped(to: r).transformed(by: t, highQualityDownsample: w > 1.5 * L), to: small, bounds: CGRect(x: 0, y: 0, width: L, height: L), colorSpace: nil)
    }
    func look(x: Double, y: Double, w: Double, h: Double) -> [RawBox] {
        draw(x: x, y: y, w: w, h: h); do { return try find?(small) ?? [] } catch { onError?(error); return [] }
    }
    func withPixels(_ f: (UnsafePointer<UInt8>, Int, Int, Int, Int) -> Void) {
        CVPixelBufferLockBaseAddress(small, .readOnly); defer { CVPixelBufferUnlockBaseAddress(small, .readOnly) }
        f(CVPixelBufferGetBaseAddress(small)!.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRow(small), 2, 1, 0)
    }
    /// The whole picture in grey, 96 × 54 or 54 × 96, to measure how far it moved
    func glance() -> Glance {
        draw(x: 0, y: 0, w: width, h: height); let W = 96, H = 54; var o = [Float](repeating: 0, count: W * H)
        withPixels { p, row, _, _, _ in for y in 0..<H { for x in 0..<W { let x0 = x * lookSize / W, x1 = (x + 1) * lookSize / W, y0 = y * lookSize / H, y1 = (y + 1) * lookSize / H; var s = 0, n = 0
            for v in y0..<y1 { for u in x0..<x1 { let q = v * row + 4 * u; s += Int(p[q]) + Int(p[q + 1]) + Int(p[q + 2]); n += 1 } }; o[y * W + x] = Float(s) / Float(max(1, n)) } } }
        return Glance(pixels: o)
    }
}
struct Glance {
    static let W = 96, H = 54
    let pixels: [Float]
    /// How far this picture moved compared with `a`, in small pixels (with fractions), searching around (cx, cy)
    func shift(from a: Glance, near c: (Double, Double), reach R: Int) -> (Double, Double) {
        let W = Self.W, H = Self.H, cx = Int(c.0.rounded()), cy = Int(c.1.rounded()), V = max(4, R / 2)
        func miss(_ dx: Int, _ dy: Int) -> Double {
            var s: Float = 0, n = 0
            for y in stride(from: max(0, dy), to: H + min(0, dy), by: 2) { for x in stride(from: max(0, dx), to: W + min(0, dx), by: 2) { s += abs(pixels[y * W + x] - a.pixels[(y - dy) * W + x - dx]); n += 1 } }
            return n > 200 ? Double(s) / Double(n) + 0.15 * Double(abs(dx - cx) + abs(dy - cy)) : 1e9
        }
        var best = Double.infinity, bx = 0, by = 0
        for dy in (cy - V)...(cy + V) { for dx in (cx - R)...(cx + R) { let s = miss(dx, dy); if s < best { best = s; bx = dx; by = dy } } }
        func part(_ l: Double, _ r: Double) -> Double { l < 1e9 && r < 1e9 && l + r > 2 * best ? clamp((l - r) / (2 * (l + r - 2 * best)), -0.5, 0.5) : 0 }
        return (Double(bx) + part(miss(bx - 1, by), miss(bx + 1, by)), Double(by) + part(miss(bx, by - 1), miss(bx, by + 1)))
    }
}
