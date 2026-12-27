import Foundation
import GhosttyTheme
import Perception

@Perceptible
final class AppSettings {
    static let terminalAppearanceDidChange = Notification.Name("AppSettings.terminalAppearanceDidChange")
    static let defaultLightTheme = "Alabaster"
    static let defaultDarkTheme = "Afterglow"

    private enum Key {
        static let lightTheme = "lightTheme"
        static let darkTheme = "darkTheme"
        static let lightConfig = "lightConfig"
        static let darkConfig = "darkConfig"
        static let fontFamily = "fontFamily"
        static let fontSize = "fontSize"
        #if !DEBUG && !SIDELOAD
            static let caffeinateDisabled = "caffeinateDisabled"
        #endif
        static let shortcuts = "shortcuts"
    }

    private var storedLightTheme: String
    private var storedDarkTheme: String
    private var storedLightConfig: String
    private var storedDarkConfig: String
    private var storedFontFamily: String
    private var storedFontSize: Double

    var lightTheme: String {
        get { storedLightTheme }
        set { save { try saveTerminalAppearance(newValue, for: Key.lightTheme, at: \.storedLightTheme) } }
    }

    var darkTheme: String {
        get { storedDarkTheme }
        set { save { try saveTerminalAppearance(newValue, for: Key.darkTheme, at: \.storedDarkTheme) } }
    }

    var lightConfig: String {
        get { storedLightConfig }
        set { save { try saveTerminalAppearance(newValue, for: Key.lightConfig, at: \.storedLightConfig) } }
    }

    var darkConfig: String {
        get { storedDarkConfig }
        set { save { try saveTerminalAppearance(newValue, for: Key.darkConfig, at: \.storedDarkConfig) } }
    }

    var fontFamily: String {
        get { storedFontFamily }
        set { save { try setFontFamily(newValue) } }
    }

    var fontSize: Double {
        get { storedFontSize }
        set { save { try setFontSize(newValue) } }
    }

    func setFontFamily(_ family: String) throws {
        try saveTerminalAppearance(family, for: Key.fontFamily, at: \.storedFontFamily)
    }

    func setFontSize(_ size: Double) throws {
        try saveTerminalAppearance(size, for: Key.fontSize, at: \.storedFontSize)
    }

    #if DEBUG || SIDELOAD
        let isCaffeinateEnabled = true
    #else
        private(set) var isCaffeinateEnabled: Bool

        func setCaffeinateEnabled(_ enabled: Bool) throws {
            try store.update(!enabled, for: Key.caffeinateDisabled)
            isCaffeinateEnabled = enabled
        }
    #endif

    private var storedShortcuts: [TerminalShortcut]

    var shortcuts: [TerminalShortcut] {
        get { storedShortcuts }
        set {
            save {
                try store.update(newValue, for: Key.shortcuts)
                storedShortcuts = newValue
            }
        }
    }

    private let store: PreferenceStore

    init(store: PreferenceStore) {
        self.store = store
        storedLightTheme = Self.storedTheme(in: store, for: Key.lightTheme) ?? Self.defaultLightTheme
        storedDarkTheme = Self.storedTheme(in: store, for: Key.darkTheme) ?? Self.defaultDarkTheme
        storedLightConfig = store.value(String.self, for: Key.lightConfig) ?? ""
        storedDarkConfig = store.value(String.self, for: Key.darkConfig) ?? ""
        storedFontFamily = store.value(String.self, for: Key.fontFamily) ?? ""
        let size = store.value(Double.self, for: Key.fontSize) ?? 10
        if (8 ... 32).contains(size) {
            storedFontSize = size
        } else {
            AppDatabase.report(CocoaError(.coderReadCorrupt, userInfo: [NSDebugDescriptionErrorKey: "fontSize: \(size) outside 8...32"]))
            storedFontSize = 10
        }
        #if !DEBUG && !SIDELOAD
            isCaffeinateEnabled = !(store.value(Bool.self, for: Key.caffeinateDisabled) ?? false)
        #endif
        storedShortcuts = store.value([TerminalShortcut].self, for: Key.shortcuts) ?? []
    }

    private static func storedTheme(in store: PreferenceStore, for name: String) -> String? {
        guard let theme = store.value(String.self, for: name) else { return nil }
        guard theme.isEmpty || GhosttyThemeCatalog.theme(named: theme) != nil else {
            AppDatabase.report(CocoaError(.coderReadCorrupt, userInfo: [NSDebugDescriptionErrorKey: "\(name): unknown theme \(theme)"]))
            return nil
        }
        return theme
    }

    private func save(_ operation: () throws -> Void) {
        do {
            try operation()
        } catch {
            AppDatabase.report(error)
        }
    }

    private func saveTerminalAppearance<Value: Encodable>(_ value: Value, for name: String, at keyPath: ReferenceWritableKeyPath<AppSettings, Value>) throws {
        try store.update(value, for: name)
        self[keyPath: keyPath] = value
        NotificationCenter.default.post(name: Self.terminalAppearanceDidChange, object: self)
    }
}
