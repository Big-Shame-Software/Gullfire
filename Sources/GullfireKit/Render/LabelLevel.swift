import CoreGraphics
import Foundation
import simd

// The labels (1.4 step 4, D3; L1): the five switches and what each draws, the L key, and the three 3D label styles.
// Every style differs from the next by boxing, size or spacing, never by colour alone (the owner is colour blind).

/// The five label switches (L1, D-0070, D-0079): each layer on or off on its own, kept per map. The 3D view's labels are
/// landmarks, streets and neighbourhood names; the corner map's are town names, neighbourhood (district) names and borders.
public struct LabelSwitches: Codable, Equatable, Hashable, Sendable {
    /// The 3D view's street names. The map draws no road names.
    public var streets: Bool
    /// The 3D view's landmark labels.
    public var landmarks: Bool
    /// The map's place names: in the whole view at the big and full sizes (C2, D-0063), and in the near view.
    public var towns: Bool
    /// The 3D view's area labels and the map's district names (D-0064), one switch for both.
    public var neighbourhoods: Bool
    /// The map's shared borders, in the whole and near views.
    public var borders: Bool

    public init(streets: Bool = false, landmarks: Bool = false, towns: Bool = false, neighbourhoods: Bool = false,
                borders: Bool = false) {
        self.streets = streets
        self.landmarks = landmarks
        self.towns = towns
        self.neighbourhoods = neighbourhoods
        self.borders = borders
    }

    /// A map's switches before they were ever changed: the 3D view without labels (as L's old default, off) and the map with
    /// its towns and borders (as the old "whole with borders" step). Neighbourhood names start off (owner, 2026-12-07).
    public static let firstLaunch = LabelSwitches(towns: true, borders: true)

    /// Every combination, in a fixed order (all off first, all on last).
    public static let all32: [LabelSwitches] = (0..<32).map { bits in
        LabelSwitches(streets: bits & 1 != 0, landmarks: bits & 2 != 0, towns: bits & 4 != 0, neighbourhoods: bits & 8 != 0,
                      borders: bits & 16 != 0)
    }

    /// One switch, in the order the panel and the start screen list them.
    public enum Switch: Int, CaseIterable, Sendable {
        case streets, landmarks, towns, neighbourhoods, borders

        public var title: String {
            switch self {
            case .streets: "Streets"
            case .landmarks: "Landmarks"
            case .towns: "Town names"
            case .neighbourhoods: "Neighbourhood names"
            case .borders: "Borders"
            }
        }
    }

    public subscript(_ which: Switch) -> Bool {
        get {
            switch which {
            case .streets: streets
            case .landmarks: landmarks
            case .towns: towns
            case .neighbourhoods: neighbourhoods
            case .borders: borders
            }
        }
        set {
            switch which {
            case .streets: streets = newValue
            case .landmarks: landmarks = newValue
            case .towns: towns = newValue
            case .neighbourhoods: neighbourhoods = newValue
            case .borders: borders = newValue
            }
        }
    }

    /// The 3D view's label kinds these switches show.
    public var kinds: Set<LabelKind> {
        var out = Set<LabelKind>()
        if landmarks { out.insert(.landmark) }
        if neighbourhoods { out.insert(.area) }
        if streets { out.insert(.street) }
        return out
    }

    /// True when the 3D view shows no label at all.
    public var noneIn3D: Bool { kinds.isEmpty }

    /// What the corner map draws in a view at a size: town names, district names, borders. Names in the whole view only at the
    /// big and full sizes (the small whole map is as 1.4 had it, too small for names); borders in both views at every size.
    public func mapLayers(mode: CornerMapMode, size: CornerMapSize) -> MapLayers {
        guard mode.isOn else { return MapLayers() }
        let namesHere = mode == .near || size != .small
        return MapLayers(towns: towns && namesHere,
                         districts: neighbourhoods && mode == .whole && size != .small,
                         borders: borders)
    }

    /// The notice when a switch is flipped: "LABELS: STREETS ON".
    public static func notice(_ which: Switch, on: Bool) -> String {
        "LABELS: \(which.title.uppercased()) \(on ? "ON" : "OFF")"
    }

    /// Where the switches are kept between launches: one entry per map, under the map's manifest name (as saved plans are).
    public static func defaultsKey(mapName: String) -> String { "labels.\(mapName)" }

    /// The switches kept for a map, or `firstLaunch` when there are none (or they can't be read). `legacyName` is the key they
    /// were kept under before C5 (the manifest name), read when the map's own key has nothing; it is never written (D-0080).
    public static func load(mapName: String, legacyName: String? = nil, from defaults: UserDefaults) -> LabelSwitches {
        for key in [mapName, legacyName].compactMap({ $0 }) {
            if let data = defaults.data(forKey: defaultsKey(mapName: key)),
               let saved = try? JSONDecoder().decode(LabelSwitches.self, from: data) {
                return saved
            }
        }
        return firstLaunch
    }

    public func save(mapName: String, to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey(mapName: mapName)) }
    }
}

/// The corner map's label layers for one view (`LabelSwitches.mapLayers`). District names are drawn only in the whole view, as
/// C2 placed them (the near view's names are places, which can include neighbourhoods; they follow the town switch).
public struct MapLayers: Equatable, Sendable {
    public var towns = false
    public var districts = false
    public var borders = false

    public init(towns: Bool = false, districts: Bool = false, borders: Bool = false) {
        self.towns = towns
        self.districts = districts
        self.borders = borders
    }

    /// Whether any names are laid out.
    public var names: Bool { towns || districts }
}

/// The L panel in flight (L1): the five switches, one selected. Tab and ↓ move down, Shift-Tab and ↑ up (wrapping), Space flips
/// the selected one, L or Esc closes it.
public struct LabelPanel: Equatable, Sendable {
    public var selected: LabelSwitches.Switch = .streets

    public init(selected: LabelSwitches.Switch = .streets) { self.selected = selected }

    public mutating func move(by step: Int) {
        let n = LabelSwitches.Switch.allCases.count
        selected = LabelSwitches.Switch(rawValue: ((selected.rawValue + step) % n + n) % n) ?? .streets
    }
}

/// The key that opens the label panel (L1; it stepped label presets before). L with no ⌘, ⌃ or ⌥ only: ⌘L must not touch the labels.
public enum LabelKey {
    public static let key = "l"

    /// True when a key press with these modifiers opens (or closes) the label panel.
    public static func stepsLabels(key: String, command: Bool, control: Bool, option: Bool) -> Bool {
        key.lowercased() == Self.key && !command && !control && !option
    }

    /// True when the key is L at all (with or without modifiers), so the caller can consume it.
    public static func isLabelKey(_ key: String) -> Bool {
        key.lowercased() == Self.key
    }
}

/// The three kinds of label, with the style each one is drawn in.
public enum LabelKind: Int, CaseIterable, Sendable {
    case landmark = 0
    case area = 1
    case street = 2

    /// Priority in placement: lower is placed first (landmarks, then areas, then streets).
    public var priority: Int { rawValue }

    /// Where the label's anchor sits above the ground, in metres: a street at ground level + 10 m, an area at 300 m (above the tallest towers, so it reads over the city); a
    /// landmark's anchor is its building top (the caller passes the height).
    public var anchorHeightM: Double? {
        switch self {
        case .landmark: nil
        case .area: 300
        case .street: 10
        }
    }

    /// The distance band in metres in which the label is drawn, fading over the last fifth of its upper limit.
    public var distanceRange: ClosedRange<Double> {
        switch self {
        case .landmark: 0...6000
        case .street: 0...1200
        case .area: 600...8000
        }
    }

    /// The most labels of this kind on screen at once.
    public var cap: Int {
        switch self {
        case .landmark: 24
        case .street: 40
        case .area: 12
        }
    }

    public var style: LabelStyle {
        switch self {
        case .landmark:
            LabelStyle(kind: self, pointSize1440: 22, inkOpacity: 1, plate: true, borderPt: 2, trackingEm: 0, stemPt: 28)
        case .street:
            LabelStyle(kind: self, pointSize1440: 16, inkOpacity: 0.75, plate: true, borderPt: 0, trackingEm: 0, stemPt: 0)
        case .area:
            LabelStyle(kind: self, pointSize1440: 26, inkOpacity: 0.45, plate: false, borderPt: 0, trackingEm: 0.5, stemPt: 0)
        }
    }
}

/// One label kind's look. Sizes are for a 1440-pixel-high drawable and scale with its height. Ink is the palette's
/// line colour at `inkOpacity` (brightness steps, never another colour); `plate` is a black box behind the text;
/// `borderPt` a solid ink box around the plate (landmarks); `trackingEm` extra letter spacing in ems; `stemPt` the
/// vertical stem from a landmark's top up to its box.
public struct LabelStyle: Sendable, Equatable {
    public var kind: LabelKind
    public var pointSize1440: Double
    public var inkOpacity: Float
    public var plate: Bool
    public var borderPt: Double
    public var trackingEm: Double
    public var stemPt: Double

    /// The text size in drawable pixels for a drawable of this height.
    public func pixelSize(drawableHeight: Double) -> Int {
        max(1, Int((pointSize1440 * drawableHeight / 1440).rounded()))
    }

    /// Whether the style is boxed (a plate with a border) or stands on its own: the boxing that tells the levels apart.
    public var isBoxed: Bool { plate && borderPt > 0 }

    /// Checks the styles differ from each other in boxing, spacing or brightness, so no two kinds are told apart by colour
    /// alone. Returns the problems found; empty when the set is distinct.
    public static func distinctnessProblems(_ styles: [LabelStyle]) -> [String] {
        var problems: [String] = []
        for i in styles.indices {
            for j in styles.indices where j > i {
                let a = styles[i], b = styles[j]
                let sameBox = a.plate == b.plate && a.borderPt == b.borderPt
                let sameSpacing = a.trackingEm == b.trackingEm
                let sameSize = a.pointSize1440 == b.pointSize1440
                if sameBox && sameSpacing && sameSize {
                    problems.append("\(a.kind) and \(b.kind) differ only by brightness")
                }
            }
        }
        return problems
    }
}

/// Where and how the L panel is drawn (L1): a black plate with an ink border at the top right, inside the map at the big and
/// full sizes (clear of the full map's preview, bottom right), at the window's top right otherwise (clear of the HUD's block,
/// top left, the key list, bottom left, and the small map, bottom right). Drawn with the HUD's text, so it is in every frame.
public enum LabelPanelLayout {
    /// Sizes in points (times the backing scale, as the HUD's text): the panel reads at the HUD's own size.
    public static let widthPt = 285.0
    public static let rowPt = 21.0
    public static let paddingPt = 10.0
    public static let title = "LABELS"
    public static let footer = "TAB MOVE · SPACE ON/OFF · L CLOSE"

    /// The panel's rectangle: top right of the map when it is on at big or full, else top right of the window. `scale` places it
    /// (drawable height / 1440, as the map); `pixelsPerPoint` sizes it (as the HUD).
    public static func frame(drawable: CGSize, scale: Double, pixelsPerPoint: Double, mapOn: Bool, mapSize: CornerMapSize) -> CGRect {
        let margin = (CornerMapLayout.marginPt * scale).rounded(.down)
        let width = (widthPt * pixelsPerPoint).rounded(.down)
        let height = ((rowPt * Double(LabelSwitches.Switch.allCases.count + 2) + 2 * paddingPt) * pixelsPerPoint).rounded(.down)
        if mapOn, mapSize != .small {
            let map = CornerMapLayout.rect(drawable: drawable, scale: scale, size: mapSize)
            return CGRect(x: map.maxX - margin - width, y: map.minY + margin, width: width, height: height)
        }
        return CGRect(x: drawable.width - margin - width, y: margin, width: width, height: height)
    }

    /// The panel as HUD rectangles and text runs. The selected row is inverted (ink plate, black text) and marked with ▶, so it is
    /// told apart by shape as well as brightness; each row says ON or OFF in words.
    public static func make(frame: CGRect, pixelsPerPoint: Double, switches: LabelSwitches, panel: LabelPanel,
                            ink: SIMD3<Float>) -> (rects: [TextRect], runs: [TextRun]) {
        let scale = pixelsPerPoint
        let border = max(1, (2 * scale).rounded(.down))
        var rects = [TextRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height, colour: .zero)]
        rects += [TextRect(x: frame.minX, y: frame.minY, width: frame.width, height: border, colour: ink),
                  TextRect(x: frame.minX, y: frame.maxY - border, width: frame.width, height: border, colour: ink),
                  TextRect(x: frame.minX, y: frame.minY, width: border, height: frame.height, colour: ink),
                  TextRect(x: frame.maxX - border, y: frame.minY, width: border, height: frame.height, colour: ink)]
        let size = HUDFrameBuilder.pixelSize(pixelsPerPoint: pixelsPerPoint)
        let metrics = TextFont.metrics(pixelSize: size)
        let pad = paddingPt * scale
        let row = rowPt * scale
        let x = frame.minX + pad
        func y(_ i: Int) -> Double { frame.minY + pad + Double(i) * row + ((row - metrics.lineHeight) / 2).rounded(.down) }
        var runs = [TextRun(text: title, x: x, y: y(0), pixelSize: size, ink: ink)]
        let valueX = frame.maxX - pad - TextLayout.width("OFF", metrics: metrics)
        for (i, which) in LabelSwitches.Switch.allCases.enumerated() {
            let selected = which == panel.selected
            let on = switches[which]
            let plate = selected ? TextPlate(colour: ink, alpha: 1, padding: 3 * scale) : nil
            runs.append(TextRun(text: (selected ? "▶ " : "  ") + which.title.uppercased(), x: x, y: y(i + 1), pixelSize: size,
                                ink: selected ? .zero : ink, opacity: on || selected ? 1 : 0.6, plate: plate))
            runs.append(TextRun(text: on ? "ON" : "OFF", x: valueX, y: y(i + 1), pixelSize: size, ink: ink, opacity: on ? 1 : 0.6))
        }
        runs.append(TextRun(text: footer, x: x, y: y(LabelSwitches.Switch.allCases.count + 1), pixelSize: max(8, size - 2), ink: ink,
                            opacity: 0.7))
        return (rects, runs)
    }

    /// The panel's words, for VoiceOver (it is drawn, not a view): "Labels: streets on, landmarks off, …; selected: streets".
    public static func speech(switches: LabelSwitches, panel: LabelPanel) -> String {
        let rows = LabelSwitches.Switch.allCases.map { "\($0.title.lowercased()) \(switches[$0] ? "on" : "off")" }
        return "Labels: " + rows.joined(separator: ", ") + "; selected: \(panel.selected.title.lowercased())"
    }
}
