import Foundation

/// Folders inside the app's Documents (visible in the Files app: "On My iPhone > Lemuroid").
enum Paths {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let roms = documents.appendingPathComponent("roms", isDirectory: true)
    /// Battery saves, named like Lemuroid/RetroArch: "<rom name without extension>.srm".
    static let saves = documents.appendingPathComponent("saves", isDirectory: true)
    /// Save states, laid out like Lemuroid Android so they sync with it:
    /// "states/<core>/<rom file name>.slotN" and "<rom file name>.state" (auto save on exit).
    static let states = documents.appendingPathComponent("states", isDirectory: true)
    /// Slot screenshots: "state-previews/<core>/<rom file name>.slotN.jpg".
    static let statePreviews = documents.appendingPathComponent("state-previews", isDirectory: true)
    static let system = documents.appendingPathComponent("system", isDirectory: true)
    /// Game extracted from a .zip, rewritten each time a zipped game starts.
    static let unzipped = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("unzipped", isDirectory: true)

    static func ensure() {
        for dir in [roms, saves, states, statePreviews, system] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

enum GameSystem: String, CaseIterable, Identifiable {
    case nes, snes, gb, gbc, gba, genesis, masterSystem, gameGear

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nes: return "Nintendo (NES)"
        case .snes: return "Super Nintendo (SNES)"
        case .gb: return "Game Boy"
        case .gbc: return "Game Boy Color"
        case .gba: return "Game Boy Advance"
        case .genesis: return "Sega Genesis / Mega Drive"
        case .masterSystem: return "Sega Master System"
        case .gameGear: return "Sega Game Gear"
        }
    }

    /// Same cores Lemuroid uses on Android, so battery saves are interchangeable.
    var coreName: String {
        switch self {
        case .nes: return "fceumm_libretro"
        case .snes: return "snes9x_libretro"
        case .gb, .gbc: return "gambatte_libretro"
        case .gba: return "mgba_libretro"
        case .genesis, .masterSystem, .gameGear: return "genesis_plus_gx_libretro"
        }
    }

    /// Folder Lemuroid Android uses for this core under states/ and state-previews/.
    var stateFolder: String { coreName.replacingOccurrences(of: "_libretro", with: "") }

    static let stateFolders = Set(allCases.map(\.stateFolder))

    var extensions: [String] {
        switch self {
        case .nes: return ["nes"]
        case .snes: return ["sfc", "smc"]
        case .gb: return ["gb"]
        case .gbc: return ["gbc"]
        case .gba: return ["gba"]
        case .genesis: return ["md", "gen", "smd", "bin"]
        case .masterSystem: return ["sms"]
        case .gameGear: return ["gg"]
        }
    }

    /// Face buttons shown on screen, left to right / in a diamond for 4 buttons.
    var faceButtons: [(label: String, button: RetroButton)] {
        switch self {
        case .snes: return [("Y", .y), ("X", .x), ("B", .b), ("A", .a)]
        case .genesis: return [("A", .y), ("B", .b), ("C", .a)]
        case .masterSystem, .gameGear: return [("1", .b), ("2", .a)]
        default: return [("B", .b), ("A", .a)]
        }
    }

    var hasShoulders: Bool { self == .snes || self == .gba }

    var hasSelect: Bool {
        switch self {
        case .genesis, .masterSystem, .gameGear: return false
        default: return true
        }
    }

    var coreURL: URL? {
        guard let frameworks = Bundle.main.privateFrameworksURL else { return nil }
        let url = frameworks.appendingPathComponent("\(coreName).framework/\(coreName)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func detect(_ url: URL) -> GameSystem? {
        let ext = url.pathExtension.lowercased()
        return allCases.first { $0.extensions.contains(ext) }
    }

    /// Like detect, but also looks inside .zip files (first supported file wins).
    static func detectGame(_ url: URL) -> (system: GameSystem, entry: String?)? {
        guard url.pathExtension.lowercased() == "zip" else {
            return detect(url).map { ($0, nil) }
        }
        guard let archive = try? ZipArchive(url: url) else { return nil }
        for entry in archive.entries where !entry.name.hasSuffix("/") {
            if let system = detect(URL(fileURLWithPath: entry.name)) {
                return (system, entry.name)
            }
        }
        return nil
    }
}

struct Game: Identifiable, Hashable {
    let url: URL
    let system: GameSystem
    /// File inside the zip to play, when url is a .zip.
    var archiveEntry: String? = nil
    /// Lives in a linked folder outside the app (opened in place, never deleted by the app).
    var isExternal = false

    var id: String { url.path }
    var title: String { url.deletingPathExtension().lastPathComponent }
    var saveURL: URL { Paths.saves.appendingPathComponent(title + ".srm") }

    /// ROM file name with its extension (the zip's name for zipped games), as Lemuroid Android names states.
    var fileName: String { url.lastPathComponent }

    static let stateSlots = 1...4
    /// The state written when leaving a game and restored when it starts again.
    static let autoSlot = 0

    func stateURL(slot: Int) -> URL {
        let name = slot == Self.autoSlot ? "\(fileName).state" : "\(fileName).slot\(slot)"
        return Paths.states
            .appendingPathComponent(system.stateFolder, isDirectory: true)
            .appendingPathComponent(name)
    }

    func statePreviewURL(slot: Int) -> URL {
        Paths.statePreviews
            .appendingPathComponent(system.stateFolder, isDirectory: true)
            .appendingPathComponent("\(fileName).slot\(slot).jpg")
    }

    /// Where versions before the Lemuroid layout kept slot states and screenshots.
    func legacyStateURL(slot: Int) -> URL {
        Paths.states.appendingPathComponent("\(title).slot\(slot).state")
    }

    func legacyStatePreviewURL(slot: Int) -> URL {
        Paths.states.appendingPathComponent("\(title).slot\(slot).png")
    }
}

/// RetroPad button ids (RETRO_DEVICE_ID_JOYPAD_*).
enum RetroButton: Int {
    case b = 0, y, select, start, up, down, left, right, a, x, l, r

    var mask: UInt16 { UInt16(1) << UInt16(rawValue) }

    static let directions: UInt16 = RetroButton.up.mask | RetroButton.down.mask |
        RetroButton.left.mask | RetroButton.right.mask
}
