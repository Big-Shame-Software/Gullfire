import AppKit
import GameController
import MetalKit
import GullfireKit
import QuartzCore

private func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
    min(max(x, lo), hi)
}

/// Held-key and modifier state. Keys are tracked from key-down and key-up, never from
/// key repeat, so a held key is one continuous input.
@MainActor
final class FlightInput {
    private(set) var held: Set<String> = []
    private var shift = false
    private var control = false
    /// Throttle is held, not set: Shift raises it and Control lowers it, 0.3 per second.
    var throttle = 0.5

    /// Mouse flight (J): the pointer drives roll and pitch, the scroll wheel the throttle.
    private var mouse = MouseFlight()
    /// The settings (sensitivity, invert pitch) are read from here each frame, so a change applies at once.
    weak var model: AppModel?
    /// True while the mouse is taken for flight. Turning it off discards the pending motion and centres the stick.
    var mouseOn = false {
        didSet {
            guard oldValue, !mouseOn else { return }
            mouseDX = 0
            mouseDY = 0
            mouseWheel = 0
            mouse.reset()
        }
    }
    private var mouseDX = 0.0
    private var mouseDY = 0.0
    private var mouseWheel = 0.0

    func keyDown(_ key: String) { held.insert(key) }
    func keyUp(_ key: String) { held.remove(key) }

    /// Releases every held key, so none stays stuck (the route picker opens with the keys up).
    func releaseAll() { held.removeAll() }

    func setModifiers(shift: Bool, control: Bool) {
        self.shift = shift
        self.control = control
    }

    /// Pointer and wheel motion since the last frame. Ignored while mouse flight is off.
    /// - Parameters:
    ///   - dx: pointer movement along x in points (right positive).
    ///   - dy: pointer movement along y in points (AppKit event sign: forward is negative).
    ///   - wheel: scroll input (positive raises throttle).
    func addMouse(dx: Double, dy: Double, wheel: Double) {
        guard mouseOn else { return }
        mouseDX += dx
        mouseDY += dy
        mouseWheel += wheel
    }

    /// The pilot's request for this frame: keyboard, plus the controller if one is connected.
    func control(dt: Double) -> ControlInput {
        var c = ControlInput()
        let up: Double = held.contains("s") ? 1 : 0
        let down: Double = held.contains("w") ? 1 : 0
        let right: Double = held.contains("d") ? 1 : 0
        let left: Double = held.contains("a") ? 1 : 0
        let yawRight: Double = held.contains("e") ? 1 : 0
        let yawLeft: Double = held.contains("q") ? 1 : 0
        c.pitch = up - down
        c.roll = right - left
        c.yaw = yawRight - yawLeft
        // Throttle by key is an Advanced key: in Simple, Shift and Ctrl held do nothing.
        let throttleKeys = ModeKeys.allows(key: "throttle", mode: model?.flightMode ?? .advanced)
        let raise: Double = shift && throttleKeys ? 0.3 * dt : 0
        let lower: Double = control && throttleKeys ? 0.3 * dt : 0
        throttle = clamp(throttle + raise - lower, 0, 1)
        if mouseOn {
            mouse.sensitivity = model?.mouseSensitivity ?? 1
            mouse.invertPitch = model?.mouseInvert ?? false
            let m = mouse.update(deltaX: mouseDX, deltaY: mouseDY, wheel: mouseWheel, dt: dt)
            mouseDX = 0
            mouseDY = 0
            mouseWheel = 0
            c.roll = clamp(c.roll + m.roll, -1, 1)
            c.pitch = clamp(c.pitch + m.pitch, -1, 1)
            throttle = clamp(throttle + m.throttleDelta, 0, 1)
        }
        c.throttle = throttle
        addController(to: &c, dt: dt)
        return c
    }

    // MARK: The game controller (G1, D-0114)

    /// The controller that flies: the current one, preferring a DualSense. Nil when none is connected.
    private var pad: GCController?
    /// The buttons held at the last frame, so a button acts once per press (`PadMapping.presses`).
    private var padHeld: Set<PadButton> = []
    /// The palette line colour last sent to the light bar, so it is set only when it changes.
    private var padLight: SIMD3<Float>?
    /// A button's action, through the same path as its key (`FlightMTKView.onAction`). Called between frames, as a key is.
    var onPadAction: ((String) -> Void)?
    /// True while the controller may fly: the window is key and no start screen, route picker or save panel is over the flight
    /// (the keys go nowhere else then either). Set by the flight view.
    var padAllowed: () -> Bool = { true }
    nonisolated(unsafe) private var padObservers: [NSObjectProtocol] = []

    /// Starts watching for controllers: connect, disconnect and the current one changing. Called once the model is set.
    func startController() {
        let names: [Notification.Name] = [.GCControllerDidConnect, .GCControllerDidDisconnect,
                                          .GCControllerDidBecomeCurrent, .GCControllerDidStopBeingCurrent]
        for name in names {
            padObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.choosePad() }
            })
        }
        choosePad()
    }

    deinit {
        for token in padObservers { NotificationCenter.default.removeObserver(token) }
    }

    /// Picks the controller to fly with: the current one if it is a DualSense, else any connected DualSense, else the current one,
    /// else the first with an extended gamepad. The key list names the DualSense's buttons only when a DualSense is chosen.
    private func choosePad() {
        let all = GCController.controllers().filter { $0.extendedGamepad != nil }
        let current = GCController.current.flatMap { $0.extendedGamepad != nil ? $0 : nil }
        let chosen: GCController?
        if let current, current.extendedGamepad is GCDualSenseGamepad {
            chosen = current
        } else if let dualSense = all.first(where: { $0.extendedGamepad is GCDualSenseGamepad }) {
            chosen = dualSense
        } else {
            chosen = current ?? all.first
        }
        if chosen !== pad {
            pad = chosen
            padLight = nil
            // A button already held when the controller is chosen does not act until it is pressed again.
            padHeld = chosen?.extendedGamepad.map { Self.state(of: $0).buttons } ?? []
            if let gamepad = chosen?.extendedGamepad { Self.keepButtonsFromSystem(gamepad) }
        }
        var dualSense = chosen?.extendedGamepad is GCDualSenseGamepad
        #if DEBUG
        // Capture builds: GULLFIRE_FAKE_PAD=1 shows the key list as with a DualSense, for the headless still (no controller needed).
        if ProcessInfo.processInfo.environment["GULLFIRE_FAKE_PAD"] == "1" { dualSense = true }
        #endif
        if model?.padLegend != dualSense { model?.padLegend = dualSense }
    }

    /// The buttons the flight uses do not also do the system's thing (Create takes no screenshot). The PS button stays the system's.
    private static func keepButtonsFromSystem(_ gamepad: GCExtendedGamepad) {
        var elements: [GCControllerElement] = [
            gamepad.buttonA, gamepad.buttonB, gamepad.buttonX, gamepad.buttonY, gamepad.dpad,
            gamepad.leftShoulder, gamepad.rightShoulder, gamepad.leftTrigger, gamepad.rightTrigger,
            gamepad.leftThumbstick, gamepad.buttonMenu,
        ]
        if let options = gamepad.buttonOptions { elements.append(options) }
        if let dualSense = gamepad as? GCDualSenseGamepad { elements.append(dualSense.touchpadButton) }
        for element in elements where element.preferredSystemGestureState != .disabled {
            element.preferredSystemGestureState = .disabled
        }
    }

    /// This frame's controller state, as `PadMapping` reads it. Cross, Circle, Square and Triangle are the extended gamepad's
    /// A, B, X and Y; Options is its menu button and Create its options button.
    private static func state(of gamepad: GCExtendedGamepad) -> PadState {
        var buttons: Set<PadButton> = []
        let pressed: [(PadButton, GCControllerButtonInput?)] = [
            (.cross, gamepad.buttonA), (.circle, gamepad.buttonB), (.square, gamepad.buttonX), (.triangle, gamepad.buttonY),
            (.dpadUp, gamepad.dpad.up), (.dpadDown, gamepad.dpad.down), (.dpadLeft, gamepad.dpad.left),
            (.dpadRight, gamepad.dpad.right), (.options, gamepad.buttonMenu), (.create, gamepad.buttonOptions),
            (.touchpad, (gamepad as? GCDualSenseGamepad)?.touchpadButton),
        ]
        for (button, input) in pressed where input?.isPressed == true { buttons.insert(button) }
        return PadState(leftX: Double(gamepad.leftThumbstick.xAxis.value), leftY: Double(gamepad.leftThumbstick.yAxis.value),
                        l1: Double(gamepad.leftShoulder.value), r1: Double(gamepad.rightShoulder.value),
                        l2: Double(gamepad.leftTrigger.value), r2: Double(gamepad.rightTrigger.value), buttons: buttons)
    }

    /// The controller, polled once per frame: the left stick pitch (forward is nose down, as W; the Invert pitch setting flips it)
    /// and roll, L1 R1 yaw, L2 R2 throttle (Advanced only), and each button once per press. The light bar takes the palette's
    /// line colour. UNVERIFIED on hardware (no controller has been tested).
    private func addController(to c: inout ControlInput, dt: Double) {
        guard let pad, let gamepad = pad.extendedGamepad else { return }
        if let light = pad.light, let line = model?.palette.line, line != padLight {
            light.color = GCColor(red: line.x, green: line.y, blue: line.z)
            padLight = line
        }
        let s = Self.state(of: gamepad)
        guard padAllowed() else {
            // Nothing flies or acts; a button held now does not act when the window comes back.
            padHeld = s.buttons
            return
        }
        let mode = model?.flightMode ?? .advanced
        let axes = PadMapping.axes(s, invertPitch: model?.mouseInvert ?? false, mode: mode, dt: dt)
        c.pitch = clamp(c.pitch + axes.pitch, -1, 1)
        c.roll = clamp(c.roll + axes.roll, -1, 1)
        c.yaw = clamp(c.yaw + axes.yaw, -1, 1)
        throttle = clamp(throttle + axes.throttleDelta, 0, 1)
        c.throttle = throttle
        let actions = PadMapping.presses(now: s.buttons, before: padHeld, mode: mode)
        padHeld = s.buttons
        if !actions.isEmpty {
            // After this frame, as a key press would arrive: an action never changes the flight in the middle of a frame.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    for name in actions { self?.onPadAction?(name) }
                }
            }
        }
    }
}

/// What the route picker does with a key while it is open (Shift-C opens it; every other key goes to the picker).
enum RoutePickerKey: Equatable {
    case open
    /// Printable text, typed into the filter.
    case type(String)
    case deleteBackward
    case up
    case down
    case choose
    case close
    /// ⌘⌫ on a saved plan: ask whether to move it to the Trash (Return then moves it, Esc keeps it).
    case askDelete
}

/// What the SAVE PLAN panel does with a key while it is open (⌘S opens it; every other key goes to the panel).
enum SavePlanKey: Equatable {
    /// Printable text, typed into the name.
    case type(String)
    case deleteBackward
    case confirm
    case escape
}

/// The Metal view, and the window's first responder, so it receives the flight keys.
final class FlightMTKView: MTKView {
    var input: FlightInput?
    /// Holds the `mouseFlight` flag the HUD shows.
    weak var model: AppModel?
    /// Keys that are not held controls (KeyLegend.actionKeys).
    var onAction: ((String) -> Void)?
    /// The route picker's keys, and Shift-C that opens it (see RoutePickerKey).
    var onPicker: ((RoutePickerKey) -> Void)?
    /// The SAVE PLAN panel's keys (see SavePlanKey).
    var onSavePlan: ((SavePlanKey) -> Void)?
    /// Click to fly: a click's place as a share of the view (x from the left, y from the top). True when it was on the corner map and
    /// was handled.
    var onCornerClick: ((CGPoint, PlanKey.Click) -> Bool)?

    /// Observers that give the mouse back: window lost key, app resigned active, app quitting, window gone.
    private var releaseObservers: [NSObjectProtocol] = []

    /// Mouse flight is on. The input owns this state.
    private var mouseOn: Bool { input?.mouseOn ?? false }

    override var acceptsFirstResponder: Bool { true }

    /// Called when the view joins a window, so the app can install its occlusion pause then.
    var onWindowChange: (() -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeReleaseEvents()
        onWindowChange?()
    }

    /// Watches the events that must give the mouse back. Replaces the observers of any earlier window.
    private func observeReleaseEvents() {
        for token in releaseObservers { NotificationCenter.default.removeObserver(token) }
        releaseObservers = []
        guard let window else {
            releaseMouse()   // left its window: the mouse must not stay taken
            return
        }
        releaseObservers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseMouse() }
        })
        releaseObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseMouse() }
        })
        releaseObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseMouse() }
        })
    }

    /// J: take the mouse for flight, or give it back.
    func toggleMouse() {
        if mouseOn { releaseMouse() } else { takeMouse() }
    }

    /// Takes the mouse: the pointer is hidden and frozen, and its motion becomes flight input.
    /// Does nothing if it is already taken, so hide and unhide stay balanced.
    private func takeMouse() {
        guard !mouseOn, let input else { return }
        CGAssociateMouseAndMouseCursorPosition(0)
        NSCursor.hide()
        window?.acceptsMouseMovedEvents = true
        input.mouseOn = true
        model?.mouseFlight = true
    }

    /// Gives the mouse back: the pointer shows and moves freely again. Idempotent; does nothing unless
    /// mouse flight is on. Called by Esc, by losing key window or app focus, by quitting, and by leaving the window.
    func releaseMouse() {
        guard mouseOn else { return }
        input?.mouseOn = false
        model?.mouseFlight = false
        window?.acceptsMouseMovedEvents = false
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
    }

    /// The start screen is over the flight (S1b): the flight takes no keys, mouse or scroll until Esc brings it back. The screen
    /// handles its own keys; ⌘ keys go to the menus.
    private var screenOver: Bool { model?.startScreen != nil }

    override func keyDown(with event: NSEvent) {
        if screenOver { return }
        // While the SAVE PLAN panel is open, every key goes to it; while the route picker is open, every key goes to that. None reaches the flight.
        if model?.savePlan != nil {
            savePlanKeyDown(event)
            return
        }
        if model?.routePicker != nil {
            pickerKeyDown(event)
            return
        }
        // The L panel (L1): Tab and ↓ move down, Shift-Tab and ↑ up, Space flips the selected switch, Esc closes it (L also
        // does, below). Every other key flies as usual, with the panel open.
        if model?.labelPanel != nil, !event.modifierFlags.contains(.command) {
            // With ⌃ or ⌥ the panel's keys do nothing (consumed), as elsewhere in the flight view.
            let plainKey = !event.modifierFlags.contains(.control) && !event.modifierFlags.contains(.option)
            if !plainKey, [48, 125, 126, 49, 53].contains(event.keyCode) { return }
            switch event.keyCode {
            case 48: model?.flight?.labelPanelMove(by: event.modifierFlags.contains(.shift) ? -1 : 1); return
            case 125: model?.flight?.labelPanelMove(by: 1); return
            case 126: model?.flight?.labelPanelMove(by: -1); return
            case 49: if !event.isARepeat { model?.flight?.labelPanelFlip() }; return
            case 53: model?.labelPanel = nil; return
            default: break
            }
        }
        // Esc backs out one step: it gives the mouse back when mouse flight has it, else leaves the full map (M2b).
        // It never leaves full screen. It is in both modes, so it goes round the mode's key table.
        if event.keyCode == 53 {
            // A held Esc backs out one step only: its repeats do nothing.
            if mouseOn { releaseMouse() } else if !event.isARepeat { onAction?("escape") }
            return
        }
        guard !event.isARepeat else { return }   // key repeat is ignored; held keys come from key-down/up
        let flags = event.modifierFlags
        // A key the flight's mode does not have does nothing, and is consumed (ModeKeys is the one table, here and in the menus).
        let mode = model?.flightMode ?? .advanced
        func act(_ name: String) {
            if ModeKeys.allows(key: name, mode: mode) { onAction?(name) }
        }
        // Backspace removes the plan's last point; ⌘Backspace clears the plan; with ⌃ or ⌥ it does nothing. Consumed always.
        if PlanKey.isBackspace(event.keyCode) {
            if PlanKey.clearsPlan(keyCode: event.keyCode, command: flags.contains(.command), control: flags.contains(.control),
                                  option: flags.contains(.option)) {
                act("cmd-backspace")
            } else if PlanKey.removesPoint(keyCode: event.keyCode, command: flags.contains(.command),
                                           control: flags.contains(.control), option: flags.contains(.option)) {
                act("backspace")
            }
            return
        }
        // O toggles Loop; with ⌘, ⌃ or ⌥ it does nothing (⌘O is Start Screen…, a menu command that never reaches here).
        if LoopKey.isLoopKey(event.charactersIgnoringModifiers?.lowercased() ?? "") {
            if LoopKey.toggles(key: "o", command: flags.contains(.command), control: flags.contains(.control), option: flags.contains(.option)) {
                act("o")
            }
            return
        }
        // Shift-C opens the route picker; plain C still steps the route (through onAction).
        if PickerKey.opens(key: event.charactersIgnoringModifiers?.lowercased() ?? "", shift: flags.contains(.shift),
                           command: flags.contains(.command), control: flags.contains(.control),
                           option: flags.contains(.option)) {
            if ModeKeys.allows(key: "shift-c", mode: mode) { onPicker?(.open) }
            return
        }
        if event.keyCode == 49 { act("space"); return }
        // Tab steps the corner map. It is consumed here, so the window's key-view loop never sees it.
        if event.keyCode == CornerMapKey.tabKeyCode {
            let flags = event.modifierFlags
            if CornerMapKey.stepsMap(keyCode: event.keyCode, command: flags.contains(.command),
                                     control: flags.contains(.control), option: flags.contains(.option),
                                     shift: flags.contains(.shift)) {
                act("tab")
            } else if CornerMapKey.switchesSize(keyCode: event.keyCode, command: flags.contains(.command),
                                                control: flags.contains(.control), option: flags.contains(.option),
                                                shift: flags.contains(.shift)) {
                act("shift-tab")
            }
            return
        }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // L opens or closes the label panel (L1); with ⌘, ⌃ or ⌥ it does nothing (the key is consumed, so no menu or action sees it as L).
        if LabelKey.isLabelKey(key) {
            let flags = event.modifierFlags
            if LabelKey.stepsLabels(key: key, command: flags.contains(.command), control: flags.contains(.control),
                                    option: flags.contains(.option)) {
                act("l")
            }
            return
        }
        // Z pauses the flight; with ⌘, ⌃ or ⌥ it does nothing (consumed either way, as L is).
        if PauseKey.isPauseKey(key) {
            let flags = event.modifierFlags
            if PauseKey.pauses(key: key, command: flags.contains(.command), control: flags.contains(.control),
                               option: flags.contains(.option)) {
                act("z")
            }
            return
        }
        // A key with ⌘ that no handler above took is a menu command's (⌘S with Save Plan off, say): never a flight key, so it
        // cannot start a held key (S is pitch) whose key-up AppKit would not send.
        if event.modifierFlags.contains(.command) { return }
        if KeyLegend.heldKeys.contains(key) {
            if ModeKeys.allows(key: key, mode: mode) { input?.keyDown(key) }
        } else if !key.isEmpty {
            act(key)
        }
    }

    override func keyUp(with event: NSEvent) {
        if screenOver { return }
        // The flight input ignores key-up while the route picker is open (its keys were released when it opened).
        guard model?.routePicker == nil, model?.savePlan == nil else { return }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        input?.keyUp(key)
    }

    /// A key while the route picker is open: its navigation keys, or printable text for the filter. Keys with ⌘, ⌃ or ⌥
    /// type nothing, and control characters (Tab, the function keys) are dropped.
    private func pickerKeyDown(_ event: NSEvent) {
        switch event.keyCode {
        case 53: onPicker?(.close)
        case 36, 76: onPicker?(.choose)
        case 51:
            // ⌘⌫ asks about moving the selected saved plan to the Trash; Backspace with ⌃ or ⌥ as well does nothing there.
            let flags = event.modifierFlags
            if flags.contains(.command) {
                if !flags.contains(.control), !flags.contains(.option) { onPicker?(.askDelete) }
            } else {
                onPicker?(.deleteBackward)
            }
        case 126: onPicker?(.up)
        case 125: onPicker?(.down)
        default:
            if let text = Self.typedText(event) { onPicker?(.type(text)) }
        }
    }

    /// A key while the SAVE PLAN panel is open: Return saves, Esc closes (or goes back), Backspace and printable text edit the name.
    /// Every other key does nothing, and none reaches the flight.
    private func savePlanKeyDown(_ event: NSEvent) {
        switch event.keyCode {
        case 53: onSavePlan?(.escape)
        case 36, 76: onSavePlan?(.confirm)
        case 51:
            let flags = event.modifierFlags
            if !flags.contains(.command), !flags.contains(.control), !flags.contains(.option) { onSavePlan?(.deleteBackward) }
        default:
            if let text = Self.typedText(event) { onSavePlan?(.type(text)) }
        }
    }

    /// The printable text of a key press, or nil: none with ⌘, ⌃ or ⌥, and control characters (Tab, the function keys) are dropped.
    private static func typedText(_ event: NSEvent) -> String? {
        let flags = event.modifierFlags
        guard !flags.contains(.command), !flags.contains(.control), !flags.contains(.option) else { return nil }
        let text = (event.characters ?? "").filter { ch in
            ch.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }
        }
        return text.isEmpty ? nil : text
    }

    override func flagsChanged(with event: NSEvent) {
        if screenOver { return }
        input?.setModifiers(shift: event.modifierFlags.contains(.shift),
                            control: event.modifierFlags.contains(.control))
    }

    override func mouseMoved(with event: NSEvent) { addMouse(event) }

    override func mouseDown(with event: NSEvent) {
        if screenOver { return }
        // Click to fly: a click on the corner map (not while the mouse is taken for flight, which J does) goes to the renderer,
        // which flies straight to the point (Shift-click adds one to the plan). A click anywhere else is what it always was.
        if !mouseOn, bounds.width > 0, bounds.height > 0 {
            let p = convert(event.locationInWindow, from: nil)
            let f = event.modifierFlags
            let kind = PlanKey.click(shift: f.contains(.shift), command: f.contains(.command), control: f.contains(.control), option: f.contains(.option))
            if onCornerClick?(CGPoint(x: Double(p.x) / Double(bounds.width), y: 1 - Double(p.y) / Double(bounds.height)), kind) == true { return }
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) { addMouse(event) }
    override func rightMouseDragged(with event: NSEvent) { addMouse(event) }
    override func otherMouseDragged(with event: NSEvent) { addMouse(event) }

    override func scrollWheel(with event: NSEvent) {
        if screenOver { return }
        // Trackpads report many small precise deltas; scale them down to the wheel's size.
        guard model?.routePicker == nil, model?.savePlan == nil else { return }
        let wheel = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.1 : event.scrollingDeltaY
        input?.addMouse(dx: 0, dy: 0, wheel: Double(wheel))
    }

    private func addMouse(_ event: NSEvent) {
        if screenOver { return }
        guard model?.routePicker == nil, model?.savePlan == nil else { return }   // a panel is open: the mouse doesn't fly
        input?.addMouse(dx: Double(event.deltaX), dy: Double(event.deltaY), wheel: 0)
    }
}
