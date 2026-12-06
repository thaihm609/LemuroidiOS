import GameController

/// Bluetooth / MFi gamepads and hardware keyboards (e.g. Logitech K380), using the user mapping.
@MainActor
final class HardwareInput {
    /// (RetroPad mask, whether any controller or keyboard is connected)
    var onChange: ((UInt16, Bool) -> Void)?
    /// Shortcut actions (menu, fast forward, quick save/load), fired once per press.
    var onShortcut: ((ControlAction) -> Void)?

    private var mapping = ControlMapping.standard
    private var padActive = Set<ControlAction>()
    private var keyActive = Set<ControlAction>()
    private var shortcutsDown = Set<ControlAction>()
    private var observers: [NSObjectProtocol] = []

    func start() {
        mapping = ControlMappingStore.load()
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            .GCControllerDidConnect, .GCControllerDidDisconnect,
            .GCKeyboardDidConnect, .GCKeyboardDidDisconnect,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.attach() }
            })
        }
        attach()
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        for controller in GCController.controllers() {
            controller.extendedGamepad?.valueChangedHandler = nil
        }
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
        padActive.removeAll()
        keyActive.removeAll()
        shortcutsDown.removeAll()
    }

    private var isConnected: Bool {
        !GCController.controllers().isEmpty || GCKeyboard.coalesced != nil
    }

    private func attach() {
        padActive.removeAll()
        keyActive.removeAll()
        for controller in GCController.controllers() {
            // valueChangedHandler exists since iOS 13 (valueDidChangeHandler needs iOS 16).
            controller.extendedGamepad?.valueChangedHandler = { [weak self] pad, _ in
                Task { @MainActor in self?.read(pad) }
            }
        }
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = { [weak self] keyboard, _, _, _ in
            Task { @MainActor in self?.read(keyboard) }
        }
        emit()
    }

    private func read(_ profile: GCPhysicalInputProfile) {
        var active = Set<ControlAction>()
        if let dpad = profile.dpads[GCInputDirectionPad] {
            if dpad.up.isPressed { active.insert(.up) }
            if dpad.down.isPressed { active.insert(.down) }
            if dpad.left.isPressed { active.insert(.left) }
            if dpad.right.isPressed { active.insert(.right) }
        }
        if let stick = profile.dpads[GCInputLeftThumbstick] {
            if stick.yAxis.value > 0.5 { active.insert(.up) }
            if stick.yAxis.value < -0.5 { active.insert(.down) }
            if stick.xAxis.value < -0.5 { active.insert(.left) }
            if stick.xAxis.value > 0.5 { active.insert(.right) }
        }
        for action in ControlAction.allCases {
            let names = mapping.buttons(action)
            if names.contains(where: { profile.buttons[$0]?.isPressed ?? false }) {
                active.insert(action)
            }
        }
        padActive = active
        emit()
    }

    private func read(_ keyboard: GCKeyboardInput) {
        var active = Set<ControlAction>()
        for action in ControlAction.allCases {
            let codes = mapping.keys(action)
            if codes.contains(where: { keyboard.button(forKeyCode: GCKeyCode(rawValue: $0))?.isPressed ?? false }) {
                active.insert(action)
            }
        }
        keyActive = active
        emit()
    }

    private func emit() {
        let all = padActive.union(keyActive)
        var mask: UInt16 = 0
        for action in all {
            if let button = action.retroButton { mask |= button.mask }
        }

        let shortcuts = all.filter { $0.isShortcut }
        let pressed = shortcuts.subtracting(shortcutsDown)
        shortcutsDown = shortcuts

        onChange?(mask, isConnected)
        for action in pressed {
            onShortcut?(action)
        }
    }
}

/// Waits for the next key or gamepad button, for the mapping screen.
@MainActor
final class InputCapture: ObservableObject {
    enum Source { case keyboard, gamepad }
    enum Captured {
        case key(Int)
        case button(String)
    }

    private var handler: ((Captured) -> Void)?

    var keyboardConnected: Bool { GCKeyboard.coalesced != nil }
    var gamepadConnected: Bool { !GCController.controllers().isEmpty }

    func start(_ source: Source, handler: @escaping (Captured) -> Void) {
        stop()
        self.handler = handler
        switch source {
        case .keyboard:
            GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = { [weak self] _, _, code, pressed in
                guard pressed else { return }
                let raw = code.rawValue
                Task { @MainActor in self?.deliver(.key(raw)) }
            }
        case .gamepad:
            for controller in GCController.controllers() {
                controller.extendedGamepad?.valueChangedHandler = { [weak self] pad, element in
                    guard let button = element as? GCControllerButtonInput, button.isPressed else { return }
                    guard let name = pad.buttons.first(where: { $0.value === button })?.key else { return }
                    Task { @MainActor in self?.deliver(.button(name)) }
                }
            }
        }
    }

    func stop() {
        handler = nil
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
        for controller in GCController.controllers() {
            controller.extendedGamepad?.valueChangedHandler = nil
        }
    }

    private func deliver(_ captured: Captured) {
        guard let handler else { return }
        stop()
        handler(captured)
    }
}
