import Foundation
import UIKit

enum EmulatorError: LocalizedError {
    case coreMissing(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case let .coreMissing(name): return "Bản build này không có core \(name)."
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

        guard lr_core_load(coreURL.path) else {
            throw EmulatorError.failed(Self.lastError)
        }
        guard lr_game_load(game.url.path, Paths.system.path, Paths.saves.path) else {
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
        hardware.start()

        saveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.flushSave() }
        }
    }

    func stop() {
        guard isRunning else { return }
        saveTimer?.invalidate()
        saveTimer = nil
        hardware.stop()
        flushSave()
        lr_stop()
        isRunning = false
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
    }

    func setTouchButtons(_ mask: UInt16) {
        touchMask = mask
        pushButtons()
    }

    func flushSave() {
        guard isRunning, let game else { return }
        _ = lr_save_sram(game.saveURL.path)
    }

    func saveState() {
        guard let game else { return }
        show(lr_save_state(game.stateURL.path) ? "Đã lưu nhanh" : Self.lastError)
    }

    func loadState() {
        guard let game else { return }
        show(lr_load_state(game.stateURL.path) ? "Đã tải bản lưu nhanh" : "Chưa có bản lưu nhanh")
    }

    func reset() {
        lr_reset()
        show("Đã khởi động lại")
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
