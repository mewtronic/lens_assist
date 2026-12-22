import AVFoundation
import BuddyCore
import Foundation
import Speech
import SpeakerKit
import WhisperKit

/// Records the meeting's video (camera only, no sound) to its own file. The microphone is handled
/// separately by the speech engine and saved as a WAV, so video and audio are separate files.
final class MeetingCamera: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let output = AVCaptureMovieFileOutput()
    private var done: CheckedContinuation<URL?, Never>?

    /// Returns false if there is no camera or permission was refused (the meeting still records audio).
    func start(to url: URL) async -> Bool {
        guard await AVCaptureDevice.requestAccess(for: .video) else { return false }
        session.automaticallyConfiguresApplicationAudioSession = false
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input), session.canAddOutput(output)
        else { session.commitConfiguration(); return false }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        let s = session, o = output
        await Task.detached { s.startRunning() }.value
        o.startRecording(to: url, recordingDelegate: self)
        return true
    }

    func stop() async -> URL? {
        guard output.isRecording else { session.stopRunning(); return nil }
        return await withCheckedContinuation { c in
            done = c
            output.stopRecording()
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: Error?) {
        session.stopRunning()
        done?.resume(returning: FileManager.default.fileExists(atPath: url.path) ? url : nil)
        done = nil
    }

    static func writeWav(_ samples: [Float], to url: URL) throws {
        guard !samples.isEmpty,
              let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)),
              let dst = buf.floatChannelData?[0] else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in if let b = src.baseAddress { dst.update(from: b, count: samples.count) } }
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
                                                               AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false],
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buf)
    }
}

/// Live meeting transcription with Apple's on-device recogniser. Restarts the recognition request
/// about every 50 s (or when one ends) so long meetings keep going, and keeps a 16 kHz copy of the
/// audio for speaker separation afterwards. Nothing goes to a server.
final class LiveSpeech: @unchecked Sendable {
    struct Seg { var start: Double; var end: Double; var text: String }
    private struct Chunk { var offset: Double; var segs: [Seg] = []; var text = "" }

    private let lock = NSLock()
    private let audio = AVAudioEngine()
    private let recognizer: SFSpeechRecognizer
    private let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var chunks: [Int: Chunk] = [:]
    private var index = -1
    private var chunkStarted = Date()
    private var chunkDone = false
    private var samples: [Float] = []
    private var level: Float = 0

    init(recognizer: SFSpeechRecognizer) { self.recognizer = recognizer }

    func start() throws {
        let input = audio.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else { throw EarsError.unavailable("the microphone") }
        converter = AVAudioConverter(from: fmt, to: out)
        newChunk()
        input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] buf, _ in self?.onAudio(buf) }
        audio.prepare()
        try audio.start()
    }

    private func onAudio(_ buf: AVAudioPCMBuffer) {
        let r = lock.withLock { request }
        r?.append(buf)
        let l = AudioLevel.of(buf)
        var mono: [Float] = []
        if let conv = converter,
           let ob = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: AVAudioFrameCount(Double(buf.frameLength) * 16_000 / buf.format.sampleRate) + 64) {
            var fed = false
            var err: NSError?
            conv.convert(to: ob, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buf
            }
            if let p = ob.floatChannelData?[0] { mono = Array(UnsafeBufferPointer(start: p, count: Int(ob.frameLength))) }
        }
        lock.withLock { samples.append(contentsOf: mono); level = l }
    }

    private func newChunk() {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true   // never Apple's servers
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        let idx: Int = lock.withLock {
            request?.endAudio()
            index += 1
            chunks[index] = Chunk(offset: Double(samples.count) / 16_000)
            request = req
            chunkStarted = Date()
            chunkDone = false
            return index
        }
        let t = recognizer.recognitionTask(with: req) { [weak self] result, error in self?.onResult(idx, result, error) }
        lock.withLock { task = t }
    }

    private func onResult(_ idx: Int, _ result: SFSpeechRecognitionResult?, _ error: Error?) {
        lock.withLock {
            guard var c = chunks[idx] else { return }
            if let r = result {
                c.text = r.bestTranscription.formattedString
                c.segs = Self.group(r.bestTranscription.segments, offset: c.offset)
                chunks[idx] = c
                if r.isFinal && idx == index { chunkDone = true }
            } else if error != nil && idx == index { chunkDone = true }
        }
    }

    /// Words into sentence-sized lines: a new line after a pause, a full stop or 30 words.
    static func group(_ words: [SFTranscriptionSegment], offset: Double) -> [Seg] {
        let timed = words.contains { $0.timestamp > 0 || $0.duration > 0 }
        var lines: [Seg] = []
        var cur: Seg?
        for (i, w) in words.enumerated() {
            let a = offset + (timed ? w.timestamp : Double(i) * 0.4)
            let b = a + (timed ? max(w.duration, 0.1) : 0.4)
            if var c = cur, a - c.end < 0.8, c.text.split(separator: " ").count < 30,
               !(c.text.hasSuffix(".") || c.text.hasSuffix("?") || c.text.hasSuffix("!")) {
                c.text += " " + w.substring
                c.end = b
                cur = c
            } else {
                if let c = cur { lines.append(c) }
                cur = Seg(start: a, end: b, text: w.substring)
            }
        }
        if let c = cur { lines.append(c) }
        return lines
    }

    /// Called twice a second by the recorder: returns the text so far and rotates the request when due.
    func tick() -> (confirmed: String, draft: String, level: Float) {
        let (rotate, confirmed, draft, l): (Bool, String, String, Float) = lock.withLock {
            let keys = chunks.keys.sorted()
            return (chunkDone || Date().timeIntervalSince(chunkStarted) > 50,
                    keys.dropLast().compactMap { chunks[$0]?.text }.joined(separator: " "),
                    keys.last.flatMap { chunks[$0]?.text } ?? "",
                    level)
        }
        if rotate { newChunk() }
        return (confirmed, draft, l)
    }

    func stop() async -> (segs: [Seg], audio: [Float]) {
        audio.stop()
        audio.inputNode.removeTap(onBus: 0)
        lock.withLock { request?.endAudio() }
        for _ in 0..<40 {
            if lock.withLock({ chunkDone }) { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        lock.withLock { task }?.cancel()
        return lock.withLock { (chunks.keys.sorted().flatMap { chunks[$0]?.segs ?? [] }, samples) }
    }
}

struct MeetingLine: Codable, Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var speaker: Int
    var text: String
}

struct Meeting: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var lines: [MeetingLine] = []
    var speakerNames: [Int: String] = [:]
    var notes: MeetingNotes?
    var durationSec: Double = 0
    var videoFile: String?   // camera only, in Documents
    var audioFile: String?   // 16 kHz mono WAV, in Documents
    func name(_ s: Int) -> String { speakerNames[s] ?? (s < 0 ? "Unknown" : "Speaker \(s + 1)") }
    var transcript: String {
        lines.map { String(format: "[%02d:%02d] ", Int($0.start) / 60, Int($0.start) % 60) + "\(name($0.speaker)): \($0.text)" }
            .joined(separator: "\n")
    }
}

/// A fully offline notetaker: WhisperKit streams words as people talk, SpeakerKit (pyannote on Core ML)
/// labels who said what, and the on-phone model writes the notes. No network is used at any step.
@MainActor
final class MeetingRecorder: ObservableObject {
    @Published var recording = false
    @Published var liveConfirmed = ""
    @Published var liveDraft = ""
    @Published var stage = ""
    @Published var current: Meeting?
    @Published var past: [Meeting] = []
    @Published var lastError: String?
    @Published var elapsed: Double = 0

    let ears: Ears
    let brain: Brain
    private var streamer: AudioStreamTranscriber?
    private var live: LiveSpeech?
    @Published var recordVideo = UserDefaults.standard.object(forKey: "meetingVideo") as? Bool ?? true {
        didSet { UserDefaults.standard.set(recordVideo, forKey: "meetingVideo") }
    }
    @Published private(set) var camera: MeetingCamera?
    private var meetingId = UUID()
    func fileURL(_ name: String) -> URL { dir.appendingPathComponent(name) }
    private var speakerKit: SpeakerKit?
    private var startedAt = Date()
    private var segments: [TranscriptionSegment] = []
    private let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    init(ears: Ears, brain: Brain) {
        self.ears = ears; self.brain = brain
        if let d = try? Data(contentsOf: dir.appendingPathComponent("meetings.json")),
           let m = try? JSONDecoder().decode([Meeting].self, from: d) { past = m }
    }

    func persist() {
        if let d = try? JSONEncoder().encode(past) {
            try? d.write(to: dir.appendingPathComponent("meetings.json"), options: [.atomic, .completeFileProtection])
        }
    }

    /// Load the diarisation models once. They ship inside the app (already compiled for Core ML), so a meeting
    /// never waits on, or is broken by, a half-finished download. Concurrent callers share one load.
    func prepare() async throws {
        if speakerKit != nil { return }
        if let pending = speakerLoad { return try await pending.value }
        let task = Task { @MainActor in
            defer { self.speakerLoad = nil }
            let sk = try await SpeakerKit(Self.speakerConfig())
            try await sk.ensureModelsLoaded()
            self.speakerKit = sk
        }
        speakerLoad = task
        try await task.value
    }

    private var speakerLoad: Task<Void, Error>?

    /// The bundled models if present; otherwise (a build without them) download into a folder of our own.
    private static func speakerConfig() -> PyannoteConfig {
        if let bundled = Bundle.main.url(forResource: "speakerkit", withExtension: nil),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent(
               "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/coremldata.bin").path) {
            // Remove any half-downloaded copy left by older builds (the cause of "compile the model" errors).
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? FileManager.default.removeItem(at: docs.appendingPathComponent("huggingface/models/argmaxinc/speakerkit-coreml"))
            return PyannoteConfig(modelDownloadConfig: ModelDownloadConfig(modelRepo: "argmaxinc/speakerkit-coreml",
                                                                           modelFolder: bundled.path),
                                  download: false, load: true, verbose: false)
        }
        return PyannoteConfig(download: true, load: true, verbose: false)
    }

    func start() async {
        guard !recording else { return }
        lastError = nil
        meetingId = UUID()
        // Speaker separation runs after the meeting; fetch its models now if they aren't on the phone yet.
        if speakerKit == nil { Task { try? await self.prepare() } }
        if recordVideo {
            let cam = MeetingCamera()
            if await cam.start(to: fileURL("meeting-\(meetingId.uuidString).mov")) { camera = cam }
            else { lastError = "Camera unavailable: recording audio only." }
        }
        if ears.engine == .apple {
            do {
                try await ears.authorize()
                let l = LiveSpeech(recognizer: try ears.recognizer())
                liveConfirmed = ""; liveDraft = ""; segments = []; current = nil
                try l.start()
                live = l
                recording = true
                startedAt = Date()
                stage = "Listening on the phone. Words appear as people talk."
                Task {
                    while self.recording, let l = self.live {
                        let t = l.tick()
                        self.liveConfirmed = t.confirmed
                        self.liveDraft = t.draft
                        self.elapsed = Date().timeIntervalSince(self.startedAt)
                        try? await Task.sleep(nanoseconds: 500_000_000)
                    }
                }
            } catch {
                lastError = error.localizedDescription; stage = ""
                if let c = camera { _ = await c.stop(); camera = nil }
            }
            return
        }
        stage = "Loading Whisper (the first time downloads 632 MB)…"
        do {
            let w = try await ears.load()
            guard let tok = w.tokenizer else { lastError = "speech model has no tokenizer"; return }
            liveConfirmed = ""; liveDraft = ""; segments = []; current = nil; lastError = nil
            let s = AudioStreamTranscriber(
                audioEncoder: w.audioEncoder, featureExtractor: w.featureExtractor, segmentSeeker: w.segmentSeeker,
                textDecoder: w.textDecoder, tokenizer: tok, audioProcessor: w.audioProcessor,
                decodingOptions: Ears.decodeOptions(timestamps: true), requiredSegmentsForConfirmation: 2,
                silenceThreshold: 0.2, useVAD: true,
                stateChangeCallback: { _, new in
                    Task { @MainActor [weak self] in self?.update(new) }
                })
            streamer = s
            recording = true
            startedAt = Date()
            stage = "Listening. Words appear as people talk."
            Task.detached { try? await s.startStreamTranscription() }
            Task { while self.recording { self.elapsed = Date().timeIntervalSince(self.startedAt); try? await Task.sleep(nanoseconds: 500_000_000) } }
        } catch { lastError = error.localizedDescription }
    }

    private func update(_ s: AudioStreamTranscriber.State) {
        segments = s.confirmedSegments + s.unconfirmedSegments
        liveConfirmed = Ears.clean(s.confirmedSegments.map(\.text).joined(separator: " "))
        liveDraft = Ears.clean(s.unconfirmedSegments.map(\.text).joined(separator: " "))
    }

    func stop() async {
        guard recording else { return }
        let stopAt = Date()
        var segs: [(start: Double, end: Double, text: String)] = []
        var audio: [Float] = []
        if let l = live {
            recording = false
            stage = "Finishing the transcript…"
            let r = await l.stop()
            live = nil
            segs = r.segs.map { ($0.start, $0.end, $0.text) }
            audio = r.audio
        } else if let s = streamer, let w = ears.whisper {
            await s.stopStreamTranscription()
            recording = false
            try? await Task.sleep(nanoseconds: 300_000_000)
            audio = Array(w.audioProcessor.audioSamples)
            var ws = segments.filter { !Ears.clean($0.text).isEmpty }
            if ws.isEmpty {
                stage = "Transcribing…"
                ws = ((try? await w.transcribe(audioArray: audio, decodeOptions: Ears.decodeOptions(timestamps: true))) ?? []).flatMap(\.segments)
            }
            segs = ws.map { (Double($0.start), Double($0.end), $0.text) }
        } else { recording = false; return }
        var meeting = Meeting(id: meetingId, durationSec: Double(audio.count) / 16_000)
        if let cam = camera {
            stage = "Saving the video…"
            if let url = await cam.stop() { meeting.videoFile = url.lastPathComponent }
            camera = nil
        }
        let wav = "meeting-\(meetingId.uuidString).wav"
        if (try? MeetingCamera.writeWav(audio, to: fileURL(wav))) != nil, FileManager.default.fileExists(atPath: fileURL(wav).path) {
            meeting.audioFile = wav
        }

        // Who said what.
        stage = "Telling voices apart…"
        var turns: [(start: Double, end: Double, speaker: Int)] = []
        do {
            try await prepare()
            if let sk = speakerKit {
                var r = try await sk.diarize(audioArray: audio, options: PyannoteDiarizationOptions())
                if r.segments.isEmpty { r.updateSegments(minActiveOffset: 0) }
                turns = r.segments.map { (Double($0.startTime), Double($0.endTime), $0.speaker.speakerId ?? -1) }
            }
        } catch { lastError = "speaker separation: \(error.localizedDescription)" }

        meeting.lines = segs.filter { !Ears.clean($0.text).isEmpty }.map { seg in
            let a = seg.start, b = seg.end
            var best = -1, bestOverlap = 0.0
            var overlapBySpeaker: [Int: Double] = [:]
            for t in turns { overlapBySpeaker[t.speaker, default: 0] += max(0, min(b, t.end) - max(a, t.start)) }
            for (spk, o) in overlapBySpeaker where o > bestOverlap { best = spk; bestOverlap = o }
            return MeetingLine(start: a, end: b, speaker: best, text: Ears.clean(seg.text))
        }
        // Merge consecutive lines from the same speaker.
        var merged: [MeetingLine] = []
        for l in meeting.lines {
            if var last = merged.last, last.speaker == l.speaker, l.start - last.end < 1.5 {
                last.text += " " + l.text; last.end = l.end; merged[merged.count - 1] = last
            } else { merged.append(l) }
        }
        meeting.lines = merged
        // The wearer is closest to the mic: the loudest voice is labelled "Me".
        if let me = loudestSpeaker(audio: audio, turns: turns) { meeting.speakerNames[me] = "Me" }
        current = meeting

        stage = "Writing notes on the phone…"
        meeting.notes = await writeNotes(meeting)
        meeting.notes?.secondsToNotes = Date().timeIntervalSince(stopAt)
        current = meeting
        past.insert(meeting, at: 0)
        persist()
        stage = String(format: "Notes ready in %.0f s, fully offline.", meeting.notes?.secondsToNotes ?? 0)
    }

    private func loudestSpeaker(audio: [Float], turns: [(start: Double, end: Double, speaker: Int)]) -> Int? {
        var energy: [Int: (Double, Int)] = [:]
        for t in turns where t.speaker >= 0 {
            let a = max(0, Int(t.start * 16_000)), b = min(audio.count, Int(t.end * 16_000))
            guard b > a else { continue }
            var sum = 0.0
            for i in stride(from: a, to: b, by: 4) { sum += Double(audio[i] * audio[i]) }
            let e = energy[t.speaker] ?? (0, 0)
            energy[t.speaker] = (e.0 + sum, e.1 + (b - a) / 4)
        }
        let rms = energy.mapValues { $0.1 > 0 ? $0.0 / Double($0.1) : 0 }
        guard rms.count >= 2, let top = rms.max(by: { $0.value < $1.value }) else { return nil }
        let second = rms.filter { $0.key != top.key }.map(\.value).max() ?? 0
        return top.value > second * 1.8 ? top.key : nil
    }

    func rename(_ speaker: Int, to name: String) {
        guard var m = current else { return }
        m.speakerNames[speaker] = name
        current = m
        if let i = past.firstIndex(where: { $0.id == m.id }) { past[i] = m }
        persist()
    }

    func regenerateNotes() async {
        guard var m = current else { return }
        let t0 = Date()
        stage = "Writing notes on the phone…"
        m.notes = await writeNotes(m)
        m.notes?.secondsToNotes = Date().timeIntervalSince(t0)
        current = m
        if let i = past.firstIndex(where: { $0.id == m.id }) { past[i] = m }
        persist()
        stage = "Notes updated."
    }

    // MARK: notes, written and then checked against the transcript

    static let notesSystem = """
    You write meeting notes from a transcript. People may switch between Hindi, English and Hinglish. Write the notes in English.
    Use only what was said. Never invent names, tasks or dates.
    Reply with exactly these four sections and nothing else:
    SUMMARY:
    - main points, 2 to 5 lines
    DECISIONS:
    - only what the group agreed. An idea that was raised and then dropped or rejected is NOT a decision.
    ACTIONS:
    - task | owner | due
    DROPPED:
    - ideas that were raised and then dropped
    For ACTIONS, owner is the person who agreed to do it (write OPEN if nobody took it) and due is the date or day said (write NONE if no date was said).
    Write "- none" under a section with nothing in it.
    """

    func writeNotes(_ m: Meeting) async -> MeetingNotes {
        let words = m.transcript.split(separator: " ").count
        var text: String
        do {
            if words <= 2200 {
                text = try await brain.complete(system: Self.notesSystem, prompt: "TRANSCRIPT:\n\(m.transcript)", maxTokens: 700, temperature: 0.2)
            } else {
                // An hour is about 10,000 words: write notes per part, then merge them, so memory stays small.
                var partial: [String] = []
                var chunk: [String] = []
                var count = 0
                for line in m.transcript.components(separatedBy: "\n") {
                    chunk.append(line); count += line.split(separator: " ").count
                    if count > 1800 {
                        partial.append(try await brain.complete(system: Self.notesSystem, prompt: "TRANSCRIPT PART:\n" + chunk.joined(separator: "\n"), maxTokens: 500, temperature: 0.2))
                        chunk = []; count = 0
                    }
                }
                if !chunk.isEmpty { partial.append(try await brain.complete(system: Self.notesSystem, prompt: "TRANSCRIPT PART:\n" + chunk.joined(separator: "\n"), maxTokens: 500, temperature: 0.2)) }
                text = try await brain.complete(system: Self.notesSystem + "\nYou are given notes from consecutive parts of one meeting. Merge them; a later part can change or drop an earlier decision.",
                                                prompt: partial.enumerated().map { "PART \($0.offset + 1):\n\($0.element)" }.joined(separator: "\n\n"),
                                                maxTokens: 800, temperature: 0.2)
            }
        } catch {
            lastError = "notes: \(error.localizedDescription)"
            return MeetingNotes(summary: ["Notes could not be written: \(error.localizedDescription)"])
        }
        var notes = NotesCheck.parse(text)
        notes.model = brain.choice.rawValue
        return Self.verify(notes, meeting: m)
    }

    static func verify(_ notes: MeetingNotes, meeting: Meeting) -> MeetingNotes {
        NotesCheck.verify(notes, speakers: meeting.lines.map { meeting.name($0.speaker) },
                          said: meeting.lines.map(\.text).joined(separator: " "))
    }

    func markdown(_ m: Meeting) -> String {
        guard let n = m.notes else { return m.transcript }
        var s = "# Meeting notes, \(m.date.formatted(date: .abbreviated, time: .shortened))\n\n## Summary\n"
        s += n.summary.map { "- \($0)" }.joined(separator: "\n")
        s += "\n\n## Decisions\n" + (n.decisions.isEmpty ? "- none" : n.decisions.map { "- \($0)" }.joined(separator: "\n"))
        s += "\n\n## Actions\n" + (n.actions.isEmpty ? "- none" : n.actions.map { "- [ ] \($0.task) (owner: \($0.owner), due: \($0.due))" }.joined(separator: "\n"))
        s += "\n\n## Raised and dropped\n" + (n.dropped.isEmpty ? "- none" : n.dropped.map { "- \($0)" }.joined(separator: "\n"))
        s += "\n\n## Transcript\n" + m.transcript
        return s
    }
}
