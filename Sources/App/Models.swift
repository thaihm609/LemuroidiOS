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
    /// Copies of games from cloud folders, when the provider only hands out temporary files.
    static let cloudCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("cloud", isDirectory: true)

    static func ensure() {
        for dir in [roms, saves, states, statePreviews, system] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

enum GameSystem: String, CaseIterable, Identifiable {
    case nes, snes, gb, gbc, gba, nds, genesis, masterSystem, gameGear, arcade, neoGeo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nes: return "Nintendo (NES)"
        case .snes: return "Super Nintendo (SNES)"
        case .gb: return "Game Boy"
        case .gbc: return "Game Boy Color"
        case .gba: return "Game Boy Advance"
        case .nds: return "Nintendo DS"
        case .genesis: return "Sega Genesis / Mega Drive"
        case .masterSystem: return "Sega Master System"
        case .gameGear: return "Sega Game Gear"
        case .arcade: return "Arcade (FBNeo)"
        case .neoGeo: return "Neo Geo (.neo)"
        }
    }

    /// Same cores Lemuroid uses on Android, so battery saves are interchangeable.
    /// Nintendo DS: melonDS like Android, or DeSmuME when the build could only bundle that one.
    var coreName: String {
        switch self {
        case .nds: return Self.bundledCore(["melonds_libretro", "desmume_libretro"])
        case .nes: return "fceumm_libretro"
        case .snes: return "snes9x_libretro"
        case .gb, .gbc: return "gambatte_libretro"
        case .gba: return "mgba_libretro"
        case .genesis, .masterSystem, .gameGear: return "genesis_plus_gx_libretro"
        // FinalBurn Neo like Lemuroid Android; MAME 2003-Plus when the build could only bundle that one.
        case .arcade: return Self.bundledCore(["fbneo_libretro", "mame2003_plus_libretro"])
        // Geolith plays TerraOnion .neo files (decrypted Neo Geo carts), which FBNeo cannot read.
        case .neoGeo: return "geolith_libretro"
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
        case .nds: return ["nds"]
        case .genesis: return ["md", "gen", "smd", "bin"]
        case .masterSystem: return ["sms"]
        case .gameGear: return ["gg"]
        case .arcade: return []  // zip sets, recognised by detectGame
        case .neoGeo: return ["neo"]
        }
    }

    /// Face buttons shown on screen, left to right / in a diamond for 4 buttons.
    var faceButtons: [(label: String, button: RetroButton)] {
        switch self {
        case .snes, .nds, .arcade: return [("Y", .y), ("X", .x), ("B", .b), ("A", .a)]
        case .genesis: return [("A", .y), ("B", .b), ("C", .a)]
        // Geolith: A = libretro B, B = A, C = Y, D = X. Diamond order: left, top, bottom, right.
        case .neoGeo: return [("A", .b), ("C", .y), ("B", .a), ("D", .x)]
        case .masterSystem, .gameGear: return [("1", .b), ("2", .a)]
        default: return [("B", .b), ("A", .a)]
        }
    }

    var hasShoulders: Bool { self == .snes || self == .gba || self == .nds || self == .arcade || self == .neoGeo }

    /// Label of the Select key (arcade games use it to insert a coin).
    var selectLabel: String { self == .arcade || self == .neoGeo ? "COIN" : "SELECT" }

    /// The lower screen takes touches (sent to the core as a libretro pointer).
    var hasTouchScreen: Bool { self == .nds }

    /// Lemuroid Android's SystemCoreConfig.statesVersion: its states carry it and it refuses others.
    var statesVersion: Int { stateFolder == "melonds" ? 2 : 0 }

    /// Applied when the user has not changed the option (same idea as Lemuroid Android's defaults).
    var defaultCoreOptions: [String: String] {
        switch coreName {
        case "melonds_libretro":
            return [
                "melonds_touch_mode": "Touch",
                "melonds_number_of_screen_layouts": "1",
                "melonds_threaded_renderer": "enabled",
                "melonds_jit_enable": "disabled",  // no JIT for apps on iOS
            ]
        case "geolith_libretro":
            // MVS mode reads neogeo.zip, the BIOS most people have (AES mode needs aes.zip).
            return ["geolith_system_type": "mvs"]
        case "desmume_libretro":
            return [
                "desmume_pointer_type": "touch",
                "desmume_cpu_mode": "interpreter",  // no JIT for apps on iOS
            ]
        default:
            return [:]
        }
    }

    var hasSelect: Bool {
        switch self {
        case .genesis, .masterSystem, .gameGear: return false
        default: return true
        }
    }

    var coreURL: URL? { Self.coreURL(coreName) }

    private static func coreURL(_ name: String) -> URL? {
        guard let frameworks = Bundle.main.privateFrameworksURL else { return nil }
        let url = frameworks.appendingPathComponent("\(name).framework/\(name)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// First of `names` bundled in this build (the first one when none is).
    private static func bundledCore(_ names: [String]) -> String {
        names.first { coreURL($0) != nil } ?? names[0]
    }

    static func detect(_ url: URL) -> GameSystem? {
        let ext = url.pathExtension.lowercased()
        return allCases.first { $0.extensions.contains(ext) }
    }

    /// Folder names that mark a zip as an arcade ROM set.
    private static let arcadeFolderHints = ["arcade", "fbneo", "fba", "mame", "neogeo", "cps1", "cps2", "cps3"]
    /// BIOS / device sets the arcade core reads itself: not games.
    private static let arcadeBiosSets: Set<String> = [
        "neogeo", "aes", "pgm", "skns", "decocass", "isgsm", "nmk004", "ym2608", "cchip", "bubsys",
        "namcoc69", "namcoc70", "namcoc75", "midssio", "qsound", "hiscore", "coleco", "msx", "spectrum",
    ]
    /// Files that never belong to a ROM set (a zip of saves or pictures is not a game).
    private static let notRomExtensions: Set<String> = [
        "srm", "sav", "state", "metadata", "json", "jpg", "jpeg", "png", "pdf", "ipa", "cht", "zip",
    ]

    /// A BIOS set such as neogeo.zip: copied to system/fbneo, where the arcade core looks for it
    /// whatever folder the game is in.
    static func isArcadeBios(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "zip"
            && arcadeBiosSets.contains(url.deletingPathExtension().lastPathComponent.lowercased())
    }

    static var arcadeBiosFolder: URL {
        Paths.system.appendingPathComponent("fbneo", isDirectory: true)
    }

    /// Copies a BIOS set to arcadeBiosFolder unless the same file (same size) is already there.
    @discardableResult
    static func installArcadeBios(_ url: URL) -> Bool {
        let fm = FileManager.default
        let destination = arcadeBiosFolder.appendingPathComponent(url.lastPathComponent.lowercased())
        func size(_ u: URL) -> Int64 {
            ((try? fm.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.int64Value ?? -1
        }
        guard let source = try? CloudFiles.download(url), size(source) > 0 else { return false }
        // Geolith (.neo games) reads neogeo.zip / aes.zip from system/ itself.
        let name = url.lastPathComponent.lowercased()
        var destinations = [destination]
        if name == "neogeo.zip" || name == "aes.zip" {
            destinations.append(Paths.system.appendingPathComponent(name))
        }
        var ok = true
        for target in destinations where size(source) != size(target) {
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            if (try? fm.copyItem(at: source, to: target)) == nil { ok = false }
        }
        return ok
    }

    /// Like detect, but also looks inside .zip files. A zip with one console ROM plays that ROM;
    /// otherwise a zip of ROM chips (or one in an "arcade"/"mame"/"neogeo"… folder) is an arcade game,
    /// given to the arcade core as it is.
    /// `namedByEntry`: Lemuroid Android names this game's saves after the file inside the zip. It does
    /// so when that file takes more than 90 % of the zip (DocumentFileParser.SINGLE_ARCHIVE_THRESHOLD);
    /// otherwise it uses the zip's own name.
    static func detectGame(_ url: URL) -> (system: GameSystem, entry: String?, namedByEntry: Bool)? {
        guard url.pathExtension.lowercased() == "zip" else {
            return detect(url).map { ($0, nil, false) }
        }
        let setName = url.deletingPathExtension().lastPathComponent.lowercased()
        if arcadeBiosSets.contains(setName) { return nil }
        let folders = url.deletingLastPathComponent().pathComponents.map { $0.lowercased() }
        if folders.contains(where: { folder in arcadeFolderHints.contains { folder.contains($0) } }) {
            // A zipped .neo file is a Neo Geo game for Geolith, not an arcade set.
            if let archive = try? ZipArchive(url: url),
               let neo = archive.entries.first(where: { $0.name.lowercased().hasSuffix(".neo") }) {
                let dominant = archive.fileSize > 0 && Double(neo.compressedSize) / Double(archive.fileSize) > 0.9
                return (.neoGeo, neo.name, dominant)
            }
            return (.arcade, nil, false)
        }

        // Zips in a cloud folder (OneDrive in the Files app) may not be downloaded yet.
        guard let archive = (try? ZipArchive(url: url))
            ?? (try? CloudFiles.download(url)).flatMap({ try? ZipArchive(url: $0) })
        else { return nil }
        let files = archive.entries.map(\.name).filter { !$0.hasSuffix("/") }
        func found(_ system: GameSystem, _ name: String) -> (system: GameSystem, entry: String?, namedByEntry: Bool) {
            let compressed = archive.entries.first { $0.name == name }?.compressedSize ?? 0
            let dominant = archive.fileSize > 0 && Double(compressed) / Double(archive.fileSize) > 0.9
            return (system, name, dominant)
        }
        guard !files.isEmpty else { return nil }
        var binary: (GameSystem, String)?
        for name in files {
            guard let system = detect(URL(fileURLWithPath: name)) else { continue }
            // ".bin" is also the usual name of arcade ROM chips: only trust it in a small zip.
            if URL(fileURLWithPath: name).pathExtension.lowercased() == "bin" {
                if binary == nil { binary = (system, name) }
                continue
            }
            return found(system, name)
        }
        if let binary, files.count <= 2 { return found(binary.0, binary.1) }
        let extensions = files.map { URL(fileURLWithPath: $0).pathExtension.lowercased() }
        // A download that wraps arcade sets ("Game (NGM-2680).zip" holding "mslug5.zip").
        if extensions.allSatisfy({ $0 == "zip" }) { return (.arcade, nil, false) }
        if extensions.contains(where: { notRomExtensions.contains($0) }) { return nil }
        return (.arcade, nil, false)
    }
}

struct Game: Identifiable, Hashable {
    let url: URL
    let system: GameSystem
    /// File inside the zip to play, when url is a .zip.
    var archiveEntry: String? = nil
    /// Lives in a linked folder outside the app (opened in place, never deleted by the app).
    var isExternal = false
    /// Saves are named after archiveEntry, like Lemuroid Android does for this zip (see detectGame).
    var namedByEntry = false
    /// Where the data actually is when it differs from url (a downloaded copy of a cloud file).
    /// Names (saves, states) always come from url.
    var playURL: URL? = nil

    var id: String { url.path }
    var title: String { url.deletingPathExtension().lastPathComponent }

    /// The ROM's name as Lemuroid Android stores it (Game.fileName there): for a zip holding one console
    /// ROM, the name of the file inside the zip; otherwise (plain ROMs, arcade sets) the file's own name.
    /// Saves and states are named after it, so both apps use the same files.
    var fileName: String { namedByEntry ? (archiveEntry ?? url.lastPathComponent) : url.lastPathComponent }

    /// "saves/<fileName without extension>.srm", relative to saves/.
    var saveRelativePath: String { (fileName as NSString).deletingPathExtension + ".srm" }
    var saveURL: URL { Paths.saves.appendingPathComponent(saveRelativePath) }

    /// Names used by versions before 1.x for zipped games (the zip's name). Empty when they are the same.
    var legacyZipFileName: String? { namedByEntry && archiveEntry != nil ? url.lastPathComponent : nil }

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
