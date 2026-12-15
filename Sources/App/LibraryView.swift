import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var sync = SyncManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showImporter = false
    @State private var pickFolder = false
    @State private var showSettings = false
    @State private var playing: Game?
    @State private var importMessage: String?
    @State private var query = ""
    @State private var recentPaths: [String] = RecentGames.paths()
    /// Read only so the library redraws (and re-reads its translated strings) when the language changes.
    @AppStorage(AppLanguage.storageKey) private var appLanguage = AppLanguage.system.rawValue

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 14)]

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
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: pickFolder ? [.folder] : [.item],
            allowsMultipleSelection: !pickFolder
        ) { result in
            guard case let .success(urls) = result else { return }
            if pickFolder {
                for url in urls {
                    if let error = library.addFolder(url) { importMessage = error }
                }
                return
            }
            let summary = library.importFiles(urls)
            var lines = [L("Đã thêm %lld game, %lld file save.", summary.roms, summary.saves)]
            if !summary.skipped.isEmpty {
                lines.append(L("Bỏ qua: %@", summary.skipped.joined(separator: ", ")))
            }
            importMessage = lines.joined(separator: "\n")
        }
        .alert(
            "Nhập file",
            isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importMessage ?? "")
        }
        .fullScreenCover(item: $playing, onDismiss: {
            recentPaths = RecentGames.paths()
            library.refresh()
            sync.autoSyncIfEnabled(force: true)  // upload the save just played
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
        pickFolder = folder
        showImporter = true
    }

    private func play(_ game: Game) {
        // Wait for a running sync so it cannot replace the save mid-game.
        guard !sync.isSyncing else { return }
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

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if query.isEmpty && !recentGames.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(L("Chơi gần đây"), icon: "clock.fill", colors: [Theme.accent, Theme.accent.opacity(0.5)], count: nil)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(recentGames) { game in
                                    gameCard(game).frame(width: 160)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                        }
                    }
                }

                let games = filteredGames
                ForEach(GameSystem.allCases) { system in
                    let list = games.filter { $0.system == system }
                    if !list.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(system.title, icon: nil, colors: system.colors, count: list.count)
                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(list) { game in
                                    gameCard(game)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }

                if games.isEmpty {
                    Text(query.isEmpty ? L("Chưa thấy game nào trong các thư mục đã liên kết.") : L("Không có game nào khớp \"%@\".", query))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }

                if query.isEmpty && !library.folders.isEmpty {
                    foldersSection
                }
            }
            .padding(.vertical, 12)
        }
    }

    private func sectionHeader(_ title: String, icon: String?, colors: [Color], count: Int?) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 26, height: 26)
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            Text(title)
                .font(.title3.bold())
            if let count {
                Text("\(count)")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }

    private func gameCard(_ game: Game) -> some View {
        Button {
            play(game)
        } label: {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 18)
                    .fill(game.system.gradient)

                // Big faded console badge in the corner
                Text(game.system.shortName)
                    .font(.system(size: 38, weight: .black, design: .rounded))
                    .foregroundColor(.white.opacity(0.16))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 6)
                    .padding(.trailing, 10)

                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 26))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(14)

                VStack(alignment: .leading, spacing: 6) {
                    Text(game.title)
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                    HStack(spacing: 6) {
                        if FileManager.default.fileExists(atPath: game.saveURL.path) {
                            badge("externaldrive.fill", "Save")
                        }
                        if game.archiveEntry != nil {
                            badge("doc.zipper", "Zip")
                        }
                        if game.isExternal {
                            badge("folder.fill", nil)
                        }
                    }
                }
                .padding(12)
            }
            .aspectRatio(1.2, contentMode: .fit)
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.14), lineWidth: 1))
            .shadow(color: game.system.colors[0].opacity(0.35), radius: 10, y: 6)
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            Button {
                play(game)
            } label: {
                Label("Chơi", systemImage: "play.fill")
            }
            if !game.isExternal {
                Button(role: .destructive) {
                    library.delete(game)
                } label: {
                    Label("Xoá game", systemImage: "trash")
                }
            }
        }
    }

    private func badge(_ icon: String, _ text: String?) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
            if let text { Text(text) }
        }
        .font(.system(size: 10, weight: .bold))
        .foregroundColor(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.black.opacity(0.28)))
    }

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(L("Thư mục đã liên kết"), icon: "folder.fill", colors: [.gray, .gray.opacity(0.5)], count: nil)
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
            Text("Liên kết thư mục chứa game để mở tại chỗ, hoặc chép file game (.nes .sfc .smc .gb .gbc .gba .md .gen .sms .gg, cả file .zip) và file save (.srm) vào app.")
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
