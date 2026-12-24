import BSSFeedback
import GullfireKit
import SwiftUI

@main
struct GullfireApp: App {
    @State private var model = AppModel()
    @StateObject private var chooseMap = ChooseMapAvailability()
    @StateObject private var savePlan = SavePlanAvailability()
    /// The Advanced-only menu items read this (the flight's mode). Flight ▸ Mode is gone (D-0077).
    @StateObject private var modes = ModeAvailability()
    /// Reads the quit request's sender for the log (`QuitSource`); it never refuses a quit.
    @NSApplicationDelegateAdaptor(QuitSource.self) private var quitSource
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    /// Test hook for the M5 screenshots only: GULLFIRE_APPEARANCE=light|dark forces a colour scheme on
    /// the new windows. Unset, the windows follow the system appearance.
    private var appearance: ColorScheme? {
        switch ProcessInfo.processInfo.environment["GULLFIRE_APPEARANCE"] {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    var body: some Scene {
        WindowGroup("Gullfire") {
            Group {
                if model.city != nil {
                    // The flight, and over it the start screen while ⌘O has the flight paused (S1b). A Fly on the same map
                    // changes the generation, so the flight's view (and renderer) is made anew.
                    ZStack {
                        FlightView(model: model)
                            .id(model.flightGeneration)
                        if model.startScreen != nil {
                            StartScreenView(model: model)
                        }
                    }
                } else if model.catalog.isEmpty {
                    EmptyStateView(looked: AppModel.cityDirectory().path)
                } else {
                    StartScreenView(model: model)
                }
            }
            .frame(minWidth: 640, minHeight: 360)
            // The Flight menu observes `chooseMap`, not the model, so the menu item is enabled exactly when it does something.
            .onChange(of: model.canChooseMap, initial: true) { _, _ in
                chooseMap.update(mapCount: model.city != nil ? max(1, model.catalog.count) : model.catalog.count)
                FlightMenu.refresh()
            }
            // Flight ▸ Save Plan… the same way: enabled in flight with a plan on the map and no panel open.
            .onChange(of: model.canSavePlan, initial: true) { _, _ in
                savePlan.update(inFlight: model.city != nil, planOnMap: model.planOnMap,
                                panelOpen: model.routePicker != nil || model.savePlan != nil || model.startScreen != nil)
                FlightMenu.refresh()
            }
            // The Advanced-only items follow the flight's mode the same way.
            .onChange(of: model.flightMode, initial: true) { _, _ in
                modes.update(flightMode: model.flightMode, preference: model.gameMode)
                FlightMenu.refresh()
            }
            .onChange(of: model.gameMode, initial: true) { _, _ in
                modes.update(flightMode: model.flightMode, preference: model.gameMode)
                FlightMenu.refresh()
            }
            .preferredColorScheme(appearance)
            .onAppear {
                // Test hook for the M5 screenshots, Debug builds only: GULLFIRE_SHOW_ABOUT=1 opens the About window at launch.
                // Deferred by a second: opening a window inside the first onAppear stopped the main window appearing.
                #if DEBUG
                SnapshotHook.chooseMapProof(model: model)
                SnapshotHook.run(attribution: { model.city?.manifest.attribution }) { NSApp.windows.filter(\.isVisible).max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height } }
                if ProcessInfo.processInfo.environment["GULLFIRE_SHOW_ABOUT"] == "1" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { openWindow(id: "about") }
                }
                // Test hook for the Settings screenshots, Debug builds only: GULLFIRE_SHOW_SETTINGS=1 opens Settings at launch.
                if ProcessInfo.processInfo.environment["GULLFIRE_SHOW_SETTINGS"] == "1" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { openSettings() }
                }
                #endif
            }
        }
        Window("About Gullfire", id: "about") {
            AboutView(attribution: model.city?.manifest.attribution)
                .preferredColorScheme(appearance)
        }
        .windowResizability(.contentSize)
        Settings {
            SettingsView(model: model)
                .preferredColorScheme(appearance)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Gullfire") { openWindow(id: "about") }
            }
            // Menu items for every flight key, so the app is usable without the README.
            // They carry no key equivalents, except Start Screen… (Command-O) and Save Plan… (Command-S): the keys belong to the flight view.
            FlightCommands(model: model, availability: chooseMap, savePlanAvailability: savePlan, modes: modes)
            CommandMenu("Music") {
                Button("Next Track (N)") { model.nextTrack() }
                Button("Play or Pause (,)") { model.togglePause() }
                Button("Music On or Off (M)") { model.toggleMusic() }
            }
            CommandMenu("View") {
                Button("Cycle Palette (B)") { model.cyclePalette() }
                    .disabled(!modes.allows("b"))
                Button("Show or Hide Performance (P)") { model.showPerformance.toggle() }
                    .disabled(!modes.allows("p"))
                Button("Cycle HUD (H)") { model.cycleHUD() }
                Button("Show or Hide Key Commands (K)") { model.showKeys.toggle() }
                Button("Show or Hide Boundary Globe") { model.showGlobe.toggle() }
                if model.hasGlider {
                    Button("Show or Hide Glider (G)") { model.flight?.toggleGlider() }
                        .disabled(!modes.allows("g"))
                }
                Button("Toggle Resolution") { model.toggleResolutionFromMenu() }
            }
            // Help ▸ Report an Issue… opens a new issue on the public repository, with the versions filled in (Gadgets BSSFeedback).
            FeedbackCommands(repository: "Big-Shame-Software/Gullfire")
        }
    }
}

/// The Flight menu. It is a `Commands` struct that observes `availability` (an ObservableObject), so Start Screen… is greyed out
/// unless it does something: when a map was found. A command that read the `@Observable` model inside the
/// `.commands` closure, or a focused value, stayed disabled for good after the first map was chosen (measured in the app).
/// ⌘O is a key equivalent on the item, so it works in full screen, where the menu bar is hidden; it does nothing while the item is
/// greyed out.
private struct FlightCommands: Commands {
    let model: AppModel
    @ObservedObject var availability: ChooseMapAvailability
    @ObservedObject var savePlanAvailability: SavePlanAvailability
    @ObservedObject var modes: ModeAvailability

    var body: some Commands {
        CommandMenu("Flight") {
            Button("Level Off (R)") { model.flight?.levelOff() }
            Button("Cycle Route (C)") { model.flight?.cycleRoute() }
                .disabled(!modes.allows("c"))
            // Not while the start screen is over the paused flight (S1b): the flight comes back as it was.
            Button("Toggle Cruise / Manual (Space)") { if model.startScreen == nil { model.flight?.toggleCruise() } }
            Divider()
            // The mode is chosen on the start screen only (D-0070, D-0077): there is no Mode menu.
            Button(ChooseMap.menuTitle) { model.openStartScreen() }
                .keyboardShortcut(KeyEquivalent(ChooseMap.shortcutKey), modifiers: .command)
                .disabled(!availability.isAvailable)
            Button(SavePlan.menuTitle) { model.flight?.savePlan() }
                .keyboardShortcut(KeyEquivalent(SavePlan.shortcutKey), modifiers: .command)
                .disabled(!savePlanAvailability.isAvailable || !modes.allows("save-plan"))
        }
    }
}

/// SwiftUI copies a command's enabled state into its menu item only when the menu opens, and Command-O never opens the menu (in
/// full screen the menu bar is hidden), so a first Command-O met the state from before. After the state changes this asks the
/// Flight menu to refresh through its own delegate, the call AppKit makes when a menu is about to open.
@MainActor
enum FlightMenu {
    static func refresh() {
        // Next turn of the run loop, after SwiftUI has rebuilt the commands from the new state.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard let menu = NSApp.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == "Flight" }) else { return }
            menu.delegate?.menuNeedsUpdate?(menu)
        }
    }
}
