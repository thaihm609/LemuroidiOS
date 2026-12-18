import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct ProviderBox: Identifiable {
    let provider: CloudProvider
    var id: String { provider.name }
}

private enum BackupSheet: Identifiable {
    case share(URL)
    case restore

    var id: String {
        switch self {
        case let .share(url): return url.path
        case .restore: return "restore"
        }
    }
}

private enum PendingDirection: Identifiable {
    case keepLocal, keepRemote
    var id: Int { self == .keepLocal ? 0 : 1 }
}

@MainActor
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var sync = SyncManager.shared
    @AppStorage("smoothVideo") private var smoothVideo = false
    @AppStorage("lcdVideo") private var lcdVideo = false
    @AppStorage("autoSaveState") private var autoSaveState = true
    @AppStorage(FastForward.speedKey) private var fastForwardSpeed = FastForward.defaultSpeed
    @AppStorage(AppLanguage.storageKey) private var appLanguage = AppLanguage.system.rawValue
    @State private var login: ProviderBox?
    @State private var pending: PendingDirection?
    @State private var backupSheet: BackupSheet?
    @State private var backupStatus = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Ngôn ngữ")) {
                    Picker("Ngôn ngữ giao diện", selection: $appLanguage) {
                        ForEach(AppLanguage.allCases) { language in
                            Text(language.displayName).tag(language.rawValue)
                        }
                    }
                    NavigationLink("Dịch trong game") {
                        TranslationSettingsView()
                    }
                }

                Section(
                    header: Text("Đồng bộ save"),
                    footer: Text("Đồng bộ save trong game (saves, file .srm) và save state (states) với cùng tài khoản Lemuroid trên Android. Google Drive chỉ đồng bộ saves. Tự đồng bộ chạy khi mở app và khi thoát game; bản sửa sau cùng sẽ được giữ.")
                ) {
                    providerRow(sync.googleDrive)
                    providerRow(sync.oneDrive)
                    Toggle("Tự đồng bộ", isOn: $sync.autoSync)
                    Button("Đồng bộ ngay") { sync.sync(.newest) }
                        .disabled(!sync.hasAccount || sync.isSyncing)
                    Button("Đồng bộ, giữ bản trên máy này") { pending = .keepLocal }
                        .disabled(!sync.hasAccount || sync.isSyncing)
                    Button("Đồng bộ, giữ bản trên đám mây") { pending = .keepRemote }
                        .disabled(!sync.hasAccount || sync.isSyncing)
                    if sync.isSyncing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Đang đồng bộ…")
                        }
                    } else if !sync.status.isEmpty {
                        Text(sync.status)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    if !sync.log.isEmpty {
                        NavigationLink("Chi tiết các lần đồng bộ") {
                            List(Array(sync.log.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundColor(line.hasPrefix(" ") ? .secondary : .primary)
                            }
                            .navigationTitle("Nhật ký đồng bộ")
                        }
                    }
                }

                Section(
                    header: Text("Sao lưu save"),
                    footer: Text("Một file .zip gồm saves, states và state-previews, cùng cấu trúc với Lemuroid Android.")
                ) {
                    Button("Xuất toàn bộ save (.zip)") {
                        do {
                            backupSheet = .share(try SaveTransfer.makeBackupZip())
                        } catch {
                            backupStatus = error.localizedDescription
                        }
                    }
                    Button("Khôi phục từ file .zip") { backupSheet = .restore }
                    if !backupStatus.isEmpty {
                        Text(backupStatus)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

                Section(
                    header: Text("Lưu tự động"),
                    footer: Text("Giống Lemuroid Android: khi thoát game, app lưu một save state và lần sau mở game sẽ chơi tiếp từ đó. Muốn chơi lại từ save trong game, dùng Khởi động lại trong menu.")
                ) {
                    Toggle("Tự lưu và chơi tiếp", isOn: $autoSaveState)
                }

                Section(
                    header: Text("Tăng tốc"),
                    footer: Text("Tốc độ khi bật tăng tốc. Game nặng (DS, arcade) nên để 1,5× hoặc 2× để không bị khựng hình.")
                ) {
                    Picker("Tốc độ", selection: $fastForwardSpeed) {
                        ForEach(FastForward.speeds, id: \.self) { speed in
                            Text(FastForward.name(speed)).tag(speed)
                        }
                    }
                }

                Section(header: Text("Điều khiển")) {
                    NavigationLink("Map phím tay cầm / bàn phím") {
                        ControlsSettingsView()
                    }
                }

                Section(header: Text("Hình ảnh")) {
                    Toggle("Hình mịn (lọc làm mượt)", isOn: $smoothVideo)
                    Toggle("Hình LCD (lưới điểm ảnh như màn hình máy cầm tay)", isOn: $lcdVideo)
                }

                Section(header: Text("Thư mục")) {
                    Text("App Tệp → Trên iPhone → Lemuroid: roms (game), saves (.srm), states và state-previews (save state), system (BIOS).")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .sheet(item: $backupSheet) { item in
                switch item {
                case let .share(url):
                    ShareSheet(items: [url]).ignoresSafeArea()
                case .restore:
                    DocumentPicker(types: [.zip], asCopy: true) { urls in
                        guard let url = urls.first else { return }
                        do {
                            let count = try SaveTransfer.restoreBackup(url)
                            backupStatus = "Đã khôi phục \(count) file."
                        } catch {
                            backupStatus = "Không khôi phục được: \(error.localizedDescription)"
                        }
                    }
                    .ignoresSafeArea()
                }
            }
            .navigationTitle("Cài đặt")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(item: $login) { box in
            DeviceLoginView(provider: box.provider)
        }
        .alert(item: $pending) { direction in
            let keepLocal = direction == .keepLocal
            return Alert(
                title: Text(L(keepLocal ? "Giữ bản trên máy này?" : "Giữ bản trên đám mây?")),
                message: Text(
                    L(
                        keepLocal
                            ? "File save nào khác nhau sẽ lấy bản trên iPhone này ghi đè lên đám mây."
                            : "File save nào khác nhau sẽ lấy bản trên đám mây ghi đè lên iPhone này."
                    )
                ),
                primaryButton: .destructive(Text("Đồng bộ")) {
                    sync.sync(keepLocal ? .preferLocal : .preferRemote)
                },
                secondaryButton: .cancel(Text("Huỷ"))
            )
        }
    }

    @ViewBuilder
    private func providerRow(_ provider: CloudProvider) -> some View {
        let _ = sync.accountsRevision
        if !provider.isAvailable {
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.name)
                Text("Bản build chưa có mã ứng dụng (xem README).")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } else if provider.isSignedIn {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.name)
                    Text(provider.accountName ?? L("Đã kết nối"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Đăng xuất") {
                    provider.signOut()
                    sync.accountsChanged()
                }
                .foregroundColor(.red)
                .buttonStyle(.borderless)
            }
        } else {
            Button("Kết nối \(provider.name)") {
                login = ProviderBox(provider: provider)
            }
        }
    }
}

/// Device code sign-in: shows a short code to type on the provider's sign-in page.
struct DeviceLoginView: View {
    let provider: CloudProvider

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var code: DeviceCodeInfo?
    @State private var message = L("Đang lấy mã đăng nhập…")
    @State private var copied = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                if let code {
                    Text("1. Bấm nút bên dưới: mã sẽ được sao chép và trang đăng nhập \(provider.name) sẽ mở.\n2. Dán mã, đăng nhập rồi đồng ý cấp quyền.\n3. Quay lại app, việc kết nối sẽ tự hoàn tất.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Text(code.userCode)
                        .font(.system(size: 34, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = code.userCode
                        copied = true
                        if let url = URL(string: code.verificationURL) { openURL(url) }
                    } label: {
                        Label(L(copied ? "Đã sao chép – mở lại trang" : "Sao chép mã và mở trang đăng nhập"),
                              systemImage: "safari")
                    }
                    .buttonStyle(.borderedProminent)
                    Text(code.verificationURL)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                HStack(spacing: 8) {
                    if code != nil { ProgressView() }
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(24)
            .navigationTitle("Kết nối \(provider.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { dismiss() }
                }
            }
        }
        .onAppear(perform: begin)
        .onDisappear { task?.cancel() }
    }

    private func begin() {
        guard task == nil else { return }
        task = Task { @MainActor in
            do {
                let info = try await provider.requestDeviceCode()
                code = info
                message = L("Đang chờ bạn đăng nhập…")
                var interval = UInt64(max(info.interval, 1))
                let deadline = Date().addingTimeInterval(TimeInterval(info.expiresIn))
                while !Task.isCancelled && Date() < deadline {
                    try await Task.sleep(nanoseconds: interval * 1_000_000_000)
                    switch await provider.poll(info) {
                    case .pending:
                        continue
                    case .slowDown:
                        interval += 5
                    case .success:
                        SyncManager.shared.accountsChanged()
                        SyncManager.shared.sync(.newest)
                        dismiss()
                        return
                    case .expired:
                        message = L("Mã đã hết hạn, hãy đóng và thử lại.")
                        return
                    case let .failure(error):
                        message = L("Lỗi: %@", "\(error)")
                        return
                    }
                }
                if !Task.isCancelled { message = L("Mã đã hết hạn, hãy đóng và thử lại.") }
            } catch is CancellationError {
                return
            } catch {
                message = L("Lỗi: %@", error.localizedDescription)
            }
        }
    }
}
