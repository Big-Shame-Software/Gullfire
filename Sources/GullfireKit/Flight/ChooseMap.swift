import Foundation

/// Getting between the start screen and flight (⌘O; the type keeps its old name): the words and rules the app and its tests
/// share, so the menu and the key list cannot drift apart.
public enum ChooseMap {
    /// The menu item, Flight ▸ Start Screen… (S1a: the start screen replaced the map chooser).
    public static let menuTitle = "Start Screen…"
    /// Its shortcut is Command plus this key. It is a menu key equivalent, so it works in full screen (where the menu bar is
    /// hidden) as well as in a window.
    public static let shortcutKey: Character = "o"

    /// The command does something whenever there is a map to choose: in flight it opens the start screen, and on the start screen
    /// it goes to the MAP field. With no map found it does nothing.
    public static func isAvailable(mapCount: Int) -> Bool {
        mapCount >= 1
    }
}

/// What the Flight ▸ Start Screen… menu item reads. A menu command that read the app model directly never saw it change, so the
/// window copies the rule's inputs here and the menu observes this object, which does invalidate it.
@MainActor
public final class ChooseMapAvailability: ObservableObject {
    @Published public private(set) var isAvailable = false

    public init() {}

    /// Called whenever the window's state changes.
    public func update(mapCount: Int) {
        let now = ChooseMap.isAvailable(mapCount: mapCount)
        if now != isAvailable { isAvailable = now }
    }
}
