import Testing
@testable import GullfireKit

/// F1b (D-0091): the wait at the start spot counts seconds and ends at the limit, with each kind's way off the spot.
@Suite("Start wait (F1b, D-0091)")
struct StartWaitTests {
    @Test("the limit is one constant of 10 s")
    func limit() {
        #expect(StartWait.limitSeconds == 10)
        #expect(StartWait(target: .endless, began: 0, generation: 1).limit == 10)
    }

    @Test("before the limit the notice counts whole seconds")
    func counts() {
        var w = StartWait(target: .route(name: "Scenic"), began: 100, generation: 1)
        let r1 = w.tick(now: 100)
        #expect(r1 == .waiting(notice: "START: PLANNING THE WAY TO SCENIC · 0 S"))
        let r2 = w.tick(now: 107.9)
        #expect(r2 == .waiting(notice: "START: PLANNING THE WAY TO SCENIC · 7 S"))
        let r3 = w.tick(now: 109.99)
        #expect(r3 == .waiting(notice: "START: PLANNING THE WAY TO SCENIC · 9 S"))
        #expect(!w.isOver)
        // A clock that steps back never shows a negative count.
        #expect(w.seconds(at: 99) == 0)
    }

    @Test("each target's notice", arguments: [
        (StartWait.Target.route(name: "River"), "START: PLANNING THE WAY TO RIVER · 3 S"),
        (.plan(name: "Lakefront"), "START: PLANNING THE WAY TO LAKEFRONT · 3 S"),
        (.endless, "START: PLANNING THE WAY TO AN ENDLESS LOOP · 3 S"),
        (.streets, "START: READING THE STREETS · 3 S"),
    ])
    func notices(target: StartWait.Target, text: String) {
        #expect(StartWait(target: target, began: 0, generation: 1).notice(at: 3.5) == text)
    }

    @Test("at the limit the wait ends with the kind's fallback", arguments: [
        (StartWait.Target.route(name: "Scenic"), StartWait.Fallback.joinChosenRoute),
        (.plan(name: "Mine"), .joinNearestRoute),
        (.endless, .startEndless),
        (.streets, .startEndless),
    ])
    func fallback(target: StartWait.Target, expected: StartWait.Fallback) {
        var w = StartWait(target: target, began: 5, generation: 1)
        let r4 = w.tick(now: 15)
        #expect(r4 == .limitReached(expected))
        #expect(w.isOver)
        let r5 = w.tick(now: 16)
        #expect(r5 == .over)
    }

    @Test("a wait made before the first frame starts its clock at the first tick")
    func clockAtFirstTick() {
        var w = StartWait(target: .route(name: "Scenic"), began: nil, generation: 1)
        #expect(w.notice(at: 500) == "START: PLANNING THE WAY TO SCENIC · 0 S")
        let first = w.tick(now: 3)
        #expect(first == .waiting(notice: "START: PLANNING THE WAY TO SCENIC · 0 S"))
        #expect(w.began == 3)
        let later = w.tick(now: 12.9)
        #expect(later == .waiting(notice: "START: PLANNING THE WAY TO SCENIC · 9 S"))
        let limit = w.tick(now: 13)
        #expect(limit == .limitReached(.joinChosenRoute))
    }

    @Test("a shorter limit (the test hook) is honoured")
    func shortLimit() {
        var w = StartWait(target: .endless, began: 0, generation: 1, limit: 0.5)
        let r6 = w.tick(now: 0.4)
        #expect(r6 == .waiting(notice: "START: PLANNING THE WAY TO AN ENDLESS LOOP · 0 S"))
        let r7 = w.tick(now: 0.5)
        #expect(r7 == .limitReached(.startEndless))
    }

    @Test("a leg that comes in before the limit is taken and ends the wait")
    func takenBefore() {
        var w = StartWait(target: .route(name: "Scenic"), began: 0, generation: 4)
        _ = w.tick(now: 9)
        let r8 = w.takes(generation: 4)
        #expect(r8)
        #expect(w.isOver)
        let after = w.tick(now: 11)
        #expect(after == .over)   // no fallback after the leg was taken
    }

    @Test("a leg that comes in after the limit is dropped")
    func droppedAfter() {
        var w = StartWait(target: .plan(name: "Mine"), began: 0, generation: 4)
        let r9 = w.tick(now: 10)
        #expect(r9 == .limitReached(.joinNearestRoute))
        let r10 = w.takes(generation: 4)
        #expect(!r10)
    }

    @Test("another build's leg is never taken")
    func otherGeneration() {
        var w = StartWait(target: .route(name: "Scenic"), began: 0, generation: 4)
        let r11 = w.takes(generation: 3)
        #expect(!r11)
        #expect(!w.isOver)
    }

    @Test("a takeover ends the wait with no fallback, and a later leg is dropped")
    func takeover() {
        var w = StartWait(target: .route(name: "Scenic"), began: 0, generation: 2)
        let r12 = w.tick(now: 3, tookOver: true)
        #expect(r12 == .tookOver)
        let r13 = w.tick(now: 20)
        #expect(r13 == .over)
        let r14 = w.takes(generation: 2)
        #expect(!r14)
    }

    @Test("streets read, then planning, keep one clock")
    func streetsThenPlanning() {
        var w = StartWait(target: .streets, began: 0, generation: 1)
        let r15 = w.tick(now: 6)
        #expect(r15 == .waiting(notice: "START: READING THE STREETS · 6 S"))
        w = w.continued(as: .endless, generation: 2)
        let r16 = w.tick(now: 8)
        #expect(r16 == .waiting(notice: "START: PLANNING THE WAY TO AN ENDLESS LOOP · 8 S"))
        let r17 = w.tick(now: 10)
        #expect(r17 == .limitReached(.startEndless))
        let r18 = w.takes(generation: 2)
        #expect(!r18)
    }

    @Test("the limit notices say what happened", arguments: [
        (StartWait.Target.route(name: "Scenic"), "START: NOT PLANNED IN TIME — JOINING SCENIC"),
        (.plan(name: "Mine"), "START: PLAN NOT READY IN TIME — JOINING RIVER"),
        (.endless, "START: LOOP NOT READY IN TIME — STARTING ENDLESS"),
        (.streets, "START: STREETS NOT READ IN TIME — ENDLESS STARTS ONCE THEY ARE"),
    ])
    func limitNotices(target: StartWait.Target, text: String) {
        let joining = target == .route(name: "Scenic") ? "Scenic" : "River"
        #expect(StartWait(target: target, began: 0, generation: 1).limitNotice(joining: joining) == text)
    }
}
