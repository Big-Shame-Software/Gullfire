import AppKit
import GullfireKit
import SwiftUI

/// The start screen's look: mockup 02 of the M1 deck (D-0070), as measured from its pixels. Plain Menlo, mixed case, flat green on
/// near-black; no glow, no scan lines, no film names, logos or lettering.
enum Console {
    static let background = Color(red: 0x06 / 255, green: 0x0C / 255, blue: 0x09 / 255)
    static let panel = Color(red: 0x0A / 255, green: 0x17 / 255, blue: 0x10 / 255)
    static let border = Color(red: 0x37 / 255, green: 0x57 / 255, blue: 0x46 / 255)
    static let ink = Color(red: 0x81 / 255, green: 0xFF / 255, blue: 0xA4 / 255)
    static let title = Color(red: 0xDA / 255, green: 0xFF / 255, blue: 0xE5 / 255)
    static let text = Color(red: 0xC9 / 255, green: 0xEE / 255, blue: 0xD4 / 255)
    static let dim = Color(red: 0x86 / 255, green: 0xB0 / 255, blue: 0x95 / 255)
    static let selected = Color(red: 0x13 / 255, green: 0x33 / 255, blue: 0x21 / 255)
    /// The map's ink in the preview, as the corner map's.
    static let map = Color(red: 0x5F / 255, green: 0xBD / 255, blue: 0x7A / 255)

    static func font(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "Menlo-Bold" : "Menlo", size: size)
    }

    /// The console is laid out on the mockup's 1600 × 1000 and scaled to the window, letterboxed in the background colour.
    static let size = CGSize(width: 1600, height: 1000)
}

/// Country is chosen with no Country maps yet: the MAP field, the middle column and the spot line say so.
private extension StartScreen {
    var showsNoCountryMaps: Bool { maps.isEmpty && family == .country }
}

/// The start screen (S1a): shown at launch and from Flight ▸ Start Screen… (⌘O). The state and the keys are `StartScreen`
/// (GullfireKit); this view draws them and forwards keys and clicks to the model.
struct StartScreenView: View {
    @Bindable var model: AppModel
    @State private var keyMonitor: Any?
    /// The window the screen is in: keys typed in any other window (Settings, About, an open panel) are left alone.
    @State private var host = WindowHolder()

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / Console.size.width, geo.size.height / Console.size.height)
            ZStack {
                if let screen = model.startScreen {
                    StartConsole(model: model, screen: screen)
                        .frame(width: Console.size.width, height: Console.size.height)
                        .scaleEffect(scale)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        // The console stays below the title bar; only the colour runs under it. The keys drive it, so no system focus rings.
        .background(Console.background.ignoresSafeArea())
        .background(WindowReader(holder: host))
        .focusEffectDisabled()
        .onAppear {
            installKeys()
            #if DEBUG
            StartScreenHook.run(model: model)
            #endif
        }
        .onDisappear { removeKeys() }
    }

    /// The keys go to the screen while it shows, over a paused flight too (the flight's view never sees them). ⌘ keys go on to the menus (⌘O is Start Screen…, which on the screen goes to the
    /// MAP field; ⌘Q quits).
    private func installKeys() {
        guard keyMonitor == nil else { return }
        let holder = host
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                let window = event.window
                guard model.startScreen != nil, let window, window === holder.window,
                      window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
                // The LANDMARKS list (P1b) takes every key while it is open.
                // The MAP menu, opened by a click while the list is open, takes the keys back: the list closes.
                if model.startLandmarks != nil, model.startMapMenuOpen { model.startLandmarks = nil }
                if model.startLandmarks != nil { return Self.landmarksKeyDown(event, model: model) }
                if event.modifierFlags.contains(.command) { return false }
                // L opens the list, unless the heading step is on (then L is not a start-screen key, as before).
                if Self.isLandmarksKey(event) {
                    guard let screen = model.startScreen, !screen.inHeadingStep else { return false }
                    model.openStartLandmarks()
                    return true
                }
                guard let key = Self.key(for: event) else { return false }
                if model.startMapMenuOpen, key == .escape { model.startMapMenuOpen = false; return true }
                model.startMapMenuOpen = false
                model.startKey(key)
                return true
            }
            return handled ? nil : event
        }
    }

    /// L with no modifiers.
    @MainActor
    private static func isLandmarksKey(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            && event.charactersIgnoringModifiers?.lowercased() == "l"
    }

    /// A key-down while the LANDMARKS list is open: the list gets it, and it is consumed (true), except ⌘ keys other than ⌘V,
    /// which go on to the menus (false). ⌘V pastes into a typed line only; the line breaks and tabs become spaces.
    @MainActor
    private static func landmarksKeyDown(_ event: NSEvent, model: AppModel) -> Bool {
        let flags = event.modifierFlags
        let isPaste = flags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "v"
        if flags.contains(.command) && !isPaste { return false }
        if isPaste {
            if model.startLandmarks?.isTyping == true, let pasted = NSPasteboard.general.string(forType: .string) {
                let flat = String(String.UnicodeScalarView(pasted.unicodeScalars.map { (u: Unicode.Scalar) -> Unicode.Scalar in
                    u == "\n" || u == "\r" || u == "\t" ? " " : u
                }))
                model.startLandmarksKey(.text(flat))
            }
            return true
        }
        switch event.keyCode {
        case 53: model.startLandmarksKey(.escape)
        case 36, 76: model.startLandmarksKey(.returnKey)
        case 51: model.startLandmarksKey(.deleteBackward)
        case 126: model.startLandmarksKey(.up)
        case 125: model.startLandmarksKey(.down)
        default:
            // Printable text only (as `FlightInput.typedText`): arrows, Tab and the function keys give nothing.
            // ⌃ gives no text; ⌥ may compose a character (é, ü), which the filter below keeps.
            if flags.contains(.control) { return true }
            let text = (event.characters ?? "").filter { ch in
                ch.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }
            }
            if !text.isEmpty { model.startLandmarksKey(.text(text)) }
        }
        return true
    }

    private func removeKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// The screen's key for a key-down, or nil for a key it doesn't use.
    nonisolated static func key(for event: NSEvent) -> StartScreen.Key? {
        switch event.keyCode {
        case 126: return .up
        case 125: return .down
        case 123: return .left
        case 124: return .right
        case 48: return event.modifierFlags.contains(.shift) ? .backTab : .tab
        case 36, 76: return .returnKey
        case 53: return .escape
        default:
            guard let c = event.charactersIgnoringModifiers?.lowercased().first, "sakxt".contains(c) else { return nil }
            return .character(c)
        }
    }
}

/// Holds the start screen's window, read by `WindowReader`.
@MainActor
final class WindowHolder {
    weak var window: NSWindow?
}

/// Puts the window it is in into a holder (a SwiftUI view has no window of its own to ask).
struct WindowReader: NSViewRepresentable {
    let holder: WindowHolder
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { holder.window = view.window }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { holder.window = view.window }
    }
}

/// The console at the mockup's size.
struct StartConsole: View {
    let model: AppModel
    let screen: StartScreen

    private var mapName: String {
        screen.maps.indices.contains(screen.mapIndex) ? screen.maps[screen.mapIndex] : ""
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Console.background
            // Header.
            Text("GULLFIRE").font(Console.font(17, bold: true)).foregroundStyle(Console.ink)
                .position(x: 54 + 44, y: 45)
            Text(mapName.uppercased()).font(Console.font(14)).foregroundStyle(Console.dim)
                .frame(width: 700, alignment: .trailing).position(x: 1546 - 350, y: 45)
            Rectangle().fill(Console.border).frame(width: 1492, height: 1).position(x: 800, y: 72)
            Text("Flight console").font(Console.font(46, bold: true)).foregroundStyle(Console.title)
                .frame(width: 700, alignment: .leading).position(x: 54 + 350, y: 120)
            Text("START SCREEN").font(Console.font(14)).foregroundStyle(Console.dim)
                .frame(width: 300, alignment: .trailing).position(x: 1546 - 150, y: 127)

            StartLeftColumn(model: model, screen: screen)
                .frame(width: 354, height: 718).position(x: 54 + 177, y: 175 + 359)
            StartMiddleColumn(model: model, screen: screen)
                .frame(width: 762, height: 718).position(x: 428 + 381, y: 175 + 359)
            StartRightColumn(model: model, screen: screen)
                .frame(width: 337, height: 718).position(x: 1210 + 168.5, y: 175 + 359)

            // Foot: the keys.
            Rectangle().fill(Console.border).frame(width: 1492, height: 1).position(x: 800, y: 928)
            HStack(spacing: 28) {
                if screen.inHeadingStep {
                    // The heading step (F1b): only its own keys work, and the foot says which.
                    FootKey(key: "← →", label: "Turn 15°")
                    FootKey(key: "↵", label: "Keep heading")
                    FootKey(key: "Esc", label: "Cancel spot")
                } else {
                    FootKey(key: "↵", label: screen.flyTitle)
                    FootKey(key: "↑ ↓", label: "Select")
                    FootKey(key: "← →", label: "Mode")
                    FootKey(key: "Tab", label: "Next column")
                    if AppModel.countryMapsEnabled { FootKey(key: "T", label: "Town / Country") }
                    FootKey(key: "K", label: screen.showsKeys ? "Hide keys" : "Keys")
                    FootKey(key: "⌘O", label: "Choose map")
                    if screen.spot != nil { FootKey(key: "X", label: "Clear start") }
                    if screen.flightBehind { FootKey(key: "Esc", label: "Back to flight") }
                }
            }
            .frame(width: 1492, alignment: .leading)
            .position(x: 800, y: 963)
            // A map that can't be opened says so here (the screen stays, and Fly is still there to try another map).
            if let problem = model.problem {
                Text("Can't fly: \(problem)").font(Console.font(14, bold: true)).foregroundStyle(Console.title)
                    .lineLimit(2).frame(width: 1100, alignment: .leading)
                    .position(x: 54 + 550, y: 902)
                    .accessibilityLabel("Can't fly: \(problem)")
            }

            if model.startMapMenuOpen {
                StartMapMenu(model: model, screen: screen)
                    .position(x: 54 + 177, y: 175 + 92 + 18 + CGFloat(min(screen.maps.count, StartMapMenu.visibleRows)) * 17)
            }
        }
        .frame(width: Console.size.width, height: Console.size.height)
    }
}

/// A key in the foot line: the key in a box, then what it does.
struct FootKey: View {
    let key: String
    let label: String
    var body: some View {
        HStack(spacing: 10) {
            Text(key).font(Console.font(14, bold: true)).foregroundStyle(Console.ink)
                .padding(.horizontal, 9).frame(minWidth: 32, minHeight: 32)
                .overlay(Rectangle().stroke(Console.border, lineWidth: 1))
            Text(label).font(Console.font(15)).foregroundStyle(Console.dim)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A panel: the mockup's box. Its border is the ink when the panel has the keys' focus.
struct ConsolePanel<Content: View>: View {
    let focused: Bool
    @ViewBuilder let content: Content
    var body: some View {
        content
            .padding(.horizontal, 23)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Console.panel)
            .overlay(Rectangle().stroke(focused ? Console.ink : Console.border, lineWidth: focused ? 2 : 1))
    }
}

/// A section heading: small, bold, in the ink.
struct ConsoleHeading: View {
    let text: String
    var body: some View {
        Text(text).font(Console.font(14, bold: true)).foregroundStyle(Console.ink).accessibilityAddTraits(.isHeader)
    }
}

/// Left: the map, the mode, what to fly, and Fly.
struct StartLeftColumn: View {
    let model: AppModel
    let screen: StartScreen

    private var mapLabel: String {
        if screen.showsNoCountryMaps { return "NO COUNTRY MAPS" }
        return screen.maps.indices.contains(screen.mapIndex) ? screen.maps[screen.mapIndex] : "No map"
    }

    private var sizeLine: String {
        guard model.startMaps.indices.contains(screen.mapIndex) else { return "" }
        return StartScreen.sizeLine(model.startMaps[screen.mapIndex], catalog: model.catalog, displayName: model.displayName)
    }

    var body: some View {
        ConsolePanel(focused: screen.focus != .settings) {
            VStack(alignment: .leading, spacing: 0) {
                ConsoleHeading(text: "MAP")
                Button {
                    if !screen.maps.isEmpty { model.startMapMenuOpen.toggle() }
                    model.startScreen?.focus = .map
                } label: {
                    HStack {
                        Text(mapLabel)
                            .font(Console.font(15)).foregroundStyle(Console.text).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text("▾").font(Console.font(13)).foregroundStyle(Console.text)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .contentShape(Rectangle())
                    .overlay(Rectangle().stroke(screen.focus == .map ? Console.ink : Console.border,
                                                lineWidth: screen.focus == .map ? 2 : 1))
                }
                .buttonStyle(.plain)
                .padding(.top, 14)
                .accessibilityLabel("Map, \(mapLabel)")
                Text(sizeLine).font(Console.font(12)).foregroundStyle(Console.dim).lineLimit(2)
                    .padding(.top, 8)

                ConsoleHeading(text: "FLIGHT MODE").padding(.top, 22)
                HStack(spacing: 8) {
                    modeButton(.simple)
                    modeButton(.advanced)
                }
                .padding(.top, 14)

                // The Town / Country choice is parked with Country maps (D-0115): no buttons, no heading.
                if AppModel.countryMapsEnabled {
                    ConsoleHeading(text: "MAPS").padding(.top, 22)
                    HStack(spacing: 8) {
                        familyButton(.town)
                        familyButton(.country)
                    }
                    .padding(.top, 14)
                }

                StartList(model: model, screen: screen)
                    .padding(.top, 22)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .clipped()

                Button {
                    model.startKey(.returnKey)
                } label: {
                    Text("\(screen.flyTitle)  →").font(Console.font(16, bold: true)).foregroundStyle(Console.background)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .background(Console.ink)
                }
                .buttonStyle(.plain)
                .disabled(screen.request == nil)
            }
        }
    }

    private func familyButton(_ family: MapFamily) -> some View {
        let on = screen.family == family
        let title = family == .town ? "Town" : "Country"
        return Button {
            model.chooseStartFamily(family)
        } label: {
            Text(title).font(Console.font(15)).foregroundStyle(on ? Console.background : Console.text)
                .frame(width: 132, height: 40)
                .background(on ? Console.ink : Color.clear)
                .overlay(Rectangle().stroke(on ? Console.ink : Console.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) maps")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func modeButton(_ mode: GameMode) -> some View {
        let on = screen.mode == mode
        return Button {
            model.startScreen?.setMode(mode)
            model.startSelectionChanged()
        } label: {
            Text(mode.title).font(Console.font(15)).foregroundStyle(on ? Console.background : Console.text)
                .frame(width: 132, height: 40)
                .background(on ? Console.ink : Color.clear)
                .overlay(Rectangle().stroke(on ? Console.ink : Console.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(mode.title) mode")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The left list: the rows under their headings. No scroll view (it can't be drawn into a still): at most `visibleRows` rows show,
/// a window that follows the selection, with a line saying how many more are above or below.
struct StartList: View {
    let model: AppModel
    let screen: StartScreen
    static let visibleRows = 5

    var body: some View {
        let items = screen.items
        let first = max(0, min(screen.selection - Self.visibleRows / 2, items.count - Self.visibleRows))
        let range = first..<min(items.count, first + Self.visibleRows)
        VStack(alignment: .leading, spacing: 0) {
            if first > 0 {
                Text("↑ \(first) more").font(Console.font(12)).foregroundStyle(Console.dim).padding(.bottom, 6)
            }
            ForEach(Array(range), id: \.self) { index in
                let item = items[index]
                if index == range.lowerBound || items[index - 1].section != item.section {
                    ConsoleHeading(text: item.section.rawValue)
                        .padding(.top, index == range.lowerBound ? 0 : 16)
                        .padding(.bottom, 6)
                }
                row(item, index: index, selected: index == screen.selection && item.enabled)
            }
            if range.upperBound < items.count {
                Text("↓ \(items.count - range.upperBound) more").font(Console.font(12)).foregroundStyle(Console.dim).padding(.top, 6)
            }
        }
    }

    /// One row. A greyed row (`enabled` false) is drawn dim, has no selection, and does nothing when clicked.
    private func row(_ item: StartScreen.Item, index: Int, selected: Bool) -> some View {
        HStack(spacing: 0) {
            Rectangle().fill(selected ? Console.ink : Color.clear).frame(width: 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(Console.font(17, bold: selected))
                    .foregroundStyle(selected ? Console.ink : (item.enabled ? Console.title : Console.dim))
                    .lineLimit(1)
                Text(item.detail).font(Console.font(13)).foregroundStyle(Console.dim).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(selected ? Console.selected : Color.clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Console.border.opacity(0.6)).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            guard item.enabled else { return }
            model.startScreen?.select(index)
            model.startScreen?.focus = .list
            model.startKey(.returnKey)
        }
        .onTapGesture {
            guard item.enabled else { return }
            model.startScreen?.select(index)
            model.startScreen?.focus = .list
            model.startSelectionChanged()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(!item.enabled ? [] : selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The MAP field's list, open below the field.
/// True when the console is drawn into a still (ImageRenderer can't draw a scroll view): lists show a window of rows instead.
private struct ConsoleStillKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var consoleStill: Bool {
        get { self[ConsoleStillKey.self] }
        set { self[ConsoleStillKey.self] = newValue }
    }
}

struct StartMapMenu: View {
    let model: AppModel
    let screen: StartScreen
    @Environment(\.consoleStill) private var still
    /// Rows shown at once; more scroll in the window (a still shows a window of rows around the chosen map).
    static let visibleRows = 12

    var body: some View {
        let count = screen.maps.count
        let first = still ? max(0, min(screen.mapIndex - Self.visibleRows / 2, count - Self.visibleRows)) : 0
        let range = first..<(still ? min(count, first + Self.visibleRows) : count)
        Group {
            if still {
                rows(range)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: count > Self.visibleRows) { rows(range) }
                        .onAppear { proxy.scrollTo(screen.mapIndex, anchor: .center) }
                }
            }
        }
        .frame(width: 308, height: CGFloat(min(count, Self.visibleRows)) * 34, alignment: .top)
        .background(Console.panel)
        .overlay(Rectangle().stroke(Console.ink, lineWidth: 1))
    }

    private func rows(_ range: Range<Int>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(range), id: \.self) { index in
                Text(screen.maps[index]).font(Console.font(14, bold: index == screen.mapIndex))
                    .foregroundStyle(index == screen.mapIndex ? Console.ink : Console.text)
                    .lineLimit(1)
                    .truncationMode(.middle)   // a long name keeps its end, where "(location)" tells two alike apart (C5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(index == screen.mapIndex ? Console.selected : Color.clear)
                    .contentShape(Rectangle())
                    .id(index)
                    .onTapGesture {
                        model.startMapMenuOpen = false
                        if case .mapChanged = model.startScreen?.chooseMap(index) ?? .none { model.startMapChanged() }
                    }
            }
        }
    }
}

/// Middle: the map with the chosen route or plan (or, after K, the mode's keys).
struct StartMiddleColumn: View {
    let model: AppModel
    let screen: StartScreen

    private var title: String {
        let map = screen.maps.indices.contains(screen.mapIndex) ? screen.maps[screen.mapIndex] : ""
        guard let item = screen.selected else { return map }
        return "\(map) / \(item.title)"
    }

    /// The line under the map: the heading step's help, a kept spot's heading and height, or how to choose one; a note (a
    /// refused click, a dropped spot) comes first.
    private var spotLine: String {
        if screen.showsNoCountryMaps { return "" }
        if let step = screen.headingStep {
            let height = screen.headingStepAltitude.map { " · \(Int($0.rounded())) M UP" } ?? ""
            return StartSpot.stepHelp + " · NOW \(String(format: "%03d", step.headingDeg))°" + height
        }
        let note = screen.spotNote.map { "\($0) · " } ?? ""
        if let spot = screen.spot {
            let line = screen.spotAltitude.map { StartSpot.line(heading: spot.headingDeg, altitudeM: $0) }
                ?? "START: HEADING \(String(format: "%03d", spot.headingDeg))°"
            // What Fly does from it: a route with Pilot set to Manual is hand flying from the spot, with no leg to the route (D-0090).
            let how: String
            switch screen.selected?.activity {
            case .route(let key)?: how = screen.settings.pilot == .manual ? "BY HAND FROM HERE" : "THEN TO \(StartScreen.routeName(key, names: screen.routeNames).uppercased())"
            case .savedPlan?: how = "THEN TO THE PLAN"
            case .endless?: how = "THEN TO AN ENDLESS LOOP"
            case .freePilot?: how = "BY HAND FROM HERE"
            case .pointAndLoop?: how = "PAUSED HERE FOR YOUR POINTS"
            case nil: how = ""
            }
            return note + line + (how.isEmpty ? "" : " · \(how)") + " · X CLEARS IT"
        }
        return note + "CLICK THE MAP TO CHOOSE WHERE EVERY FLIGHT STARTS"
    }

    private var tag: String {
        if screen.showsKeys { return "\(screen.mode.title.uppercased()) KEYS" }
        if screen.flightBehind { return "FLIGHT PAUSED · ESC TO RETURN" }
        switch screen.selected?.activity {
        case .route(let key)?: return "\(StartScreen.routeName(key, names: screen.routeNames).uppercased()) PREVIEW"
        case .savedPlan?: return "PLAN PREVIEW"
        default: return "MAP PREVIEW"
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(title).font(Console.font(16, bold: true)).foregroundStyle(Console.title).lineLimit(1)
                Spacer()
                Text(tag).font(Console.font(12)).foregroundStyle(Console.dim)
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(Console.panel)
            .overlay(Rectangle().stroke(Console.border, lineWidth: 1))

            Group {
                if screen.showsKeys {
                    StartKeysView(mode: screen.mode, glider: model.hasGlider)
                } else if screen.showsNoCountryMaps {
                    // No Country maps yet (TM3): the preview's place says so, with what would make one.
                    VStack(alignment: .leading, spacing: 14) {
                        Text("NO COUNTRY MAPS YET.").font(Console.font(15)).foregroundStyle(Console.text)
                        Text("BUILD ONE WITH THE TERRAIN CONVERTER: SEE THE README, \"COUNTRY MAPS\".")
                            .font(Console.font(14)).foregroundStyle(Console.dim)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Console.panel)
                } else {
                    // The own landmarks show when the Landmarks switch is on, and always while the LANDMARKS list is open (P1b).
                    let listOpen = model.startLandmarks != nil
                    StartPreviewCanvas(preview: model.startPreview, overlay: model.startOverlay,
                                       spot: screen.headingStep ?? screen.spot, stepping: screen.inHeadingStep,
                                       onPick: { east, north in model.startMapClick(east: east, north: north) },
                                       ownLandmarks: listOpen || screen.settings.labels.landmarks ? model.startOwnLandmarks : [],
                                       selectedOwnID: model.startLandmarks?.selectedLandmark?.id,
                                       pendingPoint: model.startLandmarks?.pendingPoint)
                }
            }
            .frame(height: model.startLandmarks == nil ? Self.mapHeight : Self.mapHeightWithList)
            .overlay(Rectangle().stroke(Console.border, lineWidth: 1))
            if let list = model.startLandmarks {
                // The LANDMARKS list (P1b), under the map in place of the spot line.
                landmarksPanel(list).frame(height: Self.panelHeight, alignment: .top)
            } else {
                // Under the map: the start spot (F1b). In the heading step, its help line, the whole time the step is on.
                Text(spotLine).font(Console.font(13, bold: screen.inHeadingStep)).foregroundStyle(screen.inHeadingStep ? Console.title : Console.dim)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                    .accessibilityLabel(spotLine)
            }
            Spacer(minLength: 0)
        }
    }

    /// The map's height, and with the LANDMARKS list open (the panel takes the rest of the column).
    static let mapHeight: CGFloat = 606
    static let mapHeightWithList: CGFloat = 356
    static let panelHeight: CGFloat = 300
    /// The names shown at once in the LANDMARKS list.
    static let listRows = 6

    /// The LANDMARKS panel: its header, the names around the selection, the line being typed, the preview, the question, the
    /// note, and how the step works.
    private func landmarksPanel(_ list: OwnLandmarkList) -> some View {
        let selected = list.selected ?? 0
        let first = max(0, min(selected - Self.listRows / 2, list.items.count - Self.listRows))
        let range = first..<min(list.items.count, first + Self.listRows)
        return VStack(alignment: .leading, spacing: 3) {
            ConsoleHeading(text: OwnLandmarkList.header)
            if list.items.isEmpty {
                Text("NO LANDMARKS YET").font(Console.font(14)).foregroundStyle(Console.dim)
                    .accessibilityLabel("No landmarks yet")
            }
            ForEach(Array(range), id: \.self) { index in
                let item = list.items[index]
                let isSelected = index == list.selected
                Text((isSelected ? "> " : "  ") + item.name)
                    .font(Console.font(14, bold: isSelected))
                    .foregroundStyle(isSelected ? Console.title : Console.text)
                    .lineLimit(1)
                    .accessibilityLabel(isSelected ? "\(item.name), selected" : item.name)
            }
            if let line = list.entryLine {
                Text(line).font(Console.font(14)).foregroundStyle(Console.title).lineLimit(1)
                    .accessibilityLabel(line)
            }
            if let line = list.previewLine {
                Text(line).font(Console.font(13)).foregroundStyle(Console.text).lineLimit(1)
                    .accessibilityLabel(line)
            }
            if let line = list.confirmLine {
                Text(line).font(Console.font(14, bold: true)).foregroundStyle(Console.title).lineLimit(1)
                    .accessibilityLabel(line)
            }
            if let note = list.note {
                Text(note).font(Console.font(13)).foregroundStyle(Console.title).lineLimit(1)
                    .accessibilityLabel(note)
            }
            ForEach(list.helpLines, id: \.self) { line in
                Text(line).font(Console.font(13, bold: true)).foregroundStyle(Console.title).lineLimit(1)
                    .accessibilityLabel(line)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.horizontal, 4)
    }
}

/// The preview: the map from above, north up, drawn as the corner map draws it, with the route or the plan's points.
struct StartPreviewCanvas: View {
    let preview: StartPreview?
    let overlay: StartPreview.Overlay
    /// The start spot to draw (F1b): the kept one, or the one being turned in the heading step (`stepping`, drawn dashed).
    var spot: StartSpot? = nil
    var stepping = false
    /// A click on the map, in package metres (east, north). Nil: clicks do nothing.
    var onPick: ((Double, Double) -> Void)? = nil
    /// The map's own landmarks to draw (P1b): empty when they are not shown.
    var ownLandmarks: [OwnLandmark] = []
    /// The selected own landmark while the LANDMARKS list is open: drawn in the title colour.
    var selectedOwnID: UUID? = nil
    /// The point a click has placed, waiting for its name (P1b): a ring in the title colour, with no name.
    var pendingPoint: (east: Double, north: Double)? = nil

    /// The rectangle the map is fitted into, inside the canvas.
    static func mapRect(_ size: CGSize) -> CGRect { CGRect(origin: .zero, size: size).insetBy(dx: 16, dy: 16) }

    private var accessibilityText: String {
        switch overlay {
        case .none: "Map preview"
        case .route: "Map preview with the route drawn on it"
        case .plan(let points, let loop): "Map preview with the plan's \(points.count) points\(loop ? ", as a loop" : "")"
        }
    }

    /// The start spot: a square (no other mark on the map is square) with a cross in it, and an arrow along the heading; dashed
    /// while the heading is being turned. Told apart by shape and line, not colour.
    static func drawSpot(_ spot: StartSpot, stepping: Bool, at c: CGPoint, in context: GraphicsContext) {
        let dash: [CGFloat] = stepping ? [4, 3] : []
        let box = CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)
        context.fill(Path(box), with: .color(Console.background))
        context.stroke(Path(box), with: .color(Console.title), style: StrokeStyle(lineWidth: 2, dash: dash))
        var cross = Path()
        cross.move(to: CGPoint(x: c.x - 4, y: c.y)); cross.addLine(to: CGPoint(x: c.x + 4, y: c.y))
        cross.move(to: CGPoint(x: c.x, y: c.y - 4)); cross.addLine(to: CGPoint(x: c.x, y: c.y + 4))
        context.stroke(cross, with: .color(Console.title), lineWidth: 1.5)
        // The arrow: screen y grows downward, and north is up.
        let h = spot.heading
        let d = CGVector(dx: sin(h), dy: -cos(h))
        let from = CGPoint(x: c.x + d.dx * 12, y: c.y + d.dy * 12)
        let tip = CGPoint(x: c.x + d.dx * 46, y: c.y + d.dy * 46)
        var arrow = Path()
        arrow.move(to: from); arrow.addLine(to: tip)
        let back = CGVector(dx: -d.dx * 11, dy: -d.dy * 11), side = CGVector(dx: -d.dy * 6, dy: d.dx * 6)
        arrow.move(to: CGPoint(x: tip.x + back.dx + side.dx, y: tip.y + back.dy + side.dy)); arrow.addLine(to: tip)
        arrow.addLine(to: CGPoint(x: tip.x + back.dx - side.dx, y: tip.y + back.dy - side.dy))
        context.stroke(arrow, with: .color(Console.background), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        context.stroke(arrow, with: .color(Console.title), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: dash))
    }

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Console.background))
            // A faint grid, as in the mockup.
            var grid = Path()
            for i in 1..<8 {
                let x = size.width * CGFloat(i) / 8, y = size.height * CGFloat(i) / 8
                grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height))
                grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(Console.border.opacity(0.25)), lineWidth: 1)
            guard let preview else {
                context.draw(Text("Reading the map…").font(Console.font(14)).foregroundStyle(Console.dim),
                             at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let projection = CornerMapProjection(box: preview.box, in: Self.mapRect(size))
            func p(_ e: Double, _ n: Double) -> CGPoint { projection.point(east: e, north: n) }
            func stroke(_ segments: [SIMD4<Float>], colour: Color, width: CGFloat, dash: [CGFloat] = []) {
                var path = Path()
                for s in segments {
                    path.move(to: p(Double(s.x), Double(s.y)))
                    path.addLine(to: p(Double(s.z), Double(s.w)))
                }
                context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: dash))
            }
            stroke(preview.water, colour: Console.map.opacity(0.55), width: 1, dash: [1.5, 3])
            // A Country map (terrain): contour lines dim and thin, index lines brighter and heavier, dim dots; one hue.
            if let terrain = preview.terrain {
                stroke(terrain.contour, colour: Console.map.opacity(Double(TerrainStyle.mapContourLightness)), width: 0.6)
                stroke(terrain.index, colour: Console.map.opacity(Double(TerrainStyle.mapIndexLightness)), width: 1.2)
                var small = Path(), medium = Path(), large = Path()
                for d in terrain.dots {
                    let c = p(Double(d.x), Double(d.y))
                    if d.z < TerrainStyle.dotSmallBelow { small.addEllipse(in: CGRect(x: c.x - 0.75, y: c.y - 0.75, width: 1.5, height: 1.5)) }
                    else if d.z < TerrainStyle.dotMediumBelow { medium.addEllipse(in: CGRect(x: c.x - 1, y: c.y - 1, width: 2, height: 2)) }
                    else { large.addEllipse(in: CGRect(x: c.x - 1.4, y: c.y - 1.4, width: 2.8, height: 2.8)) }
                }
                let dot = Console.map.opacity(Double(TerrainStyle.mapDotLightness))
                context.fill(small, with: .color(dot)); context.fill(medium, with: .color(dot)); context.fill(large, with: .color(dot))
            }
            let widths: [CGFloat] = [1.6, 1.0, 0.6]
            let alphas: [Double] = [0.85, 0.55, 0.3]
            for (tier, segments) in preview.roads.enumerated().reversed() {
                stroke(segments, colour: Console.map.opacity(alphas[min(tier, 2)]), width: widths[min(tier, 2)])
            }
            switch overlay {
            case .none:
                break
            case .route(let line):
                var path = Path()
                for (i, q) in line.enumerated() {
                    if i == 0 { path.move(to: p(q.x, q.y)) } else { path.addLine(to: p(q.x, q.y)) }
                }
                context.stroke(path, with: .color(Console.background), lineWidth: 5)
                context.stroke(path, with: .color(Console.ink), lineWidth: 2)
                // Dots along it, as in the mockup, and a ring where it starts.
                let every = max(1, line.count / 12)
                for q in stride(from: 0, to: line.count, by: every).map({ line[$0] }) {
                    let c = p(q.x, q.y)
                    context.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(Console.ink))
                }
                if let first = line.first {
                    let c = p(first.x, first.y)
                    context.stroke(Path(ellipseIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)), with: .color(Console.ink),
                                   lineWidth: 2)
                }
            case .plan(let points, let loop):
                var path = Path()
                for (i, q) in points.enumerated() {
                    if i == 0 { path.move(to: p(q.x, q.y)) } else { path.addLine(to: p(q.x, q.y)) }
                }
                if loop, points.count > 2 { path.closeSubpath() }
                context.stroke(path, with: .color(Console.ink), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                for (i, q) in points.enumerated() {
                    let c = p(q.x, q.y)
                    let ring = CGRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22)
                    context.fill(Path(ellipseIn: ring), with: .color(Console.background))
                    context.stroke(Path(ellipseIn: ring), with: .color(Console.ink), lineWidth: 2)
                    context.draw(Text("\(i + 1)").font(Console.font(11, bold: true)).foregroundStyle(Console.ink), at: c)
                }
            }
            // The landmarks: a small ring and the name, as the mockup's. Tallest first; a name that would touch one already drawn
            // is left out, ring and all.
            var placed: [CGRect] = []
            for landmark in preview.landmarks {
                let c = p(landmark.point.x, landmark.point.y)
                let name = landmark.name.uppercased()
                let box = CGRect(x: c.x - 6, y: c.y - 16, width: 18 + CGFloat(name.count) * 6.7, height: 22)
                guard !placed.contains(where: { $0.insetBy(dx: -4, dy: -3).intersects(box) }) else { continue }
                placed.append(box)
                context.stroke(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(Console.ink),
                               lineWidth: 1.5)
                context.draw(Text(name).font(Console.font(11)).foregroundStyle(Console.ink),
                             at: CGPoint(x: c.x + 9, y: c.y - 8), anchor: .leading)
            }
            // The map's own landmarks (P1b), as the built-in ones; the selected one is in the title colour and is never left out.
            for landmark in ownLandmarks {
                let c = p(landmark.east, landmark.north)
                let name = landmark.name.uppercased()
                let isSelected = landmark.id == selectedOwnID
                let box = CGRect(x: c.x - 6, y: c.y - 16, width: 18 + CGFloat(name.count) * 6.7, height: 22)
                guard isSelected || !placed.contains(where: { $0.insetBy(dx: -4, dy: -3).intersects(box) }) else { continue }
                placed.append(box)
                let colour = isSelected ? Console.title : Console.ink
                context.stroke(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(colour),
                               lineWidth: 1.5)
                context.draw(Text(name).font(Console.font(11, bold: isSelected)).foregroundStyle(colour),
                             at: CGPoint(x: c.x + 9, y: c.y - 8), anchor: .leading)
            }
            if let pendingPoint {
                let c = p(pendingPoint.east, pendingPoint.north)
                context.stroke(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), with: .color(Console.title),
                               lineWidth: 2)
            }
            // The start spot, over everything else on the map (F1b).
            if let spot { Self.drawSpot(spot, stepping: stepping, at: p(spot.east, spot.north), in: context) }
            // North.
            context.draw(Text("N").font(Console.font(12)).foregroundStyle(Console.dim), at: CGPoint(x: size.width - 28, y: 24))
            context.draw(Text("↑").font(Console.font(16)).foregroundStyle(Console.dim), at: CGPoint(x: size.width - 28, y: 46))
        }
        .clipped()
        .overlay {
            // A click on the map is a start spot (F1b): the point back through the same projection the map is drawn with.
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        guard let preview, let onPick else { return }
                        let projection = CornerMapProjection(box: preview.box, in: Self.mapRect(geo.size))
                        let k = projection.pixelsPerMetre
                        guard k > 0 else { return }   // a click beside the map is refused by the check: "OFF THE MAP"
                        onPick(preview.box.minEast + (location.x - projection.fitted.minX) / k,
                               preview.box.maxNorth - (location.y - projection.fitted.minY) / k)
                    }
            }
        }
        .accessibilityLabel(accessibilityText)
    }
}

/// K on the start screen: the chosen mode's keys, from the same list as the flight's key list (K in flight).
struct StartKeysView: View {
    let mode: GameMode
    let glider: Bool

    var body: some View {
        let groups = KeyLegend.groups(glider: glider, chooseMap: true, mode: mode)
        HStack(alignment: .top, spacing: 40) {
            ForEach([Array(groups.prefix(3)), Array(groups.dropFirst(3))], id: \.first?.title) { column in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(column, id: \.title) { group in
                        ConsoleHeading(text: group.title).padding(.top, 10)
                        ForEach(group.entries, id: \.key) { entry in
                            keyRow(entry.key, entry.label.capitalized.replacingOccurrences(of: "Hud", with: "HUD"))
                        }
                    }
                    // The start screen's own spot keys (F1b), under the flight's: not flight keys, so not in `KeyLegend`.
                    if column.first?.title != groups.first?.title {
                        ConsoleHeading(text: "START SPOT").padding(.top, 10)
                        keyRow("Click map", "Choose where flights start")
                        keyRow("← →", "Turn its heading 15°")
                        keyRow("↵ / Esc", "Keep it / cancel it")
                        keyRow("X", "Clear the start spot")
                        ConsoleHeading(text: "MAPS").padding(.top, 10)
                        if AppModel.countryMapsEnabled { keyRow("T", "Town / Country") }
                        keyRow("L", "Landmarks")
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Console.background)
    }

    private func keyRow(_ key: String, _ label: String) -> some View {
        HStack(spacing: 12) {
            Text(key).font(Console.font(13, bold: true)).foregroundStyle(Console.ink)
                .frame(width: 120, alignment: .leading)
            Text(label).font(Console.font(13)).foregroundStyle(Console.text)
        }
    }
}

/// Right: the settings, then the labels (today's L steps until L1's five switches).
struct StartRightColumn: View {
    let model: AppModel
    let screen: StartScreen

    var body: some View {
        ConsolePanel(focused: screen.focus == .settings) {
            VStack(alignment: .leading, spacing: 0) {
                ConsoleHeading(text: "SETTINGS")
                ForEach(StartSettings.Row.settingsRows, id: \.self) { row($0) }
                    .padding(.top, 6)
                Text("The pilot applies to routes. Plans and endless fly in cruise; Free pilot by hand.")
                    .font(Console.font(12)).foregroundStyle(Console.dim).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                Rectangle().fill(Console.border).frame(height: 1).padding(.vertical, 18)
                ConsoleHeading(text: "LABELS")
                // The chosen map's five switches (L1), kept for that map; in flight, L opens the same switches.
                ForEach(StartSettings.Row.labelRows, id: \.self) { labelRow($0) }
                    .padding(.top, 6)
                Spacer()
                Text("← → changes the selected setting or switch.").font(Console.font(12)).foregroundStyle(Console.dim)
            }
        }
    }

    /// A label switch: its name, and a box that says ON (filled square) or OFF (empty square), as in the mockup.
    private func labelRow(_ row: StartSettings.Row) -> some View {
        let selected = screen.focus == .settings && screen.settingRow == row
        let on = row.labelSwitch.map { screen.settings.labels[$0] } ?? false
        return HStack(spacing: 10) {
            Text(row.title).font(Console.font(16)).foregroundStyle(on ? Console.title : Console.dim).lineLimit(1)
            Spacer(minLength: 6)
            HStack(spacing: 8) {
                Rectangle().fill(on ? Console.ink : Color.clear).frame(width: 13, height: 13)
                    .overlay(Rectangle().stroke(on ? Console.ink : Console.dim, lineWidth: 1))
                Text(on ? "ON" : "OFF").font(Console.font(13)).foregroundStyle(on ? Console.ink : Console.dim)
                    .frame(width: 28, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(on ? Console.selected : Color.clear)
            .overlay(Rectangle().stroke(on ? Console.ink.opacity(0.7) : Console.border, lineWidth: 1))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(selected ? Console.selected : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            model.startScreen?.focus = .settings
            model.startScreen?.selectSetting(row)
            model.startScreen?.settings.step(row, by: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.title), \(on ? "on" : "off")")
        .accessibilityAddTraits(.isButton)
    }

    private func row(_ row: StartSettings.Row) -> some View {
        let selected = screen.focus == .settings && screen.settingRow == row
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(row.title).font(Console.font(16, bold: true)).foregroundStyle(Console.ink)
                .frame(width: 96, alignment: .leading)
            Text(screen.settings.value(row)).font(Console.font(15)).foregroundStyle(Console.text)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
        .background(selected ? Console.selected : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            model.startScreen?.focus = .settings
            model.startScreen?.selectSetting(row)
            model.startScreen?.settings.step(row, by: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

#if DEBUG
/// Capture builds only. With the start screen showing (GULLFIRE_START_SCREEN=1, or a launch without GULLFIRE_CITY):
/// - GULLFIRE_START_SPOT="e,n,deg" first picks a start spot as a click on the map and the heading step would (F1b): the click
///   at (e, n) metres, → until the heading is deg (a multiple of 15), then Return; "e,n,deg,step" leaves the step on (its still);
/// - GULLFIRE_START_KEYS="down,right,tab,…" presses those keys next (up down left right tab backtab return esc s a k cmdo);
/// - GULLFIRE_START_PNG=<file> then writes the console as a 1600 × 1000 picture (at 2×), drawn by SwiftUI's ImageRenderer;
/// - GULLFIRE_START_THEN="esc" (or other keys) then presses those, 2 s after the picture (S1b: back to the paused flight, or Fly);
/// - GULLFIRE_START_FLY=1 then presses Return, so a scripted launch goes start screen → fly.
/// It runs the first time the screen appears in a launch: at launch, or at the first ⌘O (the `startscreen` script command).
/// The steps run 2 s apart, so the map preview has been read before the picture is taken.
@MainActor
enum StartScreenHook {
    /// Once per launch: the screen appears again after ⌘O, and the steps must not run twice.
    private static var ran = false

    static func run(model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        guard !ran else { return }
        ran = true
        guard env["GULLFIRE_START_KEYS"] != nil || env["GULLFIRE_START_PNG"] != nil || env["GULLFIRE_START_FLY"] != nil
                || env["GULLFIRE_START_THEN"] != nil || env["GULLFIRE_START_SPOT"] != nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            if let text = env["GULLFIRE_START_SPOT"] {
                let parts = text.split(separator: ",").map(String.init)
                let v = parts.prefix(3).compactMap(Double.init)
                // The map's package is opened with its preview; the click needs it.
                for _ in 0..<40 where model.startCity == nil { try? await Task.sleep(for: .milliseconds(250)) }
                if v.count == 3 {
                    model.startMapClick(east: v[0], north: v[1])
                    if let step = model.startScreen?.headingStep {
                        let turns = ((Int(v[2]) - step.headingDeg) / StartSpot.stepDegrees % 24 + 24) % 24
                        for _ in 0..<turns { model.startKey(.right) }
                        if parts.count < 4 || parts[3] != "step" { model.startKey(.returnKey) }
                    }
                }
                print("gullfire-start: spot \(text) -> kept \(model.startScreen?.spot.map { "\($0)" } ?? "none") step \(model.startScreen?.headingStep.map { "\($0)" } ?? "none") note \(model.startScreen?.spotNote ?? "-")")
            }
            press(env["GULLFIRE_START_KEYS"] ?? "", model: model)
            try? await Task.sleep(for: .seconds(2))
            if let path = env["GULLFIRE_START_PNG"], let screen = model.startScreen {
                let renderer = ImageRenderer(content: StartConsole(model: model, screen: screen)
                    .environment(\.consoleStill, true)
                    .frame(width: Console.size.width, height: Console.size.height))
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                    print("gullfire-start: wrote \(path)")
                }
            }
            // GULLFIRE_START_THEN: keys after the picture, 2 s later (S1b: "esc" back to the flight, or "down,return" to fly).
            if let then = env["GULLFIRE_START_THEN"] {
                try? await Task.sleep(for: .seconds(2))
                press(then, model: model)
            }
            if env["GULLFIRE_START_FLY"] == "1" {
                print("gullfire-start: fly \(model.startScreen?.flyTitle ?? "-")")
                model.startKey(.returnKey)
            }
        }
    }

    private static func press(_ keys: String, model: AppModel) {
            for name in keys.split(separator: ",").map(String.init) {
                let key: StartScreen.Key? = switch name {
                case "up": .up
                case "down": .down
                case "left": .left
                case "right": .right
                case "tab": .tab
                case "backtab": .backTab
                case "return": .returnKey
                case "esc": .escape
                case "cmdo": .commandO
                case "mapmenu": nil   // opens the MAP list, as a click on the field does (below)
                default: name.count == 1 ? .character(Character(name)) : nil
                }
                if let key { model.startKey(key) }
                if name == "mapmenu" { model.startMapMenuOpen = true }
                print("gullfire-start: key \(name) -> \(model.startScreen.map { "\($0.mode.rawValue) row \($0.selection) \($0.selected?.title ?? "-") focus \($0.focus)" } ?? "flying")")
            }
    }
}
#endif
