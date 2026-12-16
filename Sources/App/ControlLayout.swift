import SwiftUI

/// The movable, resizable groups of the touch controls.
enum PadGroup: String, CaseIterable {
    case dpad, face, l, r, select, start, shortcuts

    var title: String {
        switch self {
        case .dpad: return "D-pad"
        case .face: return "Nút A/B/X/Y"
        case .l: return "L"
        case .r: return "R"
        case .select: return "Select"
        case .start: return "Start"
        case .shortcuts: return "Phím tắt"
        }
    }
}

/// Position offset and size of each group, saved separately for portrait and landscape.
@MainActor
final class ControlLayoutStore: ObservableObject {
    struct Item: Codable, Equatable {
        var dx: Double = 0
        var dy: Double = 0
        var scale: Double = 1
    }

    static let scaleRange: ClosedRange<Double> = 0.5...1.8

    @Published private var portrait: [String: Item]
    @Published private var landscape: [String: Item]
    private let portraitKey: String
    private let landscapeKey: String

    /// Each system keeps its own layout: arcade, DS and Game Boy pads have different buttons.
    init(system: GameSystem) {
        portraitKey = "controlLayout.\(system.rawValue).portrait"
        landscapeKey = "controlLayout.\(system.rawValue).landscape"
        portrait = Self.load(portraitKey)
        landscape = Self.load(landscapeKey)
    }

    func item(_ group: PadGroup, landscape isLandscape: Bool) -> Item {
        (isLandscape ? landscape : portrait)[group.rawValue] ?? Item()
    }

    func set(_ item: Item, for group: PadGroup, landscape isLandscape: Bool) {
        if isLandscape {
            landscape[group.rawValue] = item
        } else {
            portrait[group.rawValue] = item
        }
    }

    func reset(landscape isLandscape: Bool) {
        if isLandscape { landscape = [:] } else { portrait = [:] }
        save()
    }

    func save() {
        Self.store(portrait, portraitKey)
        Self.store(landscape, landscapeKey)
    }

    private static func load(_ key: String) -> [String: Item] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let items = try? JSONDecoder().decode([String: Item].self, from: data)
        else { return [:] }
        return items
    }

    private static func store(_ items: [String: Item], _ key: String) {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// Applies a group's saved size and position. While editing, the group can be dragged and selected
/// (its buttons do not react), and it is outlined.
struct PadGroupModifier: ViewModifier {
    let group: PadGroup
    let landscape: Bool
    let editing: Bool
    @ObservedObject var layout: ControlLayoutStore
    @Binding var selected: PadGroup?
    @State private var dragStart: ControlLayoutStore.Item?

    func body(content: Content) -> some View {
        let item = layout.item(group, landscape: landscape)
        content
            .allowsHitTesting(!editing)
            .padding(editing ? 4 : 0)
            .overlay(
                Group {
                    if editing {
                        // Nearly transparent fill: takes the drags and taps instead of the buttons.
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(selected == group ? 0.08 : 0.001))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10).stroke(
                                    selected == group ? Theme.accent : Color.white.opacity(0.5),
                                    style: StrokeStyle(lineWidth: selected == group ? 2.5 : 1.2, dash: [6, 4])
                                )
                            )
                    }
                }
            )
            .scaleEffect(CGFloat(item.scale))
            .offset(x: CGFloat(item.dx), y: CGFloat(item.dy))
            .gesture(editing ? drag(item) : nil)
            .simultaneousGesture(editing ? TapGesture().onEnded { selected = group } : nil)
    }

    private func drag(_ item: ControlLayoutStore.Item) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let start = dragStart ?? item
                if dragStart == nil {
                    dragStart = item
                    selected = group
                }
                var moved = start
                moved.dx = start.dx + Double(value.translation.width)
                moved.dy = start.dy + Double(value.translation.height)
                layout.set(moved, for: group, landscape: landscape)
            }
            .onEnded { _ in
                dragStart = nil
                layout.save()
            }
    }
}

extension View {
    func padGroup(
        _ group: PadGroup,
        landscape: Bool,
        editing: Bool,
        layout: ControlLayoutStore,
        selected: Binding<PadGroup?>
    ) -> some View {
        modifier(PadGroupModifier(group: group, landscape: landscape, editing: editing, layout: layout, selected: selected))
    }
}

/// Small icon-only outline button for the on-screen shortcuts (quick save, quick load, fast forward,
/// DS screens). The label is read by VoiceOver.
struct ShortcutKey: View {
    let icon: String
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .regular))
            .foregroundColor(.white)
            .frame(width: 40, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(active ? Color.white.opacity(0.28) : Color.black.opacity(0.001))
            )
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white.opacity(0.9), lineWidth: 1.8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Which shortcuts are shown on screen (Settings and the layout editor).
enum Shortcuts {
    static let saveKey = "shortcut.save"
    static let loadKey = "shortcut.load"
    static let fastForwardKey = "shortcut.fastForward"
    static let screensKey = "shortcut.screens"
    static let translateKey = "shortcut.translate"
}
