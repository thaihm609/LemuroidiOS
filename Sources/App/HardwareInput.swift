import GameController

/// Bluetooth / MFi gamepads and hardware keyboards (e.g. Logitech K380).
@MainActor
final class HardwareInput {
    /// (RetroPad mask, whether any controller or keyboard is connected)
    var onChange: ((UInt16, Bool) -> Void)?

    private var padMask: UInt16 = 0
    private var keyMask: UInt16 = 0
    private var observers: [NSObjectProtocol] = []

    func start() {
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
        padMask = 0
        keyMask = 0
    }

    private var isConnected: Bool {
        GCController.controllers().contains { $0.extendedGamepad != nil } || GCKeyboard.coalesced != nil
    }

    private func attach() {
        padMask = 0
        keyMask = 0
        for controller in GCController.controllers() {
            controller.extendedGamepad?.valueChangedHandler = { [weak self] pad, _ in
                Task { @MainActor in self?.read(pad) }
            }
        }
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = { [weak self] keyboard, _, _, _ in
            Task { @MainActor in self?.read(keyboard) }
        }
        emit()
    }

    private func read(_ pad: GCExtendedGamepad) {
        var mask: UInt16 = 0
        func set(_ button: RetroButton, _ on: Bool) {
            if on { mask |= button.mask }
        }
        let stick = pad.leftThumbstick
        set(.up, pad.dpad.up.isPressed || stick.yAxis.value > 0.5)
        set(.down, pad.dpad.down.isPressed || stick.yAxis.value < -0.5)
        set(.left, pad.dpad.left.isPressed || stick.xAxis.value < -0.5)
        set(.right, pad.dpad.right.isPressed || stick.xAxis.value > 0.5)
        // Nintendo layout: bottom = B, right = A, left = Y, top = X.
        set(.b, pad.buttonA.isPressed)
        set(.a, pad.buttonB.isPressed)
        set(.y, pad.buttonX.isPressed)
        set(.x, pad.buttonY.isPressed)
        set(.l, pad.leftShoulder.isPressed || pad.leftTrigger.isPressed)
        set(.r, pad.rightShoulder.isPressed || pad.rightTrigger.isPressed)
        set(.start, pad.buttonMenu.isPressed)
        set(.select, pad.buttonOptions?.isPressed ?? false)
        padMask = mask
        emit()
    }

    private func read(_ keyboard: GCKeyboardInput) {
        var mask: UInt16 = 0
        func set(_ button: RetroButton, _ keys: [GCKeyCode]) {
            if keys.contains(where: { keyboard.button(forKeyCode: $0)?.isPressed ?? false }) {
                mask |= button.mask
            }
        }
        set(.up, [.upArrow, .keyI])
        set(.down, [.downArrow, .keyK])
        set(.left, [.leftArrow, .keyJ])
        set(.right, [.rightArrow, .keyL])
        set(.a, [.keyX])
        set(.b, [.keyZ])
        set(.x, [.keyS])
        set(.y, [.keyA])
        set(.l, [.keyQ])
        set(.r, [.keyW])
        set(.start, [.returnOrEnter])
        set(.select, [.spacebar, .rightShift])
        keyMask = mask
        emit()
    }

    private func emit() {
        onChange?(padMask | keyMask, isConnected)
    }
}
