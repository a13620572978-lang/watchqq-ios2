import Foundation

/// 与 WatchNetTest 完全一致的 /healthz 探测实现：
/// ephemeral 会话、允许蜂窝/高费网络、15s/25s 超时、不缓存、
/// 带 X-Request-ID 请求头、自定义 delegate 记录重定向并允许跟随。
enum NetProbe {
    struct Result {
        var status: Int = 0
        var durationMs: Int = 0
        var errorDomain: String?
        var errorCode: Int?
        var requestId: String
        var finalPath: String = ""
        var redirects: [String] = []
        var bytes: Int = 0
        var cfRay: String = "-"

        var ok: Bool { errorDomain == nil && status == 200 }
        var summary: String {
            if let d = errorDomain, let c = errorCode { return "\(d) \(c) reqid=\(requestId)" }
            if status != 200 { return "HTTP \(status) reqid=\(requestId)" }
            return "HTTP 200 reqid=\(requestId) \(durationMs)ms"
        }
    }

    final class Capture: NSObject, URLSessionTaskDelegate {
        var redirects: [String] = []
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            let from = response.url?.path ?? ""
            let to = request.url?.path ?? ""
            redirects.append("\(response.statusCode) \(from) -> \(to)")
            completionHandler(request)
        }
    }

    static func probeHealthz() async -> Result {
        let reqId = UUID().uuidString
        var result = Result(requestId: reqId)
        guard let url = URL(string: RemoteConfig.fixedEndpoint + "/healthz") else {
            result.errorDomain = "WatchQQ"
            result.errorCode = -1
            return result
        }
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(reqId, forHTTPHeaderField: "X-Request-ID")
        request.timeoutInterval = 15

        let capture = Capture()
        let session = URLSession(configuration: config, delegate: capture, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let start = Date()
        do {
            let (data, response) = try await session.data(for: request)
            result.durationMs = Int(Date().timeIntervalSince(start) * 1000)
            result.redirects = capture.redirects
            result.finalPath = response.url?.path ?? ""
            result.bytes = data.count
            let header = response as? HTTPURLResponse
            result.status = header?.statusCode ?? 0
            result.cfRay = header?.value(forHTTPHeaderField: "CF-Ray") ?? "-"
        } catch {
            result.durationMs = Int(Date().timeIntervalSince(start) * 1000)
            result.redirects = capture.redirects
            let ns = error as NSError
            result.errorDomain = ns.domain
            result.errorCode = ns.code
        }
        return result
    }
}
