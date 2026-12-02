import CoreGraphics
import Vision

/// Text recognition with Apple's Vision framework. It runs on the device, so
/// nothing leaves the machine.
public enum OCR {
    /// The text in `image`, one line per recognised block (top candidate each), or nil
    /// if there is none. `VNRecognizeTextRequest`, accurate level, language correction
    /// on, through `VNImageRequestHandler(cgImage:)`. Blocking: call it off the main
    /// thread.
    public static func recognise(_ image: CGImage) -> String? {
        // Vision autoreleases its results; without a pool they would leak on a worker thread.
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            do {
                try VNImageRequestHandler(cgImage: image).perform([request])
            } catch {
                fputs("text recognition failed: \(error)\n", stderr)
                return nil
            }
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
    }
}
