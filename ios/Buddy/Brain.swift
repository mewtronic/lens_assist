import Foundation
import HuggingFace
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import MLXVLM
import Tokenizers

enum LocalModelChoice: String, CaseIterable, Identifiable, Codable {
    case gemma4E2B = "Gemma 4 E2B (chat + vision in one model)"
    case qwen3_4b = "Qwen3 4B Instruct"
    case qwen3_1_7b = "Qwen3 1.7B (fastest, least coherent)"
    var id: String { rawValue }
    var configuration: ModelConfiguration {
        switch self {
        case .gemma4E2B: return VLMRegistry.gemma4_E2B_it_4bit
        case .qwen3_1_7b: return LLMRegistry.qwen3_1_7b_4bit
        case .qwen3_4b: return ModelConfiguration(id: "mlx-community/Qwen3-4B-Instruct-2507-4bit")
        }
    }
    /// Gemma 4 E2B also sees images, so chat and vision share one copy in memory (held by Seer).
    var sharedWithVision: Bool { self == .gemma4E2B }
    /// Size of the 4-bit weights in memory (Gemma 4 E2B's file includes its vision and audio towers).
    var weightsGB: Double {
        switch self {
        case .gemma4E2B: return 3.55
        case .qwen3_4b: return 2.3
        case .qwen3_1_7b: return 1.0
        }
    }
}

/// The on-phone language model (4-bit MLX weights on the iPhone GPU). Downloaded once, then fully offline.
@MainActor
final class Brain: ObservableObject {
    @Published var status = "not loaded"
    @Published var progress: Double = 0
    @Published private(set) var ready = false
    @Published var choice: LocalModelChoice {
        didSet { UserDefaults.standard.set(choice.rawValue, forKey: "localModel"); container = nil; ready = false; active = nil; MemoryGuard.release() }
    }
    /// The model actually in use: `choice`, or a smaller one when this iPhone can't spare the memory.
    @Published private(set) var active: LocalModelChoice?
    var usesSharedModel: Bool { (active ?? choice).sharedWithVision }
    @Published private(set) var lastTokensPerSecond: Double?
    @Published private(set) var lastFirstTokenMs: Int?
    private var container: ModelContainer?
    private var loading: Task<ModelContainer, Error>?
    weak var seer: Seer?

    init() {
        choice = LocalModelChoice(rawValue: UserDefaults.standard.string(forKey: "localModel") ?? "") ?? .gemma4E2B
    }

    func load() async throws -> ModelContainer {
        if let c = container { return c }
        if let t = loading { return try await t.value }
        // Already loaded and shared with vision: nothing to check.
        if choice == .gemma4E2B, let seer, seer.ready, seer.choice == .gemma4E2B {
            active = .gemma4E2B
            ready = true
            return try await seer.load()
        }
        let seerHeld = (seer?.ready == true) ? (seer?.choice.weightsGB ?? 0) : 0
        let candidates = [choice] + LocalModelChoice.allCases.filter { $0.weightsGB < choice.weightsGB }.sorted { $0.weightsGB > $1.weightsGB }
        guard let pick = candidates.first(where: { MemoryGuard.fits($0.weightsGB, freeable: $0.sharedWithVision && seer?.choice == .gemma4E2B ? 0 : seerHeld) }) else {
            throw NotEnoughMemory(model: choice.rawValue, needGB: choice.weightsGB)
        }
        active = pick
        let note = pick == choice ? "" : " (\(choice.rawValue) needs \(MemoryGuard.gb(choice.weightsGB + MemoryGuard.headroomGB)), only \(MemoryGuard.gb(MemoryGuard.availableGB)) free)"
        if pick.sharedWithVision, let seer {
            if seer.choice != .gemma4E2B { seer.choice = .gemma4E2B }
            let c = try await seer.load()
            ready = true
            status = "\(pick.rawValue) ready"
            return c
        }
        seer?.unload()  // one large model in memory at a time
        MemoryGuard.release()
        let config = pick.configuration
        status = "loading \(pick.rawValue)\(note)"
        let t = Task { () throws -> ModelContainer in
            try await #huggingFaceLoadModelContainer(
                configuration: config,
                progress: LoadProgressHandlers(download: { p in
                    Task { @MainActor in
                        self.progress = p.fractionCompleted
                        self.status = "downloading model \(Int(p.fractionCompleted * 100))%"
                    }
                }))
        }
        loading = t
        defer { loading = nil }
        let c = try await t.value
        container = c
        ready = true
        status = "\(pick.rawValue) ready\(note)"
        return c
    }

    func unload() {
        guard !usesSharedModel else { return }  // the shared model stays loaded
        container = nil; ready = false; status = "chat model unloaded (vision model in use)"
        MemoryGuard.release()
    }

    /// Warm-up: one tiny generation so the first real answer doesn't pay for shader compilation.
    func warmUp() async {
        do {
            _ = try await complete(system: "Reply with one word.", prompt: "Hi", maxTokens: 2)
            if !status.contains("needs") { status = "\((active ?? choice).rawValue) ready" }
        } catch { status = "model error: \(error.localizedDescription)" }
    }

    /// Streams the answer. Qwen3's thinking mode is turned off: a voice reply should start at once.
    func stream(system: String, prompt: String, maxTokens: Int = 160, temperature: Float = 0.35)
        async throws -> AsyncThrowingStream<String, Error>
    {
        let c = try await load()
        let params = GenerateParameters(maxTokens: maxTokens, temperature: temperature, topP: 0.9)
        let session = ChatSession(c, instructions: system, generateParameters: params,
                                  additionalContext: ["enable_thinking": false])
        let upstream = session.streamResponse(to: prompt)
        let start = Date()
        return AsyncThrowingStream { cont in
            let task = Task {
                var chunks = 0
                var first: Date?
                var inThink = false
                do {
                    for try await chunk in upstream {
                        if first == nil { first = Date() }
                        chunks += 1
                        // Belt and braces: drop any <think> block if the template still emits one.
                        var text = chunk
                        if text.contains("<think>") { inThink = true }
                        if inThink {
                            if let r = text.range(of: "</think>") { inThink = false; text = String(text[r.upperBound...]) } else { continue }
                        }
                        cont.yield(text)
                    }
                    let f = first ?? Date()
                    let secs = Date().timeIntervalSince(f)
                    await MainActor.run {
                        self.lastFirstTokenMs = Int(f.timeIntervalSince(start) * 1000)
                        if secs > 0.05 { self.lastTokensPerSecond = Double(chunks) / secs }
                    }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    func complete(system: String, prompt: String, maxTokens: Int = 400, temperature: Float = 0.3) async throws -> String {
        var out = ""
        for try await c in try await stream(system: system, prompt: prompt, maxTokens: maxTokens, temperature: temperature) { out += c }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
