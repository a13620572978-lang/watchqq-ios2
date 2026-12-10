import SwiftUI
import UIKit

/// 会话头像：QQ 头像下载后缓存到本地（Caches/avatars），失败显示首字渐变占位。
struct AvatarView: View {
    var target: ChatTarget
    var size: CGFloat = 26

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Theme.avatarGradient(target.id)
                Text(String(target.name.prefix(1)))
                    .font(.system(size: size * 0.55, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.95))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle().stroke(Color.white.opacity(0.10), lineWidth: 0.6)
        )
        .task(id: target.id) {
            image = await AvatarStore.shared.image(for: target)
        }
    }
}

/// 头像缓存：内存 + 本地文件，7 天过期
final class AvatarStore {
    static let shared = AvatarStore()

    private var memory: [String: UIImage] = [:]
    private lazy var directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("avatars", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    func image(for target: ChatTarget) async -> UIImage? {
        if let cached = memory[target.id] { return cached }
        let file = directory.appendingPathComponent(target.id + ".png")
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
            let age = Date().timeIntervalSince(fileModification(file) ?? .distantPast)
            if age < 7 * 24 * 3600 {
                memory[target.id] = image
                return image
            }
        }
        guard let url = target.avatarURL else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let image = UIImage(data: data) else {
                return nil
            }
            memory[target.id] = image
            try? data.write(to: file)
            return image
        } catch {
            return nil
        }
    }

    private func fileModification(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
