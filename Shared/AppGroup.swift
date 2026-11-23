import Foundation

/// Storage shared by the app and the keyboard.
enum AppGroup {
    static let identifier = Bundle.main.object(forInfoDictionaryKey: "SimplePolishAppGroup") as! String
    static let defaults = UserDefaults(suiteName: identifier)!
    static let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)!

    /// Opened by the keyboard's Record button: the app records, since keyboards can't use the microphone.
    static let recordURL = URL(string: "simplepolish://record")!

    /// Text the app made from a recording, waiting for the keyboard to type it.
    enum PendingText {
        private static let textKey = "pendingText"
        private static let dateKey = "pendingTextDate"
        /// A recording left this long is from an earlier visit, not the field the keyboard is in now.
        private static let lifetime: TimeInterval = 5 * 60

        static func set(_ text: String) {
            defaults.set(Date(), forKey: dateKey)
            defaults.set(text, forKey: textKey)
        }

        /// The waiting text, if any, removed so it's typed once.
        static func take() -> String? {
            guard let text = defaults.string(forKey: textKey),
                  let date = defaults.object(forKey: dateKey) as? Date else { return nil }
            defaults.removeObject(forKey: textKey)
            defaults.removeObject(forKey: dateKey)
            return Date().timeIntervalSince(date) < lifetime ? text : nil
        }
    }
}
