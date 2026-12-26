import UIKit
import UniformTypeIdentifiers

/// The file window of the system. The app shows it itself instead of asking a view of the panel to do it: a view inside the
/// editor could not open it, because of the views around it only the outermost is asked.
@MainActor
final class FilePicker: NSObject, UIDocumentPickerDelegate {
    /// The open window; the system does not keep its delegate.
    private static var current: FilePicker?

    private let use: @MainActor ([URL]) -> Void

    private init(use: @escaping @MainActor ([URL]) -> Void) { self.use = use }

    /// Lets the user choose files.
    /// - Parameters:
    ///   - types: What can be chosen.
    ///   - use: Gets copies of the chosen files. They are removed when it returns.
    static func open(_ types: [UTType], allowsMultipleSelection: Bool, use: @escaping @MainActor ([URL]) -> Void) {
        // Copies: the app needs no lasting access to the originals, and files of iCloud are downloaded first.
        let window = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        window.allowsMultipleSelection = allowsMultipleSelection
        show(window, with: FilePicker(use: { urls in
            use(urls)
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }))
    }

    /// Lets the user choose one file; `use` gets a copy, which is removed when it returns.
    static func openOne(_ types: [UTType], use: @escaping @MainActor (URL) -> Void) {
        open(types, allowsMultipleSelection: false) { urls in
            if let url = urls.first { use(url) }
        }
    }

    /// Lets the user choose where a new file with `text` is saved.
    static func save(_ text: String, as name: String) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        show(UIDocumentPickerViewController(forExporting: [file], asCopy: true), with: FilePicker(use: { _ in }))
    }

    private static func show(_ window: UIDocumentPickerViewController, with picker: FilePicker) {
        guard let owner = topController else { return }
        window.delegate = picker
        window.overrideUserInterfaceStyle = .dark
        current = picker
        owner.present(window, animated: true)
    }

    /// The controller of the topmost window that is staying.
    private static var topController: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = (scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        Self.current = nil
        use(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { Self.current = nil }
}
