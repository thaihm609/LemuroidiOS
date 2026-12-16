import CoreGraphics
import Foundation
import UIKit

/// Translation by a language model (Gemini or Claude). It can read the screenshot itself and writes
/// natural game dialogue instead of a word-for-word translation.
enum AITranslator {
    struct Line {
        let original: String
        let translated: String
    }

    static let defaultModels: [TranslationProvider: String] = [
        .gemini: "gemini-3.5-flash-lite",
        .claude: "claude-haiku-5-5",
    ]

    // MARK: Prompts

    private static func systemPrompt(target: TranslationLanguage, glossary: [GlossaryEntry]) -> String {
        var text = """
        You are a professional video game localizer. Translate game text into \(target.name) (language code \(target.code)).
        Write natural, fluent text a native player would enjoy: keep each character's tone and personality, \
        keep jokes and exclamations lively, and keep menu and item labels short. \
        Keep character names and place names unchanged unless the glossary says otherwise. \
        Keep control codes, placeholders and numbers (%s, {0}, <name>, \\n) exactly as they are. \
        Never explain anything and never add text that is not in the game.
        """
        if !glossary.isEmpty {
            let lines = glossary.prefix(80).map { "- \($0.source) => \($0.translation)" }.joined(separator: "\n")
            text += "\n\nGlossary written by the player. Always use these translations:\n" + lines
        }
        return text
    }

    private static func imagePrompt() -> String {
        """
        This is a screenshot of a game. Read all the text the player is meant to read (dialogue, \
        menus, items, tutorials) in natural reading order. Join the lines of one dialogue box into one \
        item and skip scores, HUD numbers and decorative text. Translate each item. \
        Reply with only a JSON array: [{"original": "...", "translated": "..."}].
        """
    }

    private static func textPrompt(_ texts: [String]) -> String {
        let json = (try? JSONSerialization.data(withJSONObject: texts)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return """
        Translate each string of this JSON array. They are lines of one game screen, in reading order, \
        and may contain recognition mistakes: fix obvious ones using the context. \
        Reply with only a JSON array of strings with exactly \(texts.count) items, in the same order.

        \(json)
        """
    }

    // MARK: Public

    /// The model reads the screenshot itself.
    @MainActor
    static func translateImage(
        _ image: CGImage,
        provider: TranslationProvider,
        target: TranslationLanguage,
        apiKey: String
    ) async throws -> [Line] {
        guard !apiKey.isEmpty else { throw TranslatorError.missingKey }
        guard let png = pngData(image) else { throw TranslatorError.noImage }
        let system = systemPrompt(target: target, glossary: Glossary.shared.entries)
        let reply = try await send(provider: provider, apiKey: apiKey, system: system, prompt: imagePrompt(), png: png)
        let value = try parse(reply)
        guard let array = value as? [[String: Any]] else { throw TranslatorError.badResponse }
        let lines = array.compactMap { item -> Line? in
            guard let original = item["original"] as? String, let translated = item["translated"] as? String,
                  !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Line(original: original, translated: translated)
        }
        guard !lines.isEmpty else { throw TranslatorError.noText }
        return lines
    }

    /// Already recognized text (the player corrected it, or on-device recognition is used).
    @MainActor
    static func translateTexts(
        _ texts: [String],
        provider: TranslationProvider,
        target: TranslationLanguage,
        apiKey: String
    ) async throws -> [String] {
        guard !apiKey.isEmpty else { throw TranslatorError.missingKey }
        guard !texts.isEmpty else { return [] }
        let system = systemPrompt(target: target, glossary: Glossary.shared.entries)
        let reply = try await send(provider: provider, apiKey: apiKey, system: system, prompt: textPrompt(texts), png: nil)
        guard let array = try parse(reply) as? [Any] else { throw TranslatorError.badResponse }
        let strings = array.compactMap { $0 as? String }
        guard strings.count == texts.count else { throw TranslatorError.badResponse }
        return strings
    }

    // MARK: Requests

    private static func send(
        provider: TranslationProvider,
        apiKey: String,
        system: String,
        prompt: String,
        png: Data?
    ) async throws -> String {
        let model = TranslatorSettings.model(for: provider)
        switch provider {
        case .gemini:
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
                throw TranslatorError.badResponse
            }
            var parts: [[String: Any]] = [["text": prompt]]
            if let png { parts.append(["inline_data": ["mime_type": "image/png", "data": png.base64EncodedString()]]) }
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": parts]],
                "generationConfig": ["temperature": 0.4, "responseMimeType": "application/json"],
            ]
            let json = try await post(url, headers: ["x-goog-api-key": apiKey], body: body, name: "Gemini")
            guard let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let replyParts = content["parts"] as? [[String: Any]]
            else { throw TranslatorError.badResponse }
            let text = replyParts.compactMap { $0["text"] as? String }.joined()
            guard !text.isEmpty else { throw TranslatorError.badResponse }
            return text
        case .claude:
            guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { throw TranslatorError.badResponse }
            var content: [[String: Any]] = []
            if let png {
                content.append(["type": "image", "source": [
                    "type": "base64", "media_type": "image/png", "data": png.base64EncodedString(),
                ]])
            }
            content.append(["type": "text", "text": prompt])
            let body: [String: Any] = [
                "model": model,
                "max_tokens": 2048,
                "temperature": 0.4,
                "system": system,
                "messages": [["role": "user", "content": content]],
            ]
            let json = try await post(
                url,
                headers: ["x-api-key": apiKey, "anthropic-version": "2023-06-01"],
                body: body,
                name: "Claude"
            )
            guard let blocks = json["content"] as? [[String: Any]] else { throw TranslatorError.badResponse }
            let text = blocks.compactMap { $0["text"] as? String }.joined()
            guard !text.isEmpty else { throw TranslatorError.badResponse }
            return text
        default:
            throw TranslatorError.badResponse
        }
    }

    private static func post(_ url: URL, headers: [String: String], body: [String: Any], name: String) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await HTTP.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = HTTP.json(data)
        if status != 200 {
            let error = json["error"] as? [String: Any]
            let message = (error?["message"] as? String) ?? (json["error"] as? String) ?? "HTTP \(status)"
            throw TranslatorError.server("\(name): \(message)")
        }
        return json
    }

    // MARK: Helpers

    /// The model is asked for JSON only, but may still wrap it in a code fence.
    private static func parse(_ reply: String) throws -> Any {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.replacingOccurrences(of: "^```[a-zA-Z]*\\s*", with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: "\\s*```$", with: "", options: .regularExpression)
        }
        if let start = text.firstIndex(where: { $0 == "[" }), let end = text.lastIndex(where: { $0 == "]" }), start < end {
            text = String(text[start...end])
        }
        guard let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data)
        else { throw TranslatorError.badResponse }
        return value
    }

    /// Game frames are tiny; enlarge them without blurring so the model reads small fonts better.
    private static func pngData(_ image: CGImage) -> Data? {
        let scale = max(1, min(4, Int((960.0 / Double(max(image.width, 1))).rounded(.up))))
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let result = renderer.image { context in
            context.cgContext.interpolationQuality = .none
            context.cgContext.translateBy(x: 0, y: size.height)
            context.cgContext.scaleBy(x: 1, y: -1)
            context.cgContext.draw(image, in: CGRect(origin: .zero, size: size))
        }
        return result.pngData()
    }
}
