import SwiftUI

@main
struct InAppExitNodeApp: App {
    @State private var model = ExitNodeModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
        .onChange(of: scenePhase) { _, phase in
            // In-app mode: iOS suspends the app shortly after it leaves the
            // foreground, and a suspended app cannot forward traffic. Leave
            // the tailnet cleanly instead of going silent, and come back
            // when the user returns.
            switch phase {
            case .background: model.pauseForBackground()
            case .active: model.resumeFromBackground()
            default: break
            }
        }
    }
}
