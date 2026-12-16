import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var sync = SyncManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var activeSheet: LibrarySheet?
    /// nil = every system.
    @State private var systemFilter: GameSystem?
    @State private var showSettings = false
    @State private var playing: Game?
    /// The game that was open last: synced on its own as soon as it is closed.
    @State private var lastPlayed: Game?
    @State private var importMessage: String?
    @State private var deletingSavesOf: Game?
    @State private var query = ""
    /// Section titles folded by the user (kept between launches), "|"-separated.
    @AppStorage("collapsedSections") private var collapsedSections = ""
    @State private var recentPaths: [String] = RecentGames.paths()
    /// Read only so the library redraws (and re-reads its translated strings) when the language changes.
    @AppStorage(AppLanguage.storageKey) private var appLanguage = AppLanguage.system.rawValue

    var body: some View {
        NavigationView {
            ZStack {
                Theme.background.ignoresSafeArea()
                if library.games.isEmpty && library.folders.isEmpty {
                    emptyState
                } else {
                    content
                }
            }
            .navigationTitle("Lemuroid")
            .searchable(text: $query, prompt: "Tìm game")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 14) {
                        if sync.isSyncing {
                            ProgressView()
                        } else if sync.hasAccount {
                            Button {
                                sync.sync(.newest)
                            } label: {
                                Image(systemName: "arrow.triangle.2.circlepath.icloud.fill")
                            }
                        }
                        addMenu
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .onAppear {
            library.refresh()
            sync.autoSyncIfEnabled()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active && playing == nil {
                library.refresh()
                sync.autoSyncIfEnabled()
            }
        }
        .onChange(of: sync.isSyncing) { syncing in
            if !syncing { library.refresh() }
        }
        .confirmationDialog(
            "Xoá save của \(deletingSavesOf?.title ?? "")?",
            isPresented: Binding(get: { deletingSavesOf != nil }, set: { if !$0 { deletingSavesOf = nil } }),
            titleVisibility: .visible,
            presenting: deletingSavesOf
        ) { game in
            Button("Chỉ xoá save game (.srm)", role: .destructive) { deleteSaves(game, states: false) }
            Button("Xoá save và cả save state", role: .destructive) { deleteSaves(game, states: true) }
            Button("Huỷ", role: .cancel) {}
        } message: { _ in
            Text(sync.hasAccount
                ? "Xoá trên iPhone và trên đám mây (máy Android cũng sẽ mất bản này). Không hoàn tác được."
                : "Xoá trên iPhone. Không hoàn tác được.")
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(item: $activeSheet) { item in
            sheetContent(item)
        }
        .alert(
            "Thông báo",
            isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importMessage ?? "")
        }
        .fullScreenCover(item: $playing, onDismiss: {
            recentPaths = RecentGames.paths()
            library.refresh()
            // Only the game just played is synced (quick); it opens again once that is done.
            if let lastPlayed { sync.syncGame(lastPlayed) }
        }) { game in
            GameScreen(game: game)
        }
    }

    // MARK: Toolbar

    private var addMenu: some View {
        Menu {
            Button {
                openPicker(folder: true)
            } label: {
                Label("Liên kết thư mục game", systemImage: "folder.badge.plus")
            }
            Button {
                openPicker(folder: false)
            } label: {
                Label("Chép file game / save vào app", systemImage: "doc.badge.plus")
            }
            Divider()
            Button {
                library.refresh()
            } label: {
                Label("Quét lại thư viện", systemImage: "arrow.clockwise")
            }
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 20))
        }
    }

    private func openPicker(folder: Bool) {
        activeSheet = folder ? .linkFolder : .importFiles
    }

    @ViewBuilder
    private func sheetContent(_ item: LibrarySheet) -> some View {
        switch item {
        case .linkFolder:
            DocumentPicker(types: [.folder]) { urls in
                if let url = urls.first, let error = library.addFolder(url) { importMessage = error }
            }
            .ignoresSafeArea()
        case .importFiles:
            DocumentPicker(types: [.item], multiple: true, asCopy: true) { urls in
                let summary = library.importFiles(urls)
                summary.savedGames.forEach { sync.syncGame($0) }
                var lines = ["Đã thêm \(summary.roms) game, \(summary.saves) file save."]
                if summary.bios > 0 {
                    lines.append("Đã cài \(summary.bios) file BIOS arcade (như neogeo.zip).")
                }
                if !summary.skipped.isEmpty {
                    lines.append("Bỏ qua: " + summary.skipped.joined(separator: ", "))
                }
                importMessage = lines.joined(separator: "\n")
            }
            .ignoresSafeArea()
        case let .importSave(game):
            DocumentPicker(types: [.item], asCopy: true) { urls in
                guard let url = urls.first else { return }
                do {
                    try SaveTransfer.importSave(url, for: game)
                    importMessage = "Đã nhập save cho \(game.title). Lần mở tới game chạy từ save này (không tiếp tục từ bản tự lưu cũ)."
                    library.refresh()
                    sync.syncGame(game)
                } catch {
                    importMessage = "Không nhập được save: \(error.localizedDescription)"
                }
            }
            .ignoresSafeArea()
        case let .share(urls):
            ShareSheet(items: urls)
                .ignoresSafeArea()
        }
    }

    private func exportSave(_ game: Game) {
        let files = SaveTransfer.exportFiles(for: game)
        if files.isEmpty {
            importMessage = "\(game.title) chưa có file save."
        } else {
            activeSheet = .share(files)
        }
    }

    private func deleteSaves(_ game: Game, states: Bool) {
        guard !sync.syncingGames.contains(game.id) else {
            importMessage = "Đang đồng bộ save của \(game.title). Chờ vài giây rồi thử lại."
            return
        }
        Task {
            do {
                try await sync.deleteSaves(of: game, states: states)
                importMessage = sync.hasAccount
                    ? "Đã xoá save của \(game.title) trên iPhone và trên đám mây."
                    : "Đã xoá save của \(game.title)."
            } catch {
                importMessage = "Chưa xoá gì: không xoá được trên đám mây (\(error.localizedDescription)). Kiểm tra mạng rồi thử lại."
            }
            library.refresh()
        }
    }

    private func play(_ game: Game) {
        // Only the game whose save is still being synced waits; a full sync running in the background
        // leaves the played game's files alone (PlayingGameFiles).
        if sync.syncingGames.contains(game.id) {
            importMessage = "Đang đồng bộ save của \(game.title). Chờ vài giây rồi mở lại."
            return
        }
        lastPlayed = game
        RecentGames.add(game)
        playing = game
    }

    // MARK: Content

    private var filteredGames: [Game] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return library.games }
        return library.games.filter { $0.title.localizedCaseInsensitiveContains(text) }
    }

    private var recentGames: [Game] {
        let byPath = Dictionary(library.games.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return recentPaths.compactMap { byPath[$0] }
    }

    /// Systems that have at least one game, in the usual order.
    private var systemsPresent: [GameSystem] {
        let present = Set(library.games.map(\.system))
        return GameSystem.allCases.filter { present.contains($0) }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                filterBar

                let games = filteredGames.filter { systemFilter == nil || $0.system == systemFilter }
                if query.isEmpty && systemFilter == nil && !recentGames.isEmpty {
                    gameSection("Chơi gần đây", Array(recentGames.prefix(5)), showSystem: true)
                }

                if systemFilter != nil || !query.isEmpty {
                    // Filtered: one flat list, sorted by name.
                    if !games.isEmpty {
                        gameSection(
                            systemFilter?.title ?? "Kết quả",
                            games.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending },
                            showSystem: systemFilter == nil
                        )
                    }
                } else {
                    ForEach(GameSystem.allCases) { system in
                        let list = games.filter { $0.system == system }
                        if !list.isEmpty {
                            gameSection(
                                system.title,
                                list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending },
                                showSystem: false
                            )
                        }
                    }
                }

                if games.isEmpty {
                    Text(query.isEmpty ? "Chưa thấy game nào." : "Không có game nào khớp \"\(query)\".")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }

                if query.isEmpty && systemFilter == nil && !library.folders.isEmpty {
                    foldersSection
                }
            }
            .padding(.vertical, 8)
        }
    }

    /// "Tất cả" + one chip per system that has games.
    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip("Tất cả", count: library.games.count, selected: systemFilter == nil) {
                    systemFilter = nil
                }
                ForEach(systemsPresent) { system in
                    filterChip(
                        system.shortName,
                        count: library.games.filter { $0.system == system }.count,
                        selected: systemFilter == system
                    ) {
                        systemFilter = systemFilter == system ? nil : system
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func filterChip(_ title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(.subheadline.weight(.semibold))
                Text("\(count)").font(.caption).opacity(0.7)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(selected ? Theme.accent : Color.white.opacity(0.1)))
            .foregroundColor(.white)
        }
        .buttonStyle(.plain)
    }

    private var collapsed: Set<String> {
        Set(collapsedSections.split(separator: "|").map(String.init))
    }

    private func toggleSection(_ title: String) {
        var set = collapsed
        if set.contains(title) { set.remove(title) } else { set.insert(title) }
        collapsedSections = set.sorted().joined(separator: "|")
    }

    private func gameSection(_ title: String, _ games: [Game], showSystem: Bool) -> some View {
        // A search always shows its results, folded or not.
        let isCollapsed = query.isEmpty && collapsed.contains(title)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { toggleSection(title) }
            } label: {
                HStack(spacing: 6) {
                    Text(title).font(.headline).foregroundColor(.primary)
                    Text("\(games.count)").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                        .frame(width: 32, height: 28)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isCollapsed ? "Mở \(title)" : "Thu gọn \(title)")
            .padding(.horizontal, 20)
            if !isCollapsed {
                VStack(spacing: 0) {
                    ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
                        gameRow(game, showSystem: showSystem)
                        if index < games.count - 1 {
                            Divider().padding(.leading, 64)
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                .padding(.horizontal, 16)
            }
        }
    }

    /// One line per game: small system icon, name, details and a menu. A long press shows the full name.
    @ViewBuilder
    private func gameRow(_ game: Game, showSystem: Bool) -> some View {
        if #available(iOS 16.0, *) {
            gameRowBody(game, showSystem: showSystem)
                .contextMenu {
                    gameActions(game)
                } preview: {
                    gamePreview(game)
                }
        } else {
            gameRowBody(game, showSystem: showSystem)
                .contextMenu { gameActions(game) }
        }
    }

    /// Full name and details, shown above the menu on a long press.
    private func gamePreview(_ game: Game) -> some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 10)
                .fill(game.system.gradient)
                .frame(width: 52, height: 52)
                .overlay(
                    Text(game.system.shortName)
                        .font(.system(size: 13, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                )
            VStack(alignment: .leading, spacing: 6) {
                Text(game.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(game.system.title)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text(game.archiveEntry.map { "\(game.url.lastPathComponent)\n\($0)" } ?? game.url.lastPathComponent)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if FileManager.default.fileExists(atPath: game.saveURL.path) {
                    Label("Có file save", systemImage: "externaldrive.fill")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(width: 340)
        .background(Color(white: 0.12))
        .preferredColorScheme(.dark)
    }

    private func gameRowBody(_ game: Game, showSystem: Bool) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 7)
                .fill(game.system.gradient)
                .frame(width: 36, height: 36)
                .overlay(
                    Text(game.system.shortName)
                        .font(.system(size: 10, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(game.title)
                    .font(.body)
                    .foregroundColor(.white)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if showSystem {
                        Text(game.system.title)
                    }
                    if FileManager.default.fileExists(atPath: game.saveURL.path) {
                        Label("Save", systemImage: "externaldrive.fill")
                    }
                    if game.archiveEntry != nil {
                        Label("Zip", systemImage: "doc.zipper")
                    }
                    if game.isExternal {
                        Image(systemName: "folder")
                    }
                    if sync.syncingGames.contains(game.id) {
                        Label("Đang đồng bộ", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            Menu {
                gameActions(game)
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundColor(.secondary)
                    .frame(width: 32, height: 32)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { play(game) }
    }

    @ViewBuilder
    private func gameActions(_ game: Game) -> some View {
        // Full file name first (the list cuts long names).
        Section {
            Text(game.archiveEntry.map { "\(game.url.lastPathComponent)\n\($0)" } ?? game.url.lastPathComponent)
        }
        Button {
            play(game)
        } label: {
            Label("Chơi", systemImage: "play.fill")
        }
        Button {
            activeSheet = .importSave(game)
        } label: {
            Label("Nhập file save…", systemImage: "square.and.arrow.down")
        }
        Button {
            exportSave(game)
        } label: {
            Label("Xuất file save", systemImage: "square.and.arrow.up")
        }
        Divider()
        Button(role: .destructive) {
            deletingSavesOf = game
        } label: {
            Label("Xoá save…", systemImage: "externaldrive.badge.minus")
        }
        if !game.isExternal {
            Button(role: .destructive) {
                library.delete(game)
            } label: {
                Label("Xoá game", systemImage: "trash")
            }
        }
    }

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Thư mục đã liên kết")
                .font(.headline)
                .padding(.horizontal, 20)
            VStack(spacing: 0) {
                ForEach(Array(library.folders.enumerated()), id: \.offset) { index, folder in
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill")
                            .foregroundColor(Theme.accent)
                        Text(folder.lastPathComponent)
                            .lineLimit(1)
                        Spacer()
                        Menu {
                            Button(role: .destructive) {
                                library.removeFolders(at: IndexSet(integer: index))
                            } label: {
                                Label("Bỏ liên kết (không xoá file)", systemImage: "minus.circle")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    if index < library.folders.count - 1 {
                        Divider().padding(.leading, 44)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
            .padding(.horizontal, 16)
            Text("Game trong các thư mục này được mở tại chỗ, không chép vào app.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .padding(.horizontal, 20)
        }
    }

    // MARK: Empty

    private var emptyState: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: GameSystem.snes.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 110, height: 110)
                    .shadow(color: GameSystem.snes.colors[0].opacity(0.5), radius: 20, y: 8)
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 46))
                    .foregroundColor(.white)
            }
            Text("Chưa có game")
                .font(.title.bold())
            Text("Liên kết thư mục chứa game để mở tại chỗ, hoặc chép file game (.nes .sfc .smc .gb .gbc .gba .nds .md .gen .sms .gg, cả file .zip) và file save (.srm) vào app.")
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
                .padding(.horizontal, 32)
            Button {
                openPicker(folder: true)
            } label: {
                Label("Liên kết thư mục game", systemImage: "folder.badge.plus")
                    .font(.headline)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Theme.accent))
                    .foregroundColor(.white)
            }
            .buttonStyle(PressableStyle())
            Button {
                openPicker(folder: false)
            } label: {
                Label("Chép file vào app", systemImage: "doc.badge.plus")
            }
        }
    }
}
