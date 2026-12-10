import SwiftUI

struct RootView: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        ChatListView()
            .task { await store.start() }
    }
}
