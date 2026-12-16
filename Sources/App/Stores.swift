import Foundation
import GameController

// MARK: - Core options

struct CoreOption: Identifiable {
    let key: String
    let title: String
    let values: [String]
    let current: String

    var id: String { key }
}

/// User-chosen core option values, per core.
enum CoreOptionsStore {
    private static func defaultsKey(_ core: String) -> String { "coreOptions.\(core)" }

    static func values(core: String) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: defaultsKey(core)) as? [String: String] ?? [:]
    }

    static func set(_ value: String, key: String, core: String) {
        var all = values(core: core)
        all[key] = value
        UserDefaults.standard.set(all, forKey: defaultsKey(core))
    }
}

// MARK: - Controls

enum ControlAction: String, CaseIterable, Identifiable, Codable {
    case up, down, left, right, a, b, x, y, l, r, start, select
    case menu, fastForward, quickSave, quickLoad, translate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .up: return L("Lên")
        case .down: return L("Xuống")
        case .left: return L("Trái")
        case .right: return L("Phải")
        case .a: return "A"
        case .b: return "B"
        case .x: return "X"
        case .y: return "Y"
        case .l: return "L"
        case .r: return "R"
        case .start: return "Start"
        case .select: return "Select"
        case .menu: return L("Mở menu")
        case .fastForward: return L("Bật/tắt tăng tốc")
        case .quickSave: return L("Lưu nhanh (ô 1)")
        case .quickLoad: return L("Tải nhanh (ô 1)")
        case .translate: return L("Dịch màn hình")
        }
    }

    var retroButton: RetroButton? {
        switch self {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .a: return .a
        case .b: return .b
        case .x: return .x
        case .y: return .y
        case .l: return .l
        case .r: return .r
        case .start: return .start
        case .select: return .select
        default: return nil
        }
    }

    var isDirection: Bool { self == .up || self == .down || self == .left || self == .right }

    /// Shortcut actions fire once per press (a single key is enough, no combination needed).
    var isShortcut: Bool { retroButton == nil }
}

struct ControlMapping: Codable, Equatable {
    /// action -> keyboard key codes (GCKeyCode raw values = HID usage ids)
    var keyboard: [String: [Int]]
    /// action -> gamepad button names (GCPhysicalInputProfile.buttons keys)
    var gamepad: [String: [String]]

    func keys(_ action: ControlAction) -> [Int] { keyboard[action.rawValue] ?? [] }
    func buttons(_ action: ControlAction) -> [String] { gamepad[action.rawValue] ?? [] }

    static let standard: ControlMapping = {
        func k(_ codes: GCKeyCode...) -> [Int] { codes.map { $0.rawValue } }
        let keyboard: [ControlAction: [Int]] = [
            .up: k(.upArrow, .keyI),
            .down: k(.downArrow, .keyK),
            .left: k(.leftArrow, .keyJ),
            .right: k(.rightArrow, .keyL),
            .a: k(.keyX),
            .b: k(.keyZ),
            .x: k(.keyS),
            .y: k(.keyA),
            .l: k(.keyQ),
            .r: k(.keyW),
            .start: k(.returnOrEnter),
            .select: k(.spacebar, .rightShift),
            .menu: [41],  // Esc
            .fastForward: [43],  // Tab
            .quickSave: [62],  // F5
            .quickLoad: [65],  // F8
            .translate: [66],  // F9
        ]
        // Nintendo layout: bottom face button = B, right = A, left = Y, top = X.
        let gamepad: [ControlAction: [String]] = [
            .a: [GCInputButtonB],
            .b: [GCInputButtonA],
            .x: [GCInputButtonY],
            .y: [GCInputButtonX],
            .l: [GCInputLeftShoulder, GCInputLeftTrigger],
            .r: [GCInputRightShoulder, GCInputRightTrigger],
            .start: [GCInputButtonMenu],
            .select: [GCInputButtonOptions],
            .fastForward: [GCInputRightThumbstickButton],
            .menu: [GCInputLeftThumbstickButton],
        ]
        return ControlMapping(
            keyboard: Dictionary(uniqueKeysWithValues: keyboard.map { ($0.key.rawValue, $0.value) }),
            gamepad: Dictionary(uniqueKeysWithValues: gamepad.map { ($0.key.rawValue, $0.value) })
        )
    }()
}

enum ControlMappingStore {
    private static let key = "controlMapping.v1"

    static func load() -> ControlMapping {
        guard let data = UserDefaults.standard.data(forKey: key),
              let mapping = try? JSONDecoder().decode(ControlMapping.self, from: data)
        else { return .standard }
        var merged = mapping
        // Mappings saved before the translate shortcut existed get its default key.
        let translate = ControlAction.translate.rawValue
        if merged.keyboard[translate] == nil {
            merged.keyboard[translate] = ControlMapping.standard.keyboard[translate]
        }
        return merged
    }

    static func save(_ mapping: ControlMapping) {
        if let data = try? JSONEncoder().encode(mapping) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// Human readable name of a keyboard key (HID usage id).
func keyName(_ code: Int) -> String {
    switch code {
    case 4...29: return String(Character(UnicodeScalar(UInt8(65 + code - 4))))
    case 30...38: return String(code - 29)
    case 39: return "0"
    case 40: return "Enter"
    case 41: return "Esc"
    case 42: return L("Xoá lùi")
    case 43: return "Tab"
    case 44: return "Space"
    case 45: return "-"
    case 46: return "="
    case 47: return "["
    case 48: return "]"
    case 49: return "\\"
    case 51: return ";"
    case 52: return "'"
    case 53: return "`"
    case 54: return ","
    case 55: return "."
    case 56: return "/"
    case 58...69: return "F\(code - 57)"
    case 74: return "Home"
    case 75: return "PgUp"
    case 77: return "End"
    case 78: return "PgDn"
    case 79: return "→"
    case 80: return "←"
    case 81: return "↓"
    case 82: return "↑"
    case 224: return L("Ctrl trái")
    case 225: return L("Shift trái")
    case 226: return L("Alt trái")
    case 227: return L("Cmd trái")
    case 228: return L("Ctrl phải")
    case 229: return L("Shift phải")
    case 230: return L("Alt phải")
    case 231: return L("Cmd phải")
    default: return L("Phím #%lld", code)
    }
}
