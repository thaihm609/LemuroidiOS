import SwiftUI
import UniformTypeIdentifiers

/// One cheat code entered by the user (Game Genie, Action Replay, GameShark, Pro Action Replay…:
/// whatever the game's core understands).
struct Cheat: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var code: String
    var enabled = true

    /// The code as libretro cores expect it: several lines joined with "+".
    var coreCode: String {
        code
            .components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: "+;,")))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "+")
    }
}

/// Cheats are kept per game in Documents/cheats/<game file name>.json (visible in the Files app).
enum CheatStore {
    static let folder = Paths.documents.appendingPathComponent("cheats", isDirectory: true)

    private static func url(for game: Game) -> URL {
        folder.appendingPathComponent(game.url.lastPathComponent + ".json")
    }

    static func load(_ game: Game) -> [Cheat] {
        guard let data = try? Data(contentsOf: url(for: game)),
              let cheats = try? JSONDecoder().decode([Cheat].self, from: data)
        else { return [] }
        return cheats
    }

    static func save(_ cheats: [Cheat], for game: Game) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(cheats) {
            try? data.write(to: url(for: game), options: .atomic)
        }
    }

    /// Reads a RetroArch cheat file (.cht):
    ///   cheat0_desc = "Infinite lives"
    ///   cheat0_code = "AAAA-BBBB+CCCC-DDDD"
    ///   cheat0_enable = false
    /// A file without that format is read as plain text: one code per line, "name: code" allowed.
    static func parse(_ text: String) -> [Cheat] {
        var values: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            guard let equal = line.firstIndex(of: "=") else { continue }
            let key = line[..<equal].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        if values.keys.contains(where: { $0.hasPrefix("cheat") && $0.hasSuffix("_code") }) {
            let count = Int(values["cheats"] ?? "") ?? 1000
            var cheats: [Cheat] = []
            for index in 0..<count {
                guard let code = values["cheat\(index)_code"] else {
                    if values["cheats"] == nil { break } else { continue }
                }
                guard !code.isEmpty else { continue }
                let name = values["cheat\(index)_desc"].flatMap { $0.isEmpty ? nil : $0 } ?? "Cheat \(index + 1)"
                // Imported cheats start off: some lists contain codes that crash a game when combined.
                cheats.append(Cheat(name: name, code: code, enabled: false))
            }
            return cheats
        }
        var cheats: [Cheat] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            if let colon = trimmed.firstIndex(of: ":") {
                let name = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
                let code = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !code.isEmpty {
                    cheats.append(Cheat(name: name, code: code, enabled: false))
                    continue
                }
            }
            cheats.append(Cheat(name: "Cheat \(cheats.count + 1)", code: trimmed, enabled: false))
        }
        return cheats
    }
}

/// Cheat list of the running game: switch codes on and off, add, delete, import a .cht file.
struct CheatsView: View {
    let game: Game
    @ObservedObject var session: EmulatorSession
    @Environment(\.dismiss) private var dismiss
    @State private var cheats: [Cheat] = []
    @State private var newName = ""
    @State private var newCode = ""
    @State private var editing: Cheat?
    @State private var importing = false
    @State private var message: String?

    var body: some View {
        NavigationView {
            List {
                if !session.cheatsSupported {
                    Section {
                        Text("Core của hệ máy này không hỗ trợ cheat.")
                            .foregroundColor(.secondary)
                    }
                }

                Section(
                    header: Text("Cheat của game"),
                    footer: Text("Bật/tắt có tác dụng ngay. Nếu game bị lỗi, hãy tắt bớt cheat rồi chọn Khởi động lại.")
                ) {
                    if cheats.isEmpty {
                        Text("Chưa có cheat nào.")
                            .foregroundColor(.secondary)
                    }
                    ForEach($cheats) { $cheat in
                        Toggle(isOn: $cheat.enabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cheat.name)
                                Text(cheat.code)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .tint(Theme.accent)
                        .contextMenu {
                            Button {
                                editing = cheat
                            } label: {
                                Label("Sửa", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                cheats.removeAll { $0.id == cheat.id }
                            } label: {
                                Label("Xoá", systemImage: "trash")
                            }
                        }
                    }
                    .onDelete { cheats.remove(atOffsets: $0) }
                }

                Section(
                    header: Text("Thêm cheat"),
                    footer: Text("Nhập mã Game Genie, Action Replay, GameShark… Nhiều dòng sẽ được gộp thành một cheat.")
                ) {
                    TextField("Tên (ví dụ: Vô hạn máu)", text: $newName)
                    TextEditor(text: $newCode)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 80)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                    Button("Thêm") {
                        let code = newCode.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !code.isEmpty else { return }
                        let name = newName.trimmingCharacters(in: .whitespaces)
                        cheats.append(Cheat(name: name.isEmpty ? "Cheat \(cheats.count + 1)" : name, code: code))
                        newName = ""
                        newCode = ""
                    }
                    .disabled(newCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section(footer: Text("File .cht của RetroArch (thư mục cheats) hoặc file .txt, mỗi dòng một mã.")) {
                    Button {
                        importing = true
                    } label: {
                        Label("Nhập file cheat (.cht, .txt)…", systemImage: "square.and.arrow.down")
                    }
                    if !cheats.isEmpty {
                        Button(role: .destructive) {
                            cheats.removeAll()
                        } label: {
                            Label("Xoá tất cả", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle("Cheat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
            .sheet(isPresented: $importing) {
                DocumentPicker(types: [.data, .plainText, .text], asCopy: true) { urls in
                    importing = false
                    if let url = urls.first { importFile(url) }
                }
            }
            .sheet(item: $editing) { cheat in
                CheatEditView(cheat: cheat) { edited in
                    if let index = cheats.firstIndex(where: { $0.id == edited.id }) {
                        cheats[index] = edited
                    }
                }
            }
            .alert("Cheat", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") {}
            } message: {
                Text(message ?? "")
            }
        }
        .onAppear { cheats = CheatStore.load(game) }
        .onChange(of: cheats) { list in
            CheatStore.save(list, for: game)
            session.applyCheats(list)
        }
    }

    private func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            message = "Không đọc được file."
            return
        }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let found = CheatStore.parse(text)
        guard !found.isEmpty else {
            message = "Không tìm thấy mã cheat nào trong file."
            return
        }
        cheats.append(contentsOf: found)
        message = "Đã nhập \(found.count) cheat (đang tắt, bật cái bạn cần)."
    }
}

private struct CheatEditView: View {
    @State var cheat: Cheat
    let onSave: (Cheat) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                TextField("Tên", text: $cheat.name)
                TextEditor(text: $cheat.code)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 120)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
            }
            .navigationTitle("Sửa cheat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        onSave(cheat)
                        dismiss()
                    }
                }
            }
        }
    }
}
