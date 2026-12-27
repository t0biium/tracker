import AVFoundation
import UIKit

enum Quality: String, CaseIterable, Codable, Identifiable {
    case hd30, hd60, uhd30, uhd60
    var id: String { rawValue }
    var title: String { switch self { case .hd30: "1080p, 30 fps"; case .hd60: "1080p, 60 fps"; case .uhd30: "4K, 30 fps"; case .uhd60: "4K, 60 fps" } }
    var size: (Int32, Int32) { self == .hd30 || self == .hd60 ? (1920, 1080) : (3840, 2160) }
    var fps: Double { self == .hd60 || self == .uhd60 ? 60 : 30 }
}
enum Lens: String, CaseIterable, Codable, Identifiable {
    case wide, ultra, tele
    var id: String { rawValue }
    var title: String { switch self { case .wide: "Main (1×)"; case .ultra: "Ultra wide (0.5×)"; case .tele: "Zoom lens" } }
    var type: AVCaptureDevice.DeviceType { switch self { case .wide: .builtInWideAngleCamera; case .ultra: .builtInUltraWideCamera; case .tele: .builtInTelephotoCamera } }
    static var here: [Lens] { allCases.filter { AVCaptureDevice.default($0.type, for: .video, position: .back) != nil } }
}

/// The iPhone's camera: one stream of pictures for finding people, and the phone's own video recorder for the clips
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    private let work = DispatchQueue(label: "camera"), pictures: DispatchQueue, data = AVCaptureVideoDataOutput(), movie = AVCaptureMovieFileOutput()
    private var video: AVCaptureDeviceInput?, sound: AVCaptureDeviceInput?, watching = false
    private(set) var running = false
    var onPicture: ((CVPixelBuffer, Double) -> Void)?               // on the pictures queue, with its time stamp (seconds, same clock as the motion sensor)
    var onReady: ((_ view: Double, _ text: String) -> Void)?        // how many degrees the long side of the picture shows
    var onProblem: ((String) -> Void)?, onNote: ((String) -> Void)?
    var onClip: ((URL, _ begun: Double, _ ended: Double, String?) -> Void)?
    private var begun = 0.0, ended = 0.0
    init(pictures: DispatchQueue) { self.pictures = pictures; super.init() }

    func start(_ lens: Lens, _ q: Quality, steady: Bool) {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { self.onProblem?("The camera isn't allowed. Open iPhone Settings, Apps, Rider Tracker and allow it."); return }
            AVCaptureDevice.requestAccess(for: .audio) { sound in self.work.async { self.open(lens, q, steady, sound) } }
        }
    }
    func stop() { work.async { if self.movie.isRecording { self.movie.stopRecording() }; self.session.stopRunning(); self.running = false } }
    private func open(_ lens: Lens, _ q: Quality, _ steady: Bool, _ withSound: Bool) {
        guard !movie.isRecording else { return }
        guard let dev = AVCaptureDevice.default(lens.type, for: .video, position: .back) ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { onProblem?("This iPhone's camera can't be used."); return }
        if !watching { watching = true; NotificationCenter.default.addObserver(self, selector: #selector(trouble), name: AVCaptureSession.runtimeErrorNotification, object: session); NotificationCenter.default.addObserver(self, selector: #selector(interrupted), name: AVCaptureSession.wasInterruptedNotification, object: session) }
        do {
            session.beginConfiguration(); session.automaticallyConfiguresCaptureDeviceForWideColor = false
            if let video { session.removeInput(video) }
            let input = try AVCaptureDeviceInput(device: dev); guard session.canAddInput(input) else { session.commitConfiguration(); onProblem?("The camera is busy."); return }
            session.addInput(input); video = input
            if withSound, sound == nil, let mic = AVCaptureDevice.default(for: .audio), let i = try? AVCaptureDeviceInput(device: mic), session.canAddInput(i) { session.addInput(i); sound = i }
            if !session.outputs.contains(data) {
                data.alwaysDiscardsLateVideoFrames = true; data.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]; data.setSampleBufferDelegate(self, queue: pictures)
                if session.canAddOutput(data) { session.addOutput(data) }; if session.canAddOutput(movie) { session.addOutput(movie) }
            }
            try dev.lockForConfiguration()
            let fits = dev.formats.filter { f in let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription), t = CMFormatDescriptionGetMediaSubType(f.formatDescription)
                return d.width == q.size.0 && d.height == q.size.1 && (t == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || t == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= q.fps - 0.5 } }
            func top(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
            if let f = fits.sorted(by: { ($0.isVideoBinned ? 1 : 0, top($0)) < ($1.isVideoBinned ? 1 : 0, top($1)) }).first {
                dev.activeFormat = f; let d = CMTime(value: 1, timescale: CMTimeScale(q.fps)); dev.activeVideoMinFrameDuration = d; dev.activeVideoMaxFrameDuration = d
            } else { onNote?("no \(q.title) on \(lens.title)") }
            if dev.activeFormat.supportedColorSpaces.contains(.sRGB) { dev.activeColorSpace = .sRGB }
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            dev.unlockForConfiguration()
            if let c = data.connection(with: .video), c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
            if let c = movie.connection(with: .video) {
                if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = steady ? .standard : .off }
                if movie.availableVideoCodecTypes.contains(.hevc) { movie.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: c) }
            }
            session.commitConfiguration(); if !session.isRunning { session.startRunning() }; running = session.isRunning
            let f = dev.activeFormat, d = CMVideoFormatDescriptionGetDimensions(f.formatDescription), fps = 1 / max(0.001, dev.activeVideoMinFrameDuration.seconds)
            onReady?(Double(f.videoFieldOfView), "\(dev.localizedName) \(d.width)x\(d.height) \(Int(fps.rounded())) fps, sees \(String(format: "%.1f", f.videoFieldOfView)) deg, sound \(sound != nil)")
        } catch { session.commitConfiguration(); onProblem?("Couldn't start the camera (\(error.localizedDescription)).") }
    }
    @objc private func trouble(_ n: Notification) { onNote?("camera error: \((n.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription ?? "?")"); work.async { if self.running && !self.session.isRunning { self.session.startRunning() } } }
    @objc private func interrupted(_ n: Notification) { onNote?("camera interrupted: \(n.userInfo?[AVCaptureSessionInterruptionReasonKey] ?? "?")") }
    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) { if let p = CMSampleBufferGetImageBuffer(b) { onPicture?(p, CMSampleBufferGetPresentationTimeStamp(b).seconds) } }

    /// quarter: how many quarter turns clockwise the world is rotated in the camera picture. The clip gets a note to turn it upright.
    func record(to url: URL, quarter: Int) {
        work.async { guard self.running, !self.movie.isRecording else { return }
            if let c = self.movie.connection(with: .video) { let a = CGFloat((4 - quarter) % 4 * 90); if c.isVideoRotationAngleSupported(a) { c.videoRotationAngle = a } }
            self.movie.startRecording(to: url, recordingDelegate: self) }
    }
    func finish() { work.async { if self.movie.isRecording { self.ended = CACurrentMediaTime(); self.movie.stopRecording() } } }
    func fileOutput(_ o: AVCaptureFileOutput, didStartRecordingTo u: URL, from c: [AVCaptureConnection]) { begun = CACurrentMediaTime(); ended = 0 }
    func fileOutput(_ o: AVCaptureFileOutput, didFinishRecordingTo u: URL, from c: [AVCaptureConnection], error: Error?) {
        let fine = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true)
        onClip?(u, begun, ended > 0 ? ended : CACurrentMediaTime(), fine ? nil : error?.localizedDescription ?? "?")
    }
}
