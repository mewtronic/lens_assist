// Prints Apple's on-device scene-classifier labels that matter for a food gate, then classifies the given images.
import Foundation
import Vision
let req = VNClassifyImageRequest()
let known = (try? req.supportedIdentifiers()) ?? []
print("labels:", known.count)
let want = ["food", "meal", "dish", "noodles", "pasta", "rice", "curry", "bread", "dessert", "dumpling", "snack", "fruit", "vegetable",
            "hand", "people", "table", "cup", "mug", "phone", "computer", "keyboard", "paper", "container", "bowl", "plate", "utensil"]
print("present:", want.filter { known.contains($0) })
print("food-ish:", known.filter { ["food", "meal", "dish", "noodle", "curry", "bread", "rice", "dumpling", "snack", "dessert", "sweet", "fried", "baked", "soup", "salad", "pizza", "burger", "sandwich", "tea", "coffee", "drink", "beverage"].contains(where: $0.contains) }.joined(separator: ","))
for path in CommandLine.arguments.dropFirst() {
    let h = VNImageRequestHandler(url: URL(fileURLWithPath: path))
    let r = VNClassifyImageRequest()
    try? h.perform([r])
    let obs = (r.results ?? []).filter { $0.confidence > 0.05 }.sorted { $0.confidence > $1.confidence }
    let food = (r.results ?? []).first { $0.identifier == "food" }?.confidence ?? 0
    print((path as NSString).lastPathComponent, String(format: "food=%.2f", food), obs.prefix(6).map { "\($0.identifier):\(String(format: "%.2f", $0.confidence))" }.joined(separator: " "))
}
