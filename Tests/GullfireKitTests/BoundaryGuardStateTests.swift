import Foundation
import Testing
@testable import GullfireKit

/// The boundary guard with a memory (`BoundaryGuardState`, D-0065): it latches, blends its share of the roll in over
/// `boundaryBlendTime`, and lets go once the aircraft is turned back in, including on a long thin box where the centre
/// lies almost parallel to the edge.
struct BoundaryGuardStateTests {
    /// 40 km east to west, 2 km north to south.
    static let longBox = Manifest.Extent(minEast: -20_000, maxEast: 20_000, minNorth: -1_000, maxNorth: 1_000)
    static let tuning = FlightTuning()
    static let dt = FlightTuning().fixedStep

    /// 200 m inside the south edge, far to the east of the centre.
    static func state(heading: Double) -> FlightState {
        FlightState(east: 15_000, north: -800, altitude: 300, heading: heading, speed: 30)
    }

    @Test func latchesHeadingOutwardAndBlendsIn() {
        var g = BoundaryGuardState()
        let r = g.update(Self.state(heading: .pi), extent: Self.longBox, tuning: Self.tuning, dt: Self.dt)
        #expect(g.latched)
        // One step's share, not the whole roll at once.
        #expect(abs(r.weight - Self.dt / Self.tuning.boundaryBlendTime) < 1e-12)
    }

    @Test func staysLatchedWhileFlyingAlongTheEdgeAwayFromTheCentre() {
        var g = BoundaryGuardState()
        _ = g.update(Self.state(heading: .pi), extent: Self.longBox, tuning: Self.tuning, dt: Self.dt)
        // Due east, parallel to the edge but away from the centre: not yet turned back.
        _ = g.update(Self.state(heading: .pi / 2), extent: Self.longBox, tuning: Self.tuning, dt: Self.dt)
        #expect(g.latched)
    }

    @Test func letsGoOnceAimedAtTheCentreOfALongBox() {
        var g = BoundaryGuardState()
        _ = g.update(Self.state(heading: .pi), extent: Self.longBox, tuning: Self.tuning, dt: Self.dt)
        // Pointing at the centre: its inward component is only about 0.05, well short of the 0.3 release,
        // but the guard has done its job.
        let s = Self.state(heading: atan2(0 - 15_000.0, 0 - (-800.0)))
        _ = g.update(s, extent: Self.longBox, tuning: Self.tuning, dt: Self.dt)
        #expect(!g.latched)
        // And its (one step's) share of the roll goes back to zero.
        var w = 1.0
        for _ in 0..<3 { w = g.update(s, extent: Self.longBox, tuning: Self.tuning, dt: Self.dt).weight }
        #expect(w == 0)
    }
}
