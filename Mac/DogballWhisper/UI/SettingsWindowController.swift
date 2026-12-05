import AppKit
import SwiftUI

/// Hosts the settings view in a normal window. An accessory app has no menu
/// bar of its own, so the window is created on demand and reused.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let preferences: Preferences
    private let models: ModelManager
    private let cleanupModel: CleanupModelStore
    private let onHotkeyChange: (HotkeyBinding) -> Void
    private let onLaunchAtLoginChange: () -> Void

    init(
        preferences: Preferences,
        models: ModelManager,
        cleanupModel: CleanupModelStore,
        onHotkeyChange: @escaping (HotkeyBinding) -> Void,
        onLaunchAtLoginChange: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.models = models
        self.cleanupModel = cleanupModel
        self.onHotkeyChange = onHotkeyChange
        self.onLaunchAtLoginChange = onLaunchAtLoginChange
    }

    func show() {
        if window == nil {
            let view = SettingsView(
                preferences: preferences, models: models, cleanupModel: cleanupModel,
                onHotkeyChange: onHotkeyChange,
                onLaunchAtLoginChange: onLaunchAtLoginChange)
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 520, height: 420),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Dogball Whisper Settings"
            window.contentView = NSHostingView(rootView: view)
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
