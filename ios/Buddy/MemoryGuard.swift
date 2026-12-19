import Foundation
import MLX
import UIKit
import os

/// Keeps Buddy inside the memory iOS allows one app, so a model that doesn't fit is replaced
/// by a smaller one instead of the app being killed.
enum MemoryGuard {
    /// What this app can still allocate before iOS terminates it (0 where the call isn't supported).
    static var availableGB: Double { Double(os_proc_available_memory()) / 1_073_741_824 }
    /// Room for the KV cache, image tokens and activations on top of the weights.
    static let headroomGB = 0.7

    /// MLX keeps freed GPU buffers in a cache; on a phone that memory must go back to iOS.
    static func configure() { GPU.set(cacheLimit: 64 * 1024 * 1024) }
    static func release() { GPU.clearCache() }

    /// `freeable` = memory held by a model that will be unloaded first.
    static func fits(_ weightsGB: Double, freeable: Double = 0) -> Bool {
        let a = availableGB
        return a == 0 || a + freeable >= weightsGB + headroomGB
    }

    static func gb(_ x: Double) -> String { String(format: "%.1f GB", x) }

    /// Photos straight from the iPhone 16 camera are 12 to 48 MP. Gemma 4 looks at about 0.65 MP
    /// (280 tokens of 16 px patches pooled 3x3), so shrink first, keeping the shape and orientation.
    static func downscaled(_ image: UIImage, maxSide: CGFloat = 1024) -> UIImage {
        let s = image.size
        let k = min(1, maxSide / max(s.width, s.height))
        let size = CGSize(width: max(1, (s.width * k).rounded()), height: max(1, (s.height * k).rounded()))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

struct NotEnoughMemory: LocalizedError {
    let model: String
    let needGB: Double
    var errorDescription: String? {
        "\(model) needs about \(MemoryGuard.gb(needGB + MemoryGuard.headroomGB)) but Buddy can only use \(MemoryGuard.gb(MemoryGuard.availableGB)) right now. Pick a smaller model in Log."
    }
}
