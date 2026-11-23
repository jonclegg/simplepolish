import SwiftUI

@main
struct SimplePolishApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .onOpenURL { url in
                    guard url == AppGroup.recordURL else { return }
                    Task { await model.recordForKeyboard() }
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    guard phase == .active else { return }
                    CleanupLog.mirrorToDocuments()
                    model.prepare()
                }
        }
    }
}
