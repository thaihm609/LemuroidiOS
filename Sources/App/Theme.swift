import SwiftUI

enum Theme {
    /// Pure black: OLED pixels stay off, which saves battery.
    static let background = Color.black
    static let accent = Color(red: 0.45, green: 0.55, blue: 1.0)
    static let card = Color.white.opacity(0.06)
}

extension GameSystem {
    var shortName: String {
        switch self {
        case .nes: return "NES"
        case .snes: return "SNES"
        case .gb: return "GB"
        case .gbc: return "GBC"
        case .gba: return "GBA"
        case .nds: return "NDS"
        case .genesis: return "MD"
        case .masterSystem: return "SMS"
        case .gameGear: return "GG"
        case .arcade: return "ARC"
        case .neoGeo: return "NEO"
        }
    }

    var colors: [Color] {
        switch self {
        case .nes: return [Color(red: 0.86, green: 0.20, blue: 0.24), Color(red: 0.45, green: 0.07, blue: 0.14)]
        case .snes: return [Color(red: 0.52, green: 0.40, blue: 0.95), Color(red: 0.23, green: 0.16, blue: 0.55)]
        case .gb: return [Color(red: 0.55, green: 0.70, blue: 0.25), Color(red: 0.20, green: 0.33, blue: 0.12)]
        case .gbc: return [Color(red: 0.10, green: 0.75, blue: 0.75), Color(red: 0.05, green: 0.33, blue: 0.45)]
        case .gba: return [Color(red: 0.36, green: 0.42, blue: 0.98), Color(red: 0.14, green: 0.15, blue: 0.50)]
        case .nds: return [Color(red: 0.62, green: 0.64, blue: 0.70), Color(red: 0.22, green: 0.23, blue: 0.28)]
        case .genesis: return [Color(red: 0.25, green: 0.30, blue: 0.40), Color(red: 0.06, green: 0.07, blue: 0.12)]
        case .masterSystem: return [Color(red: 0.95, green: 0.35, blue: 0.20), Color(red: 0.45, green: 0.10, blue: 0.08)]
        case .gameGear: return [Color(red: 0.98, green: 0.62, blue: 0.18), Color(red: 0.55, green: 0.25, blue: 0.05)]
        case .arcade: return [Color(red: 0.95, green: 0.25, blue: 0.60), Color(red: 0.40, green: 0.06, blue: 0.30)]
        case .neoGeo: return [Color(red: 0.95, green: 0.75, blue: 0.20), Color(red: 0.45, green: 0.30, blue: 0.05)]
        }
    }

    var gradient: LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Slight shrink while pressed, for cards and menu tiles.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Recently played games (paths), newest first.
enum RecentGames {
    private static let key = "recentGames"

    static func paths() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func add(_ game: Game) {
        var list = paths().filter { $0 != game.id }
        list.insert(game.id, at: 0)
        UserDefaults.standard.set(Array(list.prefix(12)), forKey: key)
    }
}
