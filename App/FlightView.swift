import AppKit
import GullfireKit
import SwiftUI

/// The SwiftUI overlays' real sizes (1.4 layout fix), in points. Each view's fitting size is measured in a hosting view that
/// is never shown, and measured again only when what it draws changes: the key list's groups, glider row, MANUAL ONLY state
/// and the window's scale; the route list's rows and the window's scale. The sizes go to OverlayLayout, in pixels.
@MainActor
final class OverlaySizer {
    private var keyKey = ""
    private var keyPoints = CGSize.zero
    private var routeKey = ""
    private var routePoints = CGSize.zero

    /// The key list's natural size in points.
    func keyList(_ model: AppModel) -> CGSize {
        let key = "\(model.hasGlider)|\(model.catalog.count >= 2)|\(model.flightMode.rawValue)|\(model.hud.cruising)|\(model.pixelsPerPoint)|\(model.padLegend)"
        if key != keyKey {
            keyKey = key
            keyPoints = NSHostingView(rootView: KeyLegendView(model: model)).fittingSize
        }
        return keyPoints
    }

    /// The route list's natural size in points, for its rows as drawn now.
    func routeList(_ list: RouteList, line: SIMD3<Float>, pixelsPerPoint: Double) -> CGSize {
        let rows = [list.header] + list.items.indices.map { list.row(at: $0) } + [RouteList.hintLine]
        let key = rows.joined(separator: "\n") + "|\(pixelsPerPoint)"
        if key != routeKey {
            routeKey = key
            routePoints = NSHostingView(rootView: RouteListCard(list: list, line: line)).fittingSize
        }
        return routePoints
    }
}

extension CGSize {
    /// The size times a factor (points to pixels).
    func scaled(by factor: Double) -> CGSize {
        CGSize(width: width * factor, height: height * factor)
    }
}

/// The PAUSED word, top centre. Same type size, monospaced face and ink as the HUD text (HUDFrameBuilder.pointSize, palette.line).
struct PausedLabel: View {
    let model: AppModel

    private var ink: Color {
        let c = model.palette.line
        return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }

    var body: some View {
        Text("PAUSED")
            .font(.system(size: HUDFrameBuilder.pointSize, design: .monospaced))
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, OverlayLayout.insetPt)
            .allowsHitTesting(false)
            .accessibilityLabel("Paused")
    }
}

/// The window's content: the flight view, with the HUD over it. The keys are handled by the Metal
/// view, which is the window's first responder (see FlightInput.swift).
struct FlightView: View {
    @Bindable var model: AppModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            MetalView(model: model)
            // The HUD's text is Metal; this element carries it for VoiceOver.
            HUDAccessibility(model: model)
            // The key list sits bottom left and the route list above the strip, both where OverlayLayout put them (pixels,
            // converted to points by the backing scale). Until the first frame has laid them out, nothing is shown.
            if model.showKeys, let keys = model.overlayLayout?.keys {
                let ppp = model.pixelsPerPoint
                KeyLegendView(model: model)
                    .frame(width: keys.width / ppp, height: keys.height / ppp, alignment: .topLeading)
                    .offset(x: keys.minX / ppp, y: keys.minY / ppp)
            }
            // Z: PAUSED at the top centre, at every HUD level (the HUD's type, ink and no shadow, as the HUD text).
            if model.flightPaused {
                PausedLabel(model: model)
            }
            // Shift-C: the route picker, over the flight and under the route list.
            RoutePickerView(model: model)
            // Last, so the route list draws over the rest. It shows on its own after C, whatever H is set to.
            RouteListView(model: model)
        }
        .ignoresSafeArea()
        .onAppear {
            model.timing.mark("window appeared")
            model.timing.checkpoint("mark 5 window shown")
            #if DEBUG
            // Test hook for the layout captures, Debug builds only: GULLFIRE_WINDOW_SIZE=WxH sets the window's content size.
            if let size = ProcessInfo.processInfo.environment["GULLFIRE_WINDOW_SIZE"]?.split(separator: "x").compactMap({ Double($0) }),
               size.count == 2 {
                DispatchQueue.main.async {
                    let window = NSApplication.shared.windows.first(where: { $0.isVisible })
                    window?.setContentSize(NSSize(width: size[0], height: size[1]))
                    // GULLFIRE_WINDOW_CORNER=bottomright|bottomleft|topright|topleft puts the window in that corner of the main screen
                    // (the visible frame, so clear of the Dock and menu bar): a memory run that keeps the window uncovered.
                    if let corner = ProcessInfo.processInfo.environment["GULLFIRE_WINDOW_CORNER"], let window, let screen = NSScreen.main {
                        let v = screen.visibleFrame, f = window.frame
                        let x = corner.hasSuffix("right") ? v.maxX - f.width : v.minX
                        let y = corner.hasPrefix("top") ? v.maxY - f.height : v.minY
                        window.setFrameOrigin(NSPoint(x: x, y: y))
                    }
                }
            }
            #endif
            // Start full screen unless asked not to: the start screen's Display row (S1a), or GULLFIRE_WINDOWED=1 for a window.
            guard ProcessInfo.processInfo.environment["GULLFIRE_WINDOWED"] == nil else { return }
            guard model.flightGoesFullScreen else {
                // Window chosen: leave full screen if the start screen was shown in it.
                DispatchQueue.main.async {
                    if let window = NSApplication.shared.windows.first(where: { $0.isVisible }), window.styleMask.contains(.fullScreen) {
                        window.toggleFullScreen(nil)
                    }
                }
                return
            }
            #if DEBUG
            // The capture hook (SnapshotHook) sets the window's size itself and never goes full screen.
            guard ProcessInfo.processInfo.environment["GULLFIRE_SNAPSHOT_TO"] == nil else { return }
            #endif
            DispatchQueue.main.async {
                // Toggle only when not already full screen: macOS can restore the window in full
                // screen, and an unconditional toggle would then take it out again.
                if let window = NSApplication.shared.windows.first(where: { $0.isVisible }),
                   !window.styleMask.contains(.fullScreen) {
                    window.toggleFullScreen(nil)
                }
            }
        }
    }
}
