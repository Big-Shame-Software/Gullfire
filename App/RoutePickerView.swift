import AppKit
import GullfireKit
import SwiftUI

/// The route picker (Shift-C): a panel centred across the window, its top at 20% of the window's height, drawn in the look of
/// RouteListCard. It has nothing focusable, so the Metal view stays the first responder and takes the keys (FlightInput.swift).
struct RoutePickerView: View {
    let model: AppModel

    var body: some View {
        ZStack {
            GeometryReader { geo in
                if let picker = model.routePicker {
                    VStack(spacing: 0) {
                        RoutePickerCard(picker: picker, line: model.palette.line)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, geo.size.height * 0.2)
                }
            }
            .allowsHitTesting(false)
            // The SAVE PLAN panel (⌘S) is drawn here too, so it shows wherever the picker does (the flight view, the capture).
            SavePlanView(model: model)
        }
    }
}

/// The picker's box: the header, the filter line, the rows (the selection at full opacity, the others at 0.7), and the hint
/// line. At most `RoutePicker.maxRows` rows show: the model keeps the selection among them (`rowsShown`). The rows are drawn
/// as a plain stack, not a ScrollView, so the panel also draws in the capture (ImageRenderer leaves a ScrollView blank).
struct RoutePickerCard: View {
    let picker: RoutePicker
    let line: SIMD3<Float>

    /// One row's height: the line height of the body font, so every row is exactly this tall and the list's height is exact.
    private var rowPoints: CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        return ceil(font.ascender - font.descender + font.leading)
    }

    private func color(_ c: SIMD3<Float>) -> Color {
        Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }

    var body: some View {
        let shown = picker.rowsShown
        VStack(alignment: .leading, spacing: 4) {
            Text(RoutePicker.header)
            if let ask = picker.deleteAskLines {
                // ⌘⌫ on a saved plan: the question takes the place of the filter and the rows until Return or Esc answers it.
                Text(ask[0])
                Text(ask[1]).padding(.top, 8)
            } else {
            Text(picker.filterLine)
            // Each row is exactly rowPoints tall, so the stack's height is the rows' height, headings included.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(picker.sections.enumerated()), id: \.offset) { _, section in
                    let rows = section.rows.filter { shown.contains($0.position) }
                    // The header above is the first section's title; a later section gets its own heading.
                    if !rows.isEmpty, section.title != RoutePicker.header {
                        Text(section.title)
                            .frame(height: rowPoints, alignment: .leading)
                    }
                    ForEach(rows, id: \.position) { row in
                        Text(picker.row(for: row.item))
                            .frame(height: rowPoints, alignment: .leading)
                            .opacity(row.position == picker.selection ? 1 : 0.7)
                    }
                }
            }
            Text(RoutePicker.hintLine)
                .padding(.top, 8)
            // While a saved plan is selected, the hint for moving it to the Trash.
            if picker.selected?.section == RoutePicker.plansSection {
                Text(RoutePicker.planHintLine)
            }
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
        .accessibilityLabel(picker.announcement)
    }
}
