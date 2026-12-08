import Foundation

/// The icon chosen in the settings, kept where the app and its badge renderer both see it.
public enum AyuGramIconSettings {
    private static let key = "ayuGram.selectedIcon"

    public static var selectedName: String? {
        UserDefaults.standard.string(forKey: key)
    }

    public static func set(_ name: String?) {
        UserDefaults.standard.set(name ?? "AyuClassic", forKey: key)
    }
}
