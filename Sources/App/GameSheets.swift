import SwiftUI
import UIKit

/// Lists the quick save slots with their screenshot and date.
struct StateSlotsView: View {
    enum Mode { case save, load }

    let game: Game
    let mode: Mode
    let onPick: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var refresh = 0
    @State private var pendingDelete: Int?
    @State private var deleteError: String?

    var body: some View {
        NavigationView {
            List {
                ForEach(slots, id: \.self) { slot in
                    let exists = SaveStates.exists(game.stateURL(slot: slot))
                    Button {
                        onPick(slot)
                        dismiss()
                    } label: {
                        HStack(spacing: 14) {
                            preview(slot)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(slot == Game.autoSlot ? "Tự lưu khi thoát game" : "Ô \(slot)")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                Text(exists ? dateText(slot) : L("Trống"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .disabled(mode == .load && !exists)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if exists {
                            Button(role: .destructive) { pendingDelete = slot } label: {
                                Label(L("Xoá"), systemImage: "trash")
                            }
                        }
                    }
                    .contextMenu {
                        if exists {
                            Button(role: .destructive) { pendingDelete = slot } label: {
                                Label(L("Xoá ô này"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .id(refresh)
            .alert(item: Binding(
                get: { pendingDelete.map { SlotRef(slot: $0) } },
                set: { pendingDelete = $0?.slot }
            )) { ref in
                Alert(
                    title: Text(L("Xoá save state này?")),
                    message: Text(L("Sẽ xoá trên iPhone và trên đám mây (nếu đã đăng nhập). Không khôi phục được.")),
                    primaryButton: .destructive(Text(L("Xoá"))) { delete(ref.slot) },
                    secondaryButton: .cancel(Text(L("Huỷ")))
                )
            }
            .navigationTitle(L(mode == .save ? "Lưu vào ô" : "Tải từ ô"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private struct SlotRef: Identifiable {
        let slot: Int
        var id: Int { slot }
    }

    private func delete(_ slot: Int) {
        Task {
            do {
                try await SyncManager.shared.deleteState(of: game, slot: slot)
            } catch {
                deleteError = error.localizedDescription
            }
            refresh += 1
        }
    }

    /// Loading also offers the auto save (written when leaving the game, here or on Android).
    private var slots: [Int] {
        mode == .load ? [Game.autoSlot] + Array(Game.stateSlots) : Array(Game.stateSlots)
    }

    @ViewBuilder
    private func preview(_ slot: Int) -> some View {
        if let image = UIImage(contentsOfFile: game.statePreviewURL(slot: slot).path) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.none)
                .aspectRatio(contentMode: .fit)
                .frame(width: 96, height: 72)
                .background(Color.black)
                .cornerRadius(6)
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.2))
                .frame(width: 96, height: 72)
                .overlay(Image(systemName: "square.dashed").foregroundColor(.secondary))
        }
    }

    private func dateText(_ slot: Int) -> String {
        let path = game.stateURL(slot: slot).path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let date = attributes[.modificationDate] as? Date
        else { return "" }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// Options declared by the running core (palette, region, sound…), saved per core.
@MainActor
struct CoreOptionsView: View {
    @ObservedObject var session: EmulatorSession
    @State private var options: [CoreOption] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Group {
                if options.isEmpty {
                    Text("Core này không có tuỳ chỉnh.")
                        .foregroundColor(.secondary)
                } else {
                    Form {
                        Section(footer: Text("Một số tuỳ chỉnh chỉ có tác dụng sau khi khởi động lại game.")) {
                            ForEach(options) { option in
                                Picker(option.title, selection: binding(for: option)) {
                                    ForEach(option.values, id: \.self) { value in
                                        Text(value).tag(value)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Tuỳ chỉnh core")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { options = session.coreOptions() }
    }

    private func binding(for option: CoreOption) -> Binding<String> {
        Binding(
            get: { options.first { $0.key == option.key }?.current ?? option.current },
            set: { value in
                session.setCoreOption(option.key, value)
                options = session.coreOptions()
            }
        )
    }
}

/// Nintendo DS screen layouts of the running core (both screens, one screen, large + small…).
@MainActor
struct ScreenLayoutView: View {
    @ObservedObject var session: EmulatorSession
    @State private var option: CoreOption?
    @AppStorage("pictureScale.portrait") private var scalePortrait = 1.0
    @AppStorage("pictureScale.landscape") private var scaleLandscape = 1.0
    @AppStorage(EmulatorSession.portraitLayoutKey) private var portraitLayout = ""
    @AppStorage(EmulatorSession.landscapeLayoutKey) private var landscapeLayout = "left-right"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                if let option {
                    Section(footer: Text("Chỉ một màn hình thì hình to và rõ hơn. Chạm vào hình vẫn điều khiển màn hình dưới khi nó đang hiện.")) {
                        ForEach(option.values, id: \.self) { value in
                            Button {
                                session.setCoreOption(option.key, value)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(EmulatorSession.screenLayoutName(value))
                                        .foregroundColor(.primary)
                                    Spacer()
                                    if value == option.current {
                                        Image(systemName: "checkmark").foregroundColor(Theme.accent)
                                    }
                                }
                            }
                        }
                    }

                    Section(
                        header: Text("Tự đổi theo hướng xoay"),
                        footer: Text("Mỗi khi xoay máy, game dùng bố cục bạn chọn cho hướng đó. Ví dụ xoay ngang thì hai màn hình nằm cạnh nhau.")
                    ) {
                        Picker("Khi cầm dọc", selection: $portraitLayout) {
                            Text("Không đổi").tag("")
                            ForEach(option.values, id: \.self) { Text(EmulatorSession.screenLayoutName($0)).tag($0) }
                        }
                        Picker("Khi xoay ngang", selection: $landscapeLayout) {
                            Text("Không đổi").tag("")
                            ForEach(option.values, id: \.self) { Text(EmulatorSession.screenLayoutName($0)).tag($0) }
                        }
                    }
                }

                Section(
                    header: Text("Kích thước hình"),
                    footer: Text("Kéo để thu nhỏ hoặc phóng to hình. Trên 100% hình sẽ bị cắt mép nếu vượt khung.")
                ) {
                    scaleRow("Khi cầm dọc", value: $scalePortrait)
                    scaleRow("Khi xoay ngang", value: $scaleLandscape)
                }
            }
            .navigationTitle(option == nil ? LocalizedStringKey("Kích thước hình") : LocalizedStringKey("Màn hình DS"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { option = session.screenLayoutOption() }
    }

    private func scaleRow(_ title: LocalizedStringKey, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .foregroundColor(.secondary)
                Button("Đặt lại") { value.wrappedValue = 1 }
                    .buttonStyle(.borderless)
                    .disabled(abs(value.wrappedValue - 1) < 0.01)
            }
            Slider(value: value, in: 0.5...1.4, step: 0.05)
        }
    }
}
