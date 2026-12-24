#if DEBUG
import Foundation

/// Files for the UI tests, given as launch arguments: the system file picker cannot be driven reliably on a
/// simulator. Only the picker is replaced; everything after it is the code people use.
///
/// Debug builds only: the released app has none of this (the build workflow checks it).
enum DebugMedia {
    enum Kind: String {
        case video, overlay, photo, audio, srt, sticker
    }

    private static let arguments = ProcessInfo.processInfo.arguments

    private static func value(after name: String) -> String? {
        guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// The files to "pick" for `kind`; nil: the usual picker opens.
    static func files(_ kind: Kind) -> [URL]? {
        value(after: "-uitest-" + kind.rawValue)?.split(separator: "|").map { URL(fileURLWithPath: String($0)) }
    }

    /// Before the first screen: with `-uitest-reset` the app starts as if it was just installed;
    /// `-uitest-ready` beside it skips the introduction and the recognition that starts by itself.
    static func prepare() {
        guard arguments.contains("-uitest-reset") else { return }
        let files = FileManager.default
        for folder in [FileManager.SearchPathDirectory.documentDirectory, .applicationSupportDirectory] {
            let root = files.urls(for: folder, in: .userDomainMask)[0]
            for item in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] { try? files.removeItem(at: item) }
        }
        for item in (try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] {
            try? files.removeItem(at: item)
        }
        if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
        if arguments.contains("-uitest-ready") {
            var prefs = AppPrefs()
            prefs.tourSeen = true
            prefs.autoRecognize = false
            prefs.save()
        }
    }
}
#endif
