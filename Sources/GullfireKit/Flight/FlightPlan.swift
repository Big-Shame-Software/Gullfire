import Foundation
import simd

/// A flight plan on the big corner map (1.5): up to ten ground points, flown in order, once, or round and round (Loop). A pure
/// value, so the rules (what an append, a Backspace or O does; which legs the map draws) can be tested without a flight.
/// The legs themselves are built by `PlannedFlight` (`legRequests`, `build`); this is the list they are built from.
public struct FlightPlan: Equatable, Sendable {
    public static let maxPoints = 10

    /// The plan's points (east, north, metres), in the order clicked.
    public private(set) var points: [SIMD2<Double>]
    /// The index of the point being flown to. The points before it are reached. For a loop it follows the aircraft round.
    public private(set) var next: Int
    /// Loop is on. It is a switch the app keeps across plans; with fewer than two points it has no effect (`loops`).
    public private(set) var loop: Bool

    public init(points: [SIMD2<Double>] = [], loop: Bool = false, next: Int = 0) {
        self.points = Array(points.prefix(Self.maxPoints))
        self.loop = loop
        self.next = max(0, min(next, self.points.count))
        normaliseNext()
    }

    /// `next` is a point still to fly to: for a loop it wraps round (it is never one past the last point, which would read as
    /// a finished plan), for an open plan it stops at the count (every point reached).
    private mutating func normaliseNext() {
        if loops { next %= points.count } else { next = min(next, points.count) }
    }

    public var isEmpty: Bool { points.isEmpty }
    /// The plan flies as a closed loop: Loop is on and there are two points or more.
    public var loops: Bool { loop && points.count >= 2 }
    /// An open plan has no point left to reach (a loop never has).
    public var isComplete: Bool { !loops && next >= points.count }

    public enum Append: Equatable, Sendable {
        case added
        /// The plan has ten points.
        case full
        /// Within `PlannedFlight.minLeg` of the last point.
        case tooClose
    }

    /// Adds a point. Refused when the plan is full, or the point is within `PlannedFlight.minLeg` of the last one.
    @discardableResult
    public mutating func append(_ point: SIMD2<Double>) -> Append {
        guard points.count < Self.maxPoints else { return .full }
        if let last = points.last, simd_distance(last, point) < PlannedFlight.minLeg { return .tooClose }
        points.append(point)
        return .added
    }

    /// Removes the last point. False when there was none.
    @discardableResult
    public mutating func removeLast() -> Bool {
        guard !points.isEmpty else { return false }
        points.removeLast()
        next = min(next, points.count)
        normaliseNext()
        return true
    }

    public mutating func clear() {
        points = []
        next = 0
    }

    /// O: Loop on or off. Returns the new state.
    @discardableResult
    public mutating func toggleLoop() -> Bool {
        loop.toggle()
        return loop
    }

    /// Sets the Loop switch (the app keeps it across plans).
    public mutating func setLoop(_ on: Bool) { loop = on; normaliseNext() }

    /// The point being flown to is now `index` (clamped to the plan).
    public mutating func setNext(_ index: Int) {
        next = max(0, min(index, points.count))
        normaliseNext()
    }

    /// The numbers (0-based indices) of the points the map shows rings for: all of a loop, the points not yet reached otherwise.
    public var shownPoints: [Int] {
        loops ? Array(points.indices) : Array(next..<max(next, points.count))
    }

    /// A leg the map draws: from a plan point (`from`; nil is the aircraft) to a plan point.
    public struct MapLeg: Equatable, Sendable {
        public let from: Int?
        public let to: Int
    }

    /// The legs the map draws. Open: the leg from the aircraft to the point being flown to, then the legs between the points
    /// still to reach. Loop: every leg round (the last closing back to the first); while the loop is being flown, the leg into
    /// the point being flown to is drawn from the aircraft instead (`enteringLoop`: the lead-in is still being flown, so the
    /// whole loop shows and the aircraft's leg is added). `aircraftLeg` false leaves the aircraft's leg out (a plan that has
    /// stopped).
    public func mapLegs(enteringLoop: Bool = false, aircraftLeg: Bool = true) -> [MapLeg] {
        let n = points.count
        guard n > 0, next < n || loops else { return [] }
        var out: [MapLeg] = []
        if loops {
            let target = next % n
            for j in 0..<n {
                let to = (j + 1) % n
                if aircraftLeg, !enteringLoop, to == target { continue }
                out.append(MapLeg(from: j, to: to))
            }
            if aircraftLeg { out.append(MapLeg(from: nil, to: target)) }
            return out
        }
        if aircraftLeg { out.append(MapLeg(from: nil, to: next)) }
        for j in next..<(n - 1) { out.append(MapLeg(from: j, to: j + 1)) }
        return out
    }
}
