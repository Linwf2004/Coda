import Foundation

/// Version marker embedded in the binary so the plugin shelf (插件收纳)
/// can identify this plugin later by scanning the dylib, same convention
/// as the other lanrenwanji-collection plugins.
let codaAIStemsVersionMarker = "CodaVer|AIStems|1.0.2"

/// Plugin data directories. Everything this plugin owns lives under
/// Documents/CodaAIStems/ inside the host app sandbox; nothing is written
/// anywhere else, and deleting that folder removes all plugin data.
enum PluginDirs {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    static var root: URL {
        documents.appendingPathComponent("CodaAIStems", isDirectory: true)
    }

    static var models: URL {
        root.appendingPathComponent("Models", isDirectory: true)
    }

    static var stemCache: URL {
        root.appendingPathComponent("StemCache", isDirectory: true)
    }

    /// Partial model downloads kept for resume across cancel/failure/relaunch.
    static var downloads: URL {
        root.appendingPathComponent("Downloads", isDirectory: true)
    }

    static func ensureCreated() {
        for dir in [root, models, stemCache, downloads] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

/// The on/off switch. Stored in Documents/CodaPlugins.plist under the key
/// `AIStemsEnabled` — the same file the lanrenwanji plugin shelf uses for
/// its toggles — so the shelf can adopt this plugin later without a
/// migration. Default is off: the key is absent until the user turns the
/// plugin on in its own settings page.
enum PluginPrefs {
    static let enabledKey = "AIStemsEnabled"

    static var plistURL: URL {
        PluginDirs.documents.appendingPathComponent("CodaPlugins.plist")
    }

    static var isEnabled: Bool {
        guard let dict = NSDictionary(contentsOf: plistURL) as? [String: Any] else {
            return false
        }
        return (dict[enabledKey] as? NSNumber)?.boolValue ?? false
    }

    static func setEnabled(_ enabled: Bool) {
        var dict = (NSDictionary(contentsOf: plistURL) as? [String: Any]) ?? [:]
        dict[enabledKey] = enabled
        (dict as NSDictionary).write(to: plistURL, atomically: true)
    }

    // Floating-button position, persisted as fractions of the screen size
    // so it survives rotation and different devices.
    private static let buttonXKey = "aistems.buttonXFraction"
    private static let buttonYKey = "aistems.buttonYFraction"

    static var buttonPositionFraction: (x: Double, y: Double) {
        let defaults = UserDefaults.standard
        // Default anchor: in the player's bottom icon row, just left of
        // the comment icon, aligned with that row. A position the user
        // dragged to is stored and wins.
        let x = defaults.object(forKey: buttonXKey) as? Double ?? 0.47
        let y = defaults.object(forKey: buttonYKey) as? Double ?? 0.935
        return (min(max(x, 0.02), 0.98), min(max(y, 0.05), 0.95))
    }

    static func saveButtonPositionFraction(x: Double, y: Double) {
        UserDefaults.standard.set(x, forKey: buttonXKey)
        UserDefaults.standard.set(y, forKey: buttonYKey)
    }
}
