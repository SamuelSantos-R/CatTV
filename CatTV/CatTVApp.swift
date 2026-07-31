import SwiftUI

@main
struct CatTVApp: App {
    init() {
        // Cache limitado: se auto-evita, não enche o armazenamento do Apple TV.
        URLCache.shared = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 200 * 1024 * 1024
        )
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
