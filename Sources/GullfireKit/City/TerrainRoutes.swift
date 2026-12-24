import Foundation
import simd

/// Valley routes and the path graph for a terrain package (TM4; Spikes/TERRAIN_SPEC.md §3 and §5).
///
/// Everything is made from the rebased heights alone, with no randomness, so the same raw form gives the same bytes.
///
/// Method:
/// 1. A coarse grid (about 150 m) of block-mean heights. Pits are filled (priority flood), each node drains to its steepest
///    lower neighbour (D8) and the flow accumulation says where the valley floors are.
/// 2. A cost per node: low on valley floors and gentle ground, high on steep and high ground, blocked near the map edge.
/// 3. Loops: for a lattice of centres and a few radii, anchors are put round the centre, each snapped to cheap ground, and
///    joined by least-cost paths. That gives a closed circuit that runs down one valley and up another, or round a basin.
///    Each circuit is smoothed, cut into waypoints (400 m apart or more), given an altitude (the highest ground within
///    150 m of the path near the waypoint, plus a clearance, raised so no climb is steeper than `climbGradient`), repaired and
///    smoothed by `Route.prepared`, and then checked: turn radius, clearance, and a headless flight with 0 nudges, from the
///    file as written and as prepared. Cheapest first; up to three that do not overlap are kept.
/// 4. The path graph: least-cost paths between a lattice of snapped nodes, smoothed, cut at sharp bends into stretches of
///    400 m to 3 km, at the street graph's 10 m spacing.
enum TerrainRoutes {
    static let clearanceM = 80.0
    /// The largest climb between neighbouring waypoints, rise over run (the planner's own gradient is about 0.29).
    static let climbGradient = 0.15
    static let speedKt = 80.0
    static let groundRadiusM = 150.0
    static let coarseStepM = 150.0
    static let edgeMarginM = 1200.0
    static let maxRoutes = 3
    /// The most candidates flown headless for one map.
    static let maxFlown = 24
    static let minWaypointSpacingM = 400.0
    static let minLoopM = 6000.0, maxLoopM = 30000.0
    static let minRadiusM = 250.0
    static let minClearanceM = 40.0
    static let graphSpacingM = 10.0
    static let graphAltitudeM = 15.0
    static let minStretchM = 400.0, maxStretchM = 3000.0
    /// The canyon route (opt-in): its own length limits, the gap its return leg keeps from the river leg, the stretch of
    /// river at each end that the loop turns inside of, and the waypoint spacing (closer than a valley route's, so the
    /// line holds the winding floor).
    static let canyonMinLoopM = 12000.0, canyonMaxLoopM = 90000.0
    static let canyonLegMaxM = 30000.0
    /// The turn radius the canyon line is smoothed to (more than a valley route's 350 m: the waypoints are cut in more
    /// closely, and a hairpin's spline came out under 250 m at 350).
    static let canyonSmoothRadiusM = 450.0
    static let canyonRingM = 1500.0
    static let canyonTipTrimM = 2500.0
    static let canyonWaypointM = 500.0

    struct PackedRoute {
        var key: String
        var name: String
        var file: RouteFile
        var lengthM: Double
        var minClearanceM: Double
    }

    struct Generated {
        var routes: [PackedRoute] = []
        var graph: StreetGraph? = nil
        var flown = 0, candidates = 0
        /// Why candidates were dropped, by reason (for the packer's report).
        var rejected: [String: Int] = [:]
    }

    // MARK: Ground

    /// The obstacle grid of the package, in memory: the max of each cell's four corners (what obstacles.bin holds).
    struct Ground: ObstacleSource {
        let cells: [Float]
        let cols: Int, rows: Int
        let cellSizeM: Double, minEast: Double, minNorth: Double

        init(posts: UnsafePointer<Float>, rebase: Float, cols postCols: Int, rows postRows: Int, cellSizeM: Double,
             minEast: Double, minNorth: Double) {
            cols = postCols - 1
            rows = postRows - 1
            self.cellSizeM = cellSizeM
            self.minEast = minEast
            self.minNorth = minNorth
            var out = [Float](repeating: 0, count: cols * rows)
            for r in 0..<rows {
                for c in 0..<cols {
                    let a = posts[r * postCols + c], b = posts[r * postCols + c + 1]
                    let d = posts[(r + 1) * postCols + c], e = posts[(r + 1) * postCols + c + 1]
                    out[r * cols + c] = max(max(a, b), max(d, e)) - rebase
                }
            }
            cells = out
        }

        func height(east: Double, north: Double) -> Float {
            guard let i = ObstacleGrid.index(east: east, north: north, minEast: minEast, minNorth: minNorth,
                                             cellSize: cellSizeM, cols: cols, rows: rows) else { return 0 }
            return cells[i]
        }

        /// The highest cell whose centre is within `radius` (plus a cell's half diagonal) of the point.
        func maxWithin(_ p: SIMD2<Double>, radius: Double) -> Double {
            let reach = radius + cellSizeM * 0.71
            let c0 = max(0, Int(((p.x - reach - minEast) / cellSizeM).rounded(.down)))
            let c1 = min(cols - 1, Int(((p.x + reach - minEast) / cellSizeM).rounded(.down)))
            let r0 = max(0, Int(((p.y - reach - minNorth) / cellSizeM).rounded(.down)))
            let r1 = min(rows - 1, Int(((p.y + reach - minNorth) / cellSizeM).rounded(.down)))
            guard c0 <= c1, r0 <= r1 else { return 0 }
            var best = 0.0
            for r in r0...r1 {
                let dy = minNorth + (Double(r) + 0.5) * cellSizeM - p.y
                for c in c0...c1 {
                    let dx = minEast + (Double(c) + 0.5) * cellSizeM - p.x
                    if dx * dx + dy * dy <= reach * reach { best = max(best, Double(cells[r * cols + c])) }
                }
            }
            return best
        }
    }

    // MARK: A small heap

    struct MinHeap {
        var items: [(key: Double, id: Int)] = []
        var isEmpty: Bool { items.isEmpty }
        @inline(__always) static func less(_ a: (key: Double, id: Int), _ b: (key: Double, id: Int)) -> Bool {
            a.key < b.key || (a.key == b.key && a.id < b.id)
        }
        mutating func push(_ key: Double, _ id: Int) {
            items.append((key, id))
            var i = items.count - 1
            while i > 0 {
                let p = (i - 1) / 2
                if MinHeap.less(items[i], items[p]) { items.swapAt(i, p); i = p } else { break }
            }
        }
        mutating func pop() -> (key: Double, id: Int)? {
            guard let top = items.first else { return nil }
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var i = 0
                while true {
                    let l = 2 * i + 1, r = l + 1
                    var m = i
                    if l < items.count, MinHeap.less(items[l], items[m]) { m = l }
                    if r < items.count, MinHeap.less(items[r], items[m]) { m = r }
                    if m == i { break }
                    items.swapAt(i, m)
                    i = m
                }
            }
            return top
        }
    }

    // MARK: The coarse field

    struct Field {
        let nx: Int, ny: Int
        let step: Double
        let minEast: Double, minNorth: Double
        var elev: [Double]
        var slope: [Double]
        var accum: [Int]
        /// The node each node drains to (-1 at the map edge).
        var receiver: [Int]
        var cost: [Double]
        /// A node with at least this much flow accumulation is a valley floor.
        var channel: Int

        static let neighbours: [(di: Int, dj: Int, dist: Double)] = {
            var out: [(Int, Int, Double)] = []
            for dj in -1...1 { for di in -1...1 where di != 0 || dj != 0 {
                out.append((di, dj, (Double(di * di + dj * dj)).squareRoot()))
            } }
            return out
        }()

        func point(_ id: Int) -> SIMD2<Double> {
            SIMD2(minEast + Double(id % nx) * step, minNorth + Double(id / nx) * step)
        }

        func node(near p: SIMD2<Double>) -> Int {
            let i = min(max(Int(((p.x - minEast) / step).rounded()), 0), nx - 1)
            let j = min(max(Int(((p.y - minNorth) / step).rounded()), 0), ny - 1)
            return j * nx + i
        }

        init(posts h: UnsafePointer<Float>, rebase: Float, cols: Int, rows: Int, cellSizeM: Double,
             minEast: Double, minNorth: Double) {
            let k = max(1, Int((coarseStepM / cellSizeM).rounded()))
            step = Double(k) * cellSizeM
            self.minEast = minEast
            self.minNorth = minNorth
            nx = (cols - 1) / k + 1
            ny = (rows - 1) / k + 1
            let n = nx * ny
            var e = [Double](repeating: 0, count: n)
            for j in 0..<ny {
                for i in 0..<nx {
                    let c0 = max(0, i * k - k / 2), c1 = min(cols - 1, i * k + k / 2)
                    let r0 = max(0, j * k - k / 2), r1 = min(rows - 1, j * k + k / 2)
                    var sum = 0.0
                    for r in r0...r1 { for c in c0...c1 { sum += Double(h[r * cols + c] - rebase) } }
                    e[j * nx + i] = sum / Double((c1 - c0 + 1) * (r1 - r0 + 1))
                }
            }
            elev = e
            // Slope by central differences (one-sided at the edge).
            var s = [Double](repeating: 0, count: n)
            for j in 0..<ny {
                for i in 0..<nx {
                    let i0 = max(i - 1, 0), i1 = min(i + 1, nx - 1), j0 = max(j - 1, 0), j1 = min(j + 1, ny - 1)
                    let gx = (e[j * nx + i1] - e[j * nx + i0]) / (Double(i1 - i0) * step)
                    let gy = (e[j1 * nx + i] - e[j0 * nx + i]) / (Double(j1 - j0) * step)
                    s[j * nx + i] = (gx * gx + gy * gy).squareRoot()
                }
            }
            slope = s

            // Height above the lowest ground within 2 km (box window, separable).
            let reach = max(2, Int(2000 / step))
            var rowMin = e
            for j in 0..<ny { for i in 0..<nx {
                var m = Double.infinity
                for q in max(0, i - reach)...min(nx - 1, i + reach) { m = min(m, e[j * nx + q]) }
                rowMin[j * nx + i] = m
            } }
            var rel = e
            for j in 0..<ny { for i in 0..<nx {
                var m = Double.infinity
                for q in max(0, j - reach)...min(ny - 1, j + reach) { m = min(m, rowMin[q * nx + i]) }
                rel[j * nx + i] = e[j * nx + i] - m
            } }

            // Priority flood (pits filled), then D8 on the filled surface, then the accumulation.
            var fill = e
            var closed = [Bool](repeating: false, count: n)
            var parent = [Int](repeating: -1, count: n)
            var order: [Int] = []
            order.reserveCapacity(n)
            var heap = MinHeap()
            for j in 0..<ny { for i in 0..<nx where i == 0 || j == 0 || i == nx - 1 || j == ny - 1 {
                closed[j * nx + i] = true
                heap.push(e[j * nx + i], j * nx + i)
            } }
            while let top = heap.pop() {
                let id = top.id
                order.append(id)
                let i = id % nx, j = id / nx
                for nb in Field.neighbours {
                    let a = i + nb.di, b = j + nb.dj
                    guard a >= 0, a < nx, b >= 0, b < ny, !closed[b * nx + a] else { continue }
                    let q = b * nx + a
                    closed[q] = true
                    fill[q] = max(e[q], fill[id])
                    parent[q] = id
                    heap.push(fill[q], q)
                }
            }
            var receiver = [Int](repeating: -1, count: n)
            for id in 0..<n {
                let i = id % nx, j = id / nx
                if i == 0 || j == 0 || i == nx - 1 || j == ny - 1 { continue }
                var best = -1
                var bestDrop = 0.0
                for nb in Field.neighbours {
                    let q = (j + nb.dj) * nx + (i + nb.di)
                    let drop = (fill[id] - fill[q]) / nb.dist
                    if drop > bestDrop { bestDrop = drop; best = q }
                }
                receiver[id] = best >= 0 ? best : parent[id]
            }
            var acc = [Int](repeating: 1, count: n)
            for id in order.reversed() where receiver[id] >= 0 { acc[receiver[id]] += acc[id] }
            accum = acc
            self.receiver = receiver
            channel = min(400, max(15, Int(Double(n) * 0.003)))

            // The cost of flying over a node.
            var c = [Double](repeating: 1, count: n)
            let margin = TerrainRoutes.edgeMarginM
            let width = Double(nx - 1) * step, height = Double(ny - 1) * step
            let logChannel = log(1 + Double(channel) * 4)
            for j in 0..<ny { for i in 0..<nx {
                let id = j * nx + i
                let x = Double(i) * step, y = Double(j) * step
                if min(min(x, width - x), min(y, height - y)) < margin { c[id] = .infinity; continue }
                let sf = s[id] / 0.2
                var v = 1 + 6 * sf * sf + 1.5 * min(rel[id] / 500, 1)
                let valley = min(1, log(1 + Double(acc[id])) / logChannel)
                v *= 1 - 0.5 * valley
                c[id] = v
            } }
            cost = c
        }

        func isChannel(_ id: Int) -> Bool { accum[id] >= channel }

        /// The cheapest node within `radius` of a point (ties: lowest id), or nil when all are blocked.
        func snap(_ p: SIMD2<Double>, radius: Double) -> Int? {
            let k = Int((radius / step).rounded(.up))
            let centre = node(near: p)
            let ci = centre % nx, cj = centre / nx
            var best: Int? = nil
            var bestScore = Double.infinity
            for j in max(0, cj - k)...min(ny - 1, cj + k) {
                for i in max(0, ci - k)...min(nx - 1, ci + k) {
                    let id = j * nx + i
                    guard cost[id].isFinite else { continue }
                    let d = point(id) - p
                    let dist = (d.x * d.x + d.y * d.y).squareRoot()
                    guard dist <= radius else { continue }
                    let score = cost[id] + 0.0004 * dist
                    if score < bestScore { bestScore = score; best = id }
                }
            }
            return best
        }

        /// The least-cost 8-neighbour path from `a` to `b` inside a window of nodes, as node ids, with its cost.
        func path(from a: Int, to b: Int, margin: Double) -> (nodes: [Int], cost: Double)? {
            guard cost[a].isFinite, cost[b].isFinite else { return nil }
            let m = Int((margin / step).rounded(.up))
            let i0 = max(0, min(a % nx, b % nx) - m), i1 = min(nx - 1, max(a % nx, b % nx) + m)
            let j0 = max(0, min(a / nx, b / nx) - m), j1 = min(ny - 1, max(a / nx, b / nx) + m)
            let w = i1 - i0 + 1, hgt = j1 - j0 + 1
            func local(_ id: Int) -> Int { (id / nx - j0) * w + (id % nx - i0) }
            var dist = [Double](repeating: .infinity, count: w * hgt)
            var from = [Int](repeating: -1, count: w * hgt)
            var heap = MinHeap()
            dist[local(a)] = 0
            heap.push(0, a)
            while let top = heap.pop() {
                let id = top.id
                if top.key > dist[local(id)] { continue }
                if id == b { break }
                let i = id % nx, j = id / nx
                for nb in Field.neighbours {
                    let ni = i + nb.di, nj = j + nb.dj
                    guard ni >= i0, ni <= i1, nj >= j0, nj <= j1 else { continue }
                    let q = nj * nx + ni
                    guard cost[q].isFinite else { continue }
                    let d = top.key + 0.5 * (cost[id] + cost[q]) * nb.dist * step
                    if d < dist[local(q)] {
                        dist[local(q)] = d
                        from[local(q)] = id
                        heap.push(d, q)
                    }
                }
            }
            guard dist[local(b)].isFinite else { return nil }
            var nodes = [b]
            var at = b
            while at != a { at = from[local(at)]; nodes.append(at) }
            return (nodes.reversed(), dist[local(b)])
        }
    }

    // MARK: Geometry helpers

    static func length(_ p: [SIMD2<Double>], closed: Bool) -> Double {
        guard p.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<p.count { total += simd_distance(p[i - 1], p[i]) }
        if closed { total += simd_distance(p[p.count - 1], p[0]) }
        return total
    }

    /// `count` points at equal arc length along a polyline (a loop when `closed`: the first point is not repeated; open:
    /// the first and last points are the ends).
    static func resample(_ p: [SIMD2<Double>], count: Int, closed: Bool) -> [SIMD2<Double>] {
        var pts = p
        if closed { pts.append(p[0]) }
        var cum = [0.0]
        for i in 1..<pts.count { cum.append(cum[i - 1] + simd_distance(pts[i - 1], pts[i])) }
        let total = cum[cum.count - 1]
        let steps = closed ? count : count - 1
        var out: [SIMD2<Double>] = []
        out.reserveCapacity(count)
        var j = 0
        for k in 0..<count {
            let s = total * Double(k) / Double(max(steps, 1))
            while j < cum.count - 2 && cum[j + 1] < s { j += 1 }
            let seg = cum[j + 1] - cum[j]
            let f = seg > 0 ? min(1, max(0, (s - cum[j]) / seg)) : 0
            out.append(pts[j] + (pts[j + 1] - pts[j]) * f)
        }
        return out
    }

    static func smooth(_ p: [SIMD2<Double>], rounds: Int, closed: Bool) -> [SIMD2<Double>] {
        var cur = p
        let n = p.count
        guard n >= 3 else { return p }
        for _ in 0..<rounds {
            var next = cur
            for i in 0..<n {
                if !closed && (i == 0 || i == n - 1) { continue }
                let a = cur[(i - 1 + n) % n], b = cur[i], c = cur[(i + 1) % n]
                next[i] = (a + 2 * b + c) * 0.25
            }
            cur = next
        }
        return cur
    }

    /// The tightest turn of a closed polyline of even spacing, as the circle through points `reach` metres either side of each.
    static func tightestRadius(_ p: [SIMD2<Double>], spacing: Double, reach: Double) -> Double {
        let n = p.count
        let k = max(1, Int((reach / spacing).rounded()))
        var best = Double.infinity
        for i in 0..<n {
            let a = p[((i - k) % n + n) % n], b = p[i], c = p[(i + k) % n]
            let ab = simd_distance(a, b), bc = simd_distance(b, c), ca = simd_distance(c, a)
            let u = b - a, v = c - a
            let area2 = abs(u.x * v.y - u.y * v.x)
            guard area2 > 1e-9 else { continue }
            best = min(best, ab * bc * ca / (2 * area2))
        }
        return best
    }

    /// The largest heading change, degrees, over a window of `reach` metres either side, along a polyline of even spacing.
    static func sharpestBend(_ p: [SIMD2<Double>], spacing: Double, reach: Double, closed: Bool) -> (degrees: Double, at: Int) {
        let n = p.count
        let k = max(1, Int((reach / spacing).rounded()))
        var worst = 0.0, at = 0
        let range = closed ? 0..<n : k..<max(k, n - k)
        for i in range {
            let a = p[((i - k) % n + n) % n], b = p[i], c = p[(i + k) % n]
            let u = b - a, v = c - b
            let lu = simd_length(u), lv = simd_length(v)
            guard lu > 0, lv > 0 else { continue }
            let cosine = min(1, max(-1, simd_dot(u, v) / (lu * lv)))
            let deg = acos(cosine) * 180 / .pi
            if deg > worst { worst = deg; at = i }
        }
        return (worst, at)
    }

    /// True when two closed polylines cross.
    static func crosses(_ a: [SIMD2<Double>], _ b: [SIMD2<Double>]) -> Bool {
        func side(_ p: SIMD2<Double>, _ q: SIMD2<Double>, _ r: SIMD2<Double>) -> Double {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        for i in 0..<a.count {
            let p = a[i], q = a[(i + 1) % a.count]
            for j in 0..<b.count {
                let r = b[j], s = b[(j + 1) % b.count]
                if side(p, q, r) * side(p, q, s) < 0 && side(r, s, p) * side(r, s, q) < 0 { return true }
            }
        }
        return false
    }

    // MARK: Loops

    struct Candidate {
        var seq: Int
        var smoothed: [SIMD2<Double>]   // 100 m points of the smoothed loop
        var lengthM: Double
        var score: Double
        var valleyShare: Double
        var centreElevation: Double
        var meanElevation: Double
    }

    static func candidates(_ f: Field) -> [Candidate] {
        let width = Double(f.nx - 1) * f.step, height = Double(f.ny - 1) * f.step
        var out: [Candidate] = []
        var seq = 0
        for radius in [1800.0, 2800.0, 3800.0] {
            let lo = edgeMarginM + radius * 0.9, hiE = width - lo, hiN = height - lo
            guard hiE > lo, hiN > lo else { continue }
            let latticeStep = max(2000.0, max(hiE - lo, hiN - lo) / 5)
            let countE = Int((hiE - lo) / latticeStep) + 1, countN = Int((hiN - lo) / latticeStep) + 1
            for phase in [0.0, 0.3926990817] {   // 0 and 22.5 degrees
                for cj in 0..<countN {
                    for ci in 0..<countE {
                        let centre = SIMD2(f.minEast + lo + Double(ci) * latticeStep, f.minNorth + lo + Double(cj) * latticeStep)
                        seq += 1
                        if let c = candidate(f, centre: centre, radius: radius, phase: phase, seq: seq) { out.append(c) }
                    }
                }
            }
        }
        out.sort { $0.score != $1.score ? $0.score < $1.score : $0.seq < $1.seq }
        return out
    }

    static func candidate(_ f: Field, centre: SIMD2<Double>, radius: Double, phase: Double, seq: Int) -> Candidate? {
        let anchorCount = radius < 2500 ? 6 : 8
        var anchors: [Int] = []
        for k in 0..<anchorCount {
            let a = phase + 2 * Double.pi * Double(k) / Double(anchorCount)
            let p = centre + SIMD2(cos(a), sin(a)) * radius
            guard let id = f.snap(p, radius: 0.3 * radius) else { return nil }
            if anchors.contains(id) { return nil }
            anchors.append(id)
        }
        var nodes: [Int] = []
        var cost = 0.0
        for k in 0..<anchorCount {
            guard let leg = f.path(from: anchors[k], to: anchors[(k + 1) % anchorCount], margin: 1500) else { return nil }
            nodes.append(contentsOf: leg.nodes.dropLast())
            cost += leg.cost
        }
        let raw = nodes.map { f.point($0) }
        let rawLength = length(raw, closed: true)
        guard rawLength >= minLoopM * 0.8, rawLength <= maxLoopM * 1.3 else { return nil }
        let count = max(24, Int((rawLength / 100).rounded()))
        // Smooth until no turn is tighter than 350 m (the aircraft's own is about 175 m at 80 kt and 45 degrees of bank).
        var smoothed = resample(raw, count: count, closed: true)
        var rounds = 0
        repeat {
            smoothed = smooth(smoothed, rounds: 10, closed: true)
            rounds += 10
        } while rounds < 400 && tightestRadius(smoothed, spacing: length(smoothed, closed: true) / Double(count), reach: 300) < 350
        let len = length(smoothed, closed: true)
        guard len >= minLoopM, len <= maxLoopM else { return nil }
        // No leg may come back near an earlier one: no crossing and no doubling back down the same valley.
        let n = smoothed.count
        for i in 0..<n {
            for j in (i + 1)..<n {
                let arc = Double(min(j - i, n - (j - i))) * len / Double(n)
                if arc > 800, simd_distance(smoothed[i], smoothed[j]) < 350 { return nil }
            }
        }
        var valleyPoints = 0, elevation = 0.0
        for p in smoothed {
            let id = f.node(near: p)
            if f.isChannel(id) { valleyPoints += 1 }
            elevation += f.elev[id]
        }
        return Candidate(seq: seq, smoothed: smoothed, lengthM: len, score: cost / rawLength,
                         valleyShare: Double(valleyPoints) / Double(n),
                         centreElevation: f.elev[f.node(near: centre)], meanElevation: elevation / Double(n))
    }

    // MARK: The canyon route (opt-in)

    struct CanyonShape {
        var candidate: Candidate
        /// The share of the loop's length that is the river leg.
        var legShare: Double
    }

    /// The main stem of the river, from its largest-flow node inside the edge margin upstream, always through the donor
    /// with the most flow (ties: the first in neighbour order). Downstream end first.
    static func riverStem(_ f: Field) -> [Int] {
        var start = -1
        for id in 0..<(f.nx * f.ny) where f.cost[id].isFinite {
            if start < 0 || f.accum[id] > f.accum[start] { start = id }
        }
        guard start >= 0 else { return [] }
        var stem = [start]
        var at = start
        while stem.count <= f.nx * f.ny {
            let i = at % f.nx, j = at / f.nx
            var best = -1
            for nb in Field.neighbours {
                let a = i + nb.di, b = j + nb.dj
                guard a >= 0, a < f.nx, b >= 0, b < f.ny else { continue }
                let q = b * f.nx + a
                guard f.receiver[q] == at, f.cost[q].isFinite else { continue }
                if best < 0 || f.accum[q] > f.accum[best] { best = q }
            }
            if best < 0 { break }
            stem.append(best)
            at = best
        }
        return stem
    }

    /// "Down the canyon and out over a rim": the river's main stem (less a stretch at each end) is the canyon leg; the
    /// return leg is the least-cost path between the leg's ends with every node within `canyonRingM` of the leg blocked
    /// (except the ground ahead of each end, where the loop turns), so it climbs out and comes back over other ground and the
    /// no-return rule holds. Smoothed as `candidate` does. Nil, with the reason, when no such loop is found.
    static func canyonCandidate(_ f: Field) -> (shape: CanyonShape?, why: String) {
        let stem = riverStem(f)
        let trim = Int((canyonTipTrimM / f.step).rounded(.up))
        guard stem.count > 2 * trim + 20 else { return (nil, "no river line") }
        var leg = Array(stem[trim..<(stem.count - trim)])
        // A river leg longer than `canyonLegMaxM` is cut at its upstream end.
        var legLength = 0.0
        for k in 1..<leg.count {
            legLength += simd_distance(f.point(leg[k - 1]), f.point(leg[k]))
            if legLength > canyonLegMaxM { leg = Array(leg[...k]); break }
        }
        guard leg.count > 20 else { return (nil, "river line too short") }
        var blocked = f
        let k = Int((canyonRingM / f.step).rounded(.up))
        for id in leg {
            let ci = id % f.nx, cj = id / f.nx
            for j in max(0, cj - k)...min(f.ny - 1, cj + k) {
                for i in max(0, ci - k)...min(f.nx - 1, ci + k) {
                    let d = f.point(j * f.nx + i) - f.point(id)
                    if d.x * d.x + d.y * d.y <= canyonRingM * canyonRingM { blocked.cost[j * f.nx + i] = .infinity }
                }
            }
        }
        // The ground ahead of each end of the leg is free: the loop turns there.
        for (end, inner) in [(leg[0], leg[10]), (leg[leg.count - 1], leg[leg.count - 11])] {
            let tip = f.point(end)
            var dir = tip - f.point(inner)
            dir /= max(simd_length(dir), 1e-9)
            let ci = end % f.nx, cj = end / f.nx
            for j in max(0, cj - k)...min(f.ny - 1, cj + k) {
                for i in max(0, ci - k)...min(f.nx - 1, ci + k) {
                    let id = j * f.nx + i
                    let d = f.point(id) - tip
                    if simd_dot(d, dir) > 0, d.x * d.x + d.y * d.y <= canyonRingM * canyonRingM { blocked.cost[id] = f.cost[id] }
                }
            }
            blocked.cost[end] = f.cost[end]
        }
        guard let back = blocked.path(from: leg[leg.count - 1], to: leg[0], margin: 1e6) else {
            return (nil, "no way back over the rim")
        }
        let nodes = leg + back.nodes.dropFirst().dropLast()
        let raw = nodes.map { f.point($0) }
        let rawLength = length(raw, closed: true)
        let rawLeg = length(leg.map { f.point($0) }, closed: false)
        guard rawLength >= canyonMinLoopM * 0.8, rawLength <= canyonMaxLoopM * 1.3 else {
            return (nil, "loop length out of range")
        }
        let count = max(24, Int((rawLength / 100).rounded()))
        var smoothed = resample(raw, count: count, closed: true)
        var rounds = 0
        repeat {
            smoothed = smooth(smoothed, rounds: 10, closed: true)
            rounds += 10
        } while rounds < 400 && tightestRadius(smoothed, spacing: length(smoothed, closed: true) / Double(count), reach: 300) < canyonSmoothRadiusM
        let len = length(smoothed, closed: true)
        guard len >= canyonMinLoopM, len <= canyonMaxLoopM else { return (nil, "loop length out of range") }
        guard tightestRadius(smoothed, spacing: len / Double(count), reach: 300) >= canyonSmoothRadiusM else { return (nil, "turns too tight") }
        let n = smoothed.count
        for i in 0..<n {
            for j in (i + 1)..<n {
                let arc = Double(min(j - i, n - (j - i))) * len / Double(n)
                if arc > 800, simd_distance(smoothed[i], smoothed[j]) < 350 { return (nil, "loop doubles back") }
            }
        }
        var valleyPoints = 0, elevation = 0.0
        for p in smoothed {
            let id = f.node(near: p)
            if f.isChannel(id) { valleyPoints += 1 }
            elevation += f.elev[id]
        }
        let c = Candidate(seq: 0, smoothed: smoothed, lengthM: len, score: 0, valleyShare: Double(valleyPoints) / Double(n),
                          centreElevation: 0, meanElevation: elevation / Double(n))
        return (CanyonShape(candidate: c, legShare: rawLeg / rawLength), "")
    }

    static func shapeName(_ c: Candidate) -> String {
        if c.valleyShare >= 0.35 { return "Valley loop" }
        if c.centreElevation < c.meanElevation - 60 { return "Basin circuit" }
        if c.centreElevation > c.meanElevation + 60 { return "Hill circuit" }
        return "Gentle loop"
    }

    /// A candidate as a route file: waypoints, altitudes, then `Route.prepared`. Nil when it cannot be made.
    static func routeFile(for c: Candidate, ground: Ground, ceiling: Double, canyon: Bool = false) -> RouteFile? {
        let count = canyon ? max(12, Int(c.lengthM / canyonWaypointM)) : min(40, max(12, Int(c.lengthM / 700)))
        guard c.lengthM / Double(count) >= minWaypointSpacingM else { return nil }
        let points = resample(c.smoothed, count: count, closed: true)
        func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        var wps = points.map { Waypoint(east: round1($0.x), north: round1($0.y), alt: 0, speedKt: speedKt) }
        // Each waypoint governs the stretch of the spline from halfway to the previous one to halfway to the next.
        let first = Route(file: RouteFile(name: "Valley", closed: true, waypoints: wps))
        let samples = first.samples
        guard samples.count > count * 4 else { return nil }
        var at = [Int](repeating: 0, count: count)
        var hint: Int? = nil
        for k in 0..<count {
            at[k] = first.nearestIndex(east: wps[k].east, north: wps[k].north, hint: hint, window: samples.count)
            hint = at[k]
        }
        // The nearest-sample indices must go round the loop once, in order; if not the shape is too tight to use.
        var wraps = 0
        for k in 0..<count where at[(k + 1) % count] < at[k] { wraps += 1 }
        guard wraps <= 1 else { return nil }
        var alt = [Double](repeating: 0, count: count)
        let total = samples.count
        for k in 0..<count {
            let prev = at[(k - 1 + count) % count], next = at[(k + 1) % count], me = at[k]
            func forward(_ a: Int, _ b: Int) -> Int { ((b - a) % total + total) % total }
            let back = forward(prev, me) / 2, ahead = forward(me, next) / 2
            var ground0 = 0.0
            var i = -back
            while i <= ahead {
                let s = samples[((me + i) % total + total) % total]
                ground0 = max(ground0, ground.maxWithin(SIMD2(s.east, s.north), radius: groundRadiusM))
                i += 5
            }
            alt[k] = ground0 + clearanceM
        }
        // Raise so no climb between neighbours is steeper than the gentle gradient.
        for _ in 0..<(2 * count) {
            var changed = false
            for k in 0..<count {
                for other in [(k + 1) % count, (k - 1 + count) % count] {
                    let d = simd_distance(points[k], points[other])
                    let need = alt[other] - climbGradient * d
                    if need > alt[k] + 1e-9 { alt[k] = need; changed = true }
                }
            }
            if !changed { break }
        }
        guard (alt.max() ?? .infinity) <= ceiling - 100 else { return nil }
        for k in 0..<count { wps[k].alt = (alt[k] * 10).rounded(.up) / 10 }
        let prepared = Route(file: RouteFile(name: "Valley", closed: true, waypoints: wps)).prepared(obstacles: ground)
        let finished = prepared.waypoints.map {
            Waypoint(east: round1($0.east), north: round1($0.north), alt: ($0.alt * 10).rounded(.up) / 10, speedKt: $0.speedKt)
        }
        return RouteFile(name: "Valley", closed: true, waypoints: finished)
    }

    struct Check {
        var ok: Bool
        var minClearanceM = 0.0
        var lengthM = 0.0
        var reason = ""
        var avoidanceEvents = 0
    }

    /// The checks a loop must pass before it is written: the file as written and as prepared, each flown headless.
    static func verify(_ file: RouteFile, ground: Ground, tuning: FlightTuning, extent: Manifest.Extent) -> Check {
        guard file.closed, file.waypoints.count >= 4 else { return Check(ok: false, reason: "too few waypoints") }
        let loaded = Route(file: file)
        guard loaded.count > 0 else { return Check(ok: false, reason: "no samples") }
        var check = Check(ok: false, lengthM: loaded.length)
        var clearance = Double.infinity
        var steepest = 0.0
        for (i, s) in loaded.samples.enumerated() {
            clearance = min(clearance, s.altitude - ground.maxWithin(SIMD2(s.east, s.north), radius: 25))
            if s.altitude > tuning.ceiling - 50 { check.reason = "above the ceiling"; return check }
            if s.radius < minRadiusM { check.reason = String(format: "turn radius %.0f m", s.radius); return check }
            let nextAlt = loaded.samples[(i + 1) % loaded.count].altitude
            steepest = max(steepest, abs(nextAlt - s.altitude) / loaded.spacing)
        }
        check.minClearanceM = clearance
        guard clearance >= minClearanceM else { check.reason = String(format: "clearance %.0f m", clearance); return check }
        guard steepest <= JoinBuilder.planGradient else { check.reason = String(format: "gradient %.2f", steepest); return check }
        for route in [loaded, loaded.prepared(obstacles: ground)] {
            let lap = route.length / max(route.samples[0].speed, 1)
            let runs = lap <= 380 ? 1 : Int((lap / 250).rounded(.up))
            let n = route.waypoints.count
            for run in 0..<runs {
                let shift = run * n / runs
                let rotated = Array(route.waypoints[shift...] + route.waypoints[..<shift])
                let flown = Route(file: RouteFile(name: file.name, closed: true, waypoints: rotated))
                let report = DryRun.fly(route: flown, obstacles: ground, extent: extent, tuning: tuning)
                check.avoidanceEvents += report.avoidanceEvents.count
                if report.nudges > 0 { check.reason = "\(report.nudges) nudges"; return check }
            }
        }
        check.ok = true
        return check
    }

    // MARK: Path graph

    static func pathGraph(_ f: Field) -> StreetGraph? {
        let width = Double(f.nx - 1) * f.step, height = Double(f.ny - 1) * f.step
        let lo = edgeMarginM + 300
        guard width - lo > lo, height - lo > lo else { return nil }
        let latticeStep = max(2000.0, max(width - 2 * lo, height - 2 * lo) / 11)
        let countE = Int((width - 2 * lo) / latticeStep) + 1, countN = Int((height - 2 * lo) / latticeStep) + 1
        var lattice = [Int?](repeating: nil, count: countE * countN)
        for cj in 0..<countN {
            for ci in 0..<countE {
                let p = SIMD2(f.minEast + lo + Double(ci) * latticeStep, f.minNorth + lo + Double(cj) * latticeStep)
                lattice[cj * countE + ci] = f.snap(p, radius: 0.25 * latticeStep)
            }
        }
        var stretches: [StreetStretch] = []
        var number = 0
        func add(_ a: Int?, _ b: Int?) {
            guard let a, let b, a != b, let leg = f.path(from: a, to: b, margin: 1500) else { return }
            let raw = leg.nodes.map { f.point($0) }
            let chord = simd_distance(raw[0], raw[raw.count - 1])
            let rawLength = length(raw, closed: false)
            guard chord >= minStretchM, rawLength <= 1.45 * chord else { return }
            let count = max(8, Int((rawLength / 50).rounded()) + 1)
            let line = smooth(resample(raw, count: count, closed: false), rounds: 40, closed: false)
            let spacing = length(line, closed: false) / Double(line.count - 1)
            // Cut at bends sharper than 35 degrees over 150 m either side.
            var cuts = [0]
            var from = 0
            while true {
                let part = Array(line[from...])
                let bend = sharpestBend(part, spacing: spacing, reach: 150, closed: false)
                if bend.degrees > 35 && bend.at > 0 { from += bend.at; cuts.append(from) } else { break }
            }
            cuts.append(line.count - 1)
            for q in 1..<cuts.count {
                var piece = Array(line[cuts[q - 1]...cuts[q]])
                var pieceLength = length(piece, closed: false)
                guard pieceLength >= minStretchM else { continue }
                // A piece longer than the limit is cut into equal parts.
                let parts = Int((pieceLength / maxStretchM).rounded(.up))
                let whole = piece
                for part in 0..<parts {
                    let a0 = Int(Double(whole.count - 1) * Double(part) / Double(parts))
                    let a1 = Int(Double(whole.count - 1) * Double(part + 1) / Double(parts))
                    piece = Array(whole[a0...a1])
                    pieceLength = length(piece, closed: false)
                    guard pieceLength >= minStretchM, piece.count >= 3 else { continue }
                    let dense = resample(piece, count: Int((pieceLength / graphSpacingM).rounded()) + 1, closed: false)
                    var onChannel = 0
                    var gradient = 0.0
                    for p in dense {
                        let id = f.node(near: p)
                        if f.isChannel(id) { onChannel += 1 }
                        gradient += f.slope[id]
                    }
                    guard gradient / Double(dense.count) <= 0.3 else { continue }
                    let valley = Double(onChannel) / Double(dense.count) >= 0.5
                    number += 1
                    let id = String(format: "%@-%03d", valley ? "valley" : "bench", number)
                    let flat = dense.flatMap { [($0.x * 100).rounded() / 100, ($0.y * 100).rounded() / 100] }
                    stretches.append(StreetStretch(id: id, streetClass: valley ? "valley" : "bench", names: [],
                                                   length: (length(dense, closed: false)).rounded(), points: flat))
                }
            }
        }
        for cj in 0..<countN {
            for ci in 0..<countE {
                if ci + 1 < countE { add(lattice[cj * countE + ci], lattice[cj * countE + ci + 1]) }
                if cj + 1 < countN { add(lattice[cj * countE + ci], lattice[(cj + 1) * countE + ci]) }
            }
        }
        guard !stretches.isEmpty else { return nil }
        return StreetGraph(format: 1, altitude: graphAltitudeM, spacing: graphSpacingM, stretches: stretches)
    }

    // MARK: Entry points

    static func generate(posts: UnsafePointer<Float>, rebase: Float, cols: Int, rows: Int, cellSizeM: Double,
                         minEast: Double, minNorth: Double, ceilingM: Double, canyon: Bool = false) -> Generated {
        var out = Generated()
        let width = Double(cols - 1) * cellSizeM, height = Double(rows - 1) * cellSizeM
        // A map this small has no room for a loop of 6 km inside the edge margin.
        guard width >= 7000, height >= 7000 else { return out }
        let ground = Ground(posts: posts, rebase: rebase, cols: cols, rows: rows, cellSizeM: cellSizeM,
                            minEast: minEast, minNorth: minNorth)
        let field = Field(posts: posts, rebase: rebase, cols: cols, rows: rows, cellSizeM: cellSizeM,
                          minEast: minEast, minNorth: minNorth)
        var tuning = FlightTuning()
        tuning.ceiling = ceilingM   // as FlightTuning.forMap does from the manifest's ceilingM
        let extent = Manifest.Extent(minEast: minEast, maxEast: minEast + width, minNorth: minNorth, maxNorth: minNorth + height)

        let all = candidates(field)
        out.candidates = all.count
        var kept: [[SIMD2<Double>]] = []
        var names: [String: Int] = [:]
        if canyon {
            // The canyon route comes first, and its line goes into `kept` so the valley routes do not copy or cross it.
            let made = canyonCandidate(field)
            if let shape = made.shape {
                if var file = routeFile(for: shape.candidate, ground: ground, ceiling: ceilingM, canyon: true) {
                    let check = verify(file, ground: ground, tuning: tuning, extent: extent)
                    if check.ok {
                        file.name = "Canyon run"
                        kept.append(shape.candidate.smoothed)
                        out.routes.append(PackedRoute(key: "canyon", name: "Canyon run", file: file,
                                                      lengthM: check.lengthM, minClearanceM: check.minClearanceM))
                    } else {
                        out.rejected["canyon: " + (check.reason.split(whereSeparator: \.isNumber).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "failed"), default: 0] += 1
                    }
                } else {
                    out.rejected["canyon: no waypoints (too tight or too high)", default: 0] += 1
                }
            } else {
                out.rejected["canyon: " + made.why, default: 0] += 1
            }
        }
        let valleyOffset = out.routes.count
        for c in all {
            if out.routes.count - valleyOffset >= maxRoutes || out.flown >= maxFlown { break }
            // Not a near copy of a loop already kept (at most 15% of it within 500 m of one), and not crossing one.
            let near = c.smoothed.filter { p in kept.contains { other in other.contains { simd_distance($0, p) < 500 } } }.count
            if !kept.isEmpty && Double(near) / Double(c.smoothed.count) > 0.15 { continue }
            if kept.contains(where: { crosses($0, c.smoothed) }) { continue }
            guard var file = routeFile(for: c, ground: ground, ceiling: ceilingM) else {
                out.rejected["no waypoints (too tight or too high)", default: 0] += 1
                continue
            }
            out.flown += 1
            let check = verify(file, ground: ground, tuning: tuning, extent: extent)
            guard check.ok else {
                let why = check.reason.split(whereSeparator: \.isNumber).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "failed"
                out.rejected[why, default: 0] += 1
                continue
            }
            var name = shapeName(c)
            names[name, default: 0] += 1
            if names[name]! > 1 { name += " \(names[name]!)" }
            file.name = name
            kept.append(c.smoothed)
            out.routes.append(PackedRoute(key: "valley-\(out.routes.count - valleyOffset + 1)", name: name, file: file,
                                          lengthM: check.lengthM, minClearanceM: check.minClearanceM))
        }
        out.graph = pathGraph(field)
        return out
    }

    /// Writes `routes/<key>.json` and `streets.json` (sorted keys, so the same map gives the same bytes), after removing the
    /// ones an earlier pack left.
    static func write(_ g: Generated, to directory: URL) throws {
        let fm = FileManager.default
        let routes = directory.appendingPathComponent("routes", isDirectory: true)
        try? fm.removeItem(at: routes)
        try? fm.removeItem(at: directory.appendingPathComponent(StreetGraph.fileName))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if !g.routes.isEmpty {
            try fm.createDirectory(at: routes, withIntermediateDirectories: true)
            for r in g.routes {
                try encoder.encode(r.file).write(to: routes.appendingPathComponent("\(r.key).json"), options: .atomic)
            }
        }
        if let graph = g.graph {
            let compact = JSONEncoder()
            compact.outputFormatting = [.sortedKeys]
            try compact.encode(graph).write(to: directory.appendingPathComponent(StreetGraph.fileName), options: .atomic)
        }
    }
}
