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

    private var isPausedByUI: Bool { showMenu || sheet != nil }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()

                if landscape {
                    EmulatorView(aspect: session.aspect, smooth: smoothVideo)
                        .ignoresSafeArea()
                    if showTouchControls {
                        controls(landscape: true)
                            .opacity(0.75)
                    }
                } else {
                    VStack(spacing: 0) {
                        EmulatorView(aspect: session.aspect, smooth: smoothVideo)
                            .frame(height: min(geo.size.width / max(session.aspect, 0.5), geo.size.height * 0.55))
                        Spacer(minLength: 0)
                        if showTouchControls {
                            controls(landscape: false)
                                .padding(.bottom, 12)
                        }
                    }
                }

                topBar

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
            }
        }
        .statusBarHidden(true)
        .onAppear(perform: startIfNeeded)
        .onDisappear { session.stop() }
        .onChange(of: touchMask) { session.setTouchButtons($0) }
        .onChange(of: session.menuRequest) { _ in
            if sheet == nil { showMenu = true }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                if !isPausedByUI { session.setPaused(false) }
            } else {
                session.setPaused(true)
            }
        }
        .onChange(of: showMenu) { _ in session.setPaused(isPausedByUI) }
        .onChange(of: sheet?.id) { _ in session.setPaused(isPausedByUI) }
        .confirmationDialog(game.title, isPresented: $showMenu, titleVisibility: .visible) {
            Button("Lưu nhanh…") { sheet = .save }
            Button("Tải bản lưu nhanh…") { sheet = .load }
            Button(session.isFastForward ? "Tắt tăng tốc" : "Tăng tốc") {
                session.setFastForward(!session.isFastForward)
            }
            Button("Tuỳ chỉnh core…") { sheet = .coreOptions }
            Button(showTouchControls ? "Ẩn nút ảo" : "Hiện nút ảo") {
                touchControlsOverride = !showTouchControls
            }
            Button(smoothVideo ? "Hình sắc nét (pixel)" : "Hình mịn") { smoothVideo.toggle() }
            Button("Khởi động lại game") { session.reset() }
            Button("Thoát game", role: .destructive) { exitGame() }
            Button("Tiếp tục", role: .cancel) {}
        }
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

    private var topBar: some View {
        HStack {
            Button {
                showMenu = true
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.15)))
            }
            Spacer()
            if session.isFastForward {
                Image(systemName: "forward.fill")
                    .foregroundColor(.white.opacity(0.8))
                    .padding(10)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .frame(maxHeight: .infinity, alignment: .top)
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
