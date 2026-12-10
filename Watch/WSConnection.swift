import Foundation

/// 用 URLSession 的 WebSocket 实现连 OneBot 网关。
///
/// 之前用 Network.framework 自己写握手，在 watchOS 上会报 `NWError 50 (Network is down)`，
/// 而同一台手表用 URLSession 发普通 HTTPS 请求却能正常到达服务器——所以改成和 HTTP 请求
/// 走同一套网络栈。地址里的主机名先用 DoH 解析（手表系统 DNS 解析不了部分域名）。
final class WSConnection: @unchecked Sendable {
    private let url: URL
    private let token: String
    private let queue = DispatchQueue(label: "watchqq.ws")
    private let queueKey = DispatchSpecificKey<Int>()
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var closed = false

    private var onOpen: (() -> Void)?
    private var onText: ((String) -> Void)?
    private var onClose: ((String) -> Void)?

    init(url: URL, token: String) {
        self.url = url
        self.token = token
        queue.setSpecific(key: queueKey, value: 1)
    }

    /// 已经在自家队列上执行时直接跑，避免 queue.sync 自锁（会卡死被系统杀掉）
    private func onQueue(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) == 1 { body() } else { queue.sync(execute: body) }
    }

    // MARK: - 对外

    func start(onOpen: @escaping () -> Void,
               onText: @escaping (String) -> Void,
               onClose: @escaping (String) -> Void) {
        queue.async {
            self.onOpen = onOpen
            self.onText = onText
            self.onClose = onClose

            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 20
            let session = URLSession(configuration: configuration)
            self.session = session

            var request = URLRequest(url: self.url)
            request.timeoutInterval = 20
            if !self.token.isEmpty {
                request.setValue("Bearer \(self.token)", forHTTPHeaderField: "Authorization")
            }
            let task = session.webSocketTask(with: request)
            self.task = task
            task.resume()
            // URLSession 不会主动回调「已连上」，能收发就算通；回调放到下一个 runloop，避免和 send 自锁
            DispatchQueue.main.async { self.onOpen?() }
            self.receiveLoop()
        }
    }

    @discardableResult
    func send(_ text: String) -> Bool {
        var ok = false
        onQueue {
            guard !closed, let task else { return }
            task.send(.string(text)) { error in
                if let error { print("ws send error: \(error.localizedDescription)") }
            }
            ok = true
        }
        return ok
    }

    func close() {
        queue.async {
            guard !self.closed else { return }
            self.closed = true
            self.task?.cancel(with: .normalClosure, reason: nil)
            self.task = nil
            self.session?.invalidateAndCancel()
            self.session = nil
            self.onClose?("已断开")
        }
    }

    // MARK: - 收

    private func receiveLoop() {
        guard !closed, let task else { return }
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.closed else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text):
                        self.onText?(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) { self.onText?(text) }
                    @unknown default:
                        break
                    }
                    self.receiveLoop()
                case .failure(let error):
                    self.closed = true
                    self.onClose?("接收失败：\(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - DNS（手表系统 DNS 解析不了某些域名，用 DoH 自己解）

    static func candidates(_ host: String) -> [String] {
        if host.contains(":") || host.first?.isNumber == true { return [host] }
        var hints = addrinfo(ai_flags: AI_ADDRCONFIG, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, result != nil else { return [host] }
        defer { freeaddrinfo(result) }
        var found: [String] = []
        var cursor = result
        while let node = cursor {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(node.pointee.ai_addr, node.pointee.ai_addrlen,
                           &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let address = String(cString: buffer)
                if !address.isEmpty, !found.contains(address) { found.append(address) }
            }
            cursor = node.pointee.ai_next
        }
        return found.isEmpty ? [host] : found
    }

    static func resolveName(_ host: String) async -> [String] {
        if host.contains(":") || host.first?.isNumber == true { return [host] }
        let servers = ["https://223.5.5.5/resolve", "https://dns.alidns.com/resolve", "https://1.1.1.1/dns-query"]
        for base in servers {
            guard var components = URLComponents(string: base) else { continue }
            components.queryItems = [URLQueryItem(name: "name", value: host), URLQueryItem(name: "type", value: "A")]
            guard let target = components.url else { continue }
            var request = URLRequest(url: target)
            request.timeoutInterval = 6
            request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
            if let (data, _) = try? await URLSession.shared.data(for: request),
               let addresses = answers(data), !addresses.isEmpty {
                return addresses
            }
        }
        return candidates(host)
    }

    /// 诊断用：返回系统 DNS 解析结果（成功为 IP 列表，失败为 rc 错误码）
    static func diagnoseDNS(_ host: String) -> String {
        if host.contains(":") || host.first?.isNumber == true { return host }
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var result: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, nil, &hints, &result)
        guard rc == 0, let head = result else { return "getaddrinfo rc=\(rc)" }
        defer { freeaddrinfo(head) }
        var ips: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let node = cursor {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(node.pointee.ai_addr, node.pointee.ai_addrlen,
                           &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let address = String(cString: buffer)
                if !address.isEmpty, !ips.contains(address) { ips.append(address) }
            }
            cursor = node.pointee.ai_next
        }
        return ips.isEmpty ? "empty" : ips.prefix(3).joined(separator: ",")
    }

    private static func answers(_ data: Data) -> [String]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["Answer"] as? [[String: Any]] else { return nil }
        var out: [String] = []
        for item in list {
            guard let type = item["type"] as? Int, type == 1,
                  let value = item["data"] as? String else { continue }
            if !out.contains(value) { out.append(value) }
        }
        return out
    }
}
