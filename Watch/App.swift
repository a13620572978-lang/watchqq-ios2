import SwiftUI

@main
struct WatchQQApp: App {
    @State private var store = ChatStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(.dark)
                .task { await store.start() }
        }
    }
}
