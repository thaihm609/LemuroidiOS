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

/// Owns the (single, global) C core. Only one game can run at a time.
@MainActor
final class EmulatorSession: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var aspect: CGFloat = 4.0 / 3.0
    @Published private(set) var hasHardwareController = false
    @Published var toast: String?
    @Published private(set) var isFastForward = false
    /// Incremented when a controller/keyboard shortcut asks for the in-game menu.
    @Published private(set) var menuRequest = 0
    /// Incremented when a controller/keyboard shortcut asks to translate the screen.
    @Published private(set) var translateRequest = 0

    private(set) var game: Game?
    private var touchMask: UInt16 = 0
    private var hardwareMask: UInt16 = 0
    private var saveTimer: Timer?
    private var toastTask: DispatchWorkItem?
    private let hardware = HardwareInput()

    func start(_ game: Game) throws {
        guard !isRunning else { return }
        guard let coreURL = game.system.coreURL else {
            throw EmulatorError.coreMissing(game.system.coreName)
        }
        Paths.ensure()
        let romURL = try Self.prepareROM(game)

        guard lr_core_load(coreURL.path) else {
            throw EmulatorError.failed(Self.lastError)
        }
        lr_clear_option_overrides()
        for (key, value) in CoreOptionsStore.values(core: game.system.coreName) {
            lr_add_option_override(key, value)
        }
        guard lr_game_load(romURL.path, Paths.system.path, Paths.saves.path) else {
            let message = Self.lastError
            lr_stop()
            throw EmulatorError.failed(message)
        }
        _ = lr_load_sram(game.saveURL.path)

        var info = LRAVInfo()
        lr_get_av_info(&info)
        aspect = info.aspect > 0 ? CGFloat(info.aspect) : 4.0 / 3.0

        guard lr_start() else {
            let message = Self.lastError
            lr_stop()
            throw EmulatorError.failed(message)
        }

        self.game = game
        isRunning = true
        UIApplication.shared.isIdleTimerDisabled = true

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
    /// Saves still use the zip's name (game.title), like Lemuroid on Android.
    private static func prepareROM(_ game: Game) throws -> URL {
        guard let entry = game.archiveEntry else { return game.url }
        let fm = FileManager.default
        try? fm.removeItem(at: Paths.unzipped)
        try fm.createDirectory(at: Paths.unzipped, withIntermediateDirectories: true)
        let destination = Paths.unzipped.appendingPathComponent((entry as NSString).lastPathComponent)
        try ZipArchive(url: game.url).extract(entry, to: destination)
        return destination
    }

    func stop() {
        guard isRunning else { return }
        saveTimer?.invalidate()
        saveTimer = nil
        hardware.stop()
        flushSave()
        lr_stop()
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
        if lr_save_state(game.stateURL(slot: slot).path) {
            if let png = Self.currentFramePNG() {
                try? png.write(to: game.statePreviewURL(slot: slot), options: .atomic)
            }
            show(L("Đã lưu vào ô %lld", slot))
        } else {
            show(Self.lastError)
        }
    }

    func loadState(slot: Int) {
        guard let game else { return }
        show(lr_load_state(game.stateURL(slot: slot).path) ? L("Đã tải ô %lld", slot) : L("Ô %lld chưa có bản lưu", slot))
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
