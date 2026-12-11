import AVFoundation
import UIKit
import Foundation
import Observation

@MainActor
@Observable
final class ChatStore {
    // 设置
    var serverText: String {
        didSet { UserDefaults.standard.set(serverText, forKey: "watchqq.server") }
    }
    var tokenText: String {
        didSet { UserDefaults.standard.set(tokenText, forKey: "watchqq.token") }
    }

    // 状态
    var selfId: Int = 0
    var stateText: String = "未连接"
    var errorText: String?
    var targets: [ChatTarget] = []
    private(set) var names: [String: String] = [:]
    private(set) var members: [String: [GroupMember]] = [:]
    var messages: [String: [ChatMessage]] = [:]
    /// 自己发的语音：时长与转写只在本地记（QQ 侧不返回）
    var durations: [Int: Int] = [:]
    /// 语音转文字：别人的语音按消息 id 缓存，转过的就不再问
    var heard: [Int: String] = [:]
    var hearing: Set<Int> = []
    var unread: [String: Int] = [:]
    var lastPreview: [String: String] = [:]
    var lastActivity: [String: Date] = [:]
    var loading: Set<String> = []
    var activeTargetId: String?

    private var client: OneBotClient?
    private var eventTask: Task<Void, Never>?
    private var stateTask: Task<Void, Never>?
    private var started = false
    private var imageCache: [String: URL] = [:]
    private var recordCache: [String: URL] = [:]

    init() {
        pinned = Set(UserDefaults.standard.stringArray(forKey: "watchqq.pinned") ?? [])
        serverText = ChatStore.endpoints.first ?? ""
        tokenText = Self.defaultToken
    }

    private var connectedBase: String?

    var isConfigured: Bool { !serverText.trimmingCharacters(in: .whitespaces).isEmpty }

    /// 按最近活跃排序：有未读的排前面，其次是时间。
    /// 手动置顶的会话（手表本地保存，与手机 QQ 的置顶互相独立）
    /// 引用详情本地缓存：网关那边查不到旧消息时，手表自己还能显示
    private var quotedCache: [Int: String] = [:] {
        didSet {
            guard quotedCache.count > 300 else { return }
            for key in quotedCache.keys.prefix(quotedCache.count - 300) { quotedCache.removeValue(forKey: key) }
        }
    }
    var pinned: Set<String> {
        didSet { UserDefaults.standard.set(Array(pinned), forKey: "watchqq.pinned") }
    }

    func togglePin(_ target: ChatTarget) {
        if pinned.contains(target.id) { pinned.remove(target.id) } else { pinned.insert(target.id) }
    }

    var sortedTargets: [ChatTarget] {
        targets.sorted { lhs, rhs in
            let leftPin = pinned.contains(lhs.id)
            let rightPin = pinned.contains(rhs.id)
            if leftPin != rightPin { return leftPin }
            let leftUnread = (unread[lhs.id] ?? 0) > 0
            let rightUnread = (unread[rhs.id] ?? 0) > 0
            if leftUnread != rightUnread { return leftUnread }
            let left = lastActivity[lhs.id] ?? .distantPast
            let right = lastActivity[rhs.id] ?? .distantPast
            return left > right
        }
    }

    /// 固定入口：HTTPS 443（Cloudflare 隧道 → 桥接）
    static let defaultToken = "wristfeed2026"
    func start() async {
        guard !started else { return }
        started = true
        await connect()
        if client == nil { started = false }
    }

    static var endpoints: [String] { [RemoteConfigStore.shared.fixedEndpoint] }

    static let bridgeToken = "wq_7Hq2nTk9cVbLm4Xz8YpR3sD6fG1jK5"

    func connect() async {
        stateText = "连接中…"
        errorText = nil
        eventTask?.cancel()
        stateTask?.cancel()

        let endpoint = RemoteConfigStore.shared.fixedEndpoint
        guard let url = URL(string: endpoint) else {
            stateText = "连接失败"
            errorText = "入口无效：\(endpoint)"
            return
        }
        let client = OneBotClient(url: url, token: Self.defaultToken)
        do {
            let health = await ChatStore.healthProbe()
            if let err = health {
                stateText = "连接失败"
                errorText = "https://wq.watchqq-nany.asia\nhealthz: \(err)"
                return
            }
            let info = try await client.loginInfo()
            self.client = client
            serverText = endpoint
            selfId = info.user_id
            stateText = "已连接 · \(info.nickname)"
            stateTask = Task { [weak self] in
                for await text in client.states {
                    await MainActor.run { self?.stateText = text }
                }
            }
            eventTask = Task { [weak self] in
                for await event in client.events {
                    await MainActor.run { self?.handleEvent(event) }
                }
            }
            await refreshTargets()
        } catch {
            let ns = error as NSError
            let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            stateText = "连接失败"
            errorText = "https://wq.watchqq-nany.asia\n\(detail)\n[\(ns.domain) \(ns.code)]"
        }
    }

    /// GET /healthz（与 WatchNetTest 相同的请求形态和 URLSession 配置）。
    /// 返回 nil 表示通过；返回字符串表示失败原因（含状态码或 NSError）。
    static func healthProbe() async -> String? {
        // 与 WatchNetTest 完全相同的探测实现；首轮 -1003/超时重试，避开手表唤醒瞬间
        var last: NetProbe.Result?
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 2_000_000_000) }
            let r = await NetProbe.probeHealthz()
            last = r
            print("watchqq GET /healthz status=\(r.status) reqid=\(r.requestId) ms=\(r.durationMs) bytes=\(r.bytes) err=\(r.errorDomain ?? "-") \(r.errorCode ?? 0) path=\(r.finalPath)")
            if r.ok { return nil }
            if r.status != 0 { return "HTTP \(r.status) reqid=\(r.requestId)" }
        }
        return last?.summary ?? "unknown"
    }

    /// 连接前先打一次 /ping，把路径、状态码、CF-Ray 和耗时记下来。
    static func pingProbe() async -> String? {
        var comps = URLComponents(string: RemoteConfigStore.shared.fixedEndpoint + "/ping")
        comps?.queryItems = [URLQueryItem(name: "k", value: Self.bridgeToken)]
        guard let url = comps?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        let start = Date()
        do {
            let (data, resp) = try await BridgeSession.shared.data(for: request)
            let http = resp as? HTTPURLResponse
            let code = http?.statusCode ?? -1
            let ray = http?.value(forHTTPHeaderField: "CF-Ray") ?? "-"
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            print("watchqq ping path=/ping status=\(code) cfray=\(ray) ms=\(ms) bytes=\(data.count)")
            return "\(code) \(ms)ms"
        } catch {
            let ns = error as NSError
            print("watchqq ping path=/ping error=\(ns.code) \(ns.localizedDescription)")
            return "失败 \(ns.code)"
        }
    }

    // MARK: - 列表

    func refreshTargets() async {
        guard let client else { return }
        do {
            async let groups = client.groups()
            async let friends = client.friends()
            let (groupList, friendList) = try await (groups, friends)
            var mapped: [ChatTarget] = []
            for group in groupList {
                mapped.append(ChatTarget(kind: .group, peerId: group.group_id,
                                         name: group.group_name,
                                         detail: "群聊" + (group.member_count.map { " · \($0) 人" } ?? "")))
            }
            for friend in friendList {
                let name = (friend.remark?.isEmpty == false ? friend.remark : friend.nickname) ?? "好友"
                mapped.append(ChatTarget(kind: .friend, peerId: friend.user_id,
                                         name: name, detail: "好友"))
            }
            targets = mapped
        } catch {
            errorText = "拉列表失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 历史

    func loadHistory(for target: ChatTarget, older: Bool = false) async {
        guard let client else { return }
        if loading.contains(target.id) { return }
        loading.insert(target.id)
        defer { loading.remove(target.id) }
        let existing = messages[target.id] ?? []
        let oldestSeq = older ? existing.first?.seq : nil
        do {
            let raw = try await client.history(for: target, before: oldestSeq, count: 20)
            let converted = raw.compactMap { $0.toChatMessage(selfId: selfId) }
                .sorted { $0.timestamp == $1.timestamp ? $0.seq < $1.seq : $0.timestamp < $1.timestamp }
            for m in converted { rememberName(String(m.senderId), m.senderName); cacheQuote(m) }
            if older {
                let known = Set(existing.map(\.id))
                let fresh = converted.filter { !known.contains($0.id) }
                messages[target.id] = fresh + existing
            } else {
                messages[target.id] = converted
                if let last = converted.last {
                    lastPreview[target.id] = last.previewText
                    lastActivity[target.id] = last.timestamp
                }
            }
        } catch {
            errorText = "拉消息失败：\(error.localizedDescription)"
        }
    }

    func cacheQuote(_ message: ChatMessage) {
        let text = (message.isSelf ? "我" : message.senderName) + "：" + message.previewText
        quotedCache[message.id] = text
        if message.seq > 0 { quotedCache[message.seq] = text }
        let plain = quotedCache.reduce(into: [String: String]()) { $0[String($1.key)] = $1.value }
        UserDefaults.standard.set(plain, forKey: "watchqq.quoted")
    }

    func quotedText(_ id: Int) -> String? {
        if let hit = quotedCache[id] { return hit }
        let plain = UserDefaults.standard.dictionary(forKey: "watchqq.quoted") as? [String: String] ?? [:]
        return plain[String(id)]
    }

    func rememberName(_ id: String, _ name: String) {
        let key = id.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !name.isEmpty else { return }
        if names[key] != name { names[key] = name }
    }

    func name(for id: String?, fallback: String = "某人") -> String {
        guard let id else { return fallback }
        return names[id] ?? fallback
    }

    func loadMembers(_ target: ChatTarget) async {
        guard target.isGroup else { return }
        if members[target.id]?.isEmpty == false { return }
        guard let client else { return }
        do {
            let list = try await client.groupMembers(group: target.peerId)
            members[target.id] = list.sorted { $0.display < $1.display }
            for m in list { rememberName(String(m.userId), m.display) }
        } catch {
            // 拉不到就算了，@ 面板会显示空列表
        }
    }

    func sendMention(uid: Int, name: String, to target: ChatTarget) async {
        let segments = [
            Segment(type: "at", data: ["qq": .str(String(uid))]),
            Segment(type: "text", data: ["text": .str(" ")])
        ]
        await send(segments: segments, to: target, placeholder: "@\(name)")
    }

    func enter(_ target: ChatTarget) async {
        Task { await loadMembers(target) }
        activeTargetId = target.id
        unread[target.id] = 0
        if (messages[target.id]?.isEmpty ?? true) {
            await loadHistory(for: target)
        }
    }

    func leave() {
        activeTargetId = nil
    }

    // MARK: - 引用 / 拍一拍

    /// 正在引用的消息（发下一条时带上 reply 段）
    var quoting: ChatMessage?
    /// 每次点「引用」自增，输入栏据此自动展开并聚焦
    var quoteTick: Int = 0
    /// 引用面板上显示的摘要
    var quotingText: String? {
        guard let quoting else { return nil }
        return "\(quoting.senderName)：\(quoting.previewText)"
    }

    func startQuote(_ message: ChatMessage) {
        quoting = message
        quoteTick += 1
    }

    func clearQuote() {
        quoting = nil
    }

    /// 拍一拍（双击头像）：群用 group_poke，好友用 friend_poke，失败退回 send_poke
    func poke(userId: Int, in target: ChatTarget, name: String = "") async {
        let pokeName = name.isEmpty ? "对方" : name
        if client == nil { await connect() }
        guard let client else { return }
        let action = target.isGroup ? "group_poke" : "friend_poke"
        var params: [String: JSONAny] = ["user_id": .num(Double(userId))]
        if target.isGroup { params["group_id"] = .num(Double(target.peerId)) }
        do {
            _ = try await client.call(action, params)
            showBanner("拍了拍 \(pokeName)")
        } catch {
            var fallback: [String: JSONAny] = ["user_id": .num(Double(userId))]
            if target.isGroup {
                fallback["group_id"] = .num(Double(target.peerId))
            }
            _ = try? await client.call("send_poke", fallback)
            showBanner("拍了拍 \(pokeName)")
        }
    }

    /// 屏幕中央那行提示（拍一拍之类），1.5 秒后自动消失
    var pokeBanner: String?

    func showBanner(_ text: String) {
        pokeBanner = text
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if pokeBanner == text { pokeBanner = nil }
        }
    }

    // MARK: - 发送

    func send(text: String, to target: ChatTarget) async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        await send(segments: [Segment(type: "text", data: ["text": .str(body)])], to: target,
                   placeholder: body)
    }

    func send(face id: Int, to target: ChatTarget) async {
        await send(segments: [Segment(type: "face", data: ["id": .str(String(id))])],
                   to: target, placeholder: "[表情]")
    }

    /// 收藏表情（QQ 自定义表情）：拉 URL 列表
    func customFaces() async -> [String] {
        if client == nil { await connect() }
        guard let client else { return [] }
        do {
            let value = try await client.call("fetch_custom_face")
            guard case .array(let rows) = value else { return [] }
            return rows.compactMap { $0.stringValue }.filter { $0.hasPrefix("http") }
        } catch {
            errorText = "表情包：\(error.localizedDescription)"
            return []
        }
    }

    /// 收藏表情只有十来张，再从最近的聊天图片里捞一批当表情包用
    func stickerPool() async -> [String] {
        var urls = await customFaces()
        var seen = Set(urls)
        let recent = messages.values.flatMap { $0 }
            .sorted { $0.timestamp > $1.timestamp }
            .compactMap { msg -> String? in
                for seg in msg.segments where seg.type == "image" {
                    if let raw = seg.text("url"), raw.hasPrefix("http") { return raw }
                }
                return nil
            }
        for url in recent where !seen.contains(url) {
            seen.insert(url)
            urls.append(url)
            if urls.count >= 40 { break }
        }
        return urls
    }

    /// 发表情包（image 段 + subType 1，对方看到的是 QQ 表情包）
    func sendSticker(url: String, to target: ChatTarget) async {
        let segment = Segment(type: "image", data: ["file": .str(url), "sub_type": .num(1)])
        await send(segments: [segment], to: target, placeholder: "[表情包]")
    }

    /// 从手表相册选的图：按质量压到 1.5MB 以下再发（watchOS 没有 UIGraphicsImageRenderer）
    func sendImage(data: Data, to target: ChatTarget) async {
        guard let image = UIImage(data: data) else {
            errorText = "发图：读不出这张图"
            return
        }
        var jpeg: Data?
        for quality in [0.85, 0.7, 0.55, 0.4, 0.28, 0.18] {
            guard let candidate = image.jpegData(compressionQuality: CGFloat(quality)) else { continue }
            jpeg = candidate
            if candidate.count <= 900_000 { break }
        }
        guard let jpeg else {
            errorText = "发图：压缩失败"
            return
        }
        errorText = nil
        let segment = Segment(type: "image", data: ["file": .str("base64://\(jpeg.base64EncodedString())")])
        await send(segments: [segment], to: target, placeholder: "[图片 \(jpeg.count / 1024)KB]")
    }

    /// 让电脑端把剪贴板里的图片发到这个会话（手表没有相册选择器）
    func sendClipboardImage(to target: ChatTarget) async {
        guard let base = client?.bridgeEndpoint else {
            errorText = "发图：需要走电脑端桥接"
            return
        }
        var request = URLRequest(url: base.appendingPathComponent("paste"))
        request.setValue("Bearer \(Self.bridgeToken)", forHTTPHeaderField: "Authorization")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        let body: [String: JSONAny] = [
            "kind": .str(target.isGroup ? "group" : "friend"),
            "id": .num(Double(target.peerId))
        ]
        request.httpBody = try? JSONEncoder().encode(JSONAny.object(body))
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = String(data: data, encoding: .utf8) ?? ""
            if code == 200 && text.contains("\"ok\":true") {
                // 电脑端已经发出去了，这里不用再发
            } else {
                errorText = "发图失败：\(text.prefix(80))"
            }
        } catch {
            errorText = "发图失败：\(error.localizedDescription)"
        }
    }

    func sendVoice(base64: String, duration: Int, to target: ChatTarget) async {
        let segment = Segment(type: "record", data: ["file": .str("base64://" + base64)])
        durations[base64.hashValue] = duration
        await send(segments: [segment], to: target, placeholder: "[语音 " + String(duration) + "]")
    }

    private func send(segments: [Segment], to target: ChatTarget, placeholder: String,
                      silent: Bool = false) async {
        if client == nil { await connect() }
        var segments = segments
        var replied = false
        if let quoted = quoting {
            // 走系统引用：网关的 reply 段需要 data.id 是正整数，
            // 且要能在它自己的消息库里查到那条消息。
            segments.insert(Segment(type: "reply", data: ["id": .str(String(quoted.id))]), at: 0)
            replied = true
            quoting = nil
        }
        guard let client else {
            errorText = "发送：还没连上网关（地址 \(serverText)）"
            return
        }
        do {
            let sentId = try await client.send(segments: segments, to: target)
            if silent { return }
            // 网关会把消息回推，但手表上先乐观插入一条，避免等待感。
            // 必须用网关返回的真实 message_id，否则撤回一定失败。
            let echo = ChatMessage(id: sentId ?? Int(Date().timeIntervalSince1970 * 1000),
                                   seq: (messages[target.id]?.last?.seq ?? 0) + 1,
                                   timestamp: Date(),
                                   senderId: selfId,
                                   senderName: "我",
                                   segments: segments,
                                   isSelf: true)
            messages[target.id, default: []].append(echo)
            lastPreview[target.id] = placeholder
            lastActivity[target.id] = Date()
        } catch {
            // 引用失败（对方那条不在网关的库里）就退成普通消息，别整条发不出去
            if replied, let first = segments.first, first.type == "reply" {
                errorText = nil
                await send(segments: Array(segments.dropFirst()), to: target, placeholder: placeholder, silent: silent)
                return
            }
            errorText = "发送失败：\(error.localizedDescription)"
        }
    }

    func recall(_ message: ChatMessage, in target: ChatTarget) async {
        if client == nil { await connect() }
        guard let client else { return }
        // 乐观插入的旧消息可能带的是本地时间戳 id，先试真实 id，失败再试 seq
        var candidates = [message.id]
        if message.seq > 0, message.seq != message.id { candidates.append(message.seq) }
        var lastError: Error?
        for id in candidates {
            do {
                try await client.recall(messageId: id)
                messages[target.id]?.removeAll { $0.id == message.id }
                showBanner("已撤回")
                return
            } catch {
                lastError = error
            }
        }
        let age = Date().timeIntervalSince1970 - message.timestamp.timeIntervalSince1970
        if age > 120 {
            showBanner("该消息已超过撤回时间")
        } else if let err = lastError {
            showBanner("撤回失败：" + err.localizedDescription)
        } else {
            showBanner("该消息已超过撤回时间")
        }
    }

    // MARK: - 媒体地址

    private func baseURL() -> URL? {
        let raw = connectedBase ?? ChatStore.endpoints.first ?? ""
        return URL(string: raw)
    }

    func faceURL(_ id: Int) -> URL? {
        guard let base = baseURL() else { return nil }
        return base.appendingPathComponent("face/\(id).gif")
    }

    /// 自己发出去的消息回显是 base64://，落成本地文件才能显示
    static func writeBase64(_ raw: String, ext: String) -> URL? {
        let body = raw.replacingOccurrences(of: "base64://", with: "")
        guard let data = Data(base64Encoded: body), !data.isEmpty else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wq-\(abs(raw.hashValue)).\(ext)")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? data.write(to: url)
        }
        return url
    }

    func imageURL(for segment: Segment) async -> URL? {
        if let url = segment.imageURL { return url }
        guard let file = segment.imageFile else { return nil }
        if let cached = imageCache[file] { return cached }
        if file.hasPrefix("base64://") {
            if let url = Self.writeBase64(file, ext: "png") {
                imageCache[file] = url
                return url
            }
            return nil
        }
        guard let client else { return nil }
        if let url = try? await client.imageURL(file: file) {
            imageCache[file] = url
            return url
        }
        return nil
    }

    /// 转文字：直接借电脑上 QQ 自己的语音转文字（网关 fetch_ptt_text）
    func transcribeRecord(for segment: Segment, messageId: Int) async {
        if heard[messageId] != nil || hearing.contains(messageId) { return }
        if client == nil { await connect() }
        guard let client else {
            errorText = "转文字：还没连上网关"
            return
        }
        hearing.insert(messageId)
        // QQ 自己的转写实测返回 error=9，不再等它 20 秒，先走电脑端识别
        let local = await localTranscribe(segment)
        if !local.isEmpty {
            hearing.remove(messageId)
            heard[messageId] = local
            return
        }
        var qqText = ""
        do {
            let value = try await client.call("fetch_ptt_text", ["message_id": .num(messageId)])
            qqText = value["text"]?.stringValue ?? ""
        } catch {
            qqText = ""
        }
        hearing.remove(messageId)
        if !qqText.isEmpty {
            heard[messageId] = qqText
        } else {
            let current = errorText ?? ""
            if current.isEmpty || !current.hasPrefix("转文字：") {
                errorText = "转文字：没认出来（可能太短或环境太吵）"
            }
        }
    }

    private func localTranscribe(_ segment: Segment) async -> String {
        guard let base = baseURL(),
              let file = segment.text("file") else { return "" }
        var request = URLRequest(url: base.appendingPathComponent("asr"))
        request.setValue("Bearer \(Self.bridgeToken)", forHTTPHeaderField: "Authorization")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 150
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["file": file])
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
            let text = (dict["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty, let err = dict["error"] as? String, !err.isEmpty {
                errorText = "转文字：" + err
            }
            return text
        } catch {
            errorText = "转文字：" + error.localizedDescription
            return ""
        }
    }

    /// 播放用：远端地址先落到本地临时文件，AVAudioPlayer 只吃本地文件
    private var audioFiles: [String: URL] = [:]

    /// 对方语音兜底：/image 转出来的可能仍是 SILK，本地解不了就直接问网关要 mp3
    func mp3Fallback(for segment: Segment) async -> URL? {
        guard let client, let file = segment.text("file") else { return nil }
        do {
            let data = try await client.call("get_record", ["file": .str(file), "out_format": .str("mp3")])
            guard let raw = data["base64"]?.stringValue, let bytes = Data(base64Encoded: raw) else { return nil }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("wq-mp3-\(abs(file.hashValue)).mp3")
            try bytes.write(to: url)
            audioFiles[url.absoluteString] = url
            return url
        } catch { return nil }
    }

    func localRecordURL(for segment: Segment) async -> URL? {
        guard let remote = await recordURL(for: segment) else { return nil }
        if remote.isFileURL { return remote }
        let key = remote.absoluteString
        if let cached = audioFiles[key], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        do {
            let (data, _) = try await URLSession.shared.data(from: remote)
            // 只嗅探文件头，绝不拿可疑数据去构造 AVAudioPlayer（SILK 会直接崩）
            let head = [UInt8](data.prefix(4))
            let isAudio: Bool = {
                guard head.count == 4 else { return false }
                if head[0] == 0x52, head[1] == 0x49, head[2] == 0x46, head[3] == 0x46 { return true } // RIFF
                if head[0] == 0x49, head[1] == 0x44, head[2] == 0x33 { return true }                // ID3
                if head[0] == 0xFF, (head[1] & 0xE0) == 0xE0 { return true }                        // MPEG 帧
                if head[0] == 0x4F, head[1] == 0x67, head[2] == 0x67, head[3] == 0x53 { return true } // OggS
                return false
            }()
            if !isAudio { return await mp3Fallback(for: segment) }
            guard !data.isEmpty else { return nil }
            let ext = remote.pathExtension.isEmpty ? "m4a" : remote.pathExtension
            let dst = FileManager.default.temporaryDirectory
                .appendingPathComponent("wq-audio-\(abs(key.hashValue)).\(ext)")
            try data.write(to: dst, options: .atomic)
            audioFiles[key] = dst
            return dst
        } catch {
            return await mp3Fallback(for: segment)
        }
    }

    func recordURL(for segment: Segment) async -> URL? {
        if let url = segment.recordURL { return url }
        guard let file = segment.text("file") else { return nil }
        if let cached = recordCache[file] { return cached }
        if file.hasPrefix("base64://") {
            if let url = Self.writeBase64(file, ext: "m4a") {
                recordCache[file] = url
                return url
            }
            return nil
        }
        guard let client else { return nil }
        if let url = try? await client.recordURL(file: file) {
            recordCache[file] = url
            return url
        }
        return nil
    }

    // MARK: - 实时事件

    private func handleEvent(_ dict: [String: JSONAny]) {
        guard let payload = try? JSONEncoder().encode(JSONAny.object(dict)),
              let parsed = try? JSONDecoder().decode(RawMessage.self, from: payload),
              let message = parsed.toChatMessage(selfId: selfId) else { return }

        rememberName(String(message.senderId), message.senderName)
        cacheQuote(message)
        let kind: ChatTarget.Kind = (parsed.message_type == "group" || parsed.group_id != nil) ? .group : .friend
        let peerId = kind == .group ? (parsed.group_id ?? 0) : message.senderId
        let key = "\(kind.rawValue)-\(peerId)"

        if var list = messages[key] {
            if !list.contains(where: { $0.id == message.id }) {
                list.append(message)
                list.sort { $0.timestamp == $1.timestamp ? $0.seq < $1.seq : $0.timestamp < $1.timestamp }
                messages[key] = list
            }
        } else if let target = targets.first(where: { $0.id == key }) {
            messages[key] = [message]
            _ = target
        }

        lastPreview[key] = message.previewText
        lastActivity[key] = message.timestamp

        if !message.isSelf, activeTargetId != key {
            unread[key, default: 0] += 1
        }
    }
}
