import SwiftUI
import UIKit

@MainActor private let haptic = UIImpactFeedbackGenerator(style: .light)

/// A round or pill-shaped button that stays pressed while a finger is on it.
struct PadKey: View {
    let label: String
    let button: RetroButton
    var width: CGFloat = 64
    var height: CGFloat = 64
    /// Colour of the button face; nil = frosted white.
    var tint: Color? = nil
    @Binding var mask: UInt16
    @State private var pressed = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(width, height) / 2)
        let base = tint ?? Color.white
        let fill = LinearGradient(
            colors: tint == nil
                ? [Color.white.opacity(pressed ? 0.50 : 0.26), Color.white.opacity(pressed ? 0.30 : 0.10)]
                : [base.opacity(pressed ? 1.0 : 0.85), base.opacity(pressed ? 0.75 : 0.50)],
            startPoint: .top,
            endPoint: .bottom
        )
        shape
            .fill(fill)
            .overlay(
                shape.stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.7), Color.white.opacity(0.15)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.2
                )
            )
            .overlay(
                Text(label)
                    .font(.system(size: min(width, height) * 0.36, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
            )
            .shadow(color: (tint ?? .black).opacity(pressed ? 0.2 : 0.45), radius: pressed ? 2 : 6, y: pressed ? 1 : 3)
            .scaleEffect(pressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.08), value: pressed)
            .frame(width: width, height: height)
            .contentShape(shape)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !pressed {
                            pressed = true
                            mask |= button.mask
                            haptic.impactOccurred()
                        }
                    }
                    .onEnded { _ in
                        pressed = false
                        mask &= ~button.mask
                    }
            )
    }
}

/// 8-way d-pad: one gesture over the whole pad so sliding between directions works.
struct DPadView: View {
    @Binding var mask: UInt16
    var size: CGFloat = 150
    @State private var active: UInt16 = 0

    var body: some View {
        let arm = LinearGradient(
            colors: [Color.white.opacity(0.26), Color.white.opacity(0.10)],
            startPoint: .top,
            endPoint: .bottom
        )
        ZStack {
            Circle()
                .fill(RadialGradient(
                    colors: [Color.white.opacity(0.10), Color.white.opacity(0.02)],
                    center: .center,
                    startRadius: 0,
                    endRadius: size / 2
                ))
                .overlay(Circle().stroke(Color.white.opacity(0.10), lineWidth: 1))
            RoundedRectangle(cornerRadius: 12)
                .fill(arm)
                .frame(width: size * 0.34, height: size * 0.92)
            RoundedRectangle(cornerRadius: 12)
                .fill(arm)
                .frame(width: size * 0.92, height: size * 0.34)
            Circle()
                .fill(Color.black.opacity(0.18))
                .frame(width: size * 0.16, height: size * 0.16)
            arrow("arrowtriangle.up.fill", .up, x: 0, y: -1)
            arrow("arrowtriangle.down.fill", .down, x: 0, y: 1)
            arrow("arrowtriangle.left.fill", .left, x: -1, y: 0)
            arrow("arrowtriangle.right.fill", .right, x: 1, y: 0)
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in update(value.location) }
                .onEnded { _ in apply(0) }
        )
    }

    private func arrow(_ symbol: String, _ button: RetroButton, x: CGFloat, y: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.13))
            .foregroundColor(.white.opacity(active & button.mask != 0 ? 0.95 : 0.5))
            .offset(x: x * size * 0.32, y: y * size * 0.32)
    }

    private func update(_ point: CGPoint) {
        let dx = point.x - size / 2
        let dy = point.y - size / 2
        guard dx * dx + dy * dy > (size * 0.12) * (size * 0.12) else {
            apply(0)
            return
        }
        var degrees = atan2(-dy, dx) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        var newMask: UInt16 = 0
        if degrees < 67.5 || degrees >= 292.5 { newMask |= RetroButton.right.mask }
        if degrees >= 22.5 && degrees < 157.5 { newMask |= RetroButton.up.mask }
        if degrees >= 112.5 && degrees < 247.5 { newMask |= RetroButton.left.mask }
        if degrees >= 202.5 && degrees < 337.5 { newMask |= RetroButton.down.mask }
        apply(newMask)
    }

    private func apply(_ newMask: UInt16) {
        guard newMask != active else { return }
        if newMask != 0 && active == 0 { haptic.impactOccurred() }
        active = newMask
        mask = (mask & ~RetroButton.directions) | newMask
    }
}

/// Face buttons for the current system: a diamond for 4 buttons, a slanted row otherwise.
struct FaceButtonsView: View {
    let system: GameSystem
    @Binding var mask: UInt16
    var size: CGFloat = 64

    var body: some View {
        let buttons = system.faceButtons
        if buttons.count == 4 {
            // SNES order in faceButtons: Y (left), X (top), B (bottom), A (right)
            VStack(spacing: size * 0.1) {
                PadKey(label: buttons[1].label, button: buttons[1].button, width: size, height: size, tint: tint(buttons[1].label), mask: $mask)
                HStack(spacing: size * 0.9) {
                    PadKey(label: buttons[0].label, button: buttons[0].button, width: size, height: size, tint: tint(buttons[0].label), mask: $mask)
                    PadKey(label: buttons[3].label, button: buttons[3].button, width: size, height: size, tint: tint(buttons[3].label), mask: $mask)
                }
                PadKey(label: buttons[2].label, button: buttons[2].button, width: size, height: size, tint: tint(buttons[2].label), mask: $mask)
            }
        } else {
            HStack(alignment: .bottom, spacing: size * 0.25) {
                ForEach(Array(buttons.enumerated()), id: \.offset) { index, item in
                    PadKey(label: item.label, button: item.button, width: size, height: size, tint: tint(item.label), mask: $mask)
                        .offset(y: -CGFloat(index) * size * 0.35)
                }
            }
        }
    }

    private func tint(_ label: String) -> Color {
        switch system {
        case .snes:
            switch label {
            case "A": return Color(red: 0.90, green: 0.22, blue: 0.27)
            case "B": return Color(red: 0.96, green: 0.74, blue: 0.16)
            case "X": return Color(red: 0.22, green: 0.45, blue: 0.92)
            default: return Color(red: 0.20, green: 0.68, blue: 0.38)
            }
        case .genesis, .masterSystem, .gameGear:
            return Color(red: 0.32, green: 0.34, blue: 0.42)
        default:
            return Color(red: 0.72, green: 0.13, blue: 0.30)
        }
    }
}