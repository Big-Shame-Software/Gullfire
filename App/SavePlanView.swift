import AppKit
import GullfireKit
import SwiftUI

/// The SAVE PLAN panel (⌘S), drawn in the look of the route picker (`RoutePickerCard`): a box across the window, its top at 20% of the
/// window's height. It has nothing focusable, so the Metal view stays the first responder and takes the keys (FlightInput.swift).
/// `RoutePickerView` draws it, so the places that draw the picker (the flight view and the overlay capture) draw this too.
struct SavePlanView: View {
    let model: AppModel

    var body: some View {
        GeometryReader { geo in
            if let prompt = model.savePlan {
                VStack(spacing: 0) {
                    SavePlanCard(prompt: prompt, line: model.palette.line)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, geo.size.height * 0.2)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The panel's box: the header, then the name line and its hint, or the replace question and its hint.
struct SavePlanCard: View {
    let prompt: SavePlanPrompt
    let line: SIMD3<Float>

    private func color(_ c: SIMD3<Float>) -> Color {
        Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(SavePlanPrompt.header)
            ForEach(Array(prompt.lines.enumerated()), id: \.offset) { index, text in
                Text(text)
                    .padding(.top, index == prompt.lines.count - 1 ? 8 : 0)
            }
        }
        .font(.system(.body, design: .monospaced))
        .foregroundStyle(color(line))
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(color(line * 0.2), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(color(line), lineWidth: 2))
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(prompt.announcement)
    }
}
