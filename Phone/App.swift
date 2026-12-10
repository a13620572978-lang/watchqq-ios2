import SwiftUI

@main
struct WatchQQPhoneApp: App {
    var body: some Scene {
        WindowGroup { PhoneRootView() }
    }
}

/// 手机端只是说明页：界面与连接都在手表上。
struct PhoneRootView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "applewatch.watchface")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.cyan)
            Text("WatchQQ").font(.title2.bold())
            Text("在 Apple Watch 上打开 WatchQQ 就能收发群聊。\n手机不需要装 QQ，也不需要在手机上做任何设置。")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 28)
        }
        .padding()
    }
}
