import AppIntents

// Siri and the Shortcuts app.

// Intents that start music say so, otherwise iOS wouldn't let the app begin to play while it is in the background. iOS 17 has
// a new name for this protocol; the phone's iOS 16 only knows the old one, so the conformances stand in "deprecated" extensions.
@available(*, deprecated) extension AskDJIntent: AudioStartingIntent {}
@available(*, deprecated) extension ResumeIntent: AudioStartingIntent {}
@available(*, deprecated) extension NextIntent: AudioStartingIntent {}
@available(*, deprecated) extension ContinueBookIntent: AudioStartingIntent {}

/// "Ask Car DJ for music" → "What do you want to hear?" → the answer goes to the DJ.
struct AskDJIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask the DJ"
    static var description = IntentDescription("Ask for music, an album, a mix or a book in your own words.")
    static var openAppWhenRun = false

    @Parameter(title: "Request", requestValueDialog: IntentDialog("What do you want to hear?"))
    var request: String

    static var parameterSummary: some ParameterSummary { Summary("Ask the DJ for \(\.$request)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answer = await AppModel.shared.askAndWait(request)
        return .result(dialog: IntentDialog(stringLiteral: answer))
    }
}

struct TalkIntent: AppIntent {
    static var title: LocalizedStringResource = "Talk to the DJ"
    static var description = IntentDescription("Opens Car DJ with the microphone on.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.sheet = nil
        // the app needs a moment to be in front before it may record
        try? await Task.sleep(nanoseconds: 400_000_000)
        AppModel.shared.talk.begin()
        return .result()
    }
}

struct ResumeIntent: AppIntent {
    static var title: LocalizedStringResource = "Resume music"
    static var description = IntentDescription("Goes on with what was playing.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let player = AppModel.shared.player
        guard let t = player.current else { return .result(dialog: "Nothing to go on with. Ask the DJ for something.") }
        AppModel.shared.playForSiri { $0.play() }
        return .result(dialog: IntentDialog(stringLiteral: t.known ? "\(t.title), by \(t.artist)." : "Here you go."))
    }
}

struct PauseIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause music"
    static var description = IntentDescription("Pauses Car DJ.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.player.pause()
        return .result()
    }
}

struct NextIntent: AppIntent {
    static var title: LocalizedStringResource = "Next song"
    static var description = IntentDescription("Skips to the next song.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.playForSiri { $0.next() }
        return .result()
    }
}

struct WhatsPlayingIntent: AppIntent {
    static var title: LocalizedStringResource = "What's playing"
    static var description = IntentDescription("Says the song, artist and album.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let t = AppModel.shared.player.current, t.known else { return .result(dialog: "Nothing is playing.") }
        let album = t.album.isEmpty ? "" : ", from \(t.album)"
        return .result(dialog: IntentDialog(stringLiteral: "This is \(t.title) by \(t.artist)\(album)."))
    }
}

struct LikeIntent: AppIntent {
    static var title: LocalizedStringResource = "Like this song"
    static var description = IntentDescription("Adds the song that is playing to your favorites.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        guard let t = model.player.current else { return .result(dialog: "Nothing is playing.") }
        if !t.liked { model.toggleLike() }
        return .result(dialog: IntentDialog(stringLiteral: "\(t.title) is one of your favorites now."))
    }
}

struct ContinueBookIntent: AppIntent {
    static var title: LocalizedStringResource = "Continue my audiobook"
    static var description = IntentDescription("Goes on with spoken word where you stopped.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answer = await AppModel.shared.askAndWait("continue my audiobook")
        return .result(dialog: IntentDialog(stringLiteral: answer))
    }
}

struct CarDJShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskDJIntent(), phrases: [
            "Ask \(.applicationName) for music",
            "DJ in \(.applicationName)",
            "Play something in \(.applicationName)",
        ])
        AppShortcut(intent: TalkIntent(), phrases: [
            "Talk to \(.applicationName)",
            "Open the microphone in \(.applicationName)",
        ])
        AppShortcut(intent: ResumeIntent(), phrases: [
            "Resume \(.applicationName)",
            "Resume music in \(.applicationName)",
        ])
        AppShortcut(intent: PauseIntent(), phrases: ["Pause \(.applicationName)"])
        AppShortcut(intent: NextIntent(), phrases: ["Next song in \(.applicationName)", "Skip in \(.applicationName)"])
        AppShortcut(intent: WhatsPlayingIntent(), phrases: [
            "What's playing in \(.applicationName)",
            "What song is this in \(.applicationName)",
        ])
        AppShortcut(intent: LikeIntent(), phrases: ["Like this song in \(.applicationName)"])
        AppShortcut(intent: ContinueBookIntent(), phrases: [
            "Continue my book in \(.applicationName)",
            "Continue my audiobook in \(.applicationName)",
        ])
    }
}
