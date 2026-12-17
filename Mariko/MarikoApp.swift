import SwiftUI
import UIKit

@main
struct MarikoApp: App {
    init() {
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
