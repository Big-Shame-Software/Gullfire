import Foundation
import Testing
@testable import GullfireKit

@Suite("Flight pause")
struct PauseTests {
    let extent = Manifest.Extent(minEast: -1500, maxEast: 1500, minNorth: -1000, maxNorth: 1000)
    let start = FlightState(east: 0, north: 0, altitude: 300, heading: 0.5, pitch: 0.2, bank: 0.4, speed: 40)
    let control = ControlInput(pitch: 0.1, roll: 0.2, yaw: 0, throttle: 0.6)

    @Test func pausedFlightHoldsItsStateAndResumesWhereItWas() {
        var sim = Simulation(start: start)
        sim.advance(by: 1, control: control, obstacles: NoObstacles(), extent: extent)
        let frozen = sim.current
        let frozenPrevious = sim.previous
        let frozenNudges = sim.nudges
        let frozenDrawn = sim.interpolated()
        #expect(frozen != start, "the flight must have moved before the pause")

        sim.paused = true
        var controlAsked = false
        for _ in 0..<600 {
            sim.advance(by: 1.0 / 60, obstacles: NoObstacles(), extent: extent) { _, _ in
                controlAsked = true
                return control
            }
            sim.advance(by: 1.0 / 60, control: control, obstacles: NoObstacles(), extent: extent)
        }
        #expect(sim.current == frozen)
        #expect(sim.previous == frozenPrevious)
        #expect(sim.nudges == frozenNudges)
        #expect(sim.interpolated() == frozenDrawn, "the drawn state is still while paused")
        #expect(!controlAsked, "the control closure must not be called while paused")

        sim.paused = false
        sim.advance(by: 1, control: control, obstacles: NoObstacles(), extent: extent)
        #expect(sim.current != frozen, "the flight moves again after the pause")
    }
}
