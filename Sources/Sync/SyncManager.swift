import Foundation
import UIKit

/// Syncs battery saves ("saves") and, where the provider keeps folders, save states
/// ("states", "state-previews") with every connected cloud account, in Lemuroid Android's layout.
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
        status = "Đang đồng bộ…"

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
                    var stats = SyncStats()
                    for folder in Self.folders where provider.syncsStates || !folder.isState {
                        let result = try await provider.sync(
                            localFolder: folder.local,
                            remoteFolder: folder.remote,
                            direction: direction,
                            include: folder.isState ? Self.isStateOfShippedCore : nil
                        )
                        stats.add(result)
                    }
                    var line = "\(provider.name): ↑\(stats.uploaded) ↓\(stats.downloaded)"
                    if stats.failed > 0 {
                        line += ", lỗi \(stats.failed) (\(stats.firstError ?? ""))"
                    }
                    lines.append(line)
                } catch {
                    lines.append("\(provider.name): \(error.localizedDescription)")
                }
            }
            self.finish(lines, backgroundTask)
        }
    }

    nonisolated private static let folders: [(remote: String, local: URL, isState: Bool)] = [
        ("saves", Paths.saves, false),
        ("states", Paths.states, true),
        ("state-previews", Paths.statePreviews, true),
    ]

    /// "<core>/<file>" for a core this app has; Android may also keep states of other cores.
    nonisolated private static func isStateOfShippedCore(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.count == 2 && GameSystem.stateFolders.contains(String(parts[0]))
    }

    private func finish(_ lines: [String], _ backgroundTask: UIBackgroundTaskIdentifier) {
        let now = Date()
        lastSync = now
        UserDefaults.standard.set(now, forKey: "lastSync")
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        status = (["Lần cuối: \(formatter.string(from: now))"] + lines).joined(separator: "\n")
        isSyncing = false
        accountsChanged()  // a token may have been revoked during the sync
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
        }
    }
}
