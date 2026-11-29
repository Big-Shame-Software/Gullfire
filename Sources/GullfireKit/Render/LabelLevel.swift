import Foundation
import simd

// The 3D view's name labels (1.4 step 4, D3): the level L steps through, the key decision, and the three label styles.
// Every level differs from the next by boxing, size or spacing, never by colour alone (the owner is colour blind).

/// What L shows, in the order it cycles: nothing, landmarks, landmarks and streets, landmarks, streets and areas.
public enum LabelLevel: Int, CaseIterable, Sendable {
    case off = 0
    case landmarks = 1
    case landmarksStreets = 2
    case all = 3

    /// The next state for L: Off, landmarks, landmarks and streets, all, and back to Off.
    public var next: LabelLevel {
        LabelLevel(rawValue: (rawValue + 1) % LabelLevel.allCases.count) ?? .off
    }

    public var showsLandmarks: Bool { self != .off }
    public var showsStreets: Bool { self == .landmarksStreets || self == .all }
    public var showsAreas: Bool { self == .all }

    /// The short notice shown when L changes the level (the notice mechanism, four seconds).
    public var notice: String {
        switch self {
        case .off: "LABELS: OFF"
        case .landmarks: "LABELS: LANDMARKS"
        case .landmarksStreets: "LABELS: LANDMARKS + STREETS"
        case .all: "LABELS: LANDMARKS + STREETS + AREAS"
        }
    }
}

/// The key that steps the labels. L with no ⌘, ⌃ or ⌥ only: ⌘L must not touch the labels.
public enum LabelKey {
    public static let key = "l"

    /// True when a key press with these modifiers steps the labels.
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
