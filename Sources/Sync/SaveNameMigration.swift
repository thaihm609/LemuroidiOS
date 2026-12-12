import Foundation

/// Versions before this one named the saves and states of a zipped console game after the zip
/// ("Game (USA).zip" -> "Game (USA).srm", "Game (USA).zip.slot1"). Lemuroid Android names them after
/// the ROM inside the zip ("Game.gba" -> "Game.srm", "Game.gba.slot1"). This moves the old files to
/// the Android names (the newer copy wins when both exist; the other goes to backups/) and removes
/// the old names from the cloud so syncs do not bring them back.
enum SaveNameMigration {
    private static let pendingKey = "saveNameMigration.pendingCloudDeletes"

    private struct Move {
        let remoteFolder: String
        let local: URL
        let old: String
        let new: String
    }

    static func run(_ games: [Game]) {
        var pending = Set(UserDefaults.standard.stringArray(forKey: pendingKey) ?? [])
        let before = pending.count
        let fm = FileManager.default
        for game in games {
            guard let oldFileName = game.legacyZipFileName else { continue }
            for move in moves(game, oldFileName: oldFileName) where move.old != move.new {
                let oldURL = move.local.appendingPathComponent(move.old)
                let newURL = move.local.appendingPathComponent(move.new)
                guard fm.fileExists(atPath: oldURL.path) else { continue }
                if fm.fileExists(atPath: newURL.path) {
                    // Both exist: keep the newer one under the new name, the other in backups/.
                    let loser = modified(oldURL) > modified(newURL) ? newURL : oldURL
                    let keep = SaveTransfer.backups
                        .appendingPathComponent("tên cũ", isDirectory: true)
                        .appendingPathComponent(move.remoteFolder, isDirectory: true)
                        .appendingPathComponent(loser == oldURL ? move.old : move.new)
                    try? fm.createDirectory(at: keep.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.removeItem(at: keep)
                    try? fm.moveItem(at: loser, to: keep)
                    if loser == newURL {
                        try? fm.moveItem(at: oldURL, to: newURL)
                    }
                } else {
                    try? fm.createDirectory(at: newURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.moveItem(at: oldURL, to: newURL)
                }
                pending.insert("\(move.remoteFolder)|\(move.old)")
            }
        }
        if pending.count != before {
            UserDefaults.standard.set(Array(pending), forKey: pendingKey)
        }
    }

    /// Queues a file to be removed from every account at the next sync (also used when an imported
    /// save sets the old auto state aside).
    static func queueCloudDelete(folder: String, path: String) {
        var pending = Set(UserDefaults.standard.stringArray(forKey: pendingKey) ?? [])
        pending.insert("\(folder)|\(path)")
        UserDefaults.standard.set(Array(pending), forKey: pendingKey)
    }

    /// Deletes the old names from every account. Kept for the next sync when the cloud cannot be reached.
    static func deletePendingFromCloud(_ providers: [CloudProvider]) async {
        let pending = UserDefaults.standard.stringArray(forKey: pendingKey) ?? []
        guard !pending.isEmpty, !providers.isEmpty else { return }
        var byFolder: [String: [String]] = [:]
        for item in pending {
            let parts = item.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            byFolder[parts[0], default: []].append(parts[1])
        }
        var done = true
        for provider in providers {
            for (folder, paths) in byFolder where provider.syncsStates || folder == "saves" {
                do {
                    try await provider.delete(remoteFolder: folder, paths: paths)
                } catch {
                    done = false
                }
            }
        }
        if done {
            let still = Set(UserDefaults.standard.stringArray(forKey: pendingKey) ?? []).subtracting(pending)
            UserDefaults.standard.set(Array(still), forKey: pendingKey)
        }
    }

    private static func moves(_ game: Game, oldFileName: String) -> [Move] {
        let core = game.system.stateFolder
        let oldBase = (oldFileName as NSString).deletingPathExtension
        var result = [Move(remoteFolder: "saves", local: Paths.saves, old: oldBase + ".srm", new: game.saveRelativePath)]
        for suffix in [".state"] + Game.stateSlots.map({ ".slot\($0)" }) {
            for extra in ["", ".metadata"] {
                result.append(Move(
                    remoteFolder: "states",
                    local: Paths.states,
                    old: "\(core)/\(oldFileName)\(suffix)\(extra)",
                    new: "\(core)/\(game.fileName)\(suffix)\(extra)"
                ))
            }
        }
        for slot in Game.stateSlots {
            result.append(Move(
                remoteFolder: "state-previews",
                local: Paths.statePreviews,
                old: "\(core)/\(oldFileName).slot\(slot).jpg",
                new: "\(core)/\(game.fileName).slot\(slot).jpg"
            ))
        }
        return result
    }

    private static func modified(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
    }
}
