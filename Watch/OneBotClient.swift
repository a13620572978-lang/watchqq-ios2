import Foundation

struct OneBotError: LocalizedError {
    let action: String
    let message: String
    var errorDescription: String? { "\(action)：\(message)" }
}

private struct Envelope: Decodable {
    var status: String?
    var retcode: Int?
    var message: String?
    var wording: String?
    var echo: JSONAny?
    var data: JSONAny?
}

/// 只走一条 WebSocket：动作带 echo 发出去，事件主动推回来。
/// 手表上少一条 HTTP 长连接，省电也省握手。
actor OneBotClient {
    /// 网关推来的消息事件（已过滤 post_type == message）
    nonisolated let events: AsyncStream<[String: JSONAny]>
    /// 连接状态文字
    nonisolated let states: AsyncStream<String>

    private let eventCont: AsyncStream<[String: JSONAny]>.Continuation
    private let stateCont: AsyncStream<String>.Continuation

    private let url: URL
    private let token: String
    private var conn: WSConnection?
    private var bridgeBase: URL?
    private var sseTask: Task<Void, Never>?
    /// 轮询去重：同一事件只处理一次
    private var seenEventIDs = Set<String>()
    private var opened = false
    private var openWaiter: CheckedContinuation<Void, Error>?
    private var pending: [String: CheckedContinuation<JSONAny, Error>] = [:]
    private var attempts = 0
    private var stopped = false
    private var lastResponse: JSONAny = .null

    init(url: URL, token: String) {
        self.url = url
        self.token = token
        let (eventStream, eventCont) = AsyncStream.makeStream(of: [String: JSONAny].self)
        let (stateStream, stateCont) = AsyncStream.makeStream(of: String.self)
        self.events = eventStream
        self.states = stateStream
        self.eventCont = eventCont
        self.stateCont = stateCont
    }

    deinit {
        conn?.close()
        eventCont.finish()
        stateCont.finish()
    }

    // MARK: - 连接

    func connect() async throws {
        if opened, conn != nil { return }
        stopped = false
        // fixed entry: HTTPS goes through the bridge (/ping, /api/*, polling)
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            try await connectBridge()
            return
        }
        let conn = WSConnection(url: url, token: token)
        self.conn = conn
        stateCont.yield("连接中…")
        conn.start(
            onOpen: { [weak self] in
                Task { await self?.markOpen() }
            },
            onText: { [weak self] text in
                Task { await self?.handle(text) }
            },
            onClose: { [weak self] reason in
                Task { await self?.handleDrop(reason) }
            }
        )
        try await waitOpen()
    }

    private func markOpen() {
        opened = true
        attempts = 0
        stateCont.yield("已连接")
        if let waiter = openWaiter {
            openWaiter = nil
            waiter.resume()
        }
    }

    private func waitOpen() async throws {
        if opened { return }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    Task { await self?.storeWaiter(continuation) }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 15_000_000_000)
                throw OneBotError(action: "连接", message: "握手超时")
            }
            try await group.next()
            group.cancelAll()
        }
    }

    private func storeWaiter(_ continuation: CheckedContinuation<Void, Error>) {
        if opened {
            continuation.resume()
        } else if let previous = openWaiter {
            openWaiter = continuation
            previous.resume(throwing: OneBotError(action: "连接", message: "新的连接开始了"))
        } else {
            openWaiter = continuation
        }
    }

    func disconnect() {
        stopped = true
        opened = false
        conn?.close()
        conn = nil
        sseTask?.cancel()
        sseTask = nil
        bridgeBase = nil
        failAll("连接已断开")
        stateCont.yield("已断开")
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONAny.self, from: data),
              case .object(let dict) = value else { return }

        if let echo = dict["echo"]?.stringValue, let continuation = pending.removeValue(forKey: echo) {
            if let retcode = dict["retcode"]?.intValue, retcode != 0 {
                let message = dict["message"]?.stringValue ?? dict["wording"]?.stringValue ?? "retcode \(retcode)"
                continuation.resume(throwing: OneBotError(action: "请求", message: message))
            } else {
                continuation.resume(returning: dict["data"] ?? .null)
            }
            return
        }

        if dict["post_type"]?.stringValue == "message" {
            eventCont.yield(dict)
        }
    }

    // MARK: - 经 PC 端桥接（手表只走 HTTP）

    private func connectBridge() async throws {
        var base = url
        if base.path.hasSuffix("/") { base = base.deletingLastPathComponent() }
        bridgeBase = base
        bridgeEndpoint = base

        let healthURL = base.appendingPathComponent("healthz")
        let reqId = UUID().uuidString
        var request = URLRequest(url: healthURL)
        request.httpMethod = "GET"
        request.setValue(reqId, forHTTPHeaderField: "X-Request-ID")
        request.timeoutInterval = 15

        let start = Date()
        do {
            let (data, response) = try await BridgeSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let rid = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Request-ID") ?? reqId
            print("watchqq GET /healthz status=\(code) reqid=\(rid) ms=\(ms) bytes=\(data.count)")
            if code == 200 {
                await markOpen()
                startPolling(base: base)
                return
            }
            bridgeBase = nil
            bridgeEndpoint = nil
            throw OneBotError(action: "连接", message: "healthz HTTP \(code) reqid=\(rid)")
        } catch {
            bridgeBase = nil
            bridgeEndpoint = nil
            let ns = error as NSError
            print("watchqq GET /healthz error \(ns.domain) \(ns.code) reqid=\(reqId)")
            throw OneBotError(action: "连接", message: "healthz \(ns.domain) \(ns.code) reqid=\(reqId)")
        }
    }

    ///公网长连接（SSE）会被 Cloudflare 断流：改成每 2 秒拉一次最近事件，短请求不怕断
    private func startPolling(base: URL) {
        sseTask?.cancel()
        sseTask = Task { [weak self] in
            while true {
                guard let self else { return }
                if Task.isCancelled { return }
                do {
                    var evc = URLComponents(url: base.appendingPathComponent("events/poll"), resolvingAgainstBaseURL: false)
                    evc?.queryItems = [URLQueryItem(name: "k", value: ChatStore.bridgeToken)]
                    var request = URLRequest(url: evc?.url ?? base.appendingPathComponent("events/poll"))
                    request.timeoutInterval = 20
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (data, response) = try await BridgeSession.shared.data(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        throw OneBotError(action: "事件流", message: "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                    }
                    if let text = String(data: data, encoding: .utf8) {
                        for line in text.components(separatedBy: "\n") where line.hasPrefix("data: ") {
                            await self.ingestSSE(String(line.dropFirst(6)))
                        }
                    }
                } catch {
                    await self.noteState("事件拉取失败：\(error.localizedDescription)")
                }
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func startSSE(base: URL) {
        sseTask?.cancel()
        sseTask = Task { [weak self] in
            while true {
                guard let self else { return }
                if Task.isCancelled { return }
                do {
                    var evc = URLComponents(url: base.appendingPathComponent("events"), resolvingAgainstBaseURL: false)
        evc?.queryItems = [URLQueryItem(name: "k", value: ChatStore.bridgeToken)]
        var request = URLRequest(url: evc?.url ?? base.appendingPathComponent("events"))
                    request.timeoutInterval = 3600
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await BridgeSession.shared.bytes(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        throw OneBotError(action: "事件流", message: "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                    }
                    for try await line in bytes.lines {
                        if Task.isCancelled { return }
                        guard line.hasPrefix("data: ") else { continue }
                        let payload = String(line.dropFirst(6))
                        await self.ingestSSE(payload)
                    }
                } catch {
                    await self.noteState("事件流断开：\(error.localizedDescription)")
                }
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func ingestSSE(_ text: String) async {
        // 轮询会重复拉到同一批事件：按 message_id 去重，只处理新消息
        if let keyData = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: keyData) as? [String: Any],
           let mid = (obj["message"] as? [String: Any])?["message_id"] {
            let key = String(describing: mid)
            if seenEventIDs.contains(key) { return }
            seenEventIDs.insert(key)
            if seenEventIDs.count > 600 { seenEventIDs.removeAll() }
        }
        guard let data = text.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONAny.self, from: data),
              case .object(let record) = value,
              case .object(let message)? = record["message"] else { return }
        if message["post_type"]?.stringValue == "message" {
            eventCont.yield(message)
        }
    }

    private func noteState(_ text: String) {
        stateCont.yield(text)
    }

    private func handleDrop(_ reason: String) async {
        opened = false
        conn = nil
        failAll(reason)
        guard !stopped else { return }
        attempts += 1
        let delay = min(Double(attempts) * 2.0, 20.0)
        stateCont.yield("\(reason)，\(Int(delay)) 秒后重连…")
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        guard !stopped else { return }
        do {
            try await connect()
        } catch {
            stateCont.yield("重连失败：\(error.localizedDescription)")
        }
    }

    private func failAll(_ reason: String) {
        let snapshot = pending
        pending.removeAll()
        for (_, continuation) in snapshot {
            continuation.resume(throwing: OneBotError(action: "连接", message: reason))
        }
    }

    // MARK: - 请求

    private func send(_ payload: [String: JSONAny]) async throws {
        if bridgeBase != nil, let action = payload["action"]?.stringValue {
            var dict: [String: JSONAny] = [:]
            if case .object(let obj)? = payload["params"] { dict = obj }
            _ = try await bridgeCall(action, dict)
            return
        }
        guard let conn else { throw OneBotError(action: "发送", message: "还没连上网关") }
        let data = try JSONEncoder().encode(JSONAny.object(payload))
        guard let text = String(data: data, encoding: .utf8) else {
            throw OneBotError(action: "发送", message: "编码失败")
        }
        guard conn.send(text) else {
            throw OneBotError(action: "发送", message: "连接已断开")
        }
    }

    /// 桥接地址（外部用来直接打桥接的扩展接口，可从任意线程读）
    nonisolated(unsafe) private(set) var bridgeEndpoint: URL?

    func call(_ action: String, _ params: [String: JSONAny] = [:]) async throws -> JSONAny {
        // fixed entry: WebSocket only
        if bridgeBase == nil, conn == nil { try await connect() }
        let echo = UUID().uuidString
        let payload: [String: JSONAny] = [
            "action": .str(action),
            "params": .object(params),
            "echo": .str(echo)
        ]
        try await send(payload)
        return try await withThrowingTaskGroup(of: JSONAny.self) { group in
            group.addTask {
                try await self.waitPending(echo)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 18_000_000_000)
                throw OneBotError(action: action, message: "网关没响应")
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private func bridgeCall(_ action: String, _ params: [String: JSONAny]) async throws -> JSONAny {
        guard let base = bridgeBase else {
            throw OneBotError(action: action, message: "还没连上桥接")
        }
        let body = try JSONEncoder().encode(JSONAny.object(params))
        let rid = UUID().uuidString
        let endpoint = base.appendingPathComponent("api").appendingPathComponent(action)
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "k", value: ChatStore.bridgeToken)]
        var request = URLRequest(url: components?.url ?? endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
        request.setValue("WatchQQ/80", forHTTPHeaderField: "User-Agent")
        request.setValue(rid, forHTTPHeaderField: "X-Request-ID")
        // 图片走 base64，几 MB 的 body 在手表上要慢慢传，按体积放宽
        request.timeoutInterval = body.count > 400_000 ? 120 : 25
        request.httpBody = body
        let (data, response) = try await BridgeSession.shared.data(for: request)
        let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let cfRay = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "cf-ray") ?? "-"
        print("watchqq POST /api/\(action) reqid=\(rid) status=\(httpCode) cfray=\(cfRay) bytes=\(data.count)")
        guard httpCode == 200 else {
            throw OneBotError(action: action, message: "桥接返回 HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0) reqid=\(rid)")
        }
        let value = (try? JSONDecoder().decode(JSONAny.self, from: data)) ?? .null
        guard case .object(let dict) = value else {
            throw OneBotError(action: action, message: "返回不是 JSON 对象 reqid=\(rid)")
        }
        if let retcode = dict["retcode"]?.intValue, retcode != 0 {
            throw OneBotError(action: action, message: dict["message"]?.stringValue ?? "retcode \(retcode)")
        }
        return dict["data"] ?? .null
    }

    private func waitPending(_ echo: String) async throws -> JSONAny {
        try await withCheckedThrowingContinuation { continuation in
            pending[echo] = continuation
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 19_000_000_000)
                await self?.expire(echo)
            }
        }
    }

    private func expire(_ echo: String) {
        if let continuation = pending.removeValue(forKey: echo) {
            continuation.resume(throwing: OneBotError(action: "请求", message: "网关没响应"))
        }
    }
    // MARK: - 常用动作

    func loginInfo() async throws -> LoginInfo {
        try await decode("get_login_info", as: LoginInfo.self)
    }

    func groups() async throws -> [GroupInfo] {
        try await decode("get_group_list", as: [GroupInfo].self)
    }

    func friends() async throws -> [FriendInfo] {
        try await decode("get_friend_list", as: [FriendInfo].self)
    }

    func groupMembers(group: Int) async throws -> [GroupMember] {
        let value = try await call("get_group_member_list", ["group_id": .num(group)])
        guard let array = value.arrayValue else { return [] }
        return array.compactMap { item in
            guard let userId = item["user_id"]?.intValue else { return nil }
            let card = item["card"]?.stringValue ?? ""
            let nick = item["nickname"]?.stringValue ?? ""
            let name = card.isEmpty ? nick : card
            return GroupMember(id: "\(group)-\(userId)", userId: userId,
                               name: nick, card: card,
                               )
        }
    }

    func history(for target: ChatTarget, before seq: Int?, count: Int = 20) async throws -> [RawMessage] {
        var params: [String: JSONAny] = ["count": .num(count)]
        if let seq { params["message_seq"] = .num(seq) }
        let action: String
        if target.isGroup {
            action = "get_group_msg_history"
            params["group_id"] = .num(target.peerId)
        } else {
            action = "get_friend_msg_history"
            params["user_id"] = .num(target.peerId)
        }
        let payload = try await decode(action, params, as: HistoryPayload.self)
        return payload.messages
    }

    func send(segments: [Segment], to target: ChatTarget) async throws -> Int? {
        let message: JSONAny = .array(segments.map { segment in
            .object(["type": .str(segment.type), "data": .object(segment.data)])
        })
        var params: [String: JSONAny] = ["message": message]
        let action: String
        if target.isGroup {
            action = "send_group_msg"
            params["group_id"] = .num(target.peerId)
        } else {
            action = "send_private_msg"
            params["user_id"] = .num(target.peerId)
        }
        let value = try await call(action, params)
        if case .object(let dict) = value, let id = dict["message_id"]?.intValue { return id }
        return nil
    }

    func recall(messageId: Int) async throws {
        _ = try await call("delete_msg", ["message_id": .num(messageId)])
    }

    func imageURL(file: String) async throws -> URL? {
        if let base = bridgeBase, !file.hasPrefix("base64://") {
            var comps = URLComponents(url: base.appendingPathComponent("image"),
                                       resolvingAgainstBaseURL: false)
            comps?.queryItems = [URLQueryItem(name: "file", value: file), URLQueryItem(name: "k", value: ChatStore.bridgeToken)]
            return comps?.url
        }
        let value = try await call("get_image", ["file": .str(file)])
        return url(from: value)
    }

    func recordURL(file: String) async throws -> URL? {
        if let base = bridgeBase, !file.hasPrefix("base64://") {
            var comps = URLComponents(url: base.appendingPathComponent("image"),
                                       resolvingAgainstBaseURL: false)
            comps?.queryItems = [URLQueryItem(name: "file", value: file), URLQueryItem(name: "k", value: ChatStore.bridgeToken)]
            return comps?.url
        }
        let value = try await call("get_record", ["file": .str(file), "out_format": .str("mp3")])
        return url(from: value)
    }

    private func url(from value: JSONAny) -> URL? {
        guard case .object(let dict) = value else { return nil }
        if let raw = dict["url"]?.stringValue, let url = URL(string: raw) { return url }
        if let raw = dict["file"]?.stringValue, raw.hasPrefix("http"), let url = URL(string: raw) { return url }
        return nil
    }

    private func decode<T: Decodable>(_ action: String, _ params: [String: JSONAny] = [:], as type: T.Type) async throws -> T {
        let value = try await call(action, params)
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
