import Testing
@testable import GullfireKit

@Suite("Controller mapping")
struct ControllerMappingTests {
    // MARK: Sticks and the dead zone

    @Test func deadZoneCutsSmallStickValuesToZero() {
        let inside = PadMapping.axes(PadState(leftY: 0.14), invertPitch: false, mode: .advanced, dt: 0.1)
        #expect(inside.pitch == 0)
        let edge = PadMapping.axes(PadState(leftY: 0.15), invertPitch: false, mode: .advanced, dt: 0.1)
        #expect(edge.pitch != 0)
        let smallRoll = PadMapping.axes(PadState(leftX: -0.1), invertPitch: false, mode: .advanced, dt: 0.1)
        #expect(smallRoll.roll == 0)
        let roll = PadMapping.axes(PadState(leftX: 0.5), invertPitch: false, mode: .advanced, dt: 0.1)
        #expect(roll.roll == 0.5)
    }

    @Test func forwardStickPitchesTheNoseDownLikeW() {
        let forward = PadMapping.axes(PadState(leftY: 1), invertPitch: false, mode: .advanced, dt: 0.1)
        #expect(forward.pitch == -1)
        let back = PadMapping.axes(PadState(leftY: -1), invertPitch: false, mode: .advanced, dt: 0.1)
        #expect(back.pitch == 1)
    }

    @Test func invertPitchFlipsOnlyThePitchSign() {
        let inverted = PadMapping.axes(PadState(leftX: 0.5, leftY: 1), invertPitch: true, mode: .advanced, dt: 0.1)
        #expect(inverted.pitch == 1)
        #expect(inverted.roll == 0.5)
    }

    // MARK: Yaw and throttle

    @Test func shouldersYawAndCancelWhenBothAreHeld() {
        let right = PadMapping.axes(PadState(r1: 1), invertPitch: false, mode: .advanced, dt: 0.1)
        #expect(right.yaw == 1)
        let left = PadMapping.axes(PadState(l1: 1), invertPitch: false, mode: .advanced, dt: 0.1)
        #expect(left.yaw == -1)
        let both = PadMapping.axes(PadState(l1: 1, r1: 1), invertPitch: false, mode: .advanced, dt: 0.1)
        #expect(both.yaw == 0)
    }

    @Test func triggersChangeThrottleInAdvancedOnly() {
        let up = PadMapping.axes(PadState(r2: 1), invertPitch: false, mode: .advanced, dt: 0.5)
        #expect(abs(up.throttleDelta - 0.15) < 1e-9)
        let down = PadMapping.axes(PadState(l2: 1), invertPitch: false, mode: .advanced, dt: 0.5)
        #expect(abs(down.throttleDelta + 0.15) < 1e-9)
        let simpleUp = PadMapping.axes(PadState(r2: 1), invertPitch: false, mode: .simple, dt: 0.5)
        #expect(simpleUp.throttleDelta == 0)
        let simpleDown = PadMapping.axes(PadState(l2: 1), invertPitch: false, mode: .simple, dt: 0.5)
        #expect(simpleDown.throttleDelta == 0)
    }

    @Test func heldFlightAxesWorkInSimpleToo() {
        let simple = PadMapping.axes(PadState(leftX: 0.5, leftY: 1, r1: 1), invertPitch: false, mode: .simple, dt: 0.1)
        #expect(simple.roll == 0.5)
        #expect(simple.pitch == -1)
        #expect(simple.yaw == 1)
    }

    // MARK: Presses

    @Test func heldButtonGivesNoPressAndReleaseGivesNothing() {
        #expect(PadMapping.presses(now: [.cross], before: [.cross], mode: .advanced).isEmpty)
        #expect(PadMapping.presses(now: [.cross], before: [], mode: .advanced) == ["space"])
        #expect(PadMapping.presses(now: [], before: [.cross], mode: .advanced).isEmpty)
    }

    @Test func everyButtonMapsToItsActionAndEveryActionIsAKeyTheHandlerAnswersTo() {
        #expect(PadMapping.actions.count == PadButton.allCases.count)
        #expect(PadMapping.actions.count == 11)
        let expected: [PadButton: String] = [
            .cross: "space", .circle: "r", .square: "c", .triangle: "u",
            .dpadUp: "t", .dpadDown: "v", .dpadLeft: "tab", .dpadRight: "l",
            .options: "z", .create: "k", .touchpad: "h",
        ]
        #expect(PadMapping.actions == expected)
        for (button, action) in PadMapping.actions {
            #expect(KeyLegend.actionKeys.contains(action), "\(button) maps to \(action), not an action key")
            #expect(PadMapping.presses(now: [button], before: [], mode: .advanced) == [action])
        }
    }

    @Test func simpleBlocksSquareDpadUpAndDpadDownOnly() {
        let blocked: Set<PadButton> = [.square, .dpadUp, .dpadDown]
        for button in PadButton.allCases {
            let gives = PadMapping.presses(now: [button], before: [], mode: .simple)
            if blocked.contains(button) {
                #expect(gives.isEmpty, "\(button) should do nothing in Simple")
            } else {
                #expect(gives == [PadMapping.actions[button] ?? ""], "\(button) should work in Simple")
                #expect(ModeKeys.allows(key: PadMapping.actions[button] ?? "", mode: .simple))
            }
        }
        #expect(PadButton.allCases.filter { !PadMapping.presses(now: [$0], before: [], mode: .simple).isEmpty }.count == 8)
    }

    @Test func severalPressesComeInButtonOrder() {
        let presses = PadMapping.presses(now: [.touchpad, .cross, .dpadLeft], before: [], mode: .advanced)
        // PadButton.allCases order: cross, dpadLeft, touchpad.
        #expect(presses == ["space", "tab", "h"])
    }
}
