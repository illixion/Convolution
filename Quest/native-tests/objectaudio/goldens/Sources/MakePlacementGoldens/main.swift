// swift run -c debug MakePlacementGoldens > ../placement.golden
//   TRACK                       a new element timeline
//   E t ramp gain hasPos x y z  one of its events, in DAMF room space
//   S frame x y z gain lx ly lz AtmosElementTrack's state there, and the
//                               listener position FilmPlayer gives it
//   P x y z lx ly lz            a room point on its own
@testable import RAVEFilm
import simd

@available(macOS 15.0, *)
@MainActor func write() {
    let player = FilmPlayer()
    // A fixed linear congruential generator, so a rerun writes the same file.
    var seed: UInt64 = 7
    func next(_ n: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1
        return Int((seed >> 33) % UInt64(n))
    }
    // Room coordinates in eighths, past the walls and below the floor too.
    func coordinate() -> Double { Double(next(21) - 10) / 8 }
    func line(_ values: [Float]) -> String { values.map { "\($0)" }.joined(separator: " ") }

    func point(_ p: SIMD3<Float>) {
        let l = player.listenerPosition(ofRoomPoint: p)
        print("P", line([p.x, p.y, p.z, l.x, l.y, l.z]))
    }
    // The minimum-radius cases: at the head, and just off it.
    point(SIMD3(0, 0, 0)); point(SIMD3(0.01, 0, 0)); point(SIMD3(0, -0.1, -1)); point(SIMD3(0.2, 0.1, 0.1))
    for _ in 0 ..< 60 { point(SIMD3(Float(coordinate()), Float(coordinate()), Float(coordinate()))) }

    for _ in 0 ..< 24 {
        print("TRACK")
        var events: [AtmosScene.Event] = []
        var t = next(3) * 100
        for i in 0 ..< 1 + next(8) {
            let ramp = next(3) == 0 ? 0 : 40 * (1 + next(50))
            let gain = Double(-next(40)) / 2
            let pos: [Double]? = next(4) == 0 ? nil : [coordinate(), coordinate(), coordinate()]
            events.append(AtmosScene.Event(id: 1, t: t, ramp: i == 0 ? 0 : ramp, gain: gain, pos: pos))
            // Sometimes the next event lands inside this ramp.
            t += 40 * (1 + next(60))
        }
        for e in events {
            let p = e.pos ?? [0, 0, 0]
            print("E", e.t, e.ramp, Float(e.gain), e.pos == nil ? 0 : 1, line(p.map { Float($0) }))
        }
        let track = AtmosElementTrack(events: events)
        var frames = [-50, 0, t + 100_000]
        for e in events { frames += [e.t - 1, e.t, e.t + 1, e.t + e.ramp / 3, e.t + e.ramp - 1, e.t + e.ramp] }
        for frame in frames {
            let s = track.state(at: frame)
            let l = player.listenerPosition(ofRoomPoint: s.pos)
            print("S", frame, line([s.pos.x, s.pos.y, s.pos.z, s.gainDB, l.x, l.y, l.z]))
        }
    }
}

if #available(macOS 15.0, *) { MainActor.assumeIsolated { write() } }
