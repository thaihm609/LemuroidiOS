import Foundation

/// Import / export of saves: one game's .srm, or every save and state as a single backup zip
/// (same folders as Lemuroid Android: saves/, states/, state-previews/).
enum SaveTransfer {
    /// Replaced saves are copied here first. Not synced, visible in the Files app.
    static let backups = Paths.documents.appendingPathComponent("backups", isDirectory: true)
    private static let exportFolder = FileManager.default.temporaryDirectory
        .appendingPathComponent("export", isDirectory: true)

    private static let backupFolders: [(name: String, url: URL)] = [
        ("saves", Paths.saves),
        ("states", Paths.states),
        ("state-previews", Paths.statePreviews),
    ]

    // MARK: One game

    /// Files to share for one game: its battery save and its save states (with screenshots).
    static func exportFiles(for game: Game) -> [URL] {
        var files: [URL] = []
        if SaveStates.exists(game.saveURL) { files.append(game.saveURL) }
        for slot in [Game.autoSlot] + Array(Game.stateSlots) {
            let state = game.stateURL(slot: slot)
            if SaveStates.exists(state) { files.append(state) }
        }
        return files
    }

    /// Copies `source` (.srm / .sav from another device or emulator) over the game's save.
    /// The current save, if any, is kept in backups/ first.
    static func importSave(_ source: URL, for game: Game) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source)
        guard !data.isEmpty else { throw TransferError.empty }
        Paths.ensure()
        let fm = FileManager.default
        if fm.fileExists(atPath: game.saveURL.path) {
            try fm.createDirectory(at: backups, withIntermediateDirectories: true)
            let copy = backups.appendingPathComponent("\(game.title) \(timestamp()).srm")
            try? fm.copyItem(at: game.saveURL, to: copy)
        }
        // Now = newest, so the next sync uploads it instead of bringing the old cloud copy back.
        try LocalFiles.write(data, to: game.saveURL, modified: Date())
        setAsideAutoState(for: game)
    }

    /// The game resumes from its auto state ("Tự lưu khi thoát game") when it starts, which would hide
    /// an imported save. Moves that state to backups/ and removes it from the cloud at the next sync,
    /// so the game starts from the imported save. Saved state slots are not touched.
    static func setAsideAutoState(for game: Game) {
        let fm = FileManager.default
        let state = game.stateURL(slot: Game.autoSlot)
        let folder = backups.appendingPathComponent("tự lưu trước khi nhập save \(timestamp())", isDirectory: true)
        for url in [state, URL(fileURLWithPath: state.path + ".metadata")] {
            SaveNameMigration.queueCloudDelete(folder: "states", path: "\(game.system.stateFolder)/\(url.lastPathComponent)")
            guard fm.fileExists(atPath: url.path) else { continue }
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if (try? fm.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))) == nil {
                try? fm.removeItem(at: url)
            }
        }
    }

    // MARK: Everything

    /// Writes "Lemuroid saves <date>.zip" with saves/, states/ and state-previews/. Returns its URL.
    static func makeBackupZip() throws -> URL {
        var writer = ZipWriter()
        for folder in backupFolders {
            for (relative, file) in LocalFiles.list(folder.url).sorted(by: { $0.key < $1.key }) {
                writer.add("\(folder.name)/\(relative)", data: try Data(contentsOf: file.url), modified: file.modified)
            }
        }
        guard writer.count > 0 else { throw TransferError.nothingToExport }
        let fm = FileManager.default
        try? fm.removeItem(at: exportFolder)
        try fm.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        let url = exportFolder.appendingPathComponent("Lemuroid saves \(timestamp()).zip")
        try writer.finish().write(to: url, options: .atomic)
        return url
    }

    /// Restores a backup zip (from this app or with the same folders). Files in it replace local ones;
    /// replaced files are kept in backups/. Returns the number of files restored.
    static func restoreBackup(_ source: URL) throws -> Int {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let archive = try ZipArchive(url: source)
        Paths.ensure()
        let fm = FileManager.default
        let keep = backups.appendingPathComponent("before restore \(timestamp())", isDirectory: true)
        var restored = 0
        for entry in archive.entries where !entry.name.hasSuffix("/") {
            // Only the known folders, and never a path that climbs out of them.
            let parts = entry.name.split(separator: "/").map(String.init)
            guard parts.count >= 2, !parts.contains(".."), !parts.contains("."),
                  let folder = backupFolders.first(where: { $0.name == parts[0] })
            else { continue }
            let relative = parts.dropFirst().joined(separator: "/")
            let destination = folder.url.appendingPathComponent(relative)
            if fm.fileExists(atPath: destination.path) {
                let copy = keep.appendingPathComponent(entry.name)
                try? fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.copyItem(at: destination, to: copy)
            }
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try archive.extract(entry.name, to: destination)
            LocalFiles.setModified(destination, Date())
            restored += 1
        }
        guard restored > 0 else { throw TransferError.notABackup }
        return restored
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: Date())
    }
}

enum TransferError: LocalizedError {
    case empty, nothingToExport, notABackup

    var errorDescription: String? {
        switch self {
        case .empty: return "File save trống."
        case .nothingToExport: return "Chưa có file save nào để xuất."
        case .notABackup: return "File zip không có thư mục saves, states hay state-previews."
        }
    }
}

/// Minimal zip writer: stored (uncompressed) entries with UTF-8 names. Saves are small; a stored zip
/// opens anywhere, including this app's own reader and the Files app.
struct ZipWriter {
    private var body = Data()
    private var directory = Data()
    private(set) var count = 0

    mutating func add(_ name: String, data: Data, modified: Date) {
        let nameData = Data(name.utf8)
        let crc = CRC32.of(data)
        let (time, date) = Self.dosTime(modified)
        let offset = UInt32(body.count)

        body.le32(0x0403_4B50)
        body.le16(20)          // version needed
        body.le16(0x0800)      // UTF-8 names
        body.le16(0)           // stored
        body.le16(time)
        body.le16(date)
        body.le32(crc)
        body.le32(UInt32(data.count))
        body.le32(UInt32(data.count))
        body.le16(UInt16(nameData.count))
        body.le16(0)
        body.append(nameData)
        body.append(data)

        directory.le32(0x0201_4B50)
        directory.le16(20)     // version made by
        directory.le16(20)
        directory.le16(0x0800)
        directory.le16(0)
        directory.le16(time)
        directory.le16(date)
        directory.le32(crc)
        directory.le32(UInt32(data.count))
        directory.le32(UInt32(data.count))
        directory.le16(UInt16(nameData.count))
        directory.le16(0)      // extra
        directory.le16(0)      // comment
        directory.le16(0)      // disk
        directory.le16(0)      // internal attributes
        directory.le32(0)      // external attributes
        directory.le32(offset)
        directory.append(nameData)
        count += 1
    }

    func finish() -> Data {
        var out = body
        let directoryOffset = UInt32(out.count)
        out.append(directory)
        out.le32(0x0605_4B50)
        out.le16(0)
        out.le16(0)
        out.le16(UInt16(count))
        out.le16(UInt16(count))
        out.le32(UInt32(directory.count))
        out.le32(directoryOffset)
        out.le16(0)
        return out
    }

    private static func dosTime(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let hour: Int = c.hour ?? 0
        let minute: Int = c.minute ?? 0
        let second: Int = c.second ?? 0
        let year: Int = min(max((c.year ?? 1980) - 1980, 0), 127)
        let month: Int = c.month ?? 1
        let day: Int = c.day ?? 1
        let time: Int = (hour << 11) | (minute << 5) | (second / 2)
        let date: Int = (year << 9) | (month << 5) | day
        return (UInt16(time), UInt16(date))
    }
}

private enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func of(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for byte in bytes {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func le16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }

    mutating func le32(_ value: UInt32) {
        le16(UInt16(value & 0xFFFF))
        le16(UInt16(value >> 16))
    }
}
