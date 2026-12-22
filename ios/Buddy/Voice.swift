import AVFoundation
import BuddyCore

/// One voice for every answer, whether the on-phone model or the cloud wrote it, so the
/// online/offline switch can't be heard. Speaks clause by clause as text streams in.
@MainActor
final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var speaking = false
    @Published private(set) var voiceNames: [String: String] = [:]
    /// The user's choice per language from Settings ("" = automatic), by voice identifier.
    @Published var hiVoiceID = UserDefaults.standard.string(forKey: "voice.hi") ?? "" {
        didSet { UserDefaults.standard.set(hiVoiceID, forKey: "voice.hi"); refreshNames() }
    }
    @Published var enVoiceID = UserDefaults.standard.string(forKey: "voice.en") ?? "" {
        didSet { UserDefaults.standard.set(enVoiceID, forKey: "voice.en"); refreshNames() }
    }
    private let synth = AVSpeechSynthesizer()
    private var queued = 0
    private var firstAudioHandler: (() -> Void)?
    var onFinishedAll: (() -> Void)?

    override init() {
        super.init()
        synth.delegate = self
        synth.usesApplicationAudioSession = true
        refreshNames()
        // Voices downloaded in Settings while Buddy is open show up without a restart.
        NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshNames() }
        }
    }

    func refreshNames() {
        for lang in Lang.allCases { voiceNames[lang.rawValue] = voice(for: lang).map(Self.label) ?? "system default" }
    }

    /// Siri's voices ("Voice 1", "Voice 2" in Settings) are used whenever iOS offers them to apps.
    static func isSiri(_ v: AVSpeechSynthesisVoice) -> Bool {
        v.identifier.lowercased().contains("siri") || v.name.lowercased().contains("siri")
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        let q = v.quality == .premium ? "Premium" : v.quality == .enhanced ? "Enhanced" : "Compact"
        let region = Locale.current.localizedString(forIdentifier: v.language) ?? v.language
        return "\(v.name)\(isSiri(v) ? " (Siri)" : "") · \(q) · \(region)"
    }

    /// Voices iOS offers this app: Hindi voices for Devanagari, English voices for English and Hinglish.
    /// Indian voices first, then Siri voices, then the best quality, then female (Buddy speaks as a woman in Hindi).
    static func choices(for lang: Lang) -> [AVSpeechSynthesisVoice] {
        let code = lang == .hi ? "hi-IN" : "en-IN", prefix = lang == .hi ? "hi" : "en"
        func key(_ v: AVSpeechSynthesisVoice) -> (Int, Int, Int, Int) {
            (v.language == code ? 1 : 0, isSiri(v) ? 1 : 0, v.quality.rawValue, v.gender == .female ? 1 : 0)
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(prefix) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { key($0) > key($1) }
    }

    /// The voice chosen in Settings, else the best Indian voice (Siri's if iOS offers it).
    func voice(for lang: Lang) -> AVSpeechSynthesisVoice? {
        let id = lang == .hi ? hiVoiceID : enVoiceID
        if !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        let code = lang == .hi ? "hi-IN" : "en-IN"
        return Self.choices(for: lang).first { $0.language == code } ?? AVSpeechSynthesisVoice(language: code)
    }

    /// Call before a turn's first chunk; `handler` fires when the first word is actually audible.
    func expectFirstAudio(_ handler: @escaping () -> Void) { firstAudioHandler = handler }

    func speak(_ text: String, lang: Lang) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let u = AVSpeechUtterance(string: clean)
        u.voice = voice(for: Lang.detect(clean, fallback: lang))
        u.postUtteranceDelay = 0.02
        queued += 1
        speaking = true
        synth.speak(u)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        queued = 0
        speaking = false
        firstAudioHandler = nil
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        Task { @MainActor in
            if let h = self.firstAudioHandler { self.firstAudioHandler = nil; h() }
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in
            self.queued = max(0, self.queued - 1)
            if self.queued == 0 { self.speaking = false; self.onFinishedAll?() }
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in
            self.queued = max(0, self.queued - 1)
            if self.queued == 0 { self.speaking = false }
        }
    }
}

extension Lang {
    /// Pick the voice per chunk: a Devanagari chunk always gets the Hindi voice.
    static func detect(_ text: String, fallback: Lang) -> Lang {
        let d = LanguageDetector.detect(text)
        return d == .hi ? .hi : (fallback == .hi ? .en : fallback)
    }
}

/// Splits streaming text into speakable pieces: a sentence end, or a comma after enough words.
struct ClauseChunker {
    private var buffer = ""
    mutating func push(_ text: String) -> [String] {
        buffer += text
        var out: [String] = []
        while let idx = buffer.firstIndex(where: { ".?!।\n".contains($0) || ($0 == "," && wordCount(upTo: $0) >= 6) }) {
            let piece = String(buffer[...idx])
            buffer = String(buffer[buffer.index(after: idx)...])
            if !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(piece) }
        }
        return out
    }
    mutating func flush() -> String { defer { buffer = "" }; return buffer }
    private func wordCount(upTo ch: Character) -> Int {
        guard let i = buffer.firstIndex(of: ch) else { return 0 }
        return buffer[..<i].split(separator: " ").count
    }
}
