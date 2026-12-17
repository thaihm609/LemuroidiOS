import Foundation

// MARK: - Providers and languages

enum TranslationProvider: String, CaseIterable, Identifiable {
    case google, deepl, gemini, claude, offline

    var id: String { rawValue }

    var name: String {
        switch self {
        case .google: return "Google Cloud Translation"
        case .deepl: return "DeepL"
        case .gemini: return "AI: Google Gemini"
        case .claude: return "AI: Claude (Anthropic)"
        case .offline: return L("Offline (trên máy, iOS 18+)")
        }
    }

    /// Offline translation needs no account.
    var needsKey: Bool { self != .offline }

    /// Glossary terms can be protected inside a line with markers (Google, DeepL).
    var supportsMarkup: Bool { self == .google || self == .deepl }

    /// Language models read the screenshot and translate with context.
    var isAI: Bool { self == .gemini || self == .claude }
}

/// A language the text can be translated into.
struct TranslationLanguage: Identifiable, Hashable {
    /// Google code (also what is stored in the settings).
    let code: String
    /// Name written in the language itself.
    let name: String
    /// DeepL target code.
    let deepL: String

    var id: String { code }
}

/// A language the game text is written in (only used to help the text recognition).
struct OCRLanguage: Identifiable, Hashable {
    let code: String
    let name: String
    /// Vision recognition languages; empty = detect automatically.
    let vision: [String]

    var id: String { code }
}

enum TranslationLanguages {
    static let targets: [TranslationLanguage] = [
        TranslationLanguage(code: "vi", name: "Tiếng Việt", deepL: "VI"),
        TranslationLanguage(code: "en", name: "English", deepL: "EN-US"),
        TranslationLanguage(code: "ja", name: "日本語", deepL: "JA"),
        TranslationLanguage(code: "zh-CN", name: "简体中文", deepL: "ZH-HANS"),
        TranslationLanguage(code: "zh-TW", name: "繁體中文", deepL: "ZH-HANT"),
        TranslationLanguage(code: "ko", name: "한국어", deepL: "KO"),
        TranslationLanguage(code: "fr", name: "Français", deepL: "FR"),
        TranslationLanguage(code: "de", name: "Deutsch", deepL: "DE"),
        TranslationLanguage(code: "es", name: "Español", deepL: "ES"),
        TranslationLanguage(code: "it", name: "Italiano", deepL: "IT"),
        TranslationLanguage(code: "pt", name: "Português", deepL: "PT-BR"),
        TranslationLanguage(code: "ru", name: "Русский", deepL: "RU"),
        TranslationLanguage(code: "th", name: "ไทย", deepL: "TH"),
        TranslationLanguage(code: "id", name: "Bahasa Indonesia", deepL: "ID"),
    ]

    static let sources: [OCRLanguage] = [
        OCRLanguage(code: "auto", name: "Tự nhận diện", vision: []),
        OCRLanguage(code: "en", name: "English", vision: ["en-US"]),
        OCRLanguage(code: "ja", name: "日本語", vision: ["ja-JP"]),
        OCRLanguage(code: "zh-Hans", name: "简体中文", vision: ["zh-Hans", "en-US"]),
        OCRLanguage(code: "zh-Hant", name: "繁體中文", vision: ["zh-Hant", "en-US"]),
        OCRLanguage(code: "ko", name: "한국어", vision: ["ko-KR"]),
        OCRLanguage(code: "fr", name: "Français", vision: ["fr-FR"]),
        OCRLanguage(code: "de", name: "Deutsch", vision: ["de-DE"]),
        OCRLanguage(code: "es", name: "Español", vision: ["es-ES"]),
        OCRLanguage(code: "it", name: "Italiano", vision: ["it-IT"]),
        OCRLanguage(code: "pt", name: "Português", vision: ["pt-BR"]),
        OCRLanguage(code: "ru", name: "Русский", vision: ["ru-RU"]),
    ]
}

// MARK: - Settings

/// User choices for the in-game translator. API keys live in the Keychain (SecureStore).
enum TranslatorSettings {
    static let providerKey = "translate.provider"
    static let targetKey = "translate.target"
    static let sourceKey = "translate.source"

    static var provider: TranslationProvider {
        TranslationProvider(rawValue: UserDefaults.standard.string(forKey: providerKey) ?? "") ?? .google
    }

    static var target: TranslationLanguage {
        let code = UserDefaults.standard.string(forKey: targetKey) ?? "vi"
        return TranslationLanguages.targets.first { $0.code == code } ?? TranslationLanguages.targets[0]
    }

    static var source: OCRLanguage {
        let code = UserDefaults.standard.string(forKey: sourceKey) ?? "auto"
        return TranslationLanguages.sources.first { $0.code == code } ?? TranslationLanguages.sources[0]
    }

    static let aiVisionKey = "translate.aiVision"

    /// AI services read the screenshot themselves (better with stylised fonts) instead of using on-device text recognition.
    static var aiVision: Bool {
        UserDefaults.standard.object(forKey: aiVisionKey) as? Bool ?? true
    }

    static func modelKey(for provider: TranslationProvider) -> String { "translate.model.\(provider.rawValue)" }

    static func model(for provider: TranslationProvider) -> String {
        let saved = (UserDefaults.standard.string(forKey: modelKey(for: provider)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Models Google no longer offers to new users fall back to the current default.
        let retired: Set<String> = ["gemini-2.5-flash", "gemini-2.0-flash", "gemini-1.5-flash"]
        if saved.isEmpty || retired.contains(saved) { return AITranslator.defaultModels[provider] ?? "" }
        return saved
    }

    static func apiKey(for provider: TranslationProvider) -> String {
        (SecureStore.get("translate.key.\(provider.rawValue)") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func setAPIKey(_ key: String, for provider: TranslationProvider) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        SecureStore.set(trimmed.isEmpty ? nil : trimmed, for: "translate.key.\(provider.rawValue)")
    }
}

// MARK: - Errors

enum TranslatorError: LocalizedError {
    case missingKey
    case noImage
    case noText
    case badResponse
    case server(String)

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return L("Chưa nhập API key. Vào Cài đặt → Dịch trong game để nhập.")
        case .noImage:
            return L("Chưa có hình để dịch.")
        case .noText:
            return L("Không thấy chữ nào trên màn hình.")
        case .badResponse:
            return L("Dịch vụ dịch trả về dữ liệu không hợp lệ.")
        case let .server(message):
            return message
        }
    }
}

// MARK: - Online translation

enum TextTranslator {
    /// Translates every string; the result has the same order and count as `texts`.
    static func translate(
        _ texts: [String],
        provider: TranslationProvider,
        target: TranslationLanguage,
        apiKey: String,
        markup: Bool = false
    ) async throws -> [String] {
        guard !apiKey.isEmpty || !provider.needsKey else { throw TranslatorError.missingKey }
        guard !texts.isEmpty else { return [] }
        // With `markup` the texts are already escaped and glossary terms are wrapped in <x>…</x>.
        let results: [String]
        switch provider {
        case .google: results = try await google(texts, target: target, apiKey: apiKey, markup: markup)
        case .deepl: results = try await deepL(texts, target: target, apiKey: apiKey, markup: markup)
        case .gemini, .claude:
            // AI services get plain text; the glossary travels in the prompt (markers are removed).
            let plain = markup ? texts.map(Glossary.clean) : texts
            return try await AITranslator.translateTexts(plain, provider: provider, target: target, apiKey: apiKey)
        case .offline:
            return try await OfflineTranslation.translate(markup ? texts.map(Glossary.clean) : texts, target: target)
        }
        return markup ? results.map(Glossary.clean) : results
    }

    // Google Cloud Translation, Basic (v2). Source language is detected automatically.
    private static func google(_ texts: [String], target: TranslationLanguage, apiKey: String, markup: Bool) async throws -> [String] {
        guard var components = URLComponents(string: "https://translation.googleapis.com/language/translate/v2") else {
            throw TranslatorError.badResponse
        }
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let url = components.url else { throw TranslatorError.badResponse }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "q": markup
                ? texts.map {
                    $0.replacingOccurrences(of: "<x>", with: "<span class=\"notranslate\">")
                        .replacingOccurrences(of: "</x>", with: "</span>")
                }
                : texts,
            "target": target.code,
            "format": markup ? "html" : "text",
        ] as [String: Any])

        let (data, response) = try await HTTP.session.data(for: request)
        let json = HTTP.json(data)
        if let error = json["error"] as? [String: Any] {
            throw TranslatorError.server("Google: " + ((error["message"] as? String) ?? L("Lỗi không rõ")))
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let body = json["data"] as? [String: Any],
              let items = body["translations"] as? [[String: Any]]
        else { throw TranslatorError.badResponse }
        let result = items.compactMap { $0["translatedText"] as? String }
        guard result.count == texts.count else { throw TranslatorError.badResponse }
        return result
    }

    // DeepL API. Free keys end in ":fx" and use a different host.
    private static func deepL(_ texts: [String], target: TranslationLanguage, apiKey: String, markup: Bool) async throws -> [String] {
        let host = apiKey.hasSuffix(":fx") ? "api-free.deepl.com" : "api.deepl.com"
        guard let url = URL(string: "https://\(host)/v2/translate") else { throw TranslatorError.badResponse }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("DeepL-Auth-Key \(apiKey)", forHTTPHeaderField: "Authorization")
        var body: [String: Any] = [
            "text": texts,
            "target_lang": target.deepL,
        ]
        if markup {
            body["tag_handling"] = "xml"
            body["ignore_tags"] = ["x"]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await HTTP.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = HTTP.json(data)
        if status != 200 {
            let message = (json["message"] as? String) ?? "HTTP \(status)"
            throw TranslatorError.server("DeepL: " + message)
        }
        guard let items = json["translations"] as? [[String: Any]] else { throw TranslatorError.badResponse }
        let result = items.compactMap { $0["text"] as? String }
        guard result.count == texts.count else { throw TranslatorError.badResponse }
        return result
    }
}
