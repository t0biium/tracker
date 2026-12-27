import AVFoundation
import CoreImage

/// Cuts a vertical clip out of a horizontal one: a 9:16 window that follows the rider smoothly
enum TallClip {
    struct Problem: LocalizedError { let errorDescription: String? }
    /// path: seconds and where the rider was (0 left … 1 right, nil = not seen). Returns the middle of the window for a time, smooth and without delay
    static func smooth(_ path: [(Double, Double?)], length: Double, calm: Double = 0.3) -> (Double) -> Double {
        let good = path.compactMap { p in p.1.map { (p.0, $0) } }.sorted { $0.0 < $1.0 }, R = 30.0, n = max(2, Int((length * R).rounded(.up)) + 1); guard !good.isEmpty else { return { _ in 0.5 } }
        var raw = [Double](repeating: 0, count: n), k = 0
        for i in 0..<n { let t = Double(i) / R; while k + 1 < good.count && good[k + 1].0 <= t { k += 1 }; let a = good[k]; if t <= a.0 || k + 1 >= good.count { raw[i] = a.1 } else { let b = good[k + 1]; raw[i] = a.1 + (b.1 - a.1) * (t - a.0) / (b.0 - a.0) } }
        let S: Double = calm * R, r = Int((3 * S).rounded(.up)); var w: [Double] = [], sum = 0.0
        for i in 0...(2 * r) { let d = Double(i - r) / S, v = exp(-0.5 * d * d); w.append(v); sum += v }
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n { var v = 0.0; for j in 0...(2 * r) { v += w[j] * raw[min(n - 1, max(0, i + j - r))] }; out[i] = v / sum }
        return { t in let p = min(Double(n) - 1.001, max(0, t * R)); let i = Int(p); return out[i] + (out[i + 1] - out[i]) * (p - Double(i)) }
    }
    static func isWide(_ url: URL) async -> Bool {
        let a = AVURLAsset(url: url); guard let v = try? await a.loadTracks(withMediaType: .video).first, let (s, t) = try? await v.load(.naturalSize, .preferredTransform) else { return false }
        let r = CGRect(origin: .zero, size: s).applying(t); return abs(r.width) > abs(r.height)
    }
    static func make(from url: URL, to out: URL, middle: (Double) -> (Double) -> Double, progress: @escaping (Double) -> Void) async throws -> String {
        let began = Date(), asset = AVURLAsset(url: url); guard let v = try await asset.loadTracks(withMediaType: .video).first else { throw Problem(errorDescription: "no pictures in this clip") }
        let (size, turn, rate, length) = try await (v.load(.naturalSize), v.load(.preferredTransform), v.load(.nominalFrameRate), asset.load(.duration)), r = CGRect(origin: .zero, size: size).applying(turn), W = abs(r.width), H = abs(r.height)
        guard W > H else { throw Problem(errorDescription: "this clip is already vertical") }
        let to = H >= 1600 ? CGSize(width: 1080, height: 1920) : CGSize(width: 720, height: 1280), cw = H * to.width / to.height, k = to.height / H, at = middle(length.seconds)
        let c = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { q in
            let x = min(W - cw, max(0, at(q.compositionTime.seconds) * W - cw / 2)), e = q.sourceImage.extent
            q.finish(with: q.sourceImage.cropped(to: CGRect(x: e.minX + x, y: e.minY, width: cw, height: H)).transformed(by: CGAffineTransform(translationX: -e.minX - x, y: -e.minY).concatenating(CGAffineTransform(scaleX: k, y: k)), highQualityDownsample: true).cropped(to: CGRect(origin: .zero, size: to)), context: nil)
        })
        c.renderSize = to; c.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, rate.rounded())))
        guard let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else { throw Problem(errorDescription: "this iPhone can't convert the clip") }
        try? FileManager.default.removeItem(at: out); ex.outputURL = out; ex.outputFileType = .mp4; ex.videoComposition = c; ex.shouldOptimizeForNetworkUse = true
        let watch = Task { while !Task.isCancelled { progress(Double(ex.progress)); try? await Task.sleep(for: .milliseconds(200)) } }
        await withTaskCancellationHandler { await ex.export() } onCancel: { ex.cancelExport() }
        watch.cancel(); if ex.status == .cancelled || Task.isCancelled { try? FileManager.default.removeItem(at: out); throw CancellationError() }
        guard ex.status == .completed else { throw ex.error ?? Problem(errorDescription: "the conversion failed") }
        return String(format: "%.0fx%.0f to %.0fx%.0f, %.1f s in %.1f s", W, H, to.width, to.height, length.seconds, Date().timeIntervalSince(began))
    }
}
