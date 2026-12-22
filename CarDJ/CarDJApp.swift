import SwiftUI

@main
struct CarDJApp: App {
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.player)
                .environmentObject(model.settings)
                .preferredColorScheme(.dark)
        }
    }
}
