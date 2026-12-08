#if DEBUG
import AppKit
import GullfireKit
import SwiftUI

/// Capture build only (GULLFIRE_OVERLAY_PNG=<file.png>): writes the SwiftUI overlays, the key list and the route list, each
/// at the place OverlayLayout gave it, as a PNG with a transparent background. The capture composes it over the Metal frame
/// (GULLFIRE_FRAME_PNG), since the Metal frame carries the HUD but not the SwiftUI views.
@MainActor
enum OverlayCapture {
    private struct Stack: View {
        let model: AppModel
        let size: CGSize

        var body: some View {
            ZStack(alignment: .topLeading) {
                if model.showKeys, let keys = model.overlayLayout?.keys {
                    let ppp = model.pixelsPerPoint
                    KeyLegendView(model: model)
                        .frame(width: keys.width / ppp, height: keys.height / ppp, alignment: .topLeading)
                        .offset(x: keys.minX / ppp, y: keys.minY / ppp)
                }
                if model.flightPaused {
                    PausedLabel(model: model)
                }
                RoutePickerView(model: model)
                RouteListView(model: model)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    /// `size` is the drawable's size in points. The image is written at the drawable's pixel size.
    static func write(model: AppModel, size: CGSize, to path: String) {
        let renderer = ImageRenderer(content: Stack(model: model, size: size))
        renderer.scale = model.pixelsPerPoint
        if let l = model.overlayLayout {
            print("gullfire-overlay: layout topLeft \(l.topLeft) strip \(l.strip) map \(String(describing: l.map)) keys \(String(describing: l.keys)) route \(String(describing: l.route))")
        }
        print("gullfire-overlay: showKeys \(model.showKeys) keys \(String(describing: model.overlayLayout?.keys)) route \(String(describing: model.overlayLayout?.route)) routeList \(model.routeList != nil) size \(size) scale \(model.pixelsPerPoint)")
        guard let image = renderer.cgImage else {
            print("gullfire-overlay: ImageRenderer gave no image")
            return
        }
        print("gullfire-overlay: image \(image.width)x\(image.height)")
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
    }
}

/// Capture build only (GULLFIRE_LAYOUT_PNG=<file.png>, 1.4 layout check): hosts the real key list and route list in a window that
/// is never ordered on screen (no focus, no Space change), renders them at the drawable's pixel size, composites them over the
/// Metal frame (GULLFIRE_FRAME_PNG, written first), and logs each SwiftUI view's natural size against the rect OverlayLayout gave
/// it, plus any overlapping pair of rectangles. The HUD's text is Metal, so its fit is by construction (it wraps to its rect).
extension OverlayCapture {
    static func layoutProbe(model: AppModel, pixelWidth: Int, pixelHeight: Int, framePath: String?, to path: String) {
        let ppp = max(1, model.pixelsPerPoint)
        let size = CGSize(width: Double(pixelWidth) / ppp, height: Double(pixelHeight) / ppp)
        let host = NSHostingView(rootView: Stack(model: model, size: size))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        // Natural sizes against the rects, in points.
        if let layout = model.overlayLayout {
            if let keys = layout.keys, model.showKeys {
                let nat = NSHostingView(rootView: KeyLegendView(model: model)).fittingSize
                print("gullfire-layout: keys rect \(keys.width / ppp)x\(keys.height / ppp) pt, natural \(nat.width)x\(nat.height) pt")
            }
            if let route = layout.route, let list = model.routeList {
                let nat = NSHostingView(rootView: RouteListCard(list: list, line: model.palette.line)).fittingSize
                print("gullfire-layout: route rect \(route.width / ppp)x\(route.height / ppp) pt, natural \(nat.width)x\(nat.height) pt, rows \(list.items.count)")
            }
            var named: [(String, CGRect)] = [("topLeft", layout.topLeft), ("strip", layout.strip)]
            if let map = layout.map { named.append(("map", map)) }
            if let keys = layout.keys { named.append(("keys", keys)) }
            if let route = layout.route { named.append(("route", route)) }
            let pairs = OverlayLayout.overlaps(named.map(\.1))
            print("gullfire-layout: rects " + named.map { "\($0.0) \(Int($0.1.minX)),\(Int($0.1.minY)) \(Int($0.1.width))x\(Int($0.1.height))" }.joined(separator: "; "))
            print("gullfire-layout: overlapping pairs \(pairs.map { "\(named[$0.0].0)/\(named[$0.1].0)" }) (none means no two intersect)")
        } else {
            print("gullfire-layout: no overlay layout")
        }

        // The overlays alone at the pixel size, transparent where nothing is drawn.
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else {
            print("gullfire-layout: could not make a bitmap")
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(pixelWidth) / size.width, y: CGFloat(pixelHeight) / size.height)
        host.displayIgnoringOpacity(host.bounds, in: context)
        NSGraphicsContext.restoreGraphicsState()
        guard let overlay = rep.cgImage else { return }

        // Over the Metal frame when there is one.
        let whole = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        guard let out = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        var frame: CGImage?
        if let framePath, let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: framePath) as CFURL, nil) {
            frame = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        if let frame { out.draw(frame, in: whole) }
        out.draw(overlay, in: whole)
        guard let image = out.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        print("gullfire-layout: wrote \(path) (\(pixelWidth)x\(pixelHeight), frame \(frame != nil ? "under" : "absent"))")
    }
}
#endif
