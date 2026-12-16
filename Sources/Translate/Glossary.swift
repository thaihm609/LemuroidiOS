import SwiftUI

/// One user-defined rule: `source` (as it appears on screen) is always translated as `translation`.
struct GlossaryEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var source: String
    var translation: String
}

/// The user's own translations. They win over the online service:
/// - a line that matches an entry exactly (ignoring case and spacing) uses the entry directly, with no request;
/// - an entry found inside a longer line is kept as written (the service is told not to translate it).
@MainActor
final class Glossary: ObservableObject {
    static let shared = Glossary()
    private static let storageKey = "translate.glossary"

    @Published private(set) var entries: [GlossaryEntry] = []
    /// Misread text → correct text (normalized misreading as key). Applied to every recognized line.
    @Published private(set) var fixes: [GlossaryEntry] = []
    private static let fixesKey = "translate.fixes"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([GlossaryEntry].self, from: data) {
            entries = saved
        }
        if let data = UserDefaults.standard.data(forKey: Self.fixesKey),
           let saved = try? JSONDecoder().decode([GlossaryEntry].self, from: data) {
            fixes = saved
        }
    }

    /// Remembers that `wrong` (as recognized) is really `right`.
    func addFix(from wrong: String, to right: String) {
        let wrong = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = right.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wrong.isEmpty, !right.isEmpty, Self.normalize(wrong) != Self.normalize(right) else { return }
        if let index = fixes.firstIndex(where: { Self.normalize($0.source) == Self.normalize(wrong) }) {
            fixes[index].translation = right
        } else {
            fixes.append(GlossaryEntry(source: wrong, translation: right))
        }
        persistFixes()
    }

    func updateFix(_ entry: GlossaryEntry) {
        guard let index = fixes.firstIndex(where: { $0.id == entry.id }) else { return }
        fixes[index] = entry
        persistFixes()
    }

    func removeFixes(at offsets: IndexSet) {
        fixes.remove(atOffsets: offsets)
        persistFixes()
    }

    /// The corrected text when this exact line was fixed before, otherwise `text` itself.
    func fix(_ text: String) -> String {
        let key = Self.normalize(text)
        return fixes.first { Self.normalize($0.source) == key }?.translation ?? text
    }

    private func persistFixes() {
        if let data = try? JSONEncoder().encode(fixes) {
            UserDefaults.standard.set(data, forKey: Self.fixesKey)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    /// Adds an entry, or replaces the translation of an existing one with the same source.
    func upsert(source: String, translation: String) {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !translation.isEmpty else { return }
        if let index = entries.firstIndex(where: { Self.normalize($0.source) == Self.normalize(source) }) {
            entries[index].translation = translation
        } else {
            entries.append(GlossaryEntry(source: source, translation: translation))
        }
        persist()
    }

    func update(_ entry: GlossaryEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index] = entry
        persist()
    }

    func remove(at offsets: IndexSet) {
        entries.remove(atOffsets: offsets)
        persist()
    }

    func removeAll() {
        entries = []
        persist()
    }

    // MARK: Matching

    nonisolated static func normalize(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// Whole-line match.
    func exact(_ text: String) -> String? {
        let key = Self.normalize(text)
        return entries.first { Self.normalize($0.source) == key }?.translation
    }

    /// `text` with the entries it contains wrapped in markers (`<x>…</x>`) and the rest escaped,
    /// or nil when no entry occurs in it.
    func protected(_ text: String) -> String? {
        // Longest sources first so "Magic Sword" wins over "Magic".
        let candidates = entries.sorted { $0.source.count > $1.source.count }
        var ranges: [(Range<String.Index>, String)] = []
        for entry in candidates where !entry.source.isEmpty {
            var from = text.startIndex
            while let found = text.range(of: entry.source, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
                if !ranges.contains(where: { $0.0.overlaps(found) }) {
                    ranges.append((found, entry.translation))
                }
                from = found.upperBound
            }
        }
        guard !ranges.isEmpty else { return nil }
        ranges.sort { $0.0.lowerBound < $1.0.lowerBound }

        var out = ""
        var cursor = text.startIndex
        for (range, translation) in ranges {
            out += Self.escape(String(text[cursor..<range.lowerBound]))
            out += "<x>" + Self.escape(translation) + "</x>"
            cursor = range.upperBound
        }
        out += Self.escape(String(text[cursor...]))
        return out
    }

    nonisolated static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Removes the markers and decodes the entities the services add back.
    nonisolated static func clean(_ text: String) -> String {
        var result = text
        for tag in ["<x>", "</x>", "<x/>"] {
            result = result.replacingOccurrences(of: tag, with: "")
        }
        // Google may add the notranslate span form; strip any remaining tags.
        result = result.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&amp;": "&"]
        for (entity, char) in entities where entity != "&amp;" {
            result = result.replacingOccurrences(of: entity, with: char)
        }
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }
}

// MARK: - Editor

struct GlossaryView: View {
    @ObservedObject private var glossary = Glossary.shared
    @State private var editing: GlossaryEntry?
    @State private var isNew = false
    @State private var confirmClear = false

    var body: some View {
        List {
            Section(footer: Text("Từ/câu ở cột trên luôn được dịch thành cột dưới, ưu tiên hơn dịch vụ dịch. Câu khớp hoàn toàn sẽ dùng luôn, không cần gọi dịch; từ nằm trong câu dài sẽ được giữ nguyên như bạn viết.")) {
                Button {
                    isNew = true
                    editing = GlossaryEntry(source: "", translation: "")
                } label: {
                    Label("Thêm từ", systemImage: "plus.circle.fill")
                }
            }
            if glossary.entries.isEmpty {
                Section { Text("Chưa có từ nào.").foregroundColor(.secondary) }
            } else {
                Section {
                    ForEach(glossary.entries) { entry in
                        Button {
                            isNew = false
                            editing = entry
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.translation).foregroundColor(.primary)
                                Text(entry.source).font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    .onDelete { glossary.remove(at: $0) }
                }
                Section {
                    Button("Xoá tất cả", role: .destructive) { confirmClear = true }
                }
            }
            if !glossary.fixes.isEmpty {
                Section(
                    header: Text("Chữ đọc sai đã sửa"),
                    footer: Text("Khi app đọc ra chữ ở cột dưới, nó tự đổi thành chữ ở cột trên trước khi dịch.")
                ) {
                    ForEach(glossary.fixes) { fix in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fix.translation)
                            Text(fix.source).font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .onDelete { glossary.removeFixes(at: $0) }
                }
            }
        }
        .navigationTitle("Từ điển dịch")
        .toolbar { EditButton() }
        .sheet(item: $editing) { entry in
            GlossaryEditSheet(entry: entry, isNew: isNew)
        }
        .alert("Xoá toàn bộ từ điển?", isPresented: $confirmClear) {
            Button("Xoá", role: .destructive) { glossary.removeAll() }
            Button("Huỷ", role: .cancel) {}
        }
    }
}

struct GlossaryEditSheet: View {
    @State var entry: GlossaryEntry
    let isNew: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Chữ trong game")) {
                    TextField("Ví dụ: Potion", text: $entry.source)
                        .disableAutocorrection(true)
                }
                Section(header: Text("Dịch thành")) {
                    TextField("Ví dụ: Bình máu", text: $entry.translation)
                }
            }
            .navigationTitle(isNew ? "Thêm từ" : "Sửa từ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        if isNew {
                            Glossary.shared.upsert(source: entry.source, translation: entry.translation)
                        } else {
                            Glossary.shared.update(entry)
                        }
                        dismiss()
                    }
                    .disabled(entry.source.trimmingCharacters(in: .whitespaces).isEmpty
                              || entry.translation.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

/// Edits one line from the overlay: the game's own text (misread by the recognition) and/or the translation.
struct TranslationFixSheet: View {
    @ObservedObject var translator: ScreenTranslator
    let item: ScreenTranslator.Item
    @State private var original: String
    @State private var translated: String
    @State private var edited = false
    @State private var busy = false
    @State private var message: String?
    @Environment(\.dismiss) private var dismiss

    init(translator: ScreenTranslator, item: ScreenTranslator.Item) {
        self.translator = translator
        self.item = item
        _original = State(initialValue: item.original)
        _translated = State(initialValue: item.translated)
    }

    private var originalChanged: Bool {
        Glossary.normalize(original) != Glossary.normalize(item.original)
    }

    var body: some View {
        NavigationView {
            Form {
                Section(
                    header: Text("Chữ gốc trong game"),
                    footer: Text("Sửa chữ nếu app đọc sai, rồi bấm Dịch lại. Lần sau gặp đúng chỗ đọc sai này, app tự sửa.")
                ) {
                    TextEditor(text: $original)
                        .frame(minHeight: 70)
                        .disableAutocorrection(true)
                    Button {
                        retranslate()
                    } label: {
                        HStack(spacing: 10) {
                            Label("Dịch lại", systemImage: "arrow.triangle.2.circlepath")
                            if busy { ProgressView() }
                        }
                    }
                    .disabled(busy || original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let message {
                        Text(message).font(.footnote).foregroundColor(.red)
                    }
                }
                Section(
                    header: Text("Bản dịch"),
                    footer: Text("Nếu bạn tự sửa bản dịch, câu này được lưu vào từ điển và lần sau dùng đúng bản của bạn.")
                ) {
                    TextEditor(text: $translated)
                        .frame(minHeight: 70)
                        .onChange(of: translated) { _ in
                            if !busy { edited = true }
                        }
                }
            }
            .navigationTitle("Sửa dòng này")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        translator.correct(item, original: original, translated: translated, pinTranslation: edited)
                        dismiss()
                    }
                    .disabled(busy
                              || original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func retranslate() {
        busy = true
        message = nil
        let text = original
        Task {
            do {
                let result = try await translator.retranslate(text)
                translated = result
                edited = false
            } catch {
                message = error.localizedDescription
            }
            busy = false
        }
    }
}
