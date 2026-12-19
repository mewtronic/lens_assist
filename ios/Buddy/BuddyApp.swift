import AVFoundation
import BuddyCore
import SwiftUI

@main
struct BuddyApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.assistant)
                .environmentObject(model.food)
                .environmentObject(model.meeting)
                .environmentObject(model.brain)
                .environmentObject(model.ears)
                .environmentObject(model.net)
                .environmentObject(model.voice)
                .environmentObject(model.seer)
                .task { await model.startUp() }
        }
    }
}

/// Owns every engine once, so the assistant, food log and notetaker share one speech model and one LLM.
@MainActor
final class AppModel: ObservableObject {
    let brain = Brain()
    let ears = Ears()
    let voice = Voice()
    let net = NetworkMonitor()
    let food = FoodLog()
    let seer = Seer()
    lazy var assistant: Assistant = {
        let a = Assistant(brain: brain, ears: ears, voice: voice, net: net)
        a.seer = seer
        a.perform = { [weak self] act in await self?.perform(act) }
        return a
    }()
    lazy var meeting = MeetingRecorder(ears: ears, brain: brain)
    @Published var prepStatus = ""
    /// Selected tab: 0 Buddy, 1 Food, 2 Meeting, 3 Log.
    @Published var tab = 0

    /// Runs an action the user confirmed by voice or tap.
    func perform(_ act: AppAction) async {
        switch act {
        case .recordMeeting:
            tab = 2
            await meeting.start()
        case .logMeal:
            tab = 1
            food.cameraRequested = true
        }
    }

    init() { brain.seer = seer; seer.brain = brain }

    func startUp() async {
        MemoryGuard.configure()
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try? s.setActive(true)
        if net.isOnline { Task.detached { await AppModel.wakeCloud() } }
        async let a: Void = loadSpeech()
        async let b: Void = loadModel()
        _ = await (a, b)
    }

    private func loadSpeech() async { do { try await ears.prepare() } catch { ears.status = "speech error: \(error.localizedDescription)" } }
    private func loadModel() async {
        do { _ = try await brain.load(); await brain.warmUp() } catch { brain.status = "model error: \(error.localizedDescription)" }
    }

    /// Downloads everything the offline features need (speech, LLM, speaker models). Run once before going offline.
    func prepareOffline() async {
        prepStatus = "Preparing speech, language and speaker models…"
        do {
            try await ears.prepare()
            _ = try await brain.load()
            try await meeting.prepare()
            prepStatus = "Downloading the vision model…"
            _ = try await seer.load()
            _ = try await brain.load()
            prepStatus = "Ready for airplane mode: all models are on the phone."
        } catch { prepStatus = "Not ready: \(error.localizedDescription)" }
    }

    /// The cloud function sleeps when idle; one cheap request wakes it so the first real call is fast.
    nonisolated static func wakeCloud() async {
        guard let url = URL(string: Secrets.cloudURL) else { return }
        var r = URLRequest(url: url); r.httpMethod = "POST"; r.httpBody = Data("{}".utf8)
        r.setValue(Secrets.cloudKey, forHTTPHeaderField: "x-buddy-key")
        _ = try? await URLSession.shared.data(for: r)
    }
}
