import Foundation

/// A DualSense button the flight answers to. The PS button is left to the system and is not here.
public enum PadButton: String, CaseIterable, Sendable {
    case cross, circle, square, triangle, dpadUp, dpadDown, dpadLeft, dpadRight, options, create, touchpad
}

/// One frame's controller state, read from GameController by the app.
public struct PadState: Equatable, Sendable {
    /// Left stick, -1...1. x right positive; y forward (stick pushed away) positive, GameController's sign.
    public var leftX: Double
    public var leftY: Double
    /// Shoulders and triggers, 0...1.
    public var l1: Double
    public var r1: Double
    public var l2: Double
    public var r2: Double
    public var buttons: Set<PadButton>

    public init(leftX: Double = 0, leftY: Double = 0, l1: Double = 0, r1: Double = 0, l2: Double = 0, r2: Double = 0,
                buttons: Set<PadButton> = []) {
        self.leftX = leftX
        self.leftY = leftY
        self.l1 = l1
        self.r1 = r1
        self.l2 = l2
        self.r2 = r2
        self.buttons = buttons
    }
}

/// Turns a DualSense's state into flight input and key presses. Pure: the app reads the controller and passes the state in.
public enum PadMapping {
    /// Per axis: a value with |v| below this counts as zero. Other values pass unchanged (no rescale).
    public static let deadZone = 0.15
    /// Throttle change per second at full trigger, the same rate as Shift and Ctrl.
    public static let throttleRate = 0.3

    /// Each button's action, named as the key handler names the key (`KeyLegend.actionKeys`).
    public static let actions: [PadButton: String] = [
        .cross: "space", .circle: "r", .square: "c", .triangle: "u",
        .dpadUp: "t", .dpadDown: "v", .dpadLeft: "tab", .dpadRight: "l",
        .options: "z", .create: "k", .touchpad: "h",
    ]

    /// The flight axes for one frame. Pitch is -1...1 (nose up positive, as in `ControlInput`), roll is right positive, yaw is right
    /// positive, and the throttle change is per frame.
    public struct Axes: Equatable, Sendable {
        public var pitch = 0.0, roll = 0.0, yaw = 0.0, throttleDelta = 0.0
    }

    /// Stick, shoulders and triggers for one frame.
    public static func axes(_ s: PadState, invertPitch: Bool, mode: GameMode, dt: Double) -> Axes {
        var pitch = -deadZoned(s.leftY)
        if invertPitch { pitch = -pitch }
        let roll = deadZoned(s.leftX)
        let yaw = s.r1 - s.l1
        let throttleDelta = ModeKeys.allows(key: "throttle", mode: mode) ? (s.r2 - s.l2) * throttleRate * dt : 0
        return Axes(pitch: clamped(pitch), roll: clamped(roll), yaw: clamped(yaw), throttleDelta: throttleDelta)
    }

    /// Buttons that went down since the last frame, as action names, once per press. In `PadButton.allCases` order.
    /// A button whose action the mode does not have (ModeKeys.allows) gives nothing.
    public static func presses(now: Set<PadButton>, before: Set<PadButton>, mode: GameMode) -> [String] {
        PadButton.allCases.compactMap { button -> String? in
            guard now.contains(button), !before.contains(button), let action = actions[button],
                  ModeKeys.allows(key: action, mode: mode) else { return nil }
            return action
        }
    }

    private static func deadZoned(_ value: Double) -> Double {
        abs(value) < deadZone ? 0 : value
    }

    private static func clamped(_ value: Double) -> Double {
        min(1, max(-1, value))
    }
}
