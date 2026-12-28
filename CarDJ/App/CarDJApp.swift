import SwiftUI

@main
struct CarDJApp: App {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.player)
                .environmentObject(model.talk)
                .environmentObject(model.library)
                .environmentObject(model.connection)
                .environmentObject(model.settings)
                .foregroundColor(.white)
                .preferredColorScheme(.dark)
                .onOpenURL { model.open($0) }
        }
        .onChange(of: phase) { p in
            switch p {
            case .active: model.becameActive()
            case .background: model.wentToBackground()
            default: break
            }
        }
    }
}
