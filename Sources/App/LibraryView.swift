import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var sync = SyncManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showImporter = false
    @State private var showSettings = false
    @State private var playing: Game?
    @State private var importMessage: String?

    var body: some View {
        NavigationView {
            Group {
                if library.games.isEmpty {
                    emptyState
                } else {
                    gameList
                }
            }
            .navigationTitle("Lemuroid")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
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
                                Image(systemName: "arrow.triangle.2.circlepath.icloud")
                            }
                        }
                        Button {
                            showImporter = true
                        } label: {
                            Image(systemName: "plus")
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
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
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            guard case let .success(urls) = result else { return }
            let summary = library.importFiles(urls)
            var lines = ["Đã thêm \(summary.roms) game, \(summary.saves) file save."]
            if !summary.skipped.isEmpty {
                lines.append("Bỏ qua: " + summary.skipped.joined(separator: ", "))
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
            library.refresh()
            sync.autoSyncIfEnabled(force: true)  // upload the save just played
        }) { game in
            GameScreen(game: game)
        }
    }

    private var gameList: some View {
        List {
            ForEach(GameSystem.allCases) { system in
                let games = library.games(for: system)
                if !games.isEmpty {
                    Section(header: Text(system.title)) {
                        ForEach(games) { game in
                            Button {
                                // Wait for a running sync so it cannot replace the save mid-game.
                                if !sync.isSyncing { playing = game }
                            } label: {
                                HStack {
                                    Image(systemName: "gamecontroller.fill")
                                        .foregroundColor(.accentColor)
                                    Text(game.title)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    if FileManager.default.fileExists(atPath: game.saveURL.path) {
                                        Image(systemName: "externaldrive.fill")
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    library.delete(game)
                                } label: {
                                    Label("Xoá game", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "gamecontroller")
                .font(.system(size: 56))
                .foregroundColor(.secondary)
            Text("Chưa có game")
                .font(.title2.bold())
            Text("Bấm + để chọn file game (.nes, .sfc, .smc, .gb, .gbc, .gba, .md, .gen, .sms, .gg) hoặc file save (.srm).\n\nCũng có thể chép thẳng vào app Tệp → Trên iPhone → Lemuroid → roms.")
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
                .padding(.horizontal, 32)
            Button {
                showImporter = true
            } label: {
                Label("Thêm game", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
