import CoreImage
import Foundation
import HuggingFace
import MLXHuggingFace
import MLXLMCommon
import MLXVLM
import Tokenizers
import UIKit

/// Buddy's Hindi/English/Hinglish QLoRA adapter (training/bilingual_qlora). It was trained against the same 4-bit
/// Gemma 4 E2B the phone runs, ships inside the app (BuddyAdapter/), and is attached to the model after it loads:
/// no second model in memory, no extra download.
enum TunedChat {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "tunedChat") as? Bool ?? true }
    static var bundled: URL? {
        guard let dir = Bundle.main.url(forResource: "BuddyAdapter", withExtension: nil),
              FileManager.default.fileExists(atPath: dir.appendingPathComponent("adapters.safetensors").path) else { return nil }
        return dir
    }
    /// Returns a status note, or nil when the adapter is switched off or not in this build.
    static func attach(to c: ModelContainer) async -> String? {
        guard enabled, let dir = bundled else { return nil }
        do {
            let adapter = try LoRAContainer.from(directory: dir)
            try await c.perform { ctx in try ctx.model.load(adapter: adapter) }
            return "Hindi/English tuning on"
        } catch {
            return "tuning not applied: \(error.localizedDescription)"
        }
    }
}

enum VisionModelChoice: String, CaseIterable, Identifiable, Codable {
    case qwen3VL4B = "Qwen3-VL 4B"
    case gemma4E2B = "Gemma 4 E2B"
    case lfm25VL = "LFM2.5-VL 1.6B (fast)"
    var id: String { rawValue }
    var configuration: ModelConfiguration {
        switch self {
        case .qwen3VL4B: return VLMRegistry.qwen3VL4BInstruct4Bit
        case .gemma4E2B: return VLMRegistry.gemma4_E2B_it_4bit
        case .lfm25VL: return VLMRegistry.lfm2_5_vl_1_6B_4bit
        }
    }
    var weightsGB: Double {
        switch self {
        case .qwen3VL4B: return 2.9
        case .gemma4E2B: return 3.55
        case .lfm25VL: return 1.1
        }
    }
}

/// The on-phone vision-language model: looks at a photo with no network (food log, "what is this?").
/// Only one large model is kept in memory at a time, so loading this one unloads the chat model.
@MainActor
final class Seer: ObservableObject {
    @Published var status = "vision model not loaded"
    @Published private(set) var ready = false
    @Published var choice: VisionModelChoice {
        didSet { UserDefaults.standard.set(choice.rawValue, forKey: "visionModel"); container = nil; ready = false }
    }
    private var container: ModelContainer?
    private var loading: Task<ModelContainer, Error>?
    weak var brain: Brain?

    init() {
        choice = VisionModelChoice(rawValue: UserDefaults.standard.string(forKey: "visionModel") ?? "") ?? .gemma4E2B
    }

    func load() async throws -> ModelContainer {
        if let c = container { return c }
        if let t = loading { return try await t.value }
        let sharing = choice == .gemma4E2B && brain?.usesSharedModel == true
        let brainHeld = (!sharing && brain?.ready == true) ? (brain?.active ?? brain?.choice)?.weightsGB ?? 0 : 0
        if !MemoryGuard.fits(choice.weightsGB, freeable: brainHeld) {
            // Fall back to the small vision model rather than be killed by iOS.
            guard choice != .lfm25VL, MemoryGuard.fits(VisionModelChoice.lfm25VL.weightsGB, freeable: brainHeld) else {
                throw NotEnoughMemory(model: choice.rawValue, needGB: choice.weightsGB)
            }
            status = "\(choice.rawValue) needs more memory than this iPhone gives Buddy; using LFM2.5-VL"
            choice = .lfm25VL
        }
        if !(choice == .gemma4E2B && brain?.usesSharedModel == true) { brain?.unload() }
        MemoryGuard.release()
        let config = choice.configuration
        status = "loading \(choice.rawValue)"
        let t = Task { () throws -> ModelContainer in
            try await #huggingFaceLoadModelContainer(
                configuration: config,
                progress: LoadProgressHandlers(download: { p in
                    Task { @MainActor in self.status = "downloading vision model \(Int(p.fractionCompleted * 100))%" }
                }))
        }
        loading = t
        defer { loading = nil }
        let c = try await t.value
        container = c
        ready = true
        status = "\(choice.rawValue) ready"
        if choice == .gemma4E2B, let note = await TunedChat.attach(to: c) { status += " · \(note)" }
        return c
    }

    func unload() {
        if choice == .gemma4E2B && brain?.usesSharedModel == true { return }  // chat uses this model too
        container = nil; ready = false; status = "vision model unloaded (frees memory for chat)"
        MemoryGuard.release()
    }

    /// The photo is shrunk here with its shape kept (no square squashing); the model's own processor
    /// then picks its exact size (Gemma 4: about 0.65 MP, aspect preserved, 280 image tokens).
    func ask(_ prompt: String, image: UIImage?, maxTokens: Int = 320, side: CGFloat = 1024) async throws -> String {
        let c = try await load()
        let session = ChatSession(c, generateParameters: GenerateParameters(maxTokens: maxTokens, temperature: 0.1))
        defer { MemoryGuard.release() }
        var images: [UserInput.Image] = []
        if let image, let cg = MemoryGuard.downscaled(image, maxSide: side).cgImage {
            images = [.ciImage(CIImage(cgImage: cg))]
        }
        var out = ""
        for try await chunk in session.streamResponse(to: prompt, images: images) { out += chunk }
        return out.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Food on the phone (no network)

extension FoodLog {
    static let onPhonePrompt = """
    You log meals. List only the foods you can clearly see in this photo, each food once, one line each:
    name | grams | grams_low | grams_high | portion
    Do not list plates, bowls, cups, cutlery, packaging or anything you are unsure is there.
    A mixed dish (noodles with vegetables, biryani, a sabzi) is one food, not its ingredients.
    Estimate grams from size clues: a steel katori holds about 150 g when full, a roti weighs about 35 g, a thali is 30 cm across, a phone is 15 cm, a small sauce cup holds about 15 g. Count pieces when you can. Widen the range when depth or food under gravy is hard to see.
    Example:
    Dal tadka | 150 | 120 | 180 | one katori, 3/4 full
    Jeera rice | 200 | 160 | 240 | mound on plate
    Only the lines, nothing else.
    """

    func analyseOnPhone(_ image: UIImage, seer: Seer, at date: Date = Date()) async {
        analysing += 1
        defer { analysing -= 1 }
        let t0 = Date()
        // First choice: SAM 2.1 segmentation + the fine-tuned dish classifier (small, fast, no 3.5 GB model).
        // If it can't name any dish with confidence (e.g. noodles, not one of its 25 dishes), the open-vocabulary
        // vision model below names the food, and this result is kept as the backup.
        var onPhoneBackup: Meal?
        if FoodVision.isAvailable {
            do {
                let r = try await Task.detached(priority: .userInitiated) { try FoodVision.shared.analyse(image) }.value
                if !r.items.isEmpty {
                    let meal = Meal(date: date, items: r.items, question: Self.oneQuestion(r.items), setting: "unknown",
                                    scaleClues: r.note, photoFile: savePhoto(r.overlay ?? image),
                                    latencyMs: r.ms, costINR: 0, model: "on-phone SAM 2.1 + food classifier")
                    if !r.allUnsure {
                        meals.insert(meal, at: 0)
                        save()
                        return
                    }
                    onPhoneBackup = meal
                }
            } catch {
                lastError = "food vision: \(error.localizedDescription); trying the vision model"
            }
        }
        let photo = savePhoto(image)
        do {
            let raw = try await seer.ask(Self.onPhonePrompt + (hints.isEmpty ? "" : "\nNote: " + hints), image: image)
            var items: [FoodItem] = []
            for line in raw.components(separatedBy: .newlines) {
                let f = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                guard f.count >= 2, let g = Double(f[1].filter { $0.isNumber || $0 == "." }), g > 0 else { continue }
                let name = f[0].trimmingCharacters(in: CharacterSet(charactersIn: "-*•0123456789. "))
                guard !name.isEmpty, name.lowercased() != "name", !Self.isNotFood(name),
                      !items.contains(where: { $0.name.lowercased() == name.lowercased() }) else { continue }  // each food once
                let lo = f.count > 2 ? Double(f[2].filter { $0.isNumber || $0 == "." }) ?? g * 0.8 : g * 0.8
                let hi = f.count > 3 ? Double(f[3].filter { $0.isNumber || $0 == "." }) ?? g * 1.2 : g * 1.2
                let how = f.count > 4 ? f[4] : ""
                var per100: Nutrients
                var source = "INDB"
                var table = name
                var code: String?
                if let d = FoodTable.match(name) {
                    per100 = d.per100; table = d.dish; code = d.code
                } else {
                    per100 = try await estimatePer100(name, seer: seer)
                    source = "estimate (on-phone)"
                }
                let q = Self.quantize
                items.append(FoodItem(name: name, tableName: table, code: code, source: source, grams: q(g),
                                      gramsLow: min(q(lo), q(g)), gramsHigh: max(q(hi), q(g)), confidence: 0.5,
                                      extraOil: 0, how: how, per100: per100))
            }
            guard !items.isEmpty else {
                if let m = onPhoneBackup { meals.insert(m, at: 0); save(); return }
                lastError = "No food found in the photo."; return
            }
            let meal = Meal(date: date, items: items, question: Self.oneQuestion(items), setting: "unknown", scaleClues: "",
                            photoFile: photo, latencyMs: Int(Date().timeIntervalSince(t0) * 1000), costINR: 0,
                            model: "on-phone \(seer.choice.rawValue)")
            meals.insert(meal, at: 0)
            save()
        } catch {
            if let m = onPhoneBackup { meals.insert(m, at: 0); save(); return }
            lastError = "on-phone food: \(error.localizedDescription)"
        }
    }

    static func isNotFood(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["fork", "spoon", "knife", "plate", "bowl", "cup", "tray", "container", "box", "packaging", "napkin", "tissue",
                "cutlery", "glass", "bottle", "table", "mug", "lid"].contains { n == $0 || n.hasPrefix($0 + " ") || n.hasSuffix(" " + $0) || n.hasSuffix(" " + $0 + "s") || n == $0 + "s" }
    }

    nonisolated static func quantize(_ g: Double) -> Double { let s = g < 100 ? 5.0 : 10.0; return max(s, (g / s).rounded() * s) }

    /// Food not in INDB: ask the on-phone model for typical per-100 g values (marked as an estimate).
    func estimatePer100(_ name: String, seer: Seer) async throws -> Nutrients {
        let raw = try await seer.ask("Typical nutrition per 100 g of \(name). Reply with one line of five numbers only: kcal | protein g | carbs g | fat g | fibre g", image: nil, maxTokens: 40)
        let nums = raw.split(whereSeparator: { "|,\n".contains($0) }).compactMap { Double($0.filter { $0.isNumber || $0 == "." }) }
        guard nums.count >= 4 else { return Nutrients(kcal: 150) }
        return Nutrients(kcal: nums[0], protein_g: nums[1], carb_g: nums[2], fat_g: nums[3], fibre_g: nums.count > 4 ? nums[4] : nil)
    }

    /// At most one question, and only when its answer moves the meal by 15% or more.
    static func oneQuestion(_ items: [FoodItem]) -> FoodQuestion? {
        let total = items.reduce(0) { $0 + ($1.nutrients.kcal ?? 0) }
        guard total > 0 else { return nil }
        let bowls = items.enumerated().filter { ["katori", "bowl"].contains(where: $0.element.how.lowercased().contains) }
        if let (i, it) = bowls.max(by: { ($0.element.nutrients.kcal ?? 0) < ($1.element.nutrients.kcal ?? 0) }),
           (it.nutrients.kcal ?? 0) * 0.5 / total >= 0.15 {
            return FoodQuestion(text: "\(it.name): full katori or half?", item: i,
                                options: [.init(label: "Full", grams_factor: 1, oil_g: 0), .init(label: "Half", grams_factor: 0.5, oil_g: 0)])
        }
        let gravies = ["curry", "masala", "makhani", "paneer", "korma", "biryani", "gravy", "kadai", "butter"]
        if let i = items.firstIndex(where: { it in gravies.contains(where: it.name.lowercased().contains) }), 10 * 9 / total >= 0.15 {
            return FoodQuestion(text: "Home-cooked or restaurant?", item: i,
                                options: [.init(label: "Home", grams_factor: 1, oil_g: 0), .init(label: "Restaurant", grams_factor: 1, oil_g: 10)])
        }
        return nil
    }
}

extension FoodTable {
    static let synonyms: [String: String] = [
        "chapati": "roti", "chapathi": "roti", "phulka": "roti", "sabji": "sabzi", "subzi": "sabzi", "subji": "sabzi",
        "paratha": "parantha", "parotta": "parantha", "chow": "chowmein", "curd": "dahi", "yogurt": "dahi", "yoghurt": "dahi",
        "lentil": "dal", "lentils": "dal", "daal": "dal", "dhal": "dal", "chickpea": "chana", "chickpeas": "chana",
        "chole": "chana", "kidney": "rajma", "cottage": "paneer", "potato": "aloo", "potatoes": "aloo", "cauliflower": "gobi",
        "spinach": "palak", "okra": "bhindi", "eggplant": "baingan", "brinjal": "baingan", "rice": "rice", "steamed": "plain",
        "dumplings": "momos", "dumpling": "momos", "momo": "momos", "noodles": "chowmein", "noodle": "chowmein", "hakka": "chowmein", "pulao": "pulao", "pilaf": "pulao",
    ]
    static let stop: Set<String> = ["with", "and", "in", "of", "the", "a", "style", "fresh", "plain", "homemade", "indian", "dish", "small", "large", "piece", "pieces"]

    static func tokens(_ s: String) -> Set<String> {
        let words = s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 }
        return Set(words.map { synonyms[$0] ?? $0 }.filter { !stop.contains($0) })
    }

    static let dishTokens: [(TableDish, Set<String>)] = dishes.map { ($0, tokens($0.dish)) }

    /// Closest INDB dish for a free-text name, or nil when nothing is close enough.
    static func match(_ name: String) -> TableDish? {
        let q = tokens(name)
        guard !q.isEmpty else { return nil }
        var best: (TableDish, Double)?
        for (d, t) in dishTokens {
            let hit = q.intersection(t)
            guard hit.contains(where: { $0.count >= 3 }) else { continue }
            let score = Double(hit.count) / Double(q.count) - 0.03 * Double(t.subtracting(q).count)
            if score > (best?.1 ?? 0.45) { best = (d, score) }
        }
        return best?.0
    }
}
