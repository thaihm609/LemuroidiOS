import SwiftUI

private struct BindTarget: Identifiable {
    let action: ControlAction
    let source: InputCapture.Source
    var id: String { "\(action.rawValue)-\(source == .keyboard ? "k" : "g")" }
}

@MainActor
struct ControlsSettingsView: View {
    @State private var mapping = ControlMappingStore.load()
    @State private var target: BindTarget?
    @StateObject private var capture = InputCapture()

    var body: some View {
        List {
            Section(footer: Text("Bấm vào ô Bàn phím hoặc Tay cầm rồi nhấn phím / nút muốn gán. Các phím tắt (menu, tăng tốc, lưu/tải nhanh, dịch màn hình) chỉ cần 1 phím. Hướng đi trên tay cầm luôn dùng D-pad và cần trái.")) {
                ForEach(ControlAction.allCases) { action in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(action.title).font(.headline)
                        HStack(spacing: 12) {
                            bindingButton(
                                icon: "keyboard",
                                text: mapping.keys(action).map(keyName).joined(separator: ", ")
                            ) {
                                target = BindTarget(action: action, source: .keyboard)
                            }
                            if action.isDirection {
                                bindingButton(icon: "gamecontroller", text: L("D-pad / cần trái"), action: nil)
                            } else {
                                bindingButton(
                                    icon: "gamecontroller",
                                    text: mapping.buttons(action).joined(separator: ", ")
                                ) {
                                    target = BindTarget(action: action, source: .gamepad)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            Section {
                Button("Khôi phục mặc định") {
                    mapping = .standard
                    ControlMappingStore.save(mapping)
                }
                .foregroundColor(.red)
            }
        }
        .navigationTitle("Map phím")
        .sheet(item: $target, onDismiss: { capture.stop() }) { target in
            CaptureSheet(
                target: target,
                capture: capture,
                onCaptured: { captured in
                    apply(captured, to: target)
                    self.target = nil
                },
                onClear: {
                    clear(target)
                    self.target = nil
                }
            )
        }
    }

    private func bindingButton(icon: String, text: String, action: (() -> Void)?) -> some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(text.isEmpty ? L("Chưa gán") : text)
                    .lineLimit(1)
                    .font(.footnote)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15)))
        }
        .buttonStyle(.borderless)
        .disabled(action == nil)
    }

    private func apply(_ captured: InputCapture.Captured, to target: BindTarget) {
        let key = target.action.rawValue
        switch captured {
        case let .key(code):
            // A key drives only one action: remove it elsewhere first.
            for (other, codes) in mapping.keyboard {
                mapping.keyboard[other] = codes.filter { $0 != code }
            }
            mapping.keyboard[key] = [code]
        case let .button(name):
            for (other, names) in mapping.gamepad {
                mapping.gamepad[other] = names.filter { $0 != name }
            }
            mapping.gamepad[key] = [name]
        }
        ControlMappingStore.save(mapping)
    }

    private func clear(_ target: BindTarget) {
        if target.source == .keyboard {
            mapping.keyboard[target.action.rawValue] = []
        } else {
            mapping.gamepad[target.action.rawValue] = []
        }
        ControlMappingStore.save(mapping)
    }
}

private struct CaptureSheet: View {
    let target: BindTarget
    @ObservedObject var capture: InputCapture
    let onCaptured: (InputCapture.Captured) -> Void
    let onClear: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: target.source == .keyboard ? "keyboard" : "gamecontroller")
                .font(.system(size: 44))
            Text(target.action.title).font(.title2.bold())
            Text(L(target.source == .keyboard ? "Nhấn một phím trên bàn phím Bluetooth…" : "Nhấn một nút trên tay cầm…"))
                .foregroundColor(.secondary)
            if target.source == .keyboard && !capture.keyboardConnected {
                Text("Chưa thấy bàn phím nào được kết nối.").foregroundColor(.orange).font(.footnote)
            }
            if target.source == .gamepad && !capture.gamepadConnected {
                Text("Chưa thấy tay cầm nào được kết nối.").foregroundColor(.orange).font(.footnote)
            }
            HStack(spacing: 16) {
                Button("Bỏ gán", action: onClear)
                    .foregroundColor(.red)
                Button("Huỷ") { dismiss() }
            }
            .buttonStyle(.bordered)
        }
        .padding(32)
        .onAppear {
            capture.start(target.source) { captured in onCaptured(captured) }
        }
        .onDisappear { capture.stop() }
    }
}
