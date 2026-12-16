import Foundation

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var games: [Game] = []
    /// Folders picked by the user (anywhere in Files); their games are opened in place.
    @Published private(set) var folders: [URL] = []

    private static let foldersKey = "linkedFolders"
    private var accessing: [URL] = []
    private var scanID = 0

    init() {
        loadFolders()
    }

    // MARK: Scan

    func refresh() {
        Paths.ensure()
        let sources: [(url: URL, external: Bool)] = [(Paths.roms, false)] + folders.map { ($0, true) }
        scanID += 1
        let id = scanID
        Task.detached(priority: .userInitiated) { [weak self] in
            let found = LibraryStore.scan(sources)
            await self?.finishScan(found, id: id)
        }
    }

    private func finishScan(_ found: [Game], id: Int) {
        guard id == scanID else { return }
        SaveNameMigration.run(found)
        games = found
    }

    nonisolated static func scan(_ sources: [(url: URL, external: Bool)]) -> [Game] {
        var result: [Game] = []
        var seen = Set<String>()
        for source in sources {
            if source.external {
                // Ask the provider for the folder first so cloud folders list their files.
                var error: NSError?
                NSFileCoordinator(filePresenter: nil).coordinate(
                    readingItemAt: source.url, options: [.withoutChanges], error: &error
                ) { _ in }
            }
            guard let enumerator = FileManager.default.enumerator(
                at: source.url,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in enumerator {
                guard seen.insert(url.standardizedFileURL.path).inserted else { continue }
                if GameSystem.isArcadeBios(url) {
                    GameSystem.installArcadeBios(url)
                    continue
                }
                guard let found = GameSystem.detectGame(url)
                else { continue }
                result.append(Game(
                    url: url,
                    system: found.system,
                    archiveEntry: found.entry,
                    isExternal: source.external,
                    namedByEntry: found.namedByEntry
                ))
            }
        }
        return result.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func games(for system: GameSystem) -> [Game] {
        games.filter { $0.system == system }
    }

    // MARK: Linked folders

    private func loadFolders() {
        accessing.forEach { $0.stopAccessingSecurityScopedResource() }
        accessing.removeAll()
        var urls: [URL] = []
        var bookmarks: [Data] = []
        for data in UserDefaults.standard.array(forKey: Self.foldersKey) as? [Data] ?? [] {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            else { continue }
            // Keep access open for the whole app run: the core reads the ROM by path.
            if url.startAccessingSecurityScopedResource() { accessing.append(url) }
            if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                bookmarks.append(fresh)
            } else {
                bookmarks.append(data)
            }
            urls.append(url)
        }
        UserDefaults.standard.set(bookmarks, forKey: Self.foldersKey)
        folders = urls
    }

    /// Returns an error message, or nil on success.
    func addFolder(_ url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if folders.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) {
            return nil
        }
        do {
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            var bookmarks = UserDefaults.standard.array(forKey: Self.foldersKey) as? [Data] ?? []
            bookmarks.append(data)
            UserDefaults.standard.set(bookmarks, forKey: Self.foldersKey)
        } catch {
            return L("Không lưu được quyền truy cập thư mục: %@", error.localizedDescription)
        }
        loadFolders()
        refresh()
        return nil
    }

    func removeFolders(at offsets: IndexSet) {
        var bookmarks = UserDefaults.standard.array(forKey: Self.foldersKey) as? [Data] ?? []
        // loadFolders keeps bookmarks and folders in the same order.
        for index in offsets.sorted(by: >) where index < bookmarks.count {
            bookmarks.remove(at: index)
        }
        UserDefaults.standard.set(bookmarks, forKey: Self.foldersKey)
        loadFolders()
        refresh()
    }

    // MARK: Import

    struct ImportResult {
        var roms = 0
        var saves = 0
        var bios = 0
        var skipped: [String] = []
        /// Games whose save was replaced: sync them so the new save reaches the cloud.
        var savedGames: [Game] = []
    }

    /// Copies picked files: ROMs (and zipped ROMs) go to roms/, battery saves (.srm/.sav) go to saves/ as .srm.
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
            if GameSystem.isArcadeBios(url) {
                if GameSystem.installArcadeBios(url) {
                    result.bios += 1
                } else {
                    result.skipped.append(url.lastPathComponent)
                }
                continue
            }
            if isSave {
                let name = url.deletingPathExtension().lastPathComponent + ".srm"
                destination = Paths.saves.appendingPathComponent(name)
            } else if GameSystem.detectGame(url) != nil {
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
                    // Newest now, or the next sync would bring the older cloud copy back.
                    LocalFiles.setModified(destination, Date())
                    for game in games where game.saveURL.standardizedFileURL == destination.standardizedFileURL {
                        SaveTransfer.setAsideAutoState(for: game)
                        result.savedGames.append(game)
                    }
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
        guard !game.isExternal else { return }
        try? FileManager.default.removeItem(at: game.url)
        refresh()
    }
}
