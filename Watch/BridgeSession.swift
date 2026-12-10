import Foundation

// 与 WatchNetTest 验证通过的 URLSession 配置保持一致：
// ephemeral + 允许蜂窝/高费网络 + 短超时 + 不缓存。
enum BridgeSession {
    static let shared: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()
}