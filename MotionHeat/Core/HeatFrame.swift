import Foundation

/// One reading of the 8 x 8 heat sensor, as the board sends it over Bluetooth.
struct HeatFrame: Equatable {
    var sequence: UInt16
    var deviceMs: UInt32
    var sensorOK: Bool
    var bodyC: Float
    /// 64 temperatures in Celsius, sensor pixel 1 first.
    var raw: [Float]

    static let byteCount = 138

    /// Layout from the firmware's phonelink.h, little-endian.
    static func decode(_ data: Data) -> HeatFrame? {
        let b = [UInt8](data)
        guard b.count >= byteCount, b[0] == 1 else { return nil }
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        func i16(_ i: Int) -> Int16 { Int16(bitPattern: u16(i)) }
        let ms = UInt32(u16(4)) | UInt32(u16(6)) << 16
        return HeatFrame(sequence: u16(2), deviceMs: ms, sensorOK: b[1] & 1 == 1, bodyC: Float(i16(8)) / 16,
                         raw: (0..<64).map { Float(i16(10 + $0 * 2)) / 4 })
    }
}

/// The heat picture the way the phone sees the scene: row 0 at the top, column 0 at the left.
struct HeatImage: Equatable {
    var t: [Float]
    subscript(row: Int, col: Int) -> Float { t[row * 8 + col] }

    /// The datasheet draws pixel 64 at the top left and pixel 1 at the bottom right when the sensor's window end is up.
    /// `turn` is how many quarter turns clockwise the picture still needs.
    init(frame: HeatFrame, turn: Int) {
        var a = (0..<64).map { frame.raw[63 - $0] }
        for _ in 0..<(((turn % 4) + 4) % 4) {
            var b = a
            for r in 0..<8 { for c in 0..<8 { b[c * 8 + (7 - r)] = a[r * 8 + c] } }
            a = b
        }
        t = a
    }
    init(_ values: [Float]) { t = values }

    var low: Float { t.min() ?? 0 }
    var high: Float { t.max() ?? 0 }
    var average: Float { t.reduce(0, +) / 64 }
    var centre: Float { (self[3, 3] + self[3, 4] + self[4, 3] + self[4, 4]) / 4 }

    /// Smooth lookup. Whole numbers are pixel centres.
    func sample(col: Float, row: Float) -> Float {
        let c = clamp(col, 0, 7), r = clamp(row, 0, 7)
        let i = min(Int(c), 6), j = min(Int(r), 6), a = c - Float(i), b = r - Float(j)
        let top = self[j, i] * (1 - a) + self[j, i + 1] * a, bottom = self[j + 1, i] * (1 - a) + self[j + 1, i + 1] * a
        return top * (1 - b) + bottom * b
    }

    /// Quiets sensor noise between readings but follows real changes.
    func smoothed(after previous: HeatImage?) -> HeatImage {
        guard let p = previous else { return self }
        return HeatImage((0..<64).map { i in let d = t[i] - p.t[i]; return p.t[i] + d * (abs(d) > 1.5 ? 0.9 : 0.45) })
    }
}

/// How the sensor sits relative to the phone's back camera, in the phone's upright (portrait) directions.
struct Mounting: Codable, Equatable {
    var right: Float = -0.092         // metres; the clip holds the lens 37 mm left of the phone's edge, below its camera
    var up: Float = -0.085
    var yaw: Float = 0                // degrees the sensor aims right of the camera
    var pitch: Float = 0              // degrees it aims above the camera
    var turn: Int = 0                 // quarter turns of the picture

    func sensorPose(camera c: Pose) -> Pose {
        let cy = cosf(yaw * radPerDeg), sy = sinf(yaw * radPerDeg), cp = cosf(pitch * radPerDeg), sp = sinf(pitch * radPerDeg)
        let f1 = c.forward * cy + c.right * sy, r1 = c.right * cy - c.forward * sy
        let f2 = f1 * cp + c.up * sp, u2 = c.up * cp - f1 * sp
        return Pose(origin: c.origin + c.right * right + c.up * up, right: r1, up: u2, back: -f2)
    }
}

/// Where each of the sensor's pixels looks, from the datasheet's viewing angle chart.
enum SensorOptics {
    static let angles: [Float] = [-32, -21.8, -12.8, -4.3, 4.3, 12.8, 21.8, 32]
    static let halfView: Float = 36

    /// Pixel position (0...7, a little beyond at the edges) for an angle in degrees, nil outside the view.
    static func position(_ a: Float) -> Float? {
        guard abs(a) <= halfView else { return nil }
        if a <= angles[0] { return (a - angles[0]) / 10 }
        if a >= angles[7] { return 7 + (a - angles[7]) / 10 }
        for i in 1..<8 where a <= angles[i] { return Float(i - 1) + (a - angles[i - 1]) / (angles[i] - angles[i - 1]) }
        return nil
    }

    /// Where a point in the room lands in the heat picture.
    static func project(_ p: V3, _ sensor: Pose) -> (col: Float, row: Float, distance: Float)? {
        let d = p - sensor.origin, z = dot(d, sensor.forward)
        guard z > 0.05 else { return nil }
        guard let c = position(atan2f(dot(d, sensor.right), z) / radPerDeg),
              let r = position(-atan2f(dot(d, sensor.up), z) / radPerDeg) else { return nil }
        return (c, r, length(d))
    }

    /// Direction a picture position looks in.
    static func ray(col: Float, row: Float, _ s: Pose) -> V3 {
        func angle(_ p: Float) -> Float {
            if p <= 0 { return angles[0] + p * 10 }
            if p >= 7 { return angles[7] + (p - 7) * 10 }
            let i = Int(p); return angles[i] + (angles[i + 1] - angles[i]) * (p - Float(i))
        }
        return normalize(s.forward + s.right * tanf(angle(col) * radPerDeg) + s.up * tanf(-angle(row) * radPerDeg))
    }
}
