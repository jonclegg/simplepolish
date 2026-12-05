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
                    switch phase {
                    case .active:
                        EventLog.mirrorToDocuments()
                        model.refresh()
                        model.prepare()
                    case .background:
                        model.appWillLeaveFront()
                    case .inactive:
                        break
                    @unknown default:
                        break
                    }
                }
        }
    }
}
