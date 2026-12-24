import SwiftUI
import UIKit

@main
struct MarikoApp: App {
    init() {
        #if DEBUG
        DebugMedia.prepare()
        #endif
        UIWindow.appearance().backgroundColor = Theme.uiBG
        UITextView.appearance().backgroundColor = .clear
        FontStore.registerAll()
        Housekeeping.run()
    }

    var body: some Scene {
        WindowGroup {
            EditorView()
        }
    }
}
