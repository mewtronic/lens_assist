import Foundation
import UIKit

struct Nutrients: Codable, Equatable {
    var kcal: Double?, protein_g: Double?, carb_g: Double?, fat_g: Double?, fibre_g: Double?, free_sugar_g: Double?
    var sodium_mg: Double?, potassium_mg: Double?, calcium_mg: Double?, iron_mg: Double?, zinc_mg: Double?
    var vit_c_mg: Double?, vit_a_ug: Double?, folate_ug: Double?

    static let keys: [(String, WritableKeyPath<Nutrients, Double?>, String)] = [
        ("Calories", \.kcal, "kcal"), ("Protein", \.protein_g, "g"), ("Carbs", \.carb_g, "g"), ("Fat", \.fat_g, "g"),
        ("Fibre", \.fibre_g, "g"), ("Sugar", \.free_sugar_g, "g"), ("Sodium", \.sodium_mg, "mg"),
        ("Potassium", \.potassium_mg, "mg"), ("Calcium", \.calcium_mg, "mg"), ("Iron", \.iron_mg, "mg"),
        ("Zinc", \.zinc_mg, "mg"), ("Vitamin C", \.vit_c_mg, "mg"), ("Vitamin A", \.vit_a_ug, "µg"), ("Folate", \.folate_ug, "µg"),
    ]

    func scaled(_ f: Double) -> Nutrients {
        var n = Nutrients()
        for (_, k, _) in Self.keys { n[keyPath: k] = self[keyPath: k].map { $0 * f } }
        return n
    }
    static func + (a: Nutrients, b: Nutrients) -> Nutrients {
        var n = Nutrients()
        for (_, k, _) in keys {
            let x = a[keyPath: k], y = b[keyPath: k]
            n[keyPath: k] = (x == nil && y == nil) ? nil : (x ?? 0) + (y ?? 0)
        }
        return n
    }
}

struct FoodItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var tableName: String
    var code: String?
    var source: String
    var grams: Double
    var gramsLow: Double
    var gramsHigh: Double
    var confidence: Double
    var extraOil: Double
    var how: String
    var per100: Nutrients
    var corrected = false

    var nutrients: Nutrients {
        var n = per100.scaled(grams / 100)
        n.fat_g = (n.fat_g ?? 0) + extraOil
        n.kcal = (n.kcal ?? 0) + extraOil * 9
        return n
    }
    var kcalRange: (Double, Double) {
        let k = per100.kcal ?? 0
        return (k * gramsLow / 100 + extraOil * 9, k * gramsHigh / 100 + extraOil * 9)
    }
}

struct FoodQuestion: Codable, Equatable {
    struct Option: Codable, Equatable { var label: String; var grams_factor: Double?; var oil_g: Double? }
    var text: String
    var item: Int?
    var options: [Option]
}

struct Meal: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var items: [FoodItem]
    var question: FoodQuestion?
    var answer: String?
    var setting: String
    var scaleClues: String
    var photoFile: String?
    var latencyMs: Int
    var costINR: Double
    var model: String

    var totals: Nutrients { items.map(\.nutrients).reduce(Nutrients(), +) }
    var kcalRange: (Double, Double) {
        items.reduce((0, 0)) { ($0.0 + $1.kcalRange.0, $0.1 + $1.kcalRange.1) }
    }
    var slot: String {
        let h = Calendar.current.component(.hour, from: date)
        switch h { case 4..<11: return "breakfast"; case 11..<16: return "lunch"; case 16..<19: return "snacks"; default: return "dinner" }
    }
}

// MARK: - server response

private struct FoodResponse: Decodable {
    struct Item: Decodable {
        let name: String; let table_name: String?; let code: String?; let source: String
        let grams: Double; let grams_low: Double; let grams_high: Double
        let confidence: Double?; let extra_oil_g: Double?; let how: String?; let per100g: Nutrients
    }
    let items: [Item]
    let question: FoodQuestion?
    let setting: String?
    let scale_clues: String?
    let latency_ms: Int?
    let cost_inr: Double?
    let model: String?
    let error: String?
}

// MARK: - INDB table on the phone (for corrections, works offline)

struct TableDish: Identifiable, Hashable { var id: String { code }; let code: String; let dish: String; let unit: String; let servingG: Double?; let per100: Nutrients
    static func == (a: TableDish, b: TableDish) -> Bool { a.code == b.code }
    func hash(into h: inout Hasher) { h.combine(code) }
}

enum FoodTable {
    static let dishes: [TableDish] = {
        guard let url = Bundle.main.url(forResource: "indian_dishes_nutrition_per100g", withExtension: "csv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var rows = text.components(separatedBy: .newlines)
        let header = parse(rows.removeFirst())
        func col(_ name: String) -> Int? { header.firstIndex(of: name) }
        return rows.compactMap { line in
            let f = parse(line)
            guard f.count == header.count, let c = col("food_code"), let d = col("dish") else { return nil }
            func v(_ n: String) -> Double? { col(n).flatMap { Double(f[$0]) } }
            let n = Nutrients(kcal: v("kcal"), protein_g: v("protein_g"), carb_g: v("carb_g"), fat_g: v("fat_g"),
                              fibre_g: v("fibre_g"), free_sugar_g: v("free_sugar_g"), sodium_mg: v("sodium_mg"),
                              potassium_mg: v("potassium_mg"), calcium_mg: v("calcium_mg"), iron_mg: v("iron_mg"),
                              zinc_mg: v("zinc_mg"), vit_c_mg: v("vit_c_mg"), vit_a_ug: v("vit_a_ug"), folate_ug: v("folate_ug"))
            return TableDish(code: f[c], dish: f[d], unit: col("serving_unit").map { f[$0] } ?? "", servingG: v("serving_g"), per100: n)
        }
    }()

    /// Minimal CSV field splitter with quote support.
    static func parse(_ line: String) -> [String] {
        var out: [String] = [], cur = "", quoted = false
        for ch in line {
            if ch == "\"" { quoted.toggle() } else if ch == "," && !quoted { out.append(cur); cur = "" } else { cur.append(ch) }
        }
        out.append(cur)
        return out
    }

    static func search(_ q: String) -> [TableDish] {
        let words = q.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return Array(dishes.prefix(40)) }
        return dishes.filter { d in words.allSatisfy { d.dish.lowercased().contains($0) } }.prefix(40).map { $0 }
    }
}

// MARK: - the log

/// ICMR-NIN 2020 reference values for a moderately active adult, used when the user shares no profile.
struct Targets: Codable, Equatable {
    var kcal = 2000.0, protein = 54.0, fibre = 30.0, iron = 19.0, calcium = 1000.0, vitC = 80.0, sodiumMax = 2000.0
}

@MainActor
final class FoodLog: ObservableObject {
    @Published var meals: [Meal] = []
    @Published var unitGrams: [String: Double] = [:]   // learned: "katori" -> grams when full
    @Published var targets = Targets()
    @Published var analysing = 0
    /// Set when the user asked Buddy by voice to log a meal: the Food tab opens its camera.
    @Published var cameraRequested = false
    @Published var lastError: String?
    /// Off: every photo is analysed on the phone. On: the cloud model is used when there is a network.
    @Published var useCloudWhenOnline = UserDefaults.standard.bool(forKey: "foodCloud") {
        didSet { UserDefaults.standard.set(useCloudWhenOnline, forKey: "foodCloud") }
    }
    private let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var file: URL { dir.appendingPathComponent("food.json") }

    private struct Saved: Codable { var meals: [Meal]; var unitGrams: [String: Double]; var targets: Targets }

    init() {
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            meals = s.meals; unitGrams = s.unitGrams; targets = s.targets
        }
    }

    func save() {
        if let d = try? JSONEncoder().encode(Saved(meals: meals, unitGrams: unitGrams, targets: targets)) {
            try? d.write(to: file, options: [.atomic, .completeFileProtection])
        }
    }

    var hints: String {
        unitGrams.map { "This user's \($0.key) holds about \(Int($0.value)) g when full." }.joined(separator: " ")
    }

    func analyse(_ image: UIImage, at date: Date = Date(), model: String? = nil) async {
        analysing += 1
        defer { analysing -= 1 }
        guard let b64 = Eyes.jpegBase64(image, maxSide: 1024) else { return }
        let photo = savePhoto(image)
        var req = URLRequest(url: URL(string: Secrets.cloudURL)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(Secrets.cloudKey, forHTTPHeaderField: "x-buddy-key")
        var body: [String: Any] = ["route": "FOOD", "query": hints, "image_b64": b64]
        if let model { body["food_model"] = model }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let t0 = Date()
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let r = try JSONDecoder().decode(FoodResponse.self, from: data)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { lastError = r.error ?? "food analysis failed"; return }
            let items = r.items.map {
                FoodItem(name: $0.name, tableName: $0.table_name ?? $0.name, code: $0.code, source: $0.source, grams: $0.grams,
                         gramsLow: $0.grams_low, gramsHigh: $0.grams_high, confidence: $0.confidence ?? 0.5,
                         extraOil: $0.extra_oil_g ?? 0, how: $0.how ?? "", per100: $0.per100g)
            }
            let meal = Meal(date: date, items: items, question: r.question, setting: r.setting ?? "unknown",
                            scaleClues: r.scale_clues ?? "", photoFile: photo,
                            latencyMs: Int(Date().timeIntervalSince(t0) * 1000), costINR: r.cost_inr ?? 0, model: r.model ?? "")
            meals.insert(meal, at: 0)
            save()
        } catch {
            lastError = "food: \(error.localizedDescription)"
        }
    }

    func savePhoto(_ image: UIImage) -> String? {
        let name = "meal-\(UUID().uuidString).jpg"
        guard let b64 = Eyes.jpegBase64(image, maxSide: 1024), let jpg = Data(base64Encoded: b64) else { return nil }
        try? jpg.write(to: dir.appendingPathComponent(name))
        return name
    }

    func photo(_ meal: Meal) -> UIImage? {
        meal.photoFile.flatMap { UIImage(contentsOfFile: dir.appendingPathComponent($0).path) }
    }

    // MARK: corrections (one tap or voice), and learning from them

    func setGrams(meal: UUID, item: UUID, grams: Double) {
        guard let mi = meals.firstIndex(where: { $0.id == meal }),
              let ii = meals[mi].items.firstIndex(where: { $0.id == item }) else { return }
        let old = meals[mi].items[ii]
        let f = grams / max(old.grams, 1)
        meals[mi].items[ii].grams = grams
        meals[mi].items[ii].gramsLow = grams
        meals[mi].items[ii].gramsHigh = grams
        meals[mi].items[ii].corrected = true
        // Learn the size of the user's own katori/bowl from portion fixes.
        for unit in ["katori", "bowl", "glass", "cup"] where old.how.lowercased().contains(unit) {
            let fullGuess = unit == "katori" ? 150.0 : (unit == "bowl" ? 250 : 200)
            let learned = (unitGrams[unit] ?? fullGuess) * (0.5 + 0.5 * f)
            unitGrams[unit] = (learned / 5).rounded() * 5
        }
        save()
    }

    func replace(meal: UUID, item: UUID, with dish: TableDish) {
        guard let mi = meals.firstIndex(where: { $0.id == meal }),
              let ii = meals[mi].items.firstIndex(where: { $0.id == item }) else { return }
        meals[mi].items[ii].name = dish.dish
        meals[mi].items[ii].tableName = dish.dish
        meals[mi].items[ii].code = dish.code
        meals[mi].items[ii].source = "INDB"
        meals[mi].items[ii].per100 = dish.per100
        meals[mi].items[ii].corrected = true
        save()
    }

    func answer(meal: UUID, option: FoodQuestion.Option) {
        guard let mi = meals.firstIndex(where: { $0.id == meal }), let q = meals[mi].question else { return }
        let idx = min(max(q.item ?? 0, 0), meals[mi].items.count - 1)
        guard idx >= 0 else { return }
        let f = option.grams_factor ?? 1
        meals[mi].items[idx].grams *= f
        meals[mi].items[idx].gramsLow = meals[mi].items[idx].grams * 0.9
        meals[mi].items[idx].gramsHigh = meals[mi].items[idx].grams * 1.1
        meals[mi].items[idx].extraOil += option.oil_g ?? 0
        meals[mi].answer = option.label
        save()
    }

    func delete(_ meal: Meal) { meals.removeAll { $0.id == meal.id }; save() }

    /// Voice fixes like "dal half katori tha", "rice 200 grams", "roti do thi".
    func applyVoiceCorrection(_ text: String, meal: UUID) -> String {
        guard let m = meals.first(where: { $0.id == meal }) else { return "No meal selected." }
        let t = text.lowercased()
        guard let item = m.items.first(where: { it in
            it.name.lowercased().split(separator: " ").contains { w in w.count > 2 && t.contains(w) }
        }) else { return "I couldn't tell which dish you meant." }
        if let r = t.range(of: #"(\d+)\s*(g|gm|gram|grams|ग्राम)"#, options: .regularExpression) {
            let g = Double(t[r].filter(\.isNumber)) ?? item.grams
            setGrams(meal: meal, item: item.id, grams: g)
            return "\(item.name): \(Int(g)) g."
        }
        let factors: [(String, Double)] = [("quarter", 0.25), ("chauthai", 0.25), ("half", 0.5), ("aadha", 0.5), ("aadhi", 0.5),
                                           ("आधा", 0.5), ("double", 2), ("twice", 2), ("dugna", 2), ("full", 1), ("poora", 1), ("pura", 1)]
        if let f = factors.first(where: { t.contains($0.0) })?.1 {
            let base = item.gramsHigh > item.grams ? item.grams : item.grams
            setGrams(meal: meal, item: item.id, grams: (base * f / 5).rounded() * 5)
            return "\(item.name): \(Int((base * f / 5).rounded() * 5)) g."
        }
        return "Say a size, like half katori or 150 grams."
    }

    // MARK: totals, trends, insights

    func meals(on day: Date) -> [Meal] { meals.filter { Calendar.current.isDate($0.date, inSameDayAs: day) } }
    func totals(on day: Date) -> Nutrients { meals(on: day).map(\.totals).reduce(Nutrients(), +) }

    func lastDays(_ n: Int) -> [(Date, Nutrients)] {
        let cal = Calendar.current
        return (0..<n).reversed().map { i in
            let d = cal.startOfDay(for: cal.date(byAdding: .day, value: -i, to: Date())!)
            return (d, totals(on: d))
        }
    }

    /// Specific, checkable observations from the log. Suggestions only, never a diagnosis.
    func insights() -> [String] {
        var out: [String] = []
        let logged = lastDays(14).filter { !meals(on: $0.0).isEmpty }
        guard !logged.isEmpty else { return ["Log a meal to see your patterns. Until you share a profile, targets are ICMR-NIN reference values for an adult."] }
        let today = totals(on: Date())
        let n = logged.count
        func slotShare(_ key: KeyPath<Nutrients, Double?>) -> (String, Double)? {
            var bySlot: [String: Double] = [:]
            for m in meals where logged.contains(where: { Calendar.current.isDate($0.0, inSameDayAs: m.date) }) {
                bySlot[m.slot, default: 0] += m.totals[keyPath: key] ?? 0
            }
            let total = bySlot.values.reduce(0, +)
            guard total > 0 else { return nil }
            return bySlot.min { $0.value < $1.value }.map { ($0.key, $0.value / total) }
        }
        func topSource(_ key: KeyPath<Nutrients, Double?>, day: Date) -> String? {
            meals(on: day).flatMap(\.items).max { ($0.nutrients[keyPath: key] ?? 0) < ($1.nutrients[keyPath: key] ?? 0) }?.name
        }

        let lowProtein = logged.filter { ($0.1.protein_g ?? 0) < targets.protein }.count
        if lowProtein > 0 {
            let weak = slotShare(\.protein_g).map { " The least protein came at \($0.0)." } ?? ""
            out.append(n == 1
                ? "Protein today is \(Int(today.protein_g ?? 0)) g, under the \(Int(targets.protein)) g reference.\(weak) A katori of dal, curd, paneer or eggs would close the gap."
                : "Protein was under \(Int(targets.protein)) g on \(lowProtein) of the last \(n) logged days.\(weak)")
        }
        let saltyDays = logged.filter { ($0.1.sodium_mg ?? 0) > targets.sodiumMax }
        if let d = saltyDays.first {
            let src = topSource(\.sodium_mg, day: d.0).map { ", mostly from \($0)" } ?? ""
            out.append(n == 1 ? "Sodium today is \(Int(d.1.sodium_mg ?? 0)) mg, above the 2,000 mg daily limit\(src)."
                              : "Sodium went over 2,000 mg on \(saltyDays.count) of \(n) days\(src).")
        }
        let lowFibre = logged.filter { ($0.1.fibre_g ?? 0) < targets.fibre * 0.6 }.count
        if lowFibre > 0 {
            out.append("Fibre was under \(Int(targets.fibre * 0.6)) g on \(lowFibre) of \(n) days. Salad, fruit, whole dals or a millet roti add fibre.")
        }
        if (today.vit_c_mg ?? 0) < targets.vitC * 0.5, !meals(on: Date()).isEmpty {
            out.append("Vitamin C today is \(Int(today.vit_c_mg ?? 0)) mg. A guava, orange or amla would cover most of the day.")
        }
        if (today.iron_mg ?? 0) < targets.iron * 0.5, !meals(on: Date()).isEmpty {
            out.append("Iron today is \(String(format: "%.1f", today.iron_mg ?? 0)) mg of about \(Int(targets.iron)) mg. Greens, chana or rajma help, with vitamin C to absorb it.")
        }
        let todayMeals = meals(on: Date())
        let kcal = today.kcal ?? 0, fat = today.fat_g ?? 0
        if kcal > 0, fat * 9 / kcal > 0.40 {
            let oily = todayMeals.flatMap(\.items).filter { $0.extraOil > 0 }.map(\.name)
            out.append("\(Int(fat * 9 / kcal * 100))% of today's calories came from fat\(oily.isEmpty ? "" : " (restaurant-style oil in \(oily.prefix(2).joined(separator: ", ")))"). Home-style versions usually use less oil.")
        }
        if out.isEmpty { out.append("Today looks balanced against the reference targets. Keep it up.") }
        return out
    }
}
