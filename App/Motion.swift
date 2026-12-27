import CoreMotion

/// Feeds the phone's motion sensor into the pose, 100 times a second, with the sensor's own time stamps
final class Motion {
    private let m = CMMotionManager(), ops = OperationQueue()
    init(queue: DispatchQueue) { ops.underlyingQueue = queue; ops.maxConcurrentOperationCount = 1 }
    func start(_ f: @escaping (_ forward: (x: Double, y: Double, z: Double), _ up: (right: Double, top: Double), _ t: Double) -> Void) {
        guard m.isDeviceMotionAvailable, !m.isDeviceMotionActive else { return }
        m.deviceMotionUpdateInterval = 0.01
        m.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: ops) { d, _ in guard let d else { return }; let (a, b) = Self.read(d.attitude.rotationMatrix, gravity: d.gravity); f(a, b, d.timestamp) }
    }
    func stop() { m.stopDeviceMotionUpdates() }
    /// The back camera looks along the phone's -z axis. Which way round the matrix is meant is checked with gravity.
    static func read(_ r: CMRotationMatrix, gravity g: CMAcceleration) -> ((x: Double, y: Double, z: Double), (right: Double, top: Double)) {
        let up = (-g.x, -g.y, -g.z), columns = abs(r.m13 - up.0) + abs(r.m23 - up.1) + abs(r.m33 - up.2), rows = abs(r.m31 - up.0) + abs(r.m32 - up.1) + abs(r.m33 - up.2)
        let z = columns <= rows ? (r.m31, r.m32, r.m33) : (r.m13, r.m23, r.m33)      // the phone's z axis in the world
        return ((-z.0, -z.1, g.z), (up.0, up.1))
    }
}
