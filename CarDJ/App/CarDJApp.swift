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
            diary("phase \(p)")
            switch p {
            case .active: model.becameActive()
            case .background: model.wentToBackground()
            default: break
            }
        }
    }
}

import os

/// Only for finding out what iOS does; to be removed.
func diary(_ text: String) {
    DispatchQueue.main.async {
        let scenes = UIApplication.shared.connectedScenes.map { "\($0.session.role.rawValue.suffix(24)):\($0.activationState.rawValue)" }.sorted()
        Logger(subsystem: "com.cardj.app", category: "diary").notice("\(text, privacy: .public) | app \(UIApplication.shared.applicationState.rawValue, privacy: .public) \(scenes, privacy: .public)")
    }
}