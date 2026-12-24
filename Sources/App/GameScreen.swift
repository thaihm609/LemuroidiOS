import SwiftUI

private enum GameSheet: Identifiable {
    case save, load, coreOptions, screens, cheats
    var id: Int {
        switch self {
        case .cheats: return 4
        case .save: return 0
        case .load: return 1
        case .coreOptions: return 2
        case .screens: return 3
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
    @AppStorage("lcdVideo") private var lcdVideo = false
    @AppStorage("pictureScale.portrait") private var scalePortrait = 1.0
    @AppStorage("pictureScale.landscape") private var scaleLandscape = 1.0
    @State private var isLandscape = false
    @AppStorage(Shortcuts.saveKey) private var shortcutSave = true
    @AppStorage(Shortcuts.loadKey) private var shortcutLoad = true
    @AppStorage(Shortcuts.fastForwardKey) private var shortcutFastForward = true
    @AppStorage(Shortcuts.screensKey) private var shortcutScreens = true
    @AppStorage(Shortcuts.translateKey) private var shortcutTranslate = true
    @StateObject private var layout: ControlLayoutStore
    @State private var loadingMessage: String?

    init(game: Game) {
        self.game = game
        _layout = StateObject(wrappedValue: ControlLayoutStore(system: game.system))
    }
    @State private var editingControls = false
    @State private var selectedGroup: PadGroup?

    private var showTouchControls: Bool {
        editingControls || (touchControlsOverride ?? !session.hasHardwareController)
    }

    private var isPausedByUI: Bool { showMenu || sheet != nil || editingControls || translator.isActive }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                // Pure black in both orientations: OLED pixels stay off.
                Color.black.ignoresSafeArea()

                if landscape {
                    EmulatorView(aspect: session.aspect, smooth: smoothVideo, lcd: lcdVideo, scale: CGFloat(scaleLandscape), touchScreen: game.system.hasTouchScreen)
                        .ignoresSafeArea()
                    if showTouchControls {
                        controls(landscape: true)
                            .opacity(0.75)
                    }
                    // Landscape: the picture is centred, so the corner sits in the black side bar.
                    landscapeMenu
                    shortcutsBar(landscape: true)
                        .padding(.top, 6)
                        .padding(.trailing, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                } else {
                    let videoHeight = portraitVideoHeight(geo.size)
                    VStack(spacing: 0) {
                        EmulatorView(aspect: session.aspect, smooth: smoothVideo, lcd: lcdVideo, scale: CGFloat(scalePortrait), touchScreen: game.system.hasTouchScreen)
                            .frame(height: videoHeight)
                        // Portrait: menu sits in its own row under the picture, never on top of it.
                        HStack {
                            menuButton
                            fastForwardBadge
                            Spacer()
                            shortcutsBar(landscape: false)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: Self.menuRowHeight)
                        Spacer(minLength: 0)
                        if showTouchControls {
                            portraitControls(
                                width: geo.size.width,
                                height: geo.size.height - videoHeight - Self.menuRowHeight
                            )
                        }
                    }
                }

                if let loadingMessage {
                    VStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text(loadingMessage)
                            .font(.callout)
                            .foregroundColor(.white.opacity(0.8))
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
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

                if editingControls {
                    editPanel(landscape: landscape)
                        .frame(maxHeight: .infinity, alignment: landscape ? .center : .top)
                        .padding(.top, landscape ? 0 : 40)
                }

                if showMenu {
                    pauseMenu(landscape: landscape)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                TranslationOverlay(translator: translator, landscape: landscape)
                    .offlineTranslationHost()
            }
            .animation(.easeOut(duration: 0.16), value: showMenu)
            .animation(.easeOut(duration: 0.16), value: translator.isActive)
            .onAppear { isLandscape = landscape }
            .onChange(of: landscape) { value in
                isLandscape = value
                session.applyOrientationLayout(landscape: value)
            }
        }
        .onChange(of: session.isRunning) { running in
            if running { session.applyOrientationLayout(landscape: isLandscape) }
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
        .onChange(of: editingControls) { _ in session.setPaused(isPausedByUI) }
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
            case .screens:
                ScreenLayoutView(session: session)
            case .cheats:
                CheatsView(game: game, session: session)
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

    /// Picture filter: pixel → smooth → LCD grid → pixel.
    private var videoModeTitle: String {
        lcdVideo ? "Hình LCD" : (smoothVideo ? "Hình mịn" : "Hình pixel")
    }

    private var videoModeIcon: String {
        lcdVideo ? "rectangle.split.3x3" : (smoothVideo ? "drop.fill" : "square.grid.3x3.fill")
    }

    private func cycleVideoMode() {
        if lcdVideo {
            lcdVideo = false
            smoothVideo = false
        } else if smoothVideo {
            smoothVideo = false
            lcdVideo = true
        } else {
            smoothVideo = true
        }
    }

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
                    menuTile("Tải bản lưu", "square.and.arrow.up.fill") { openSheet(.load) }
                    menuTile(session.isFastForward ? "Tắt tăng tốc" : "Tăng tốc", "forward.fill", active: session.isFastForward) {
                        session.setFastForward(!session.isFastForward)
                    }
                    menuTile("Cheat", "wand.and.stars") { openSheet(.cheats) }
                    menuTile("Dịch màn hình", "character.bubble.fill") { startTranslation() }
                    menuTile("Tuỳ chỉnh core", "slider.horizontal.3") { openSheet(.coreOptions) }
                    menuTile(showTouchControls ? "Ẩn nút ảo" : "Hiện nút ảo", "gamecontroller.fill", active: showTouchControls) {
                        touchControlsOverride = !showTouchControls
                    }
                    menuTile(LocalizedStringKey(videoModeTitle), videoModeIcon, active: smoothVideo || lcdVideo) {
                        cycleVideoMode()
                    }
                    menuTile("Chỉnh nút ảo", "arrow.up.and.down.and.arrow.left.and.right") {
                        showMenu = false
                        selectedGroup = nil
                        editingControls = true
                    }
                    menuTile(session.isMuted ? "Bật tiếng" : "Tắt tiếng", session.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", active: session.isMuted) {
                        session.setMuted(!session.isMuted)
                    }
                    if game.system.hasTouchScreen {
                        menuTile("Màn hình DS", "rectangle.split.1x2") { openSheet(.screens) }
                    } else {
                        menuTile("Kích thước hình", "arrow.up.left.and.arrow.down.right") { openSheet(.screens) }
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
                        .padGroup(.l, landscape: landscape, editing: editingControls, layout: layout, selected: $selectedGroup)
                    Spacer()
                    PadKey(label: "R", button: .r, width: 96, height: 40, mask: $touchMask)
                        .padGroup(.r, landscape: landscape, editing: editingControls, layout: layout, selected: $selectedGroup)
                }
            }
            HStack(alignment: .center) {
                DPadView(mask: $touchMask, size: landscape ? 140 : 156)
                    .padGroup(.dpad, landscape: landscape, editing: editingControls, layout: layout, selected: $selectedGroup)
                Spacer()
                FaceButtonsView(system: system, mask: $touchMask, size: landscape ? 56 : 62)
                    .padGroup(.face, landscape: landscape, editing: editingControls, layout: layout, selected: $selectedGroup)
            }
            HStack(spacing: 24) {
                if system.hasSelect {
                    PadKey(label: system.selectLabel, button: .select, width: 84, height: 30, mask: $touchMask)
                        .padGroup(.select, landscape: landscape, editing: editingControls, layout: layout, selected: $selectedGroup)
                }
                PadKey(label: "START", button: .start, width: 84, height: 30, mask: $touchMask)
                    .padGroup(.start, landscape: landscape, editing: editingControls, layout: layout, selected: $selectedGroup)
            }
        }
        .padding(.horizontal, 20)
        .frame(maxHeight: .infinity, alignment: landscape ? .bottom : .center)
        .padding(.bottom, landscape ? 16 : 0)
    }

    // MARK: Portrait sizing

    private static let menuRowHeight: CGFloat = 44

    /// The picture fills the screen width. The DS (both screens stacked) may use up to about 70 % of
    /// the height, at 95 % of the full-width size so the pad keeps a comfortable size.
    private func portraitVideoHeight(_ size: CGSize) -> CGFloat {
        let fullWidth = size.width / max(session.aspect, 0.3)
        if game.system.hasTouchScreen {
            return max(0, min(fullWidth, size.height * 0.72) * 0.95)
        }
        return max(0, min(fullWidth, size.height * 0.6))
    }

    /// Size the portrait pad needs at 100 %, from the same numbers controls(landscape:) uses.
    private var portraitControlsSize: CGSize {
        let system = game.system
        let face: CGFloat = 62
        let dpad: CGFloat = 156
        let faceSize: CGSize
        switch system.faceButtons.count {
        case 4: faceSize = CGSize(width: face * 2.9, height: face * 3.2)
        case 3: faceSize = CGSize(width: face * 3.5, height: face * 1.7)  // raised to the right
        default: faceSize = CGSize(width: face * 2.25, height: face)
        }
        let shoulders: CGFloat = system.hasShoulders ? 40 + 14 : 0
        let height = shoulders + max(dpad, faceSize.height) + 14 + 30 + 24
        let width = 20 + dpad + 16 + faceSize.width + 20
        return CGSize(width: width, height: height)
    }

    /// The pad, shrunk when it does not fit, centred in the space under the picture (higher on the
    /// screen than pinned to the bottom, easier to reach).
    @ViewBuilder
    private func portraitControls(width: CGFloat, height: CGFloat) -> some View {
        let natural = portraitControlsSize
        let available = max(0, height)
        let scale = max(0.5, min(1, available / natural.height, width / natural.width))
        controls(landscape: false)
            .frame(width: width / scale, height: natural.height)
            .scaleEffect(scale)
            .frame(width: width, height: available)
    }

    /// On-screen shortcuts chosen in the layout editor; movable and resizable like the other controls.
    @ViewBuilder
    private func shortcutsBar(landscape: Bool) -> some View {
        let showScreens = shortcutScreens && game.system.hasTouchScreen
        if shortcutSave || shortcutLoad || shortcutFastForward || shortcutTranslate || showScreens {
            HStack(spacing: 8) {
                if shortcutSave {
                    ShortcutKey(icon: "square.and.arrow.down", label: "Lưu ô 1") { session.saveState(slot: 1) }
                }
                if shortcutLoad {
                    ShortcutKey(icon: "square.and.arrow.up", label: "Tải ô 1") { session.loadState(slot: 1) }
                }
                if shortcutFastForward {
                    ShortcutKey(icon: "forward.fill", label: "Tăng tốc", active: session.isFastForward) {
                        session.setFastForward(!session.isFastForward)
                    }
                }
                if shortcutTranslate {
                    ShortcutKey(icon: "character.bubble.fill", label: L("Dịch"), active: translator.isActive) {
                        if translator.isActive { translator.dismiss() } else { startTranslation() }
                    }
                }
                if showScreens {
                    ShortcutKey(icon: "rectangle.split.1x2", label: "Màn hình") { session.cycleScreenLayout(landscape: landscape) }
                }
            }
            .opacity(landscape ? 0.8 : 1)
            .padGroup(.shortcuts, landscape: landscape, editing: editingControls, layout: layout, selected: $selectedGroup)
        }
    }

    // MARK: Layout editor

    private func editPanel(landscape: Bool) -> some View {
        let scale = Binding<Double>(
            get: { layout.item(selectedGroup ?? .dpad, landscape: landscape).scale },
            set: { value in
                for group in selectedGroup.map({ [$0] }) ?? PadGroup.allCases {
                    var item = layout.item(group, landscape: landscape)
                    item.scale = value
                    layout.set(item, for: group, landscape: landscape)
                }
            }
        )
        return VStack(spacing: 10) {
            Text("Chỉnh nút ảo (\(landscape ? "màn ngang" : "màn dọc"))")
                .font(.headline)
            Text(selectedGroup.map { "Đang chọn: \($0.title). Chạm chỗ trống trong khung này để chọn tất cả." }
                ?? "Kéo các nút để di chuyển. Chạm một cụm nút để chọn, rồi kéo thanh dưới để đổi kích thước (chưa chọn = tất cả).")
                .font(.caption)
                .foregroundColor(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Image(systemName: "minus.magnifyingglass")
                Slider(value: scale, in: ControlLayoutStore.scaleRange, onEditingChanged: { editing in
                    if !editing { layout.save() }
                })
                Image(systemName: "plus.magnifyingglass")
            }
            HStack(spacing: 6) {
                shortcutToggle("Lưu", $shortcutSave)
                shortcutToggle("Tải", $shortcutLoad)
                shortcutToggle("Tăng tốc", $shortcutFastForward)
                shortcutToggle(L("Dịch"), $shortcutTranslate)
                if game.system.hasTouchScreen {
                    shortcutToggle("Màn hình", $shortcutScreens)
                }
            }
            HStack(spacing: 10) {
                Button {
                    layout.reset(landscape: landscape)
                    selectedGroup = nil
                } label: {
                    Text("Mặc định")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                Button {
                    layout.save()
                    selectedGroup = nil
                    editingControls = false
                } label: {
                    Text("Xong")
                        .bold()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Theme.accent))
                }
            }
            .buttonStyle(.plain)
        }
        .foregroundColor(.white)
        .padding(16)
        .frame(maxWidth: 380)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(white: 0.1).opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.15), lineWidth: 1))
        .onTapGesture { selectedGroup = nil }
        .padding(.horizontal, 16)
    }

    /// Shows or hides one on-screen shortcut.
    private func shortcutToggle(_ title: String, _ isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isOn.wrappedValue ? "checkmark.circle.fill" : "circle")
                Text(title)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(Capsule().fill(isOn.wrappedValue ? Theme.accent.opacity(0.35) : Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        guard game.isExternal else {
            launch(game)
            return
        }
        // Games in a linked folder may live in OneDrive / iCloud: download them first, off the main thread.
        loadingMessage = "Đang tải game…"
        let original = game
        Task {
            let result: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                Result { try CloudFiles.download(original.url) }
            }.value
            loadingMessage = nil
            switch result {
            case let .success(url):
                var local = original
                local.playURL = url
                launch(local)
            case let .failure(error):
                errorMessage = error.localizedDescription
            }
        }
    }

    private func launch(_ game: Game) {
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
