import Foundation

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var games: [Game] = []

    func refresh() {
        Paths.ensure()
        var result: [Game] = []
        if let enumerator = FileManager.default.enumerator(
            at: Paths.roms,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                if let system = GameSystem.detect(url) {
                    result.append(Game(url: url, system: system))
                }
            }
        }
        games = result.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func games(for system: GameSystem) -> [Game] {
        games.filter { $0.system == system }
    }

    struct ImportResult {
        var roms = 0
        var saves = 0
        var skipped: [String] = []
    }

    /// Copies picked files: ROMs go to roms/, battery saves (.srm/.sav) go to saves/ as .srm.
    func importFiles(_ urls: [URL]) -> ImportResult {
        Paths.ensure()
        var result = ImportResult()
        let fm = FileManager.default
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            let ext = url.pathExtension.lowercased()
            let destination: URL
            let isSave = ext == "srm" || ext == "sav"
            if isSave {
                let name = url.deletingPathExtension().lastPathComponent + ".srm"
                destination = Paths.saves.appendingPathComponent(name)
            } else if GameSystem.detect(url) != nil {
                destination = Paths.roms.appendingPathComponent(url.lastPathComponent)
            } else {
                result.skipped.append(url.lastPathComponent)
                continue
            }

            do {
                if fm.fileExists(atPath: destination.path) {
                    try fm.removeItem(at: destination)
                }
                try fm.copyItem(at: url, to: destination)
                if isSave {
                    result.saves += 1
                } else {
                    result.roms += 1
                }
            } catch {
                result.skipped.append(url.lastPathComponent)
            }
        }
        refresh()
        return result
    }

    func delete(_ game: Game) {
        try? FileManager.default.removeItem(at: game.url)
        refresh()
    }
}
