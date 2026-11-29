import AppKit
import GullfireKit
import SwiftUI

/// The route list (D1), at the bottom centre in a box that catches the eye: a bright border, a dark fill in the
/// palette's ink, and bright text. Shown at launch and after C for 4 s, with the hint line under the routes (D4 to D6),
/// then faded over 0.5 s (dropped at once with Reduce Motion). The route that flies is marked `▶`, the word NOW and full opacity; the others are dimmer.
/// The marks carry the meaning, not the colour.
struct RouteListView: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Redraws at 30 Hz only while the list is on screen; the timing lives in RouteList.
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            if let list = model.routeList, let rect = model.overlayLayout?.route {
                let opacity = list.opacity(at: CACurrentMediaTime(), reduceMotion: reduceMotion)
                if opacity > 0 {
                    let ppp = model.pixelsPerPoint
                    // Clipped to its rect: OverlayLayout gives it less height when the window is short.
                    RouteListCard(list: list, line: model.palette.line)
                        .opacity(opacity)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(list.announcement)
                        .frame(width: rect.width / ppp, height: rect.height / ppp, alignment: .topLeading)
                        .clipped()
                        .offset(x: rect.minX / ppp, y: rect.minY / ppp)
                }
            }
        }
    }
}

/// The route list's box: its rows, the hint line and the frame. RouteListView places it; OverlaySizer measures it at its
/// natural size, so the layout gives it the room it needs.
struct RouteListCard: View {
    let list: RouteList
    let line: SIMD3<Float>

    private func color(_ c: SIMD3<Float>) -> Color {
        Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(list.header)
            ForEach(list.items.indices, id: \.self) { index in
                Text(list.row(at: index))
                    .opacity(index == list.current ? 1 : 0.7)
            }
            // D4, D5: the hint is on every showing, so the list always says how the route changes.
            Text(RouteList.hintLine)
                .padding(.top, 8)
        }
        .font(.system(.body, design: .monospaced))
        .foregroundStyle(color(line))
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(color(line * 0.2), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(color(line), lineWidth: 2))
    }
}
