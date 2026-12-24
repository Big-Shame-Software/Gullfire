/// The look of a terrain map (D-0094): contours, index lines and the dot field. Pixel values are for a 1440-pixel-tall
/// drawable and scale with the height, like the line width (`1.6 * height / 1440`).
public enum TerrainStyle {
    /// Contour lines: the palette's line colour times this, at 1x the standard line width.
    public static let contourLightness: Float = 0.5
    public static let contourWidth: Float = 1
    /// Index lines (every fifth contour): full lightness, twice the width.
    public static let indexLightness: Float = 1.0
    public static let indexWidth: Float = 2
    /// Lines fade with distance as the city's do (the approved valley look), in metres.
    public static let lineFadeDist: Float = 600

    /// Dot lightness in the 3D view, the palette's line colour times this: E7, full lightness. The owner chose E7 for the 3D view
    /// (2026-12-17, D-0094). The renderer reads `Renderer.terrainDotLightness`, which starts at this and which stills and tests can set.
    public static let dotLightness: Float = 1.0
    /// The dimmer option, E8 (half lightness): the look the 3D view started from before the owner chose E7.
    public static let dotLightnessDim: Float = 0.5

    /// Dot size steps by the point's `size` (height over the map's highest ground): below `dotSmallBelow` a small dot, below
    /// `dotMediumBelow` a medium one, else a large one. Diameters are multiples of the standard line width.
    public static let dotSmallBelow: Float = 1.0 / 3.0
    public static let dotMediumBelow: Float = 2.0 / 3.0
    public static let dotSmallDiameter: Float = 2.0
    public static let dotMediumDiameter: Float = 3.0
    public static let dotLargeDiameter: Float = 4.2
    /// Dots are pulled toward the eye by this fraction of their depth, as the lines are, so a dot on the surface is not hidden
    /// by its own triangles.
    public static let dotDepthBias: Float = 0.002
    /// A dot nearer the eye than this (metres) is not drawn.
    public static let dotNearest: Float = 5

    // MARK: The corner and full map (TM2b; D-0094)

    /// The map draws the ground top-down in the map's ink: contour and index lines and the sparser E0 dot field (`mappoints.bin`),
    /// and nothing else (no roads, water or names). One hue; the differences are lightness, weight and dot size only.
    /// Widths and diameters are in points: they scale with the drawable's height like the rest of the map (`CornerMapLayout.scale`).
    /// Contour lines: the ink times this lightness, at `mapContourWidthPt`.
    public static let mapContourLightness: Float = 0.4
    public static let mapContourWidthPt: Float = 0.8
    /// Index lines (every fifth contour): brighter and heavier than the contours, so the heights read at a glance.
    public static let mapIndexLightness: Float = 1.0
    public static let mapIndexWidthPt: Float = 1.6
    /// The E0 dots: the ink times this lightness, dim so that they do not blotch on the map (the T2 deck's E0 was 0.5).
    public static let mapDotLightness: Float = 0.5
    /// The dots' diameters in points, by the same size steps as the 3D dots (`dotSmallBelow`, `dotMediumBelow`).
    public static let mapDotSmallDiameterPt: Float = 2.0
    public static let mapDotMediumDiameterPt: Float = 3.0
    public static let mapDotLargeDiameterPt: Float = 4.2
}
