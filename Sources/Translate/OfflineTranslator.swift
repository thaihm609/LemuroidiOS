import SwiftUI
import Translation

/// Translation on the device with Apple's Translation framework (iOS 18+). The language pack is
/// downloaded once (iOS asks for it); after that no network is needed.
///
/// The framework only hands out a translation session to a SwiftUI view, so the work goes through a
/// bridge: `translate` stores the request, and `offlineTranslationHost()` (attached to the game screen
/// and to the translation settings) runs it inside the session.
@available(iOS 18.0, *)
@MainActor
final class OfflineTranslationBridge: ObservableObject {
    static let shared = OfflineTranslationBridge()

    @Published var configuration: TranslationSession.Configuration?

    private struct Pending {
        let texts: [String]
        let continuation: CheckedContinuation<[String], Error>
        let token: UUID
    }

    private var pending: Pending?

    func translate(_ texts: [String], target code: String) async throws -> [String] {
        guard pending == nil else { throw TranslatorError.server(L("Đang dịch dở, thử lại sau giây lát.")) }
        let target = Locale.Language(identifier: OfflineTranslation.systemCode(code))
        let token = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            pending = Pending(texts: texts, continuation: continuation, token: token)
            if var current = configuration, current.target == target, current.source == nil {
                current.invalidate()
                configuration = current
            } else {
                configuration = TranslationSession.Configuration(source: nil, target: target)
            }
            // Without a host view nothing would ever answer; the download prompt can take a while.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 180 * 1_000_000_000)
                self?.fail(token: token, message: L("Dịch offline không phản hồi. Mở lại game rồi thử lại."))
            }
        }
    }

    private func fail(token: UUID, message: String) {
        guard let current = pending, current.token == token else { return }
        pending = nil
        current.continuation.resume(throwing: TranslatorError.server(message))
    }

    func run(_ session: TranslationSession) async {
        guard let current = pending else { return }
        pending = nil
        do {
            let requests = current.texts.enumerated().map {
                TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
            }
            let responses = try await session.translations(from: requests)
            var result = current.texts
            for response in responses {
                if let id = response.clientIdentifier, let index = Int(id), result.indices.contains(index) {
                    result[index] = response.targetText
                }
            }
            current.continuation.resume(returning: result)
        } catch {
            current.continuation.resume(throwing: TranslatorError.server(error.localizedDescription))
        }
    }
}

enum OfflineTranslation {
    static var isSupported: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    static func systemCode(_ code: String) -> String {
        switch code {
        case "zh-CN": return "zh-Hans"
        case "zh-TW": return "zh-Hant"
        default: return code
        }
    }

    static func translate(_ texts: [String], target: TranslationLanguage) async throws -> [String] {
        if #available(iOS 18.0, *) {
            return try await OfflineTranslationBridge.shared.translate(texts, target: target.code)
        }
        throw TranslatorError.server(L("Dịch offline cần iOS 18 trở lên."))
    }
}

private struct OfflineTranslationHost: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.modifier(OfflineTranslationHost18())
        } else {
            content
        }
    }
}

@available(iOS 18.0, *)
private struct OfflineTranslationHost18: ViewModifier {
    @ObservedObject private var bridge = OfflineTranslationBridge.shared

    func body(content: Content) -> some View {
        content.translationTask(bridge.configuration) { session in
            await bridge.run(session)
        }
    }
}

extension View {
    /// Lets the offline translator run inside this view (needed for the language pack prompt too).
    func offlineTranslationHost() -> some View {
        modifier(OfflineTranslationHost())
    }
}
