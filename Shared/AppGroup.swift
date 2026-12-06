import Foundation

/// Storage shared by the app and the keyboard.
enum AppGroup {
    static let identifier = Bundle.main.object(forInfoDictionaryKey: "SimplePolishAppGroup") as! String
    static let defaults = UserDefaults(suiteName: identifier)!
    static let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)!

    /// Opened by the keyboard's Record button: the app records, since keyboards can't use the microphone.
    static let recordURL = URL(string: "simplepolish://record")!

    /// What the app heard in a recording, waiting for the keyboard to clean up and type.
    /// Text and time are one value under one key, so the keyboard can never read
    /// one recording's text with another's time.
    enum PendingTranscript {
        private static let key = "pendingTranscript"
        /// A recording left this long is from an earlier visit, not the field the keyboard is in now.
        private static let lifetime: TimeInterval = 5 * 60

        private static let documentKey = "recordDocument"

        /// The keyboard notes which text box Record was tapped in, so the
        /// recording types itself only there.
        static func noteDocument(_ id: UUID?) {
            defaults.set(id?.uuidString, forKey: documentKey)
        }

        static func set(_ text: String, recordedAt date: Date = Date()) {
            defaults.set(["text": text, "date": date], forKey: key)
        }

        /// How long after a recording the keyboard types it on its own into
        /// whatever text box it shows in: coming back from the app usually
        /// starts a new text box as far as iOS is concerned, even the same one.
        private static let typesItselfFor: TimeInterval = 2 * 60

        /// The waiting transcript, if any, and whether to type it here without
        /// asking: in the text box Record was tapped in, or shortly after recording. Left in place.
        static func peek(for document: UUID?) -> (text: String, date: Date, typesItself: Bool)? {
            guard let value = defaults.dictionary(forKey: key),
                  let text = value["text"] as? String, let date = value["date"] as? Date else { return nil }
            let age = Date().timeIntervalSince(date)
            guard age < lifetime else {
                defaults.removeObject(forKey: key)
                return nil
            }
            if value["waitsToBeAsked"] as? Bool == true { return (text, date, false) }
            return (text, date, (document.map { defaults.string(forKey: documentKey) == $0.uuidString } ?? false) || age < typesItselfFor)
        }

        /// Keeps a transcript the keyboard couldn't type, for Type what you
        /// said; it never types itself again, so a failure can't repeat on its own.
        static func putBack(_ text: String, recordedAt date: Date) {
            defaults.set(["text": text, "date": date, "waitsToBeAsked": true], forKey: key)
        }

        /// Removes the waiting transcript, so it's typed once.
        static func clear() {
            defaults.removeObject(forKey: key)
        }
    }

    /// The keyboard notes each time it shows with Full Access, so the app can
    /// tell the keyboard is set up. Without Full Access it can't write here at all.
    enum KeyboardCheckIn {
        private static let key = "keyboardLastSeen"

        static func record() {
            defaults.set(Date(), forKey: key)
        }

        static var lastSeen: Date? {
            defaults.object(forKey: key) as? Date
        }
    }
}
