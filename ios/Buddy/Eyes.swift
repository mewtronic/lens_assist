import SwiftUI
import UIKit
import Vision

/// What the camera sees, worked out on the phone: the text in view (OCR) and what's in the picture.
struct Sight {
    var text: String
    var labels: [String]
}

enum Eyes {
    static func look(at image: UIImage) async -> Sight {
        guard let cg = image.cgImage else { return Sight(text: "", labels: []) }
        return await Task.detached(priority: .userInitiated) {
            let ocr = VNRecognizeTextRequest()
            ocr.recognitionLevel = .accurate
            ocr.usesLanguageCorrection = true
            if let langs = try? ocr.supportedRecognitionLanguages() {
                ocr.recognitionLanguages = ["en-US", "hi-IN"].filter { langs.contains($0) }
            }
            let classify = VNClassifyImageRequest()
            let handler = VNImageRequestHandler(cgImage: cg, orientation: .init(image.imageOrientation))
            try? handler.perform([ocr, classify])
            let lines = (ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let labels = (classify.results ?? [])
                .filter { $0.confidence > 0.25 }
                .prefix(6)
                .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
            return Sight(text: lines.joined(separator: "\n"), labels: Array(labels))
        }.value
    }

    /// Small JPEG for the cloud (about 300-600 image tokens), only used when routing allows it.
    static func jpegBase64(_ image: UIImage, maxSide: CGFloat = 768) -> String? {
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let small = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return small.jpegData(compressionQuality: 0.7)?.base64EncodedString()
    }
}

extension CGImagePropertyOrientation {
    init(_ o: UIImage.Orientation) {
        switch o {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

/// System camera (or photo library when there's no camera).
struct CameraPicker: UIViewControllerRepresentable {
    var onPick: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onPick: (UIImage?) -> Void
        init(onPick: @escaping (UIImage?) -> Void) { self.onPick = onPick }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onPick(info[.originalImage] as? UIImage)
            picker.dismiss(animated: true)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onPick(nil)
            picker.dismiss(animated: true)
        }
    }
}
