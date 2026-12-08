import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The system document picker for one kind of item. SwiftUI's single fileImporter could open in the
/// wrong mode when its content types changed right before it was shown ("Open" stayed disabled), so each
/// use here gets its own picker with fixed types.
struct DocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    var multiple = false
    /// Files are downloaded and copied for the app first: works with every cloud provider
    /// (OneDrive, Google Drive…). Folders must be opened in place (false).
    var asCopy = false
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = multiple
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void

        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if !urls.isEmpty { onPick(urls) }
        }
    }
}

/// iOS share sheet ("Lưu vào Tệp", AirDrop, Zalo…).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Something to show in a sheet of the library: a picker or the share sheet.
enum LibrarySheet: Identifiable {
    case linkFolder
    case importFiles
    case importSave(Game)
    case share([URL])

    var id: String {
        switch self {
        case .linkFolder: return "linkFolder"
        case .importFiles: return "importFiles"
        case let .importSave(game): return "importSave:\(game.id)"
        case let .share(urls): return "share:" + urls.map(\.path).joined(separator: "|")
        }
    }
}
