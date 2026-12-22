import AppIntents

/// "Hey Siri, DJ in Car DJ" → "What do you want to hear?" → the answer goes to the DJ service.
struct AskDJIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask the DJ"
    static var description = IntentDescription("Ask the Car DJ for some music.")
    static var openAppWhenRun = false

    @Parameter(title: "Request", requestValueDialog: IntentDialog("What do you want to hear?"))
    var request: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answer = await AppModel.shared.ask(request)
        return .result(dialog: IntentDialog(stringLiteral: answer))
    }
}

struct CarDJShortcuts: AppShortcutsProvider {
    // iOS 16 form (no shortTitle / systemImageName, which are iOS 17)
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskDJIntent(), phrases: [
            "DJ in \(.applicationName)",
            "Ask \(.applicationName) for music",
            "Play something in \(.applicationName)",
        ])
    }
}
