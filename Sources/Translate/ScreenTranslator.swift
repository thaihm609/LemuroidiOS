import CoreGraphics
import SwiftUI
import UIKit

/// Runs "capture frame → read text → translate" and holds what the overlay shows.
@MainActor
final class ScreenTranslator: ObservableObject {
    struct Item: Identifiable, Equatable {
        var id = UUID()
        let original: String
        let translated: String
    }

    enum State: Equatable {
        case idle
        case working(String)
        case result([Item])
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    /// True while the overlay is on screen (the game stays paused meanwhile).
    var isActive: Bool { state != .idle }

    private var task: Task<Void, Never>?
    private var cache: [String: String] = [:]

    func translate(frame: CGImage?) {
        task?.cancel()

        let provider = TranslatorSettings.provider
        let apiKey = TranslatorSettings.apiKey(for: provider)
        let target = TranslatorSettings.target
        let languages = TranslatorSettings.source.vision

        guard !apiKey.isEmpty || !provider.needsKey else {
            state = .failed(TranslatorError.missingKey.localizedDescription)
            return
        }
        guard let frame else {
            state = .failed(TranslatorError.noImage.localizedDescription)
            return
        }

        let useVision = provider.isAI && TranslatorSettings.aiVision
        state = .working(useVision ? L("AI đang đọc và dịch…") : L("Đang nhận diện chữ…"))
        task = Task { [weak self] in
            do {
                let glossary = Glossary.shared

                // AI reads the screenshot itself.
                if useVision {
                    let lines = try await AITranslator.translateImage(frame, provider: provider, target: target, apiKey: apiKey)
                    try Task.checkCancellation()
                    guard let self else { return }
                    self.state = .result(lines.map { line in
                        let original = glossary.fix(line.original)
                        return Item(original: original, translated: glossary.exact(original) ?? line.translated)
                    })
                    return
                }

                let recognized = try await ScreenOCR.recognize(frame, languages: languages)
                try Task.checkCancellation()
                guard !recognized.isEmpty else { throw TranslatorError.noText }
                guard let self else { return }
                // Misreadings the player corrected before are fixed automatically.
                let paragraphs = recognized.map { glossary.fix($0) }

                self.state = .working(L("Đang dịch…"))
                func cacheKey(_ text: String) -> String { "\(provider.rawValue)|\(target.code)|\(text)" }

                // The user's glossary wins: exact lines are used as they are, known terms inside a
                // line are protected from the online service (AI services get the glossary in the prompt).
                var translated = [String](repeating: "", count: paragraphs.count)
                var marked: [Int: String] = [:]
                var missing: [Int] = []
                for (index, text) in paragraphs.enumerated() {
                    if let own = glossary.exact(text) {
                        translated[index] = own
                    } else if provider.supportsMarkup, let protected = glossary.protected(text) {
                        marked[index] = protected
                        missing.append(index)
                    } else if let cached = self.cache[cacheKey(text)] {
                        translated[index] = cached
                    } else {
                        missing.append(index)
                    }
                }
                if !missing.isEmpty {
                    let hasMarkup = !marked.isEmpty
                    let results = try await TextTranslator.translate(
                        missing.map { index in
                            hasMarkup ? (marked[index] ?? Glossary.escape(paragraphs[index])) : paragraphs[index]
                        },
                        provider: provider,
                        target: target,
                        apiKey: apiKey,
                        markup: hasMarkup
                    )
                    try Task.checkCancellation()
                    for (offset, index) in missing.enumerated() {
                        translated[index] = results[offset]
                        if marked[index] == nil { self.cache[cacheKey(paragraphs[index])] = results[offset] }
                    }
                }

                self.state = .result(
                    zip(paragraphs, translated).map { Item(original: $0, translated: $1) }
                )
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    /// Translates one line again (the player corrected the original text).
    func retranslate(_ text: String) async throws -> String {
        let glossary = Glossary.shared
        let fixed = glossary.fix(text)
        if let own = glossary.exact(fixed) { return own }
        let provider = TranslatorSettings.provider
        let apiKey = TranslatorSettings.apiKey(for: provider)
        let target = TranslatorSettings.target
        let protected = provider.supportsMarkup ? glossary.protected(fixed) : nil
        let result = try await TextTranslator.translate(
            [protected ?? fixed],
            provider: provider,
            target: target,
            apiKey: apiKey,
            markup: protected != nil
        )
        return result.first ?? ""
    }

    /// The player corrected a line: `original` may have been misread, `translated` may be reworded.
    func correct(_ item: Item, original: String, translated: String, pinTranslation: Bool) {
        let original = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let translated = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty, !translated.isEmpty, case let .result(items) = state else { return }
        if Glossary.normalize(original) != Glossary.normalize(item.original) {
            Glossary.shared.addFix(from: item.original, to: original)
        }
        if pinTranslation { Glossary.shared.upsert(source: original, translation: translated) }
        state = .result(items.map {
            $0.id == item.id ? Item(id: $0.id, original: original, translated: translated) : $0
        })
    }

    func dismiss() {
        task?.cancel()
        task = nil
        state = .idle
    }
}

/// Card with the translation, shown over the paused game.
struct TranslationOverlay: View {
    @ObservedObject var translator: ScreenTranslator
    let landscape: Bool
    @State private var editingItem: ScreenTranslator.Item?

    var body: some View {
        if translator.isActive {
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { translator.dismiss() }

                card
                    .frame(maxWidth: landscape ? 560 : 520)
                    .padding(.horizontal, 12)
                    .padding(.bottom, landscape ? 8 : 24)
            }
            .transition(.opacity)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Bản dịch", systemImage: "character.bubble.fill")
                    .font(.headline)
                Spacer()
                if case let .result(items) = translator.state {
                    Button {
                        UIPasteboard.general.string = items.map(\.translated).joined(separator: "\n\n")
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .padding(.trailing, 8)
                }
                Button {
                    translator.dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(.white.opacity(0.6))
                }
            }

            switch translator.state {
            case .idle:
                EmptyView()
            case let .working(message):
                HStack(spacing: 10) {
                    ProgressView()
                    Text(message).foregroundColor(.white.opacity(0.8))
                }
                .padding(.vertical, 8)
            case let .failed(message):
                Text(message)
                    .foregroundColor(Color(red: 1, green: 0.55, blue: 0.5))
                    .fixedSize(horizontal: false, vertical: true)
            case let .result(items):
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(items) { item in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.translated)
                                        .font(.body.weight(.medium))
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(item.original)
                                        .font(.caption)
                                        .foregroundColor(.white.opacity(0.55))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                Button {
                                    editingItem = item
                                } label: {
                                    Image(systemName: "pencil.circle")
                                        .font(.title3)
                                        .foregroundColor(.white.opacity(0.7))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: landscape ? 150 : 320)
            }
        }
        .foregroundColor(.white)
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
        .environment(\.colorScheme, .dark)
        .sheet(item: $editingItem) { item in
            TranslationFixSheet(translator: translator, item: item)
        }
    }
}
