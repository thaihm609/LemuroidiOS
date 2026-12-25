import AVFoundation
import Foundation
import UIKit

enum EmulatorError: LocalizedError {
    case coreMissing(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case let .coreMissing(name): return L("Bản build này không có core %@.", name)
        case let .failed(message): return message
        }
    }
}

/// Fast-forward speed, in percent of normal speed (Settings).
enum FastForward {
    static let speedKey = "fastForwardSpeed"
    static let defaultSpeed = 200
    static let speeds = [150, 200, 300, 400]

    static var speed: Int {
        let value = UserDefaults.standard.integer(forKey: speedKey)
        return speeds.contains(value) ? value : defaultSpeed
    }

    static func name(_ speed: Int) -> String {
        speed % 100 == 0 ? "\(speed / 100)×" : String(format: "%.1f×", Double(speed) / 100).replacingOccurrences(of: ".", with: ",")
    }
}

/// Owns the (single, global) C core. Only one game can run at a time.
@MainActor
final class EmulatorSession: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var isMuted = UserDefaults.standard.bool(forKey: "audioMuted")
    @Published private(set) var aspect: CGFloat = 4.0 / 3.0
    @Published private(set) var hasHardwareController = false
    @Published var toast: String?
    @Published private(set) var isFastForward = false
    /// Incremented when a controller/keyboard shortcut asks for the in-game menu.
    @Published private(set) var menuRequest = 0
    @Published private(set) var cheatsSupported = false
    /// Incremented when a controller/keyboard shortcut asks to translate the screen.
    @Published private(set) var translateRequest = 0

    private(set) var game: Game?
    private var keepAutoSave = false

    private enum Resume { case none, resumed, failed }
    private var touchMask: UInt16 = 0
    private var hardwareMask: UInt16 = 0
    private var saveTimer: Timer?
    private var toastTask: DispatchWorkItem?
    private let hardware = HardwareInput()

    /// Closing the core (unload, deinit) can take long or even hang in some cores; it runs here so the
    /// app stays responsive. A new game waits for it to end.
    private static let teardownQueue = DispatchQueue(label: "lemuroid.teardown")
    private static let teardownGroup = DispatchGroup()

    func start(_ game: Game) throws {
        guard !isRunning else { return }
        if Self.teardownGroup.wait(timeout: .now() + 5) == .timedOut {
            throw EmulatorError.failed(L("Game trước vẫn đang đóng, thử lại sau giây lát."))
        }
        guard let coreURL = game.system.coreURL else {
            throw EmulatorError.coreMissing(game.system.coreName)
        }
        Paths.ensure()
        if game.system == .neoGeo { try Self.checkNeoGeoBios() }
        let romURL = try Self.prepareROM(game)

        guard lr_core_load(coreURL.path) else {
            throw EmulatorError.failed(Self.lastError)
        }
        lr_clear_option_overrides()
        let saved = CoreOptionsStore.values(core: game.system.coreName)
        for (key, value) in game.system.defaultCoreOptions where saved[key] == nil {
            lr_add_option_override(key, value)
        }
        for (key, value) in saved {
            lr_add_option_override(key, value)
        }
        guard lr_game_load(romURL.path, Paths.system.path, Paths.saves.path) else {
            let message = Self.lastError
            lr_stop()
            PlayingGameFiles.shared.set(nil)
            throw EmulatorError.failed(message)
        }
        // From here on a running sync leaves this game's files alone.
        PlayingGameFiles.shared.set(game)
        // Like Lemuroid Android's MelonDsSavesMigrator: the old melonDS core kept DS saves as
        // "<game>.sav"; melonDS DS uses the .srm. Start from the .sav when there is no .srm yet.
        let legacySav = game.saveURL.deletingPathExtension().appendingPathExtension("sav")
        let sramSource = game.system == .nds && !SaveStates.exists(game.saveURL) && SaveStates.exists(legacySav)
            ? legacySav : game.saveURL
        _ = lr_load_sram(sramSource.path)
        SaveStates.migrateLegacy(game)
        let resume = restoreAutoSave(game)
        // An auto save that could not be loaded is kept as it is, not replaced when leaving the game.
        keepAutoSave = resume == .failed
        cheatsSupported = lr_cheats_supported()
        applyCheats(CheatStore.load(game))

        var info = LRAVInfo()
        lr_get_av_info(&info)
        aspect = info.aspect > 0 ? CGFloat(info.aspect) : 4.0 / 3.0

        guard lr_start() else {
            let message = Self.lastError
            lr_stop()
            PlayingGameFiles.shared.set(nil)
            throw EmulatorError.failed(message)
        }

        self.game = game
        isRunning = true
        lr_set_muted(isMuted)
        observeAudioSession()
        UIApplication.shared.isIdleTimerDisabled = true
        switch resume {
        case .resumed: show("Tiếp tục từ lần chơi trước")
        case .failed: show("Không tải được bản tự lưu (không tương thích với core này)")
        case .none: break
        }

        hardware.onChange = { [weak self] mask, connected in
            guard let self else { return }
            self.hardwareMask = mask
            self.hasHardwareController = connected
            self.pushButtons()
        }
        hardware.onShortcut = { [weak self] action in
            guard let self else { return }
            switch action {
            case .menu: self.menuRequest += 1
            case .fastForward: self.setFastForward(!self.isFastForward)
            case .quickSave: self.saveState(slot: 1)
            case .quickLoad: self.loadState(slot: 1)
            case .translate: self.translateRequest += 1
            default: break
            }
        }
        hardware.start()

        saveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.flushSave() }
        }
    }

    /// Plain ROMs load as they are; zipped ones are extracted to Caches first.
    /// Saves use the name of the file inside the zip (game.fileName), like Lemuroid on Android.
    private static func prepareROM(_ game: Game) throws -> URL {
        let source = game.playURL ?? game.url
        if game.system == .arcade { return try arcadeSetURL(source) }
        guard let entry = game.archiveEntry else { return source }
        let fm = FileManager.default
        try? fm.removeItem(at: Paths.unzipped)
        try fm.createDirectory(at: Paths.unzipped, withIntermediateDirectories: true)
        let destination = Paths.unzipped.appendingPathComponent((entry as NSString).lastPathComponent)
        try ZipArchive(url: source).extract(entry, to: destination)
        return destination
    }

    /// FBNeo finds the game by the zip's name, exactly ("mslug5", never "Mslug5" or "mslug5 "): the
    /// Files app's keyboard often capitalises a renamed file. When the name is not already lower case,
    /// the core gets a lower-case link to the zip, next to links to the other zips of its folder
    /// (parent sets of clones). BIOS sets are in system/fbneo.
    private static func arcadeSetURL(_ source: URL) throws -> URL {
        let name = source.deletingPathExtension().lastPathComponent
        let setName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard setName != name else { return source }
        let fm = FileManager.default
        let folder = Paths.unzipped.appendingPathComponent("arcade", isDirectory: true)
        try? fm.removeItem(at: Paths.unzipped)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let siblings = (try? fm.contentsOfDirectory(at: source.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        for sibling in siblings where sibling.pathExtension.lowercased() == "zip" && sibling != source {
            let link = folder.appendingPathComponent(
                sibling.deletingPathExtension().lastPathComponent
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() + ".zip")
            try? fm.createSymbolicLink(at: link, withDestinationURL: sibling)
        }
        let link = folder.appendingPathComponent(setName + ".zip")
        try? fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: source)
        return link
    }

    /// Geolith only says "could not load" without its BIOS: name the missing file instead.
    /// MVS and Universe BIOS modes read neogeo.zip, AES mode aes.zip, from system/.
    private static func checkNeoGeoBios() throws {
        let mode = CoreOptionsStore.values(core: GameSystem.neoGeo.coreName)["geolith_system_type"]
            ?? GameSystem.neoGeo.defaultCoreOptions["geolith_system_type"] ?? "mvs"
        let name = mode == "aes" ? "aes.zip" : "neogeo.zip"
        let fm = FileManager.default
        let target = Paths.system.appendingPathComponent(name)
        if fm.fileExists(atPath: target.path) { return }
        // Installed for FBNeo by an earlier version: copy it to where Geolith looks.
        let fbneo = GameSystem.arcadeBiosFolder.appendingPathComponent(name)
        if fm.fileExists(atPath: fbneo.path), (try? fm.copyItem(at: fbneo, to: target)) != nil { return }
        throw EmulatorError.failed(
            "Thiếu BIOS \(name). Chép file \(name) vào thư mục game rồi mở lại thư viện, "
                + "hoặc thêm nó bằng nút nhập file. Nên dùng \(name) của bộ MAME bản mới."
        )
    }

    /// Sends the enabled cheats to the core (all of them again: libretro has no "remove one").
    func applyCheats(_ cheats: [Cheat]) {
        guard lr_cheats_supported() else { return }
        lr_cheat_reset()
        var index: UInt32 = 0
        for cheat in cheats where cheat.enabled {
            let code = cheat.coreCode
            guard !code.isEmpty else { continue }
            lr_cheat_set(index, true, code)
            index += 1
        }
    }

    func stop() {
        guard isRunning else { return }
        saveTimer?.invalidate()
        saveTimer = nil
        hardware.stop()
        flushSave()
        if Self.autoSaveEnabled, !keepAutoSave, let game {
            _ = writeState(game, slot: Game.autoSlot)
        }
        PlayingGameFiles.shared.set(nil)
        Self.teardownGroup.enter()
        Self.teardownQueue.async {
            lr_stop()
            // Temporary copies of the game (unzipped ROM, cloud copy) only take space once it is closed.
            try? FileManager.default.removeItem(at: Paths.unzipped)
            try? FileManager.default.removeItem(at: Paths.cloudCache)
            Self.teardownGroup.leave()
        }
        isRunning = false
        isFastForward = false
        game = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func setPaused(_ paused: Bool) {
        guard isRunning else { return }
        lr_set_paused(paused)
        if paused { flushSave() }
    }

    func setFastForward(_ enabled: Bool) {
        guard isRunning else { return }
        lr_set_fast_forward_speed(Int32(FastForward.speed))
        lr_set_fast_forward(enabled)
        isFastForward = enabled
    }

    func setTouchButtons(_ mask: UInt16) {
        touchMask = mask
        pushButtons()
    }

    func flushSave() {
        guard isRunning, let game else { return }
        _ = lr_save_sram(game.saveURL.path)
    }

    func saveState(slot: Int) {
        guard let game else { return }
        if writeState(game, slot: slot) {
            if let png = Self.currentFramePNG() {
                SaveStates.writePreview(png, to: game.statePreviewURL(slot: slot))
            }
            show(L("Đã lưu vào ô %lld", slot))
        } else {
            show(Self.lastError)
        }
    }

    func loadState(slot: Int) {
        guard let game else { return }
        let name = slot == Game.autoSlot ? "bản tự lưu" : "ô \(slot)"
        guard let data = SaveStates.read(game.stateURL(slot: slot)) else {
            show("Chưa có \(name)")
            return
        }
        show(Self.loadState(data) ? "Đã tải \(name)" : "Không tải được \(name): bản lưu không tương thích với core này")
    }

    /// Like Lemuroid Android: the game is saved to a state when leaving it and resumed from it next time.
    static var autoSaveEnabled: Bool {
        UserDefaults.standard.object(forKey: "autoSaveState") as? Bool ?? true
    }

    private func writeState(_ game: Game, slot: Int) -> Bool {
        let url = game.stateURL(slot: slot)
        SaveStates.prepareFolder(for: url)
        guard lr_save_state(url.path) else { return false }
        SaveStates.compress(url)
        SaveStates.writeMetadata(for: url, version: game.system.statesVersion)
        return true
    }

    private static func loadState(_ data: Data) -> Bool {
        data.withUnsafeBytes { lr_load_state_data($0.baseAddress, $0.count) }
    }

    /// Loads the auto save before the game starts running. If loading it crashed the app (a state from
    /// an incompatible core version), that file is skipped from then on until it changes, instead of
    /// crashing every time the game opens.
    private func restoreAutoSave(_ game: Game) -> Resume {
        guard Self.autoSaveEnabled else { return .none }
        let url = game.stateURL(slot: Game.autoSlot)
        guard SaveStates.exists(url) else { return .none }

        let defaults = UserDefaults.standard
        let signature = Self.signature(url)
        if let loading = defaults.string(forKey: "loadingAutoSave") {  // the last attempt never returned
            defaults.set(loading, forKey: "badAutoSave")
            defaults.removeObject(forKey: "loadingAutoSave")
        }
        if defaults.string(forKey: "badAutoSave") == signature { return .failed }

        guard let data = SaveStates.read(url) else { return .failed }
        defaults.set(signature, forKey: "loadingAutoSave")
        defaults.synchronize()
        let ok = Self.loadState(data)
        defaults.removeObject(forKey: "loadingAutoSave")
        return ok ? .resumed : .failed
    }

    private static func signature(_ url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(size)|\(Int64(modified))"
    }

    /// Core options of the running core (empty when the core declares none).
    func coreOptions() -> [CoreOption] {
        (0..<Int(lr_option_count())).map { index in
            let i = Int32(index)
            return CoreOption(
                key: String(cString: lr_option_key(i)),
                title: String(cString: lr_option_desc(i)),
                values: (0..<Int(lr_option_value_count(i))).map { String(cString: lr_option_value(i, Int32($0))) },
                current: String(cString: lr_option_current(i))
            )
        }
    }

    func setCoreOption(_ key: String, _ value: String) {
        guard let game, lr_set_option(key, value) else { return }
        CoreOptionsStore.set(value, key: key, core: game.system.coreName)
        // Some options change the picture size (e.g. the DS screen layout): pick it up once the core
        // has run a frame with the new value.
        for delay in [0.15, 0.5, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refreshAspect() }
        }
    }

    func refreshAspect() {
        guard isRunning else { return }
        let value = CGFloat(lr_get_aspect())
        if value > 0, abs(value - aspect) > 0.001 { aspect = value }
    }

    private static var audioObserversAdded = false

    /// After a call, Siri, an alarm, a headphone change or an audio server reset the output can stay
    /// silent; bring it back.
    private func observeAudioSession() {
        guard !Self.audioObserversAdded else { return }
        Self.audioObserversAdded = true
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        func restart() {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
            lr_audio_restart()
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.ended.rawValue { restart() }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
            restart()
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            if reason == .oldDeviceUnavailable || reason == .newDeviceAvailable { restart() }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            restart()
        }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        UserDefaults.standard.set(muted, forKey: "audioMuted")
        lr_set_muted(muted)
        show(muted ? L("Đã tắt tiếng") : L("Đã bật tiếng"))
    }

    // MARK: Nintendo DS screens

    /// The core's screen layout option (melonDS or DeSmuME), if the running core has one.
    func screenLayoutOption() -> CoreOption? {
        // melonDS DS (what Lemuroid Android ships as "melonds"), old melonDS, DeSmuME.
        let keys = ["melonds_screen_layout1", "melonds_screen_layout", "desmume_screens_layout"]
        let options = coreOptions()
        return keys.lazy.compactMap { key in options.first { $0.key == key } }.first
    }

    /// Readable name of a layout value of either core.
    static func screenLayoutName(_ value: String) -> String {
        let v = value.lowercased()
        switch v {  // melonDS DS values
        case "top": return "Chỉ màn hình trên"
        case "bottom": return "Chỉ màn hình dưới"
        case "top-bottom": return "Hai màn: trên / dưới"
        case "bottom-top": return "Hai màn: dưới / trên"
        case "left-right": return "Hai màn cạnh nhau"
        case "right-left": return "Hai màn cạnh nhau (đảo)"
        default: break
        }
        if v.contains("hybrid") {
            return v.contains("bottom") ? "Màn dưới lớn, màn trên nhỏ" : "Màn trên lớn, màn dưới nhỏ"
        }
        if v.contains("top only") { return "Chỉ màn hình trên" }
        if v.contains("bottom only") { return "Chỉ màn hình dưới" }
        if v.contains("top/bottom") { return "Hai màn: trên / dưới" }
        if v.contains("bottom/top") { return "Hai màn: dưới / trên" }
        if v.contains("left/right") { return "Hai màn cạnh nhau" }
        if v.contains("right/left") { return "Hai màn cạnh nhau (đảo)" }
        return value
    }

    /// Quick switch: both screens → top only → bottom only → large top → large bottom → both screens.
    func cycleScreenLayout() {
        guard let option = screenLayoutOption() else {
            show("Core này không đổi được bố cục màn hình")
            return
        }
        let order = [
            "top-bottom", "top/bottom", "top", "top only", "bottom", "bottom only",
            "hybrid-top", "hybrid top", "hybrid/top", "hybrid-bottom", "hybrid bottom", "hybrid/bottom",
        ]
        let cycle = order.compactMap { wanted in option.values.first { $0.lowercased() == wanted } }
        let values = cycle.isEmpty ? option.values : cycle
        guard !values.isEmpty else { return }
        let index = values.firstIndex(of: option.current).map { ($0 + 1) % values.count } ?? 0
        setCoreOption(option.key, values[index])
        show(Self.screenLayoutName(values[index]))
    }

    /// The latest video frame (used by the screen translator).
    func captureFrame() -> CGImage? {
        Self.currentFrameImage()
    }

    private static func currentFramePNG() -> Data? {
        guard let image = currentFrameImage() else { return nil }
        return UIImage(cgImage: image).pngData()
    }

    private static func currentFrameImage() -> CGImage? {
        var width: UInt32 = 0
        var height: UInt32 = 0
        _ = lr_copy_frame(nil, 0, &width, &height)
        let pixels = Int(width) * Int(height)
        guard pixels > 0 else { return nil }
        var buffer = [UInt32](repeating: 0, count: pixels)
        let sequence = buffer.withUnsafeMutableBufferPointer { pointer in
            lr_copy_frame(pointer.baseAddress, pixels, &width, &height)
        }
        guard sequence != 0, Int(width) * Int(height) == pixels else { return nil }
        let data = buffer.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: Int(width),
            height: Int(height),
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: Int(width) * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(
                rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    func reset() {
        lr_reset()
        show(L("Đã khởi động lại"))
    }

    private func pushButtons() {
        lr_set_buttons(touchMask | hardwareMask)
    }

    private func show(_ message: String) {
        toast = message
        toastTask?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: task)
    }

    private static var lastError: String {
        String(cString: lr_last_error())
    }
}
