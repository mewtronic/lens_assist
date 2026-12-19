import AVFoundation
import Foundation
import Speech
import WhisperKit

/// Which on-phone speech recogniser Buddy listens with. Both run on the iPhone; audio never leaves it.
enum SpeechEngine: String, CaseIterable, Identifiable {
    case apple = "Apple on-device (instant, built in)"
    case whisper = "Whisper large-v3 turbo (632 MB download)"
    var id: String { rawValue }
}

enum EarsError: LocalizedError {
    case notAllowed, unavailable(String), notOnDevice(String)
    var errorDescription: String? {
        switch self {
        case .notAllowed:
            return "Microphone or speech recognition is off for Buddy. Turn both on in Settings > Buddy."
        case .unavailable(let l):
            return "Speech recognition for \(l) is not available right now."
        case .notOnDevice(let l):
            return "On-device speech for \(l) is not installed on this iPhone, and Buddy never sends audio to a server. Add it under Settings > General > Keyboard > Dictation Languages, or pick English (India)."
        }
    }
}

/// Shared between the audio thread, the recogniser callback and the UI loop.
final class SpeechBox: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    private var final = false
    private var changed = Date()
    private var level: Float = 0
    func set(text t: String, final f: Bool) {
        lock.withLock { if t != text { text = t; changed = Date() }; if f { final = true } }
    }
    func finish() { lock.withLock { final = true } }
    func setLevel(_ l: Float) { lock.withLock { level = l } }
    func snapshot() -> (text: String, final: Bool, changed: Date, level: Float) {
        lock.withLock { (text, final, changed, level) }
    }
}

enum AudioLevel {
    /// 0...1 loudness of a buffer (RMS, scaled so normal speech sits around 0.5 to 1).
    static func of(_ buf: AVAudioPCMBuffer) -> Float {
        guard let ch = buf.floatChannelData?[0] else { return 0 }
        let n = Int(buf.frameLength)
        guard n > 1 else { return 0 }
        var sum: Float = 0
        for i in stride(from: 0, to: n, by: 2) { sum += ch[i] * ch[i] }
        return min(1, sqrt(sum / Float(n / 2)) * 12)
    }
}

/// On-phone speech recognition. Default: Apple's built-in recogniser with `requiresOnDeviceRecognition`
/// (fails closed rather than using Apple's servers). Option: WhisperKit (Core ML on the Neural Engine).
@MainActor
final class Ears: ObservableObject {
    @Published var status = "not loaded"
    @Published private(set) var ready = false
    @Published private(set) var listening = false
    @Published private(set) var level: Float = 0
    /// Words recognised so far, shown live while listening.
    @Published private(set) var partial = ""
    @Published var engine: SpeechEngine {
        didSet { UserDefaults.standard.set(engine.rawValue, forKey: "speechEngine"); ready = false; status = "speech: \(engine.rawValue)" }
    }
    @Published var locale: String {
        didSet { UserDefaults.standard.set(locale, forKey: "speechLocale"); ready = false }
    }
    static let locales: [(id: String, name: String)] = [("en-IN", "English (India)"), ("hi-IN", "हिंदी Hindi"), ("en-US", "English (US)")]

    @Published var modelName: String {
        didSet { UserDefaults.standard.set(modelName, forKey: "whisperModel"); whisper = nil; ready = false }
    }
    static let models = ["openai_whisper-large-v3-v20240930_turbo_632MB", "openai_whisper-small", "openai_whisper-base"]

    private(set) var whisper: WhisperKit?
    private var loading: Task<WhisperKit, Error>?
    private var stopRequested = false

    init() {
        modelName = UserDefaults.standard.string(forKey: "whisperModel") ?? Ears.models[0]
        engine = SpeechEngine(rawValue: UserDefaults.standard.string(forKey: "speechEngine") ?? "") ?? .apple
        locale = UserDefaults.standard.string(forKey: "speechLocale") ?? "en-IN"
    }

    /// Ask for the microphone and speech permissions, and check the chosen recogniser is on the phone.
    func prepare() async throws {
        switch engine {
        case .apple:
            try await authorize()
            _ = try recognizer()
            ready = true
            status = "speech ready (Apple on-device, \(locale))"
        case .whisper:
            try await authorize()
            _ = try await load()
        }
    }

    func authorize() async throws {
        let speech = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        let mic = await AVAudioApplication.requestRecordPermission()
        guard mic, engine == .whisper || speech == .authorized else { throw EarsError.notAllowed }
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func recognizer() throws -> SFSpeechRecognizer {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: locale)) else { throw EarsError.unavailable(locale) }
        guard r.supportsOnDeviceRecognition else { throw EarsError.notOnDevice(locale) }
        return r
    }

    func load() async throws -> WhisperKit {
        if let w = whisper { return w }
        if let t = loading { return try await t.value }
        status = "loading speech model (first time downloads it)"
        let name = modelName
        let t = Task { () throws -> WhisperKit in
            try await WhisperKit(WhisperKitConfig(model: name, verbose: false, prewarm: true, load: true, download: true))
        }
        loading = t
        defer { loading = nil }
        let w = try await t.value
        whisper = w
        ready = true
        status = "speech ready (\(name.replacingOccurrences(of: "openai_whisper-", with: "")))"
        return w
    }

    static func decodeOptions(language: String? = nil, timestamps: Bool = false) -> DecodingOptions {
        var o = DecodingOptions()
        o.task = .transcribe
        o.language = language
        o.detectLanguage = language == nil
        o.usePrefillPrompt = language != nil
        o.skipSpecialTokens = true
        o.withoutTimestamps = !timestamps
        o.temperature = 0
        return o
    }

    /// Records one utterance and returns the text. Ends 1 s after the speaker stops, or on `finish()`.
    func listenOnce(maxSeconds: Double = 15) async throws -> (text: String, asrMs: Int) {
        switch engine {
        case .apple: return try await listenApple(maxSeconds: maxSeconds)
        case .whisper: return try await listenWhisper(maxSeconds: maxSeconds)
        }
    }

    func finish() { stopRequested = true }

    // MARK: Apple on-device

    nonisolated private static func makeTap(_ req: SFSpeechAudioBufferRecognitionRequest, _ box: SpeechBox) -> AVAudioNodeTapBlock {
        { buf, _ in
            req.append(buf)
            box.setLevel(AudioLevel.of(buf))
        }
    }

    nonisolated private static func makeHandler(_ box: SpeechBox) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            if let r = result { box.set(text: r.bestTranscription.formattedString, final: r.isFinal) }
            else if error != nil { box.finish() }
        }
    }

    private func listenApple(maxSeconds: Double) async throws -> (text: String, asrMs: Int) {
        try await authorize()
        let rec = try recognizer()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true   // never Apple's servers
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        let box = SpeechBox()
        let audio = AVAudioEngine()
        let input = audio.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else { throw EarsError.unavailable("the microphone") }
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt, block: Self.makeTap(req, box))
        audio.prepare()
        try audio.start()
        let task = rec.recognitionTask(with: req, resultHandler: Self.makeHandler(box))
        ready = true
        status = "speech ready (Apple on-device, \(locale))"

        stopRequested = false
        listening = true
        partial = ""
        let started = Date()
        while true {
            try? await Task.sleep(nanoseconds: 80_000_000)
            let s = box.snapshot()
            level = s.level
            partial = s.text
            if stopRequested || s.final { break }
            let age = Date().timeIntervalSince(started)
            if age > maxSeconds { break }
            if s.text.isEmpty { if age > 7 { break } else { continue } }  // nobody spoke
            if Date().timeIntervalSince(s.changed) > 1.0 && s.level < 0.3 { break }  // speaker went quiet
        }
        let spokenEnd = Date()
        audio.stop()
        input.removeTap(onBus: 0)
        req.endAudio()
        listening = false
        level = 0
        for _ in 0..<20 where !box.snapshot().final { try? await Task.sleep(nanoseconds: 80_000_000) }
        task.cancel()
        let text = box.snapshot().text.trimmingCharacters(in: .whitespacesAndNewlines)
        partial = ""
        return (text, Int(Date().timeIntervalSince(spokenEnd) * 1000))
    }

    // MARK: WhisperKit

    private func listenWhisper(maxSeconds: Double) async throws -> (text: String, asrMs: Int) {
        let w = try await load()
        stopRequested = false
        listening = true
        defer { listening = false; level = 0 }
        try w.audioProcessor.startRecordingLive(inputDeviceID: nil) { _ in }
        let started = Date()
        var heardSpeech = false
        var quietSince: Date?
        while !stopRequested, Date().timeIntervalSince(started) < maxSeconds {
            try await Task.sleep(nanoseconds: 80_000_000)
            let e = w.audioProcessor.relativeEnergy.suffix(3).max() ?? 0
            level = e
            if e > 0.32 { heardSpeech = true; quietSince = nil }
            else if heardSpeech {
                if quietSince == nil { quietSince = Date() }
                if let q = quietSince, Date().timeIntervalSince(q) > 0.7 { break }
            } else if Date().timeIntervalSince(started) > 6 { break }  // nobody spoke
        }
        w.audioProcessor.stopRecording()
        let samples = Array(w.audioProcessor.audioSamples)
        guard heardSpeech || stopRequested, samples.count > 8_000 else { return ("", 0) }
        let t0 = Date()
        let text = try await transcribe(samples)
        return (text, Int(Date().timeIntervalSince(t0) * 1000))
    }

    /// Hindi is sometimes detected as Urdu (and written in Urdu script). Anything that isn't
    /// English or Hindi is decoded again as Hindi.
    func transcribe(_ samples: [Float]) async throws -> String {
        let w = try await load()
        var results = try await w.transcribe(audioArray: samples, decodeOptions: Self.decodeOptions())
        let lang = results.first?.language ?? "en"
        if lang != "en" && lang != "hi" {
            results = try await w.transcribe(audioArray: samples, decodeOptions: Self.decodeOptions(language: "hi"))
        }
        return Self.clean(results.map(\.text).joined(separator: " "))
    }

    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)|<\|[^|]*\|>"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
