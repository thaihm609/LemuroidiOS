import SwiftUI

private enum GameSheet: Identifiable {
    case save, load, coreOptions
    var id: Int {
        switch self {
        case .save: return 0
        case .load: return 1
        case .coreOptions: return 2
        }
    }
}

@MainActor
struct GameScreen: View {
    let game: Game

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var session = EmulatorSession()
    @StateObject private var translator = ScreenTranslator()
    @State private var touchMask: UInt16 = 0
    @State private var showMenu = false
    @State private var sheet: GameSheet?
    @State private var errorMessage: String?
    @State private var started = false
    @State private var touchControlsOverride: Bool?
    @AppStorage("smoothVideo") private var smoothVideo = false

    private var showTouchControls: Bool {
        touchControlsOverride ?? !session.hasHardwareController
    }

    private var isPausedByUI: Bool { showMenu || sheet != nil || translator.isActive }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                if landscape {
                    Color.black.ignoresSafeArea()
                } else {
                    // Portrait: soft tinted backdrop behind the controls
                    LinearGradient(
                        colors: [Color.black, game.system.colors[1].opacity(0.45), Color.black],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                }

                if landscape {
                    EmulatorView(aspect: session.aspect, smooth: smoothVideo)
                        .ignoresSafeArea()
                    if showTouchControls {
                        controls(landscape: true)
                            .opacity(0.75)
                    }
                    // Landscape: the picture is centred, so the corner sits in the black side bar.
                    landscapeMenu
                } else {
                    VStack(spacing: 0) {
                        EmulatorView(aspect: session.aspect, smooth: smoothVideo)
                            .frame(height: min(geo.size.width / max(session.aspect, 0.5), geo.size.height * 0.55))
                        // Portrait: menu sits in its own row under the picture, never on top of it.
                        HStack {
                            menuButton
                            Spacer()
                            fastForwardBadge
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        Spacer(minLength: 0)
                        if showTouchControls {
                            controls(landscape: false)
                                .padding(.bottom, 12)
                        }
                    }
                }

                if let toast = session.toast {
                    Text(toast)
                        .font(.callout.bold())
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .foregroundColor(.white)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 56)
                        .allowsHitTesting(false)
                }

                if showMenu {
                    pauseMenu(landscape: landscape)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                TranslationOverlay(translator: translator, landscape: landscape)
            }
            .animation(.easeOut(duration: 0.16), value: showMenu)
            .animation(.easeOut(duration: 0.16), value: translator.isActive)
        }
        .statusBarHidden(true)
        .onAppear(perform: startIfNeeded)
        .onDisappear { session.stop() }
        .onChange(of: touchMask) { session.setTouchButtons($0) }
        .onChange(of: session.menuRequest) { _ in
            if sheet == nil { showMenu.toggle() }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                if !isPausedByUI { session.setPaused(false) }
            } else {
                session.setPaused(true)
            }
        }
        .onChange(of: session.translateRequest) { _ in
            if translator.isActive {
                translator.dismiss()
            } else if sheet == nil {
                startTranslation()
            }
        }
        .onChange(of: showMenu) { _ in session.setPaused(isPausedByUI) }
        .onChange(of: translator.isActive) { _ in session.setPaused(isPausedByUI) }
        .onChange(of: sheet?.id) { _ in session.setPaused(isPausedByUI) }
        .sheet(item: $sheet) { item in
            switch item {
            case .save:
                StateSlotsView(game: game, mode: .save) { session.saveState(slot: $0) }
            case .load:
                StateSlotsView(game: game, mode: .load) { session.loadState(slot: $0) }
            case .coreOptions:
                CoreOptionsView(session: session)
            }
        }
        .alert(
            "Không mở được game",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK") { dismiss() }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: Pause menu

    private func pauseMenu(landscape: Bool) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: landscape ? 4 : 3)
        return ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { showMenu = false }

            VStack(spacing: landscape ? 12 : 16) {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(game.system.gradient)
                        .frame(width: 40, height: 40)
                        .overlay(
                            Text(game.system.shortName)
                                .font(.system(size: 11, weight: .black, design: .rounded))
                                .foregroundColor(.white)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(game.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text("Đã tạm dừng")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.6))
                    }
                    Spacer()
                }
                .foregroundColor(.white)

                LazyVGrid(columns: columns, spacing: 10) {
                    menuTile("Lưu nhanh", "square.and.arrow.down.fill") { openSheet(.save) }
                    menuTile("Tải bản lưu", "clock.arrow.circlepath") { openSheet(.load) }
                    menuTile(session.isFastForward ? "Tắt tăng tốc" : "Tăng tốc", "forward.fill", active: session.isFastForward) {
                        session.setFastForward(!session.isFastForward)
                    }
                    menuTile("Dịch màn hình", "character.bubble.fill") { startTranslation() }
                    menuTile("Tuỳ chỉnh core", "slider.horizontal.3") { openSheet(.coreOptions) }
                    menuTile(showTouchControls ? "Ẩn nút ảo" : "Hiện nút ảo", "gamecontroller.fill", active: showTouchControls) {
                        touchControlsOverride = !showTouchControls
                    }
                    menuTile(smoothVideo ? "Hình mịn" : "Hình pixel", smoothVideo ? "drop.fill" : "square.grid.3x3.fill", active: smoothVideo) {
                        smoothVideo.toggle()
                    }
                    menuTile("Khởi động lại", "arrow.counterclockwise") {
                        session.reset()
                        showMenu = false
                    }
                    if landscape {
                        menuTile("Thoát game", "xmark", tint: .red) { exitGame() }
                    }
                }

                HStack(spacing: 10) {
                    if !landscape {
                        Button {
                            exitGame()
                        } label: {
                            Label("Thoát", systemImage: "xmark")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.red.opacity(0.22)))
                                .foregroundColor(Color(red: 1, green: 0.45, blue: 0.45))
                        }
                        .buttonStyle(PressableStyle())
                    }
                    Button {
                        showMenu = false
                    } label: {
                        Label("Tiếp tục", systemImage: "play.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, landscape ? 10 : 13)
                            .background(Capsule().fill(Theme.accent))
                            .foregroundColor(.white)
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .padding(landscape ? 16 : 20)
            .frame(maxWidth: landscape ? 560 : 420)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26))
            .overlay(RoundedRectangle(cornerRadius: 26).stroke(Color.white.opacity(0.15), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 10)
            .padding(.horizontal, 20)
            .environment(\.colorScheme, .dark)
        }
    }

    private func menuTile(
        _ title: LocalizedStringKey,
        _ icon: String,
        active: Bool = false,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundColor(tint ?? (active ? Theme.accent : .white))
            .frame(maxWidth: .infinity)
            .frame(height: 62)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(active ? Theme.accent.opacity(0.18) : Color.white.opacity(0.08))
            )
        }
        .buttonStyle(PressableStyle())
    }

    private func startTranslation() {
        showMenu = false
        translator.translate(frame: session.captureFrame())
    }

    private func openSheet(_ item: GameSheet) {
        showMenu = false
        sheet = item
    }

    private var menuButton: some View {
        Button {
            showMenu = true
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white.opacity(0.7))
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(0.1)))
        }
    }

    @ViewBuilder
    private var fastForwardBadge: some View {
        if session.isFastForward {
            Image(systemName: "forward.fill")
                .foregroundColor(.white.opacity(0.6))
                .padding(8)
        }
    }

    private var landscapeMenu: some View {
        VStack(spacing: 8) {
            menuButton
            fastForwardBadge
        }
        .padding(.leading, 4)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func controls(landscape: Bool) -> some View {
        let system = game.system
        VStack(spacing: 14) {
            if system.hasShoulders {
                HStack {
                    PadKey(label: "L", button: .l, width: 96, height: 40, mask: $touchMask)
                    Spacer()
                    PadKey(label: "R", button: .r, width: 96, height: 40, mask: $touchMask)
                }
            }
            HStack(alignment: .center) {
                DPadView(mask: $touchMask, size: landscape ? 140 : 156)
                Spacer()
                FaceButtonsView(system: system, mask: $touchMask, size: landscape ? 56 : 62)
            }
            HStack(spacing: 24) {
                if system.hasSelect {
                    PadKey(label: "SELECT", button: .select, width: 84, height: 30, mask: $touchMask)
                }
                PadKey(label: "START", button: .start, width: 84, height: 30, mask: $touchMask)
            }
        }
        .padding(.horizontal, 20)
        .frame(maxHeight: .infinity, alignment: landscape ? .bottom : .center)
        .padding(.bottom, landscape ? 16 : 0)
    }

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        do {
            try session.start(game)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func exitGame() {
        session.stop()
        dismiss()
    }
}
