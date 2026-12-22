import Foundation

/// Storage shared by the app and the keyboard.
enum AppGroup {
    static let identifier = Bundle.main.object(forInfoDictionaryKey: "SimplePolishAppGroup") as! String
    static let defaults = UserDefaults(suiteName: identifier)!
    static let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)!

    /// Opened by the keyboard's Record button: the app records, since keyboards can't use the microphone.
    static let recordURL = URL(string: "simplepolish://record")!

    /// What the app heard in a recording, waiting for the keyboard to type.
    /// Text and time are one value under one key, so the keyboard can never read
    /// one recording's text with another's time.
    enum PendingTranscript {
        private static let key = "pendingTranscript"
        /// A recording left this long is from an earlier visit, not the field the keyboard is in now.
        private static let lifetime: TimeInterval = 5 * 60

        static func set(_ text: String, recordedAt date: Date = Date()) {
            defaults.set(["text": text, "date": date], forKey: key)
        }

        /// The waiting transcript, if any, removed so it's typed once.
        static func take() -> String? {
            guard let value = defaults.dictionary(forKey: key) else { return nil }
            defaults.removeObject(forKey: key)
            guard let text = value["text"] as? String, let date = value["date"] as? Date,
                  Date().timeIntervalSince(date) < lifetime else { return nil }
            return text
        }
    }

    /// Opened by the keyboard's Polish button when the app isn't running: the
    /// app runs the big model, which is far too large for a keyboard, on the text
    /// left in `BigPolishJob`.
    static let bigPolishURL = URL(string: "simplepolish://bigpolish")!

    /// Posted by the keyboard when it leaves a Polish for an app that is
    /// already running behind it (`BigPolishService.isRunning`).
    static let bigPolishRequestNotification = "com.jonclegg.SimplePolish.bigPolishRequest"

    /// Posted by the keyboard as it appears while the app runs behind it, so the
    /// app loads the model before Polish is tapped.
    static let bigPolishWarmUpNotification = "com.jonclegg.SimplePolish.bigPolishWarmUp"

    static func postDarwinNotification(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(name as CFString), nil, nil, true)
    }

    /// While the app is kept running in the background for Polish, it notes
    /// the time every second; the keyboard hands it work only while that's fresh.
    enum BigPolishService {
        static let stoppedMessage = "SimplePolish stopped running in the background. Nothing was changed; try again."

        private static let key = "bigPolishServiceBeat"

        static func beat() {
            defaults.set(Date(), forKey: key)
        }

        static func stop() {
            defaults.removeObject(forKey: key)
        }

        static var isRunning: Bool {
            guard let beat = defaults.object(forKey: key) as? Date else { return false }
            return Date().timeIntervalSince(beat) < 3
        }
    }

    /// One Polish handed from the keyboard to the app and back. The keyboard
    /// writes the text box's whole text; the app marks it accepted and adds the
    /// polished text; the keyboard swaps it in, waiting in place when the app was
    /// already running, or once the person comes back from the app.
    enum BigPolishJob {
        struct Value: Codable, Equatable {
            let id: UUID
            let date: Date
            let before: String
            /// When the app took the job, so it runs once and the keyboard knows the app is on it.
            var acceptedAt: Date?
            var after: String?
            /// How many parts were left as typed because the rewrite changed a name or lost a link or number.
            var partsLeftAsTyped = 0
            var failure: String?
        }

        private static let key = "bigPolishJob"
        /// A job left this long is from an earlier visit; it's dropped rather than typed.
        private static let lifetime: TimeInterval = 10 * 60

        // About 300 characters in 20 seconds on iPhone Air. Allow for slower
        // phones and leave time to swap in the result before the job expires.
        static func backgroundTimeLimit(forCharacters count: Int) -> Duration {
            .seconds(min(60 + count / 8, Int(lifetime) - 30))
        }

        static func start(_ text: String) -> Value {
            let value = Value(id: UUID(), date: Date(), before: text)
            save(value)
            return value
        }

        static func save(_ value: Value) {
            // Encoding these plain fields can't fail.
            defaults.set(try! JSONEncoder().encode(value), forKey: key)
        }

        static func current() -> Value? {
            guard let data = defaults.data(forKey: key) else { return nil }
            // A job saved by an earlier build may not read; it's dropped, not typed.
            guard let value = try? JSONDecoder().decode(Value.self, from: data) else {
                EventLog.write("big polish job unreadable, dropped")
                clear()
                return nil
            }
            guard Date().timeIntervalSince(value.date) < lifetime else {
                clear()
                return nil
            }
            return value
        }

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
