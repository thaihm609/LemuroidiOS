import AVFoundation
import SwiftUI

@main
struct LemuroidApp: App {
    @StateObject private var library = LibraryStore()

    init() {
        Paths.ensure()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(library)
                .preferredColorScheme(.dark)
        }
    }
}
