import AVFoundation
import BuddyCore

/// One voice for every answer, whether the on-phone model or the cloud wrote it, so the
/// online/offline switch can't be heard. Speaks clause by clause as text streams in.
@MainActor
final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var speaking = false
    @Published private(set) var voiceNames: [String: String] = [:]
    private let synth = AVSpeechSynthesizer()
    private var queued = 0
    private var firstAudioHandler: (() -> Void)?
    var onFinishedAll: (() -> Void)?

    override init() {
        super.init()
        synth.delegate = self
        synth.usesApplicationAudioSession = true
        for lang in Lang.allCases { voiceNames[lang.rawValue] = voice(for: lang)?.name ?? "system default" }
    }

    /// Best installed voice: Hindi for Devanagari, Indian English for English and Hinglish.
    /// Prefers premium/enhanced quality and a female voice (Buddy speaks as a woman in Hindi).
    func voice(for lang: Lang) -> AVSpeechSynthesisVoice? {
        let code = lang == .hi ? "hi-IN" : "en-IN"
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == code }
        return all.sorted { a, b in
            if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
            return (a.gender == .female ? 1 : 0) > (b.gender == .female ? 1 : 0)
        }.first ?? AVSpeechSynthesisVoice(language: code)
    }

    /// Call before a turn's first chunk; `handler` fires when the first word is actually audible.
    func expectFirstAudio(_ handler: @escaping () -> Void) { firstAudioHandler = handler }

    func speak(_ text: String, lang: Lang) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let u = AVSpeechUtterance(string: clean)
        u.voice = voice(for: Lang.detect(clean, fallback: lang))
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        u.pitchMultiplier = 1.05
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
