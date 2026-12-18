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
    /// Games whose own files are being synced right after they were played (Game.id).
    @Published private(set) var syncingGames: Set<String> = []
    @Published private(set) var status = ""
    /// Files moved by the last syncs, newest first (Settings > Chi tiết).
    @Published private(set) var log: [String] = []
    @Published private(set) var lastSync: Date?
    /// Bumped after sign-in / sign-out so views re-read the provider state.
    @Published private(set) var accountsRevision = 0
    @Published var autoSync: Bool {
        didSet { UserDefaults.standard.set(autoSync, forKey: "autoSync") }
    }

    private var lastAutoSync = Date.distantPast
    /// A sync was asked for while one was running (e.g. after a game): run again when it ends.
    private var syncAgain = false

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
        guard autoSync, hasAccount else { return }
        if isSyncing {
            if force { syncAgain = true }
            return
        }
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
            // Old-name copies (zip name) left in the cloud by earlier versions: remove them first, or
            // this sync would bring them back.
            await SaveNameMigration.deletePendingFromCloud(active)
            for provider in active {
                do {
                    var stats = SyncStats()
                    for folder in Self.folders where provider.syncsStates || !folder.isState {
                        let result = try await provider.sync(
                            localFolder: folder.local,
                            remoteFolder: folder.remote,
                            direction: direction,
                            include: Self.filter(folder)
                        )
                        stats.add(result)
                    }
                    self.appendLog(stats.log, title: "Đồng bộ toàn bộ (\(provider.name))")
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

    /// Syncs only the files of one game (its save, states and screenshots), right after it was played.
    /// Quick: only that game's files and its core's state folder are looked at. The game cannot be
    /// started again until this ends; other games can.
    func syncGame(_ game: Game) {
        guard autoSync, hasAccount, !syncingGames.contains(game.id) else { return }
        syncingGames.insert(game.id)

        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "game-sync") {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }

        let save = game.saveRelativePath
        let statePrefix = "\(game.system.stateFolder)/\(game.fileName)."
        let stateFolder = "\(game.system.stateFolder)/_"
        let active = providers.filter { $0.isAvailable && $0.isSignedIn }
        Task {
            Paths.ensure()
            // The game screen writes the last save and the auto state when it closes: wait for it.
            for _ in 0..<50 where PlayingGameFiles.shared.contains(game.saveURL) {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            // An auto state set aside by an imported save must go from the cloud before this sync.
            await SaveNameMigration.deletePendingFromCloud(active)
            var failed: String?
            var total = SyncStats()
            for provider in active {
                for folder in Self.folders where provider.syncsStates || !folder.isState {
                    let include: (String) -> Bool = folder.isState
                        ? { $0 == stateFolder || $0.hasPrefix(statePrefix) }
                        : { $0 == save }
                    do {
                        let stats = try await provider.sync(
                            localFolder: folder.local,
                            remoteFolder: folder.remote,
                            direction: .newest,
                            include: include
                        )
                        total.add(stats)
                        if stats.failed > 0, failed == nil { failed = stats.firstError }
                    } catch {
                        if failed == nil { failed = error.localizedDescription }
                    }
                }
            }
            self.syncingGames.remove(game.id)
            self.appendLog(total.log, title: game.title)
            let now = Date()
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            var line = "\(game.title): ↑\(total.uploaded) ↓\(total.downloaded)"
            if let failed { line += ", lỗi (\(failed))" }
            self.status = "Lần cuối: \(formatter.string(from: now))\n" + line
            if failed == nil {
                self.lastSync = now
                UserDefaults.standard.set(now, forKey: "lastSync")
            }
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
            }
        }
    }

    /// Deletes a game's battery save (and, with `states`, its save states and screenshots) on this
    /// device and in every connected cloud account. The cloud goes first: if it cannot be reached
    /// nothing is deleted, otherwise the next sync would bring the files back.
    func deleteSaves(of game: Game, states: Bool) async throws {
        var targets: [(remote: String, local: URL, paths: [String])] = [
            ("saves", Paths.saves, [game.saveRelativePath]),
        ]
        if states {
            let core = game.system.stateFolder
            var statePaths: [String] = []
            var previewPaths: [String] = []
            for slot in [Game.autoSlot] + Array(Game.stateSlots) {
                let name = slot == Game.autoSlot ? "\(game.fileName).state" : "\(game.fileName).slot\(slot)"
                statePaths += ["\(core)/\(name)", "\(core)/\(name).metadata"]
                if slot != Game.autoSlot {
                    previewPaths.append("\(core)/\(game.fileName).slot\(slot).jpg")
                }
            }
            targets.append(("states", Paths.states, statePaths))
            targets.append(("state-previews", Paths.statePreviews, previewPaths))
        }
        for provider in providers where provider.isAvailable && provider.isSignedIn {
            for target in targets where provider.syncsStates || target.remote == "saves" {
                try await provider.delete(remoteFolder: target.remote, paths: target.paths)
            }
        }
        let fm = FileManager.default
        for target in targets {
            for path in target.paths {
                try? fm.removeItem(at: target.local.appendingPathComponent(path))
            }
        }
    }

    /// Deletes one save state slot (state, metadata and screenshot) here and in the cloud accounts.
    /// Cloud first, like `deleteSaves`, so the next sync does not bring it back.
    func deleteState(of game: Game, slot: Int) async throws {
        let core = game.system.stateFolder
        let name = slot == Game.autoSlot ? "\(game.fileName).state" : "\(game.fileName).slot\(slot)"
        var targets: [(remote: String, local: URL, paths: [String])] = [
            ("states", Paths.states, ["\(core)/\(name)", "\(core)/\(name).metadata"]),
        ]
        if slot != Game.autoSlot {
            targets.append(("state-previews", Paths.statePreviews, ["\(core)/\(game.fileName).slot\(slot).jpg"]))
        }
        for provider in providers where provider.isAvailable && provider.isSignedIn && provider.syncsStates {
            for target in targets {
                try await provider.delete(remoteFolder: target.remote, paths: target.paths)
            }
        }
        let fm = FileManager.default
        for target in targets {
            for path in target.paths {
                try? fm.removeItem(at: target.local.appendingPathComponent(path))
            }
        }
    }

    private func appendLog(_ lines: [String], title: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let header = "\(formatter.string(from: Date())) · \(title): " + (lines.isEmpty ? "không có gì thay đổi" : "\(lines.count) file")
        log = Array(([header] + lines.map { "   " + $0 } + log).prefix(200))
    }

    nonisolated private static let folders: [(remote: String, local: URL, isState: Bool)] = [
        ("saves", Paths.saves, false),
        ("states", Paths.states, true),
        ("state-previews", Paths.statePreviews, true),
    ]

    /// Paths a sync looks at: states of the cores this app has, and nothing the game being played owns.
    nonisolated private static func filter(_ folder: (remote: String, local: URL, isState: Bool)) -> (String) -> Bool {
        { path in
            if folder.isState && !isStateOfShippedCore(path) { return false }
            return !PlayingGameFiles.shared.contains(folder.local.appendingPathComponent(path))
        }
    }

    /// "<core>/<file>" for a core this app has; Android may also keep states of other cores.
    nonisolated private static func isStateOfShippedCore(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.count >= 2 && GameSystem.stateFolders.contains(String(parts[0]))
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
        if syncAgain {
            syncAgain = false
            lastAutoSync = Date()
            sync(.newest)
        }
    }
}

/// Save, save states and screenshots of the game being played. Syncs leave them alone until the game
/// ends, so a game can start while a sync is still running.
final class PlayingGameFiles: @unchecked Sendable {
    static let shared = PlayingGameFiles()

    private let lock = NSLock()
    private var exact: Set<String> = []
    private var prefixes: [String] = []

    func set(_ game: Game?) {
        lock.lock()
        defer { lock.unlock() }
        guard let game else {
            exact = []
            prefixes = []
            return
        }
        exact = [game.saveURL.standardizedFileURL.path]
        let core = game.system.stateFolder
        prefixes = [
            Paths.states.appendingPathComponent(core).appendingPathComponent(game.fileName).standardizedFileURL.path + ".",
            Paths.statePreviews.appendingPathComponent(core).appendingPathComponent(game.fileName).standardizedFileURL.path + ".",
        ]
    }

    func contains(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        return exact.contains(path) || prefixes.contains { path.hasPrefix($0) }
    }
}
