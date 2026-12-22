import Accelerate
import CoreML
import UIKit
import Vision

/// Food photo -> logged items, fully on the phone and without the 3.5 GB vision-language model:
/// 1. SAM 2.1 tiny (Apple's Core ML export) encodes the photo once; a 6 x 6 grid of point prompts gives 3 masks each.
/// 2. Near-identical masks are clustered. A region is kept when SAM is confident and the mask is stable, or when 3+
///    separate points agree on it (textured food such as noodles gets low SAM scores but recurs). Masks touching 3+
///    image edges are background. The plate is found by shape; its size gives the scale.
/// 3. Food check: Apple's on-device scene classifier (1,303 labels) drops hands, phones, cups, napkins and tables.
/// 4. Dish name from about 3,000 common dishes of the top countries of every continent: MobileCLIP-S2 (Apple's Core ML
///    image encoder) embeds the region and it is matched against precomputed dish vectors (the dish name, what it looks
///    like and where it is from, plus photo prototypes where training photos exist). A ConvNeXt-Tiny (DINOv3-pretrained)
///    fine-tuned with augmentation on 122 photographed dishes (25 Indian + Food-101) decides when it is confident.
/// 5. INDB gives nutrition per 100 g where it has the dish; other dishes carry typical values marked "estimate".
///    Grams come from the region's area on the plate, pieces, or a typical serving.
/// When no dish is recognised with confidence, `allUnsure` tells the caller to ask the open-vocabulary vision model.
/// Models are loaded for one photo and released afterwards (~250 MB peak), so chat keeps its memory.
final class FoodVision: @unchecked Sendable {
    static let shared = FoodVision()
    private let lock = NSLock()

    static let modelNames = ["SAM2_1TinyImageEncoderFLOAT16", "SAM2_1TinyPromptEncoderFLOAT16",
                             "SAM2_1TinyMaskDecoderFLOAT16", "FoodClassifier"]
    static var isAvailable: Bool {
        modelNames.allSatisfy { Bundle.main.url(forResource: $0, withExtension: "mlmodelc", subdirectory: "FoodModels") != nil }
            && Bundle.main.url(forResource: "food_classes", withExtension: "json") != nil
    }

    struct ClassInfo: Decodable {
        struct Part: Decodable { let code: String; let name: String; let share: Double }
        let name: String
        let code: String?
        let parts: [Part]?
        let estimate: Nutrients?
        let g_per_cm2: Double
        let serving_g: Double
        let piece_g: Double?
    }
    private struct Config: Decodable { let plate_cm: Double; let classes: [String: ClassInfo] }
    private lazy var config: Config? = Bundle.main.url(forResource: "food_classes", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Config.self, from: $0) }

    /// The dish list (training/food_embed) and its vectors: Float16, one 512-number row per dish.
    struct Dish: Decodable {
        struct Ingredient: Decodable { let name: String; let share: Double; let kcal: Double? }
        let name: String
        let hi: String?
        let countries: [String]?
        let serving_g: Double?
        let kcal: Double?, protein_g: Double?, carb_g: Double?, fat_g: Double?, fibre_g: Double?
        let g_per_cm2: Double?
        let piece_g: Double?
        let ingredients: [Ingredient]?
        let photo_class: String?
        let bias: Float?          // score offset for dishes with a photo prototype (training/food_embed/evaluate.py)
    }
    private struct DishFile: Decodable {
        struct Specialist: Decodable { let min_prob: Double; let within_top: Int }
        let dim: Int
        let logit_scale: Double
        let specialist: Specialist
        let dishes: [Dish]
    }
    private struct DishIndex {
        let file: DishFile
        let vectors: [Float]
        let photoClass: [String: Int]
    }
    static let clipModel = "MobileCLIPImageS2"
    private lazy var dishIndex: DishIndex? = {
        guard Bundle.main.url(forResource: Self.clipModel, withExtension: "mlmodelc", subdirectory: "FoodModels") != nil,
              let j = Bundle.main.url(forResource: "dishes", withExtension: "json"),
              let b = Bundle.main.url(forResource: "dish_vectors", withExtension: "bin"),
              let data = try? Data(contentsOf: j), let f = try? JSONDecoder().decode(DishFile.self, from: data),
              let raw = try? Data(contentsOf: b), raw.count == f.dishes.count * f.dim * 2 else { return nil }
        var v = [Float](repeating: 0, count: f.dishes.count * f.dim)
        raw.withUnsafeBytes { p in
            let h = p.bindMemory(to: Float16.self)
            for i in 0..<v.count { v[i] = Float(h[i]) }
        }
        var pc: [String: Int] = [:]
        for (i, d) in f.dishes.enumerated() { if let c = d.photo_class { pc[c] = i } }
        return DishIndex(file: f, vectors: v, photoClass: pc)
    }()
    /// South Asian dishes get INDB values when the table has a close match.
    private static let indbCountries: Set<String> = ["India", "Pakistan", "Bangladesh", "Nepal", "Sri Lanka"]

    /// A SAM region on the 256 x 256 mask grid.
    struct Region {
        var mask: [UInt8]
        var pixels: Int
        var box: (x0: Int, y0: Int, x1: Int, y1: Int)
        var score: Float
        var stability: Float
        var edges: Int            // image edges the mask touches
        var points: Set<Int>      // grid points that produced this mask
        var fill: Double { Double(pixels) / Double(max(1, (box.x1 - box.x0 + 1) * (box.y1 - box.y0 + 1))) }
    }
    struct Output {
        var items: [FoodItem]
        var overlay: UIImage?
        var note: String
        var ms: Int
        var allUnsure: Bool
    }

    /// Apple scene-classifier labels that point to a group of our dishes. Single-dish labels decide the dish;
    /// group labels choose the most likely dish inside the group.
    private static let sceneHints: [String: [String]] = [
        "dumpling": ["momos"], "pizza": ["pizza"], "hamburger": ["burger"], "tea_drink": ["chai"],
        "rice": ["biryani", "fried_rice"],
        "curry": ["dal", "dal_makhani", "paneer_curry", "kofta", "chole_bhature", "pav_bhaji"],
        "frozen_dessert": ["kulfi"], "dessert": ["kulfi", "jalebi"],
    ]
    private static let foodLabels: Set<String> = ["food", "dumpling", "pizza", "hamburger", "rice", "curry", "bread",
        "baked_goods", "dessert", "frozen_dessert", "soup", "salad", "sandwich", "tea_drink", "fried_chicken", "fried_egg",
        "seafood", "steak", "oatmeal", "pasta", "fruit", "vegetable"]
    enum Failure: LocalizedError {
        case missing(String), noImage
        var errorDescription: String? {
            switch self {
            case .missing(let n): return "on-phone food model missing: \(n)"
            case .noImage: return "could not read the photo"
            }
        }
    }

    private static let grid = 256

    // MARK: - Pipeline

    func analyse(_ image: UIImage) throws -> Output {
        lock.lock(); defer { lock.unlock() }
        let t0 = Date()
        guard let config else { throw Failure.missing("food_classes.json") }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        func model(_ n: String) throws -> MLModel {
            guard let u = Bundle.main.url(forResource: n, withExtension: "mlmodelc", subdirectory: "FoodModels") else { throw Failure.missing(n) }
            return try MLModel(contentsOf: u, configuration: cfg)
        }
        let small = MemoryGuard.downscaled(image, maxSide: 1024)
        guard let cg = small.cgImage else { throw Failure.noImage }
        let W = Double(cg.width), H = Double(cg.height)

        // 1. Segment.
        var candidates: [Region] = []
        try autoreleasepool {
            let encoder = try model(Self.modelNames[0]), prompt = try model(Self.modelNames[1]), decoder = try model(Self.modelNames[2])
            guard let constraint = encoder.modelDescription.inputDescriptionsByName["image"]?.imageConstraint else { throw Failure.missing("SAM image input") }
            // SAM 2 resizes the photo straight to 1024 x 1024 (no letterbox); point prompts use the same space.
            let img = try MLFeatureValue(cgImage: cg, constraint: constraint,
                                         options: [.cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue])
            let enc = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": img]))
            guard let emb = enc.featureValue(for: "image_embedding"), let s0 = enc.featureValue(for: "feats_s0"),
                  let s1 = enc.featureValue(for: "feats_s1") else { throw Failure.missing("SAM encoder outputs") }
            let n = 6
            for gy in 0..<n {
                for gx in 0..<n {
                    let px = 0.08 + 0.84 * (Double(gx) + 0.5) / Double(n), py = 0.08 + 0.84 * (Double(gy) + 0.5) / Double(n)
                    let pts = try MLMultiArray(shape: [1, 1, 2], dataType: .float32)
                    pts[0] = NSNumber(value: Float(px * 1024)); pts[1] = NSNumber(value: Float(py * 1024))
                    let labels = try MLMultiArray(shape: [1, 1], dataType: .int32)
                    labels[0] = 1
                    let pe = try prompt.prediction(from: MLDictionaryFeatureProvider(dictionary: ["points": pts, "labels": labels]))
                    guard let sparse = pe.featureValue(for: "sparse_embeddings"), let dense = pe.featureValue(for: "dense_embeddings") else { continue }
                    let out = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                        "image_embedding": emb, "sparse_embedding": sparse, "dense_embedding": dense, "feats_s0": s0, "feats_s1": s1]))
                    guard let scoresArr = out.featureValue(for: "scores")?.multiArrayValue,
                          let masks = out.featureValue(for: "low_res_masks")?.multiArrayValue else { continue }
                    for k in 0..<min(3, scoresArr.count) {
                        if let r = Self.region(masks, index: k, score: Float(truncating: scoresArr[k]), point: gy * n + gx) {
                            candidates.append(r)
                        }
                    }
                }
            }
        }

        // 2. Cluster near-identical masks; keep confident-and-stable ones, or ones several points agree on.
        let total = Double(Self.grid * Self.grid)
        var clusters: [Region] = []
        for r in candidates.sorted(by: { $0.score > $1.score }) {
            if let i = clusters.firstIndex(where: { Self.iou($0, r) >= 0.75 }) {
                clusters[i].points.formUnion(r.points)
            } else {
                clusters.append(r)
            }
        }
        let kept = clusters.filter { ($0.score >= 0.7 && $0.stability >= 0.8) || $0.points.count >= 3 }
        let plate = kept.filter { $0.edges <= 2 && Double($0.pixels) / total > 0.18 && (0.6...0.92).contains($0.fill) }
            .max { $0.pixels < $1.pixels }
        let regions = kept
            .filter { r in r.edges < 3 && !(plate.map { Self.iou(r, $0) > 0.7 } ?? false) }
            .sorted { Double($0.points.count) + Double($0.score) > Double($1.points.count) + Double($1.score) }
            .prefix(16)

        // 3. Food check (Apple's scene classifier), then the dish: the ~3,000-dish matcher, with the fine-tuned
        //    dish model (ConvNeXt-Tiny, 122 photographed dishes) deciding when it is confident and the matcher has
        //    that dish near the top (or always, when the validation photos chose within_top = whole list).
        let classifier = try VNCoreMLModel(for: try model(Self.modelNames[3]))
        let index = dishIndex
        let matcher: VNCoreMLModel? = index == nil ? nil : try VNCoreMLModel(for: try model(Self.clipModel))
        func dishProbs(_ crop: CGImage) -> [String: Double] {
            let req = VNCoreMLRequest(model: classifier)
            req.imageCropAndScaleOption = .centerCrop
            try? VNImageRequestHandler(cgImage: crop, options: [:]).perform([req])
            var d: [String: Double] = [:]
            for o in (req.results as? [VNClassificationObservation]) ?? [] { d[o.identifier] = Double(o.confidence) }
            return d
        }
        func sceneLabels(_ crop: CGImage) -> [String: Double] {
            let req = VNClassifyImageRequest()
            try? VNImageRequestHandler(cgImage: crop, options: [:]).perform([req])
            var d: [String: Double] = [:]
            for o in req.results ?? [] where o.confidence >= 0.05 { d[o.identifier] = Double(o.confidence) }
            return d
        }
        /// Top 5 dishes for a crop, with softmax probabilities over the whole list.
        func matchDishes(_ crop: CGImage) -> [(dish: Int, prob: Double)] {
            guard let index, let matcher else { return [] }
            let req = VNCoreMLRequest(model: matcher)
            req.imageCropAndScaleOption = .centerCrop  // as OpenCLIP: shorter side to 256, centre crop
            try? VNImageRequestHandler(cgImage: crop, options: [:]).perform([req])
            guard let arr = (req.results as? [VNCoreMLFeatureValueObservation])?.first?.featureValue.multiArrayValue,
                  arr.count == index.file.dim else { return [] }
            var x = (0..<arr.count).map { Float(truncating: arr[$0]) }
            var norm: Float = 0
            vDSP_svesq(x, 1, &norm, vDSP_Length(x.count))
            guard norm > 0 else { return [] }
            x = x.map { $0 / norm.squareRoot() }
            let n = index.file.dishes.count, d = index.file.dim
            var sc = [Float](repeating: 0, count: n)
            index.vectors.withUnsafeBufferPointer { m in
                x.withUnsafeBufferPointer { xv in
                    sc.withUnsafeMutableBufferPointer { out in
                        vDSP_mmul(m.baseAddress!, 1, xv.baseAddress!, 1, out.baseAddress!, 1, vDSP_Length(n), 1, vDSP_Length(d))
                    }
                }
            }
            for (i, d) in index.file.dishes.enumerated() { if let b = d.bias { sc[i] += b } }
            let k = Float(index.file.logit_scale), top = sc.max() ?? 0
            let e = sc.map { exp(k * ($0 - top)) }
            let z = e.reduce(0, +)
            let keep = min(max(5, index.file.specialist.within_top), 50)
            return sc.indices.sorted { sc[$0] > sc[$1] }.prefix(keep).map { ($0, Double(e[$0] / z)) }
        }
        struct Named { var key: String; var prob: Double; var sure: Bool; var why: String; var alts: [String]; var pixels: Int; var pieces: Int }
        var named: [String: Named] = [:]
        var food: [Region] = []
        for r in regions {
            if food.contains(where: { Self.iou($0, r) > 0.5 || Self.containment($0, r) > 0.85 }) { continue }
            let sx = W / Double(Self.grid), sy = H / Double(Self.grid)
            var rect = CGRect(x: Double(r.box.x0) * sx, y: Double(r.box.y0) * sy,
                              width: Double(r.box.x1 - r.box.x0 + 1) * sx, height: Double(r.box.y1 - r.box.y0 + 1) * sy)
            rect = rect.insetBy(dx: -rect.width * 0.12, dy: -rect.height * 0.12).intersection(CGRect(x: 0, y: 0, width: W, height: H))
            guard let crop = cg.cropping(to: rect.integral) else { continue }
            let scene = sceneLabels(crop)
            let isFood = (scene["food"] ?? 0) >= 0.08 || scene.contains { Self.foodLabels.contains($0.key) && $0.value >= 0.1 }
            guard isFood else { continue }  // hands, phones, cups, napkins, tables
            let probs = dishProbs(crop)
            let rankedAll = probs.sorted { $0.value > $1.value }.map(\.key)
            let ranked = rankedAll.filter { config.classes[$0] != nil }  // the 25 Indian dishes with INDB rows
            var key: String, prob: Double, why = "", agreed = false, alts: [String] = []
            let matches = matchDishes(crop)
            if let index, let first = matches.first {
                var pick = first.dish
                prob = first.prob
                let within = index.file.specialist.within_top
                if let sp = rankedAll.first, (probs[sp] ?? 0) >= index.file.specialist.min_prob, let e = index.photoClass[sp],
                   within >= index.file.dishes.count || matches.prefix(within).contains(where: { $0.dish == e }) {
                    if e != pick { why = " · fine-tuned dish model" }
                    // "Sure" only when the two models agree, or the classifier alone is at least 50% sure:
                    // the test photos are all dishes it knows, so a low-confidence pick on other food is a guess.
                    agreed = matches.prefix(5).contains(where: { $0.dish == e })
                    pick = e; prob = max(prob, probs[sp] ?? 0)
                }
                alts = matches.filter { $0.dish != pick }.prefix(2).map { index.file.dishes[$0.dish].name }
                // The 25 Indian dishes keep their INDB rows, parts and portion data from food_classes.json.
                if let c = index.file.dishes[pick].photo_class, config.classes[c] != nil { key = c } else { key = "dish:\(pick)" }
            } else {
                // No dish list in this build: the classifier's Indian dishes, corrected by Apple's specific food labels.
                guard var label = ranked.first else { continue }
                if let best = Self.sceneHints.filter({ (scene[$0.key] ?? 0) >= 0.25 }).max(by: { (scene[$0.key] ?? 0) < (scene[$1.key] ?? 0) }) {
                    let pick = best.value.max { (probs[$0] ?? 0) < (probs[$1] ?? 0) } ?? label
                    if best.value.count == 1 || (probs[pick] ?? 0) >= 0.05 {
                        if pick != label { why = " · Apple's food labels say \(best.key.replacingOccurrences(of: "_", with: " "))" }
                        label = pick; agreed = true
                    }
                }
                key = label; prob = probs[label] ?? 0
                alts = ranked.filter { $0 != label }.prefix(2).compactMap { config.classes[$0]?.name }
            }
            food.append(r)
            if var e = named[key] {
                e.pixels += r.pixels; e.pieces += 1; e.prob = max(e.prob, prob); e.sure = e.sure || prob >= 0.5 || agreed; named[key] = e
            } else {
                named[key] = Named(key: key, prob: prob, sure: prob >= 0.5 || agreed, why: why, alts: alts, pixels: r.pixels, pieces: 1)
            }
            if food.count == 8 { break }
        }

        // 4. Scale, then grams and nutrition for each component.
        // A bank card (8.56 x 5.40 cm) in the photo gives real centimetres; otherwise the plate (assumed size);
        // otherwise typical servings. Card, plate and food lie in the same table plane, so tilt mostly cancels.
        let plateCm2 = Double.pi * pow(config.plate_cm / 2, 2)
        let plateNorm: Double? = plate.map { p in Double.pi / 4 * Double(p.box.x1 - p.box.x0 + 1) * Double(p.box.y1 - p.box.y0 + 1) / total }
        let card = Self.findCard(cg, plateNorm: plateNorm)
        var cm2PerUnit: Double?          // cm² per unit of image area (image area = 1)
        var scaleText: String
        if let card {
            cm2PerUnit = Self.cardCm2 / card
            scaleText = "bank card for scale"
            if let pn = plateNorm { scaleText += String(format: ", plate ≈ %.0f cm", (4 / Double.pi * pn * Self.cardCm2 / card).squareRoot()) }
        } else if let pn = plateNorm {
            cm2PerUnit = plateCm2 / pn
            scaleText = "plate assumed \(Int(config.plate_cm)) cm (a bank card beside it makes this exact)"
        } else {
            scaleText = "no plate or card for scale"
        }
        /// "≈ 210 kcal rice · 90 kcal chicken" for a component of `grams`, from the dish's main ingredients.
        func ingredientText(_ dish: Dish?, grams: Double) -> String {
            guard let ing = dish?.ingredients, !ing.isEmpty else { return "" }
            let parts = ing.compactMap { i -> String? in
                guard let k = i.kcal, i.share > 0 else { return nil }
                return "\(Int((grams * i.share * k / 100).rounded())) kcal \(i.name.lowercased())"
            }
            return parts.isEmpty ? "" : " · " + parts.prefix(4).joined(separator: " · ")
        }
        var items: [FoodItem] = []
        for n in named.values.sorted(by: { $0.pixels > $1.pixels }) {
            let altText = n.alts.joined(separator: " or ")
            let sureText = n.sure ? " · \(Int(n.prob * 100))% sure\(n.why)" : " · not sure (\(Int(n.prob * 100))%)" + (altText.isEmpty ? "" : ", could be \(altText)")
            guard let info = config.classes[n.key] else {
                // One of the ~3,000 listed dishes: typical serving, INDB where it has the dish, else typical values.
                guard n.key.hasPrefix("dish:"), let i = Int(n.key.dropFirst(5)), let dish = dishIndex?.file.dishes[i] else { continue }
                let serving = dish.serving_g ?? 200
                var raw = serving, spread = 0.45, size = "typical serving"
                if let k = cm2PerUnit, let gpc = dish.g_per_cm2, n.pixels > 0 {
                    let cm2 = Double(n.pixels) / total * k
                    raw = min(max(cm2 * gpc, serving * 0.3), serving * 4); spread = card != nil ? 0.25 : 0.35
                    size = "\(Int(cm2)) cm², \(scaleText)"
                } else if let piece = dish.piece_g, n.pieces > 1 {
                    raw = piece * Double(n.pieces); spread = 0.35; size = "\(n.pieces) pieces"
                }
                let grams = FoodLog.quantize(raw)
                var per100 = Nutrients(kcal: dish.kcal, protein_g: dish.protein_g, carb_g: dish.carb_g, fat_g: dish.fat_g, fibre_g: dish.fibre_g)
                var source = "estimate (typical recipe)", table = dish.name, code: String?
                if !Self.indbCountries.isDisjoint(with: dish.countries ?? []), let d = FoodTable.match(dish.name) {
                    per100 = d.per100; source = "INDB"; table = d.dish; code = d.code
                }
                let from = (dish.countries ?? []).prefix(2).joined(separator: ", ")
                let how = size + (from.isEmpty ? "" : " · \(from)") + sureText + ingredientText(dish, grams: grams)
                items.append(FoodItem(name: dish.name, tableName: table, code: code, source: source, grams: grams,
                                      gramsLow: FoodLog.quantize(grams * (1 - spread)), gramsHigh: FoodLog.quantize(grams * (1 + spread)),
                                      confidence: n.sure ? max(n.prob, 0.5) : n.prob, extraOil: 0, how: how, per100: per100))
                continue
            }
            var grams: Double, spread: Double, how: String
            if let k = cm2PerUnit, n.pixels > 0 {
                let cm2 = Double(n.pixels) / total * k
                grams = min(max(cm2 * info.g_per_cm2, info.serving_g * 0.3), info.serving_g * 4)
                spread = card != nil ? 0.25 : 0.3
                how = "\(Int(cm2)) cm², \(scaleText)"
            } else if let piece = info.piece_g, n.pieces > 1 {
                grams = piece * Double(n.pieces); spread = 0.35
                how = "\(n.pieces) pieces"
            } else {
                grams = info.serving_g; spread = 0.45
                how = "typical serving (no plate for scale)"
            }
            how += sureText + ingredientText(dishIndex.flatMap { ix in ix.photoClass[n.key].map { ix.file.dishes[$0] } }, grams: grams)
            let parts: [(code: String?, name: String, share: Double)] =
                info.parts?.map { ($0.code, $0.name, $0.share) } ?? [(info.code, info.name, 1)]
            for part in parts {
                let g = FoodLog.quantize(grams * part.share)
                var per100 = info.estimate ?? Nutrients(kcal: 150)
                var source = "estimate (not in INDB)"
                var table = part.name
                if let code = part.code, let d = FoodTable.dishes.first(where: { $0.code == code }) {
                    per100 = d.per100; source = "INDB"; table = d.dish
                }
                items.append(FoodItem(name: part.name, tableName: table, code: part.code, source: source, grams: g,
                                      gramsLow: FoodLog.quantize(g * (1 - spread)), gramsHigh: FoodLog.quantize(g * (1 + spread)),
                                      confidence: n.sure ? max(n.prob, 0.5) : n.prob, extraOil: 0, how: how, per100: per100))
            }
        }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let note = "SAM 2.1: \(clusters.count) masks, \(regions.count) regions, \(food.count) food · \(scaleText) · \(ms) ms"
        return Output(items: items, overlay: Self.overlay(small, regions: food, plate: plate), note: note, ms: ms,
                      allUnsure: !named.values.contains { $0.sure })
    }

    // MARK: - Helpers

    static let cardCm2 = 8.56 * 5.398   // ISO/IEC 7810 ID-1: bank, debit, ID and metro cards

    /// A bank-card-shaped rectangle (aspect 0.63, phones are about 0.46) and its area as a fraction of the image.
    /// When a plate is visible, the card must be a plausible size next to it (about 4-20% of the plate's area).
    private static func findCard(_ cg: CGImage, plateNorm: Double?) -> Double? {
        let req = VNDetectRectanglesRequest()
        req.minimumAspectRatio = 0.5; req.maximumAspectRatio = 0.8
        req.minimumSize = 0.05; req.quadratureTolerance = 25; req.minimumConfidence = 0.6; req.maximumObservations = 8
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
        let W = Double(cg.width), H = Double(cg.height)
        for r in req.results ?? [] {
            let p = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft].map { (x: Double($0.x) * W, y: Double($0.y) * H) }
            func d(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double { hypot(a.x - b.x, a.y - b.y) }
            let s1 = (d(p[0], p[1]) + d(p[3], p[2])) / 2, s2 = (d(p[1], p[2]) + d(p[0], p[3])) / 2
            guard max(s1, s2) > 0, (0.55...0.72).contains(min(s1, s2) / max(s1, s2)) else { continue }
            var twice = 0.0
            for i in 0..<4 { let a = p[i], b = p[(i + 1) % 4]; twice += a.x * b.y - b.x * a.y }
            let area = abs(twice) / 2 / (W * H)
            guard area > 0.003, area < 0.25 else { continue }
            if let pn = plateNorm, !(0.04...0.2).contains(area / pn) { continue }
            return area
        }
        return nil
    }

    /// Threshold one of the decoder's 3 masks (logits > 0); reject unstable ones (SAM's stability score) and
    /// specks or near-whole-image masks.
    private static func region(_ masks: MLMultiArray, index k: Int, score: Float, point: Int) -> Region? {
        let g = grid
        let st = masks.strides.map(\.intValue)
        guard masks.shape.count == 4, masks.shape[2].intValue == g, masks.shape[3].intValue == g else { return nil }
        func logits(_ body: (_ at: (Int, Int) -> Float) -> Void) {
            switch masks.dataType {
            case .float16:
                let p = masks.dataPointer.assumingMemoryBound(to: Float16.self)
                body { y, x in Float(p[k * st[1] + y * st[2] + x * st[3]]) }
            case .float32:
                let p = masks.dataPointer.assumingMemoryBound(to: Float.self)
                body { y, x in p[k * st[1] + y * st[2] + x * st[3]] }
            default:
                body { y, x in masks[[0, k, y, x] as [NSNumber]].floatValue }
            }
        }
        var m = [UInt8](repeating: 0, count: g * g)
        var on = 0, hi = 0, lo = 0, x0 = g, y0 = g, x1 = -1, y1 = -1
        logits { at in
            for y in 0..<g {
                for x in 0..<g {
                    let v = at(y, x)
                    if v > 1 { hi += 1 }
                    if v > -1 { lo += 1 }
                    if v > 0 {
                        m[y * g + x] = 1; on += 1
                        x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y)
                    }
                }
            }
        }
        let frac = Double(on) / Double(g * g)
        guard frac >= 0.004, frac <= 0.6, lo > 0 else { return nil }
        let stability = Float(hi) / Float(lo)
        guard stability >= 0.7 else { return nil }
        let edges = (y0 == 0 ? 1 : 0) + (y1 == g - 1 ? 1 : 0) + (x0 == 0 ? 1 : 0) + (x1 == g - 1 ? 1 : 0)
        return Region(mask: m, pixels: on, box: (x0, y0, x1, y1), score: score, stability: stability, edges: edges, points: [point])
    }

    private static func overlapCount(_ a: Region, _ b: Region) -> Int {
        var n = 0
        let x0 = max(a.box.x0, b.box.x0), x1 = min(a.box.x1, b.box.x1), y0 = max(a.box.y0, b.box.y0), y1 = min(a.box.y1, b.box.y1)
        guard x0 <= x1, y0 <= y1 else { return 0 }
        for y in y0...y1 { for x in x0...x1 where a.mask[y * grid + x] == 1 && b.mask[y * grid + x] == 1 { n += 1 } }
        return n
    }
    private static func iou(_ a: Region, _ b: Region) -> Double {
        // IoU can't exceed the smaller/larger size ratio: skip the pixel count when that is already too low.
        if Double(min(a.pixels, b.pixels)) / Double(max(a.pixels, b.pixels)) < 0.5 { return 0 }
        let i = Double(overlapCount(a, b)); return i / Double(a.pixels + b.pixels - Int(i))
    }
    private static func containment(_ a: Region, _ b: Region) -> Double {
        Double(overlapCount(a, b)) / Double(min(a.pixels, b.pixels))
    }

    /// The photo with each food region tinted, so the user sees what was measured.
    private static func overlay(_ image: UIImage, regions: [Region], plate: Region?) -> UIImage? {
        guard !regions.isEmpty else { return nil }
        let g = grid
        let colors: [(UInt8, UInt8, UInt8)] = [(0, 191, 165), (255, 152, 0), (233, 30, 99), (63, 81, 181), (139, 195, 74), (0, 150, 136), (255, 87, 34), (156, 39, 176)]
        var rgba = [UInt8](repeating: 0, count: g * g * 4)
        for (i, r) in regions.enumerated() {
            let c = colors[i % colors.count]
            // Premultiplied alpha: colour channels scaled by alpha (120/255).
            let a = 120.0 / 255.0
            for p in 0..<(g * g) where r.mask[p] == 1 {
                rgba[p * 4] = UInt8(Double(c.0) * a); rgba[p * 4 + 1] = UInt8(Double(c.1) * a)
                rgba[p * 4 + 2] = UInt8(Double(c.2) * a); rgba[p * 4 + 3] = 120
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let maskImage = CGImage(width: g, height: g, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: g * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: fmt).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
            UIImage(cgImage: maskImage).draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}
