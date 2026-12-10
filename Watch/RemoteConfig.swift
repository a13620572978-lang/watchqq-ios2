import Foundation
import Observation

/// 服务端下发的可变配置：文案与功能开关（入口地址已固定，不再走候选线路）。
struct RemoteConfig: Codable, Sendable {
    struct Features: Codable, Sendable {
        var voice: Bool
        var stickers: Bool
        var images: Bool
        var transcribe: Bool
    }

    struct Texts: Codable, Sendable {
        var emptyTitle: String
        var connectFailed: String
    }

    var endpoints: [String]
    var features: Features
    var texts: Texts

    /// 唯一入口：HTTPS 443（Cloudflare 隧道直连桥接）
    static let fixedEndpoint = "https://wq.watchqq-nany.asia"

    static let bundled = RemoteConfig(
        endpoints: [fixedEndpoint],
        features: Features(voice: true, stickers: true, images: true, transcribe: true),
        texts: Texts(emptyTitle: "还没有会话", connectFailed: "连不上网关")
    )
}

@MainActor
@Observable
final class RemoteConfigStore {
    static let shared = RemoteConfigStore()
    private static let key = "watchqq.remoteConfig"

    var config: RemoteConfig
    var updatedAt: String = ""

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(RemoteConfig.self, from: data) {
            config = saved
        } else {
            config = .bundled
        }
    }

    /// 固定入口；任何远端下发的 candidates 一律忽略。
    var fixedEndpoint: String { RemoteConfig.fixedEndpoint }

    var orderedEndpoints: [String] { [RemoteConfig.fixedEndpoint] }

    /// 只同步文案/开关，不再读取 endpoints。
    func refresh(base: String) async {
        guard let url = URL(string: RemoteConfig.fixedEndpoint + "/config") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            if let cfg = try? JSONDecoder().decode(RemoteConfig.self, from: data) {
                config = cfg
                UserDefaults.standard.set(data, forKey: Self.key)
                updatedAt = ISO8601DateFormatter().string(from: Date())
            }
        } catch {
            // 保持旧配置，不阻塞启动
        }
    }
}
