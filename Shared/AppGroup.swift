import Foundation

/// Storage shared by the app and the keyboard.
enum AppGroup {
    static let identifier = Bundle.main.object(forInfoDictionaryKey: "SimplePolishAppGroup") as! String
    static let defaults = UserDefaults(suiteName: identifier)!
    static let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)!

    /// Opened by the keyboard's Record button: the app records, since keyboards can't use the microphone.
    static let recordURL = URL(string: "simplepolish://record")!

    /// Text the app made from a recording, waiting for the keyboard to type it.
    /// Text and time are one value under one key, so the keyboard can never read
    /// one recording's text with another's time.
    enum PendingText {
        private static let key = "pendingText"
        /// A recording left this long is from an earlier visit, not the field the keyboard is in now.
        private static let lifetime: TimeInterval = 5 * 60

        static func set(_ text: String) {
            defaults.set(["text": text, "date": Date()], forKey: key)
        }

        /// The waiting text, if any, removed so it's typed once.
        static func take() -> String? {
            guard let value = defaults.dictionary(forKey: key) else { return nil }
            defaults.removeObject(forKey: key)
            guard let text = value["text"] as? String, let date = value["date"] as? Date,
                  Date().timeIntervalSince(date) < lifetime else { return nil }
            return text
        }
    }
}
