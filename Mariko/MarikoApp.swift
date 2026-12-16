import SwiftUI
import UIKit

@main
struct MarikoApp: App {
    init() {
        UIWindow.appearance().backgroundColor = Theme.uiBG
        UITextView.appearance().backgroundColor = .clear
    }

    var body: some Scene {
        WindowGroup {
            EditorView()
        }
    }
}
