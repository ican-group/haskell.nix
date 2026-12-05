import SwiftUI

@main
struct ConfluenceApp: App {
    init() {
        // Start the Haskell runtime before the first view calls into it.
        confluence_init()
    }

    var body: some Scene {
        WindowGroup {
            ConfluenceView()
                .ignoresSafeArea()
                .background(Color.black)
        }
    }
}
