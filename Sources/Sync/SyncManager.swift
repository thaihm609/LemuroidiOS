import Foundation
import UIKit

/// Runs the battery save sync (folder "saves") with every connected cloud account.
@MainActor
final class SyncManager: ObservableObject {
    static let shared = SyncManager()

    let googleDrive = GoogleDriveProvider()
    let oneDrive = OneDriveProvider()

    var providers: [CloudProvider] { [googleDrive, oneDrive] }

    @Published private(set) var isSyncing = false
    @Published private(set) var status = ""
    @Published private(set) var lastSync: Date?
    /// Bumped after sign-in / sign-out so views re-read the provider state.
    @Published private(set) var accountsRevision = 0
    @Published var autoSync: Bool {
        didSet { UserDefaults.standard.set(autoSync, forKey: "autoSync") }
    }

    private var lastAutoSync = Date.distantPast

    private init() {
        autoSync = UserDefaults.standard.object(forKey: "autoSync") as? Bool ?? true
        lastSync = UserDefaults.standard.object(forKey: "lastSync") as? Date
    }

    var hasAccount: Bool {
        providers.contains { $0.isAvailable && $0.isSignedIn }
    }

    func accountsChanged() {
        accountsRevision += 1
    }

    /// Automatic sync (newest copy wins). `force` skips the one-minute throttle (e.g. after a game).
    func autoSyncIfEnabled(force: Bool = false) {
        guard autoSync, hasAccount, !isSyncing else { return }
        guard force || Date().timeIntervalSince(lastAutoSync) > 60 else { return }
        lastAutoSync = Date()
        sync(.newest)
    }

    func sync(_ direction: SyncDirection) {
        guard !isSyncing, hasAccount else { return }
        isSyncing = true
        status = L("Đang đồng bộ…")

        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "save-sync") {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }

        let active = providers.filter { $0.isAvailable && $0.isSignedIn }
        Task {
            Paths.ensure()
            var lines: [String] = []
            for provider in active {
                do {
                    let stats = try await provider.sync(
                        localFolder: Paths.saves,
                        remoteFolder: "saves",
                        direction: direction
                    )
                    var line = "\(provider.name): ↑\(stats.uploaded) ↓\(stats.downloaded)"
                    if stats.failed > 0 {
                        line += L(", lỗi %lld (%@)", stats.failed, stats.firstError ?? "")
                    }
                    lines.append(line)
                } catch {
                    lines.append("\(provider.name): \(error.localizedDescription)")
                }
            }
            self.finish(lines, backgroundTask)
        }
    }

    private func finish(_ lines: [String], _ backgroundTask: UIBackgroundTaskIdentifier) {
        let now = Date()
        lastSync = now
        UserDefaults.standard.set(now, forKey: "lastSync")
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        status = ([L("Lần cuối: %@", formatter.string(from: now))] + lines).joined(separator: "\n")
        isSyncing = false
        accountsChanged()  // a token may have been revoked during the sync
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
        }
    }
}
