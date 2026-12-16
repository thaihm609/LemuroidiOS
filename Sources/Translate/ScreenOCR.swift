import CoreGraphics
import Foundation
import Vision

/// Reads the text of one game frame with Apple's Vision framework (on device, offline).
enum ScreenOCR {
    private struct Line {
        var text: String
        var box: CGRect  // Vision coordinates: normalized, origin at the bottom-left
    }

    /// Returns the text of the frame as paragraphs, top to bottom.
    /// `languages` are Vision language codes; empty means "detect automatically".
    static func recognize(_ frame: CGImage, languages: [String]) async throws -> [String] {
        let image = upscaled(frame)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                if languages.isEmpty {
                    if #available(iOS 16.0, *) {
                        request.automaticallyDetectsLanguage = true
                    }
                } else {
                    let supported = (try? request.supportedRecognitionLanguages()) ?? []
                    let usable = languages.filter { supported.contains($0) }
                    if !usable.isEmpty { request.recognitionLanguages = usable }
                }

                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    let lines: [Line] = observations.compactMap { observation in
                        guard let candidate = observation.topCandidates(1).first,
                              candidate.confidence >= 0.3
                        else { return nil }
                        return Line(text: candidate.string, box: observation.boundingBox)
                    }
                    continuation.resume(returning: paragraphs(from: lines))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: Pre-processing

    /// Pixel fonts are far too small for the recognizer: enlarge the frame with hard pixel edges.
    private static func upscaled(_ image: CGImage) -> CGImage {
        let factor = max(2, min(8, Int((1400.0 / Double(max(image.width, 1))).rounded())))
        let width = image.width * factor
        let height = image.height * factor
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else { return image }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    // MARK: Post-processing

    /// Joins consecutive lines of one text box (dialog, menu entry) into a single paragraph,
    /// so the translator sees whole sentences instead of fragments.
    private static func paragraphs(from lines: [Line]) -> [String] {
        let sorted = lines.sorted { $0.box.maxY > $1.box.maxY }
        var groups: [(text: String, box: CGRect, lineHeight: CGFloat, count: Int)] = []

        for line in sorted {
            if var last = groups.last {
                let lineHeight = (last.lineHeight + line.box.height) / 2
                let gap = last.box.minY - line.box.maxY
                let aligned = abs(last.box.minX - line.box.minX) < lineHeight * 4
                if gap < lineHeight * 0.9 && aligned {
                    last.text = join(last.text, line.text)
                    last.box = last.box.union(line.box)
                    last.lineHeight = lineHeight
                    last.count += 1
                    groups[groups.count - 1] = last
                    continue
                }
            }
            groups.append((line.text, line.box, line.box.height, 1))
        }

        return groups
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.rangeOfCharacter(from: .letters) != nil }  // drop scores, timers, digits
    }

    private static func join(_ first: String, _ second: String) -> String {
        guard let last = first.unicodeScalars.last, let next = second.unicodeScalars.first else {
            return first + second
        }
        // Chinese / Japanese lines continue without a space.
        return isCJK(last) && isCJK(next) ? first + second : first + " " + second
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xFF00...0xFFEF, 0xAC00...0xD7AF:
            return true
        default:
            return false
        }
    }
}
