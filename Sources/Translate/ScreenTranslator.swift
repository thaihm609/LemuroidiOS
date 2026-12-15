import CoreGraphics
import SwiftUI
import UIKit

/// Runs "capture frame → read text → translate" and holds what the overlay shows.
@MainActor
final class ScreenTranslator: ObservableObject {
    struct Item: Identifiable, Equatable {
        let id = UUID()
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

        guard !apiKey.isEmpty else {
            state = .failed(TranslatorError.missingKey.localizedDescription)
            return
        }
        guard let frame else {
            state = .failed(TranslatorError.noImage.localizedDescription)
            return
        }

        state = .working(L("Đang nhận diện chữ…"))
        task = Task { [weak self] in
            do {
                let paragraphs = try await ScreenOCR.recognize(frame, languages: languages)
                try Task.checkCancellation()
                guard !paragraphs.isEmpty else { throw TranslatorError.noText }
                guard let self else { return }

                self.state = .working(L("Đang dịch…"))
                func cacheKey(_ text: String) -> String { "\(provider.rawValue)|\(target.code)|\(text)" }

                var translated = [String](repeating: "", count: paragraphs.count)
                var missing: [Int] = []
                for (index, text) in paragraphs.enumerated() {
                    if let cached = self.cache[cacheKey(text)] {
                        translated[index] = cached
                    } else {
                        missing.append(index)
                    }
                }
                if !missing.isEmpty {
                    let results = try await TextTranslator.translate(
                        missing.map { paragraphs[$0] },
                        provider: provider,
                        target: target,
                        apiKey: apiKey
                    )
                    try Task.checkCancellation()
                    for (offset, index) in missing.enumerated() {
                        translated[index] = results[offset]
                        self.cache[cacheKey(paragraphs[index])] = results[offset]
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
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.translated)
                                    .font(.body.weight(.medium))
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(item.original)
                                    .font(.caption)
                                    .foregroundColor(.white.opacity(0.55))
                                    .fixedSize(horizontal: false, vertical: true)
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
    }
}
