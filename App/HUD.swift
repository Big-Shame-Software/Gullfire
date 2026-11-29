import SwiftUI

/// The HUD's text is drawn by the Metal renderer (HUDFrame, TextRenderer). VoiceOver reads it through this one invisible
/// element, whose label is the same text, joined with commas, refreshed at most 4 times a second (MetalView).
struct HUDAccessibility: View {
    let model: AppModel

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.hudSpeech)
    }
}
