import XCTest
@testable import MotionHeat

final class RoomTests: XCTestCase {
    /// Walks the furnished room the way a person would and builds the model.
    static func build(seconds: Float, noise: Float = 0.012, room: DemoRoom = DemoRoom(furnished: true), flicker: Bool = true) -> RoomModel {
        let model = RoomModel(size: 0.04), m = Mounting(); var spent = 0.0
        for i in 0..<Int(seconds * 10) {
            let cam = DemoRoom.sweep(Float(i) / 10), s = m.sensorPose(camera: cam), heat = room.heat(sensor: s, noise: 0.5)
            let depth = room.depthView(camera: cam, noise: noise), photo = DemoRoom.Picture(room: room, camera: cam, gain: flicker ? 1 + 0.25 * sinf(Float(i) * 0.05) : 1)
            let t = Date(); model.look(depth, photo: photo, steady: 1, heat: heat, sensor: s); spent += Date().timeIntervalSince(t)
        }
        print(String(format: "%.1f ms a look, %d blocks, %d photo pieces", spent / Double(seconds * 10) * 1000, model.blocks.count, model.photoPieces)); return model
    }
    static func judge(_ r: RoomMesh, _ room: DemoRoom) -> (shape: Float, stray: Float, heat: Float, colour: Float, area: Float) {
        var far: Float = 0, stray: Float = 0, heat: Float = 0, hn: Float = 0, colour: Float = 0, cn: Float = 0, area: Float = 0
        for p in r.positions { let d = room.away(p); if d > 0.05 { stray += 1 } else { far += d } }
        for (i, f) in r.faces.enumerated() {
            let c = r.centre(f), n = r.normal(i); area += length(cross(r.positions[Int(f.y)] - r.positions[Int(f.x)], r.positions[Int(f.w)] - r.positions[Int(f.x)]))
            guard let h = room.hit(from: c + n * 0.15, along: -n), abs(h.distance - 0.15) < 0.05 else { continue }
            if r.heated(f) > 0.5 { heat += abs(h.temp - r.temp(f)); hn += 1 }
            let o = ((i / r.side * r.tile + r.tile / 2) * r.wide + i % r.side * r.tile + r.tile / 2) * 4
            colour += abs(Float(r.picture[o + 1]) - h.colour.y); cn += 1
        }
        return (far / Float(r.positions.count), stray / Float(r.positions.count), heat / max(hn, 1), colour / max(cn, 1), area)
    }

    func testRoomIsBuiltTrue() throws {
        let room = DemoRoom(furnished: true), model = Self.build(seconds: 40), t = Date(), r = model.finished(), j = Self.judge(r, room)
        print(String(format: "room: %d faces, %.1f m2, off by %.1f mm, stray %.2f %%, heat off by %.2f C, colour off by %.1f, no photo %.1f %%, finished in %.0f ms", r.faces.count, j.area, j.shape * 1000, j.stray * 100, j.heat, j.colour, Float(r.unseen) / Float(r.faces.count) * 100, Date().timeIntervalSince(t) * 1000))
        XCTAssertLessThan(j.shape, 0.01); XCTAssertLessThan(j.stray, 0.02); XCTAssertLessThan(j.heat, 1.8); XCTAssertLessThan(j.colour, 16); XCTAssertGreaterThan(j.area, 25)
        XCTAssertLessThan(Float(r.unseen) / Float(r.faces.count), 0.05)
        let s = try XCTUnwrap(model.summary()); XCTAssertEqual(s.room, j.area, accuracy: 3); XCTAssertGreaterThan(s.stats.area, 20)
        // Looking at things from the middle of the room finds them where they are
        let eye = V3(0, 1.4, -0.6); var found = 0, looked = 0
        for a in stride(from: Float(-0.9), through: 0.9, by: 0.06) { for b in stride(from: Float(-0.5), through: 0.1, by: 0.06) {
            let d = normalize(V3(a, b, -1)); guard let real = room.hit(from: eye, along: d) else { continue }; looked += 1
            if let h = model.hit(from: eye, along: d), abs(length(h.point - eye) - real.distance) < 0.06 + real.distance * 0.02 { found += 1 }
        } }
        print("sight lines \(found) of \(looked)"); XCTAssertGreaterThan(Float(found) / Float(looked), 0.93)
        if let dir = ProcessInfo.processInfo.environment["ROOM_OUT"] { try Self.dump(r, dir) }
    }
    static func dump(_ r: RoomMesh, _ dir: String) throws {
        let w = r.wide
        for (n, k) in [("photo", Float(0)), ("mix", 0.6), ("heat", 1)] { var d = Data("P6 \(w) \(w) 255\n".utf8); let b = r.baked(heat: k, palette: .iron, range: TempRange(low: 15, high: 34)); for i in 0..<(w * w) { d.append(contentsOf: b[(i * 4)..<(i * 4 + 3)]) }; try d.write(to: URL(fileURLWithPath: dir + "/\(n).ppm")) }
        try r.glb(image: Data("PNG".utf8), type: "image/png").write(to: URL(fileURLWithPath: dir + "/room.glb"))
    }

    func testThingsThatLeaveDisappear() {
        var busy = DemoRoom(furnished: true); let plain = DemoRoom(furnished: true); _ = busy
        let model = RoomModel(size: 0.04), cam = Pose.looking(from: V3(0, 1.4, -0.3), at: V3(0, 0.9, -3.4)), still = HeatImage([Float](repeating: 21, count: 64))
        var visitor = plain.depthView(camera: cam); for r in 40..<100 { for c in 40..<56 { visitor.z[r * 96 + c] = 1.3 } }                // someone stands in the way
        for _ in 0..<15 { model.look(visitor, photo: nil, steady: 1, heat: still, sensor: cam) }
        let there = model.finished().positions.filter { plain.away($0) > 0.15 }.count; XCTAssertGreaterThan(there, 40)
        for _ in 0..<160 { model.look(plain.depthView(camera: cam), photo: nil, steady: 1, heat: still, sensor: cam) }
        let left = model.finished().positions.filter { plain.away($0) > 0.15 }.count; print("visitor: \(there) corners, then \(left)"); XCTAssertLessThan(left, there / 8); busy = plain
    }

    func testRoomFileAndModelForOtherPrograms() throws {
        let model = Self.build(seconds: 5), r = model.finished(), s = try XCTUnwrap(model.summary()), png = Data([1, 2, 3, 4, 5, 6, 7])
        let info = HeatMapFile.Info(name: "Shop", date: Date(timeIntervalSince1970: 1_800_000_000), cellSize: 0.04, range: .fitting(low: s.stats.low, high: s.stats.high), labels: [TempLabel(x: 1, y: 2, z: 3, temp: 21)], average: s.stats.average, area: s.stats.area)
        let d = try RoomFile.encode(info: info, mesh: r, image: png), back = try RoomFile(d)
        XCTAssertEqual(back.info, info); XCTAssertEqual(try RoomFile.info(from: d), info); XCTAssertEqual(back.image, png); XCTAssertEqual(back.mesh.faces, r.faces); XCTAssertEqual(back.mesh.flipped, r.flipped); XCTAssertEqual(back.mesh.positions, r.positions); XCTAssertEqual(back.mesh.temps, r.temps)
        XCTAssertThrowsError(try RoomFile(d.dropLast(3))); XCTAssertThrowsError(try RoomFile(Data("MHT2".utf8))); XCTAssertThrowsError(try RoomFile(Data("MHT1aaaaaaaa".utf8)))
        let g = try r.glb(image: png, type: "image/png"); func u(_ o: Int) -> Int { Int(g[o]) | Int(g[o + 1]) << 8 | Int(g[o + 2]) << 16 | Int(g[o + 3]) << 24 }
        XCTAssertEqual(u(0), 0x46546C67); XCTAssertEqual(u(8), g.count); let n = u(12); let j = try XCTUnwrap(JSONSerialization.jsonObject(with: g.subdata(in: 20..<(20 + n))) as? [String: Any])
        XCTAssertEqual(((j["accessors"] as? [[String: Any]])?[2]["count"] as? NSNumber)?.intValue, r.faces.count * 6); XCTAssertEqual(u(20 + n), g.count - 28 - n)
        XCTAssertEqual(r.baked(heat: 0, palette: .iron, range: info.range), r.picture)
    }
}
