import SwiftUI
import AVFoundation

enum TextSanitizer {
    static func clean(_ raw: String?) -> String {
        guard let raw else { return "" }
        var text = raw
        for token in ["[reply]", "[Reply]", "[REPLY]", "[回复]"] {
            text = text.replacingOccurrences(of: token, with: "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    let target: ChatTarget
    @Environment(ChatStore.self) private var store

    @State private var preview: MediaPreview?
    @State private var playingVoice = false
    @State private var showActions = false
    @State private var showQuote = false

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            if message.isSelf { Spacer(minLength: 20) }
            if !message.isSelf {
                AvatarView(target: senderTarget, size: 17)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        TapGesture(count: 2).onEnded {
                            Task { @MainActor in
                                await store.poke(userId: message.senderId, in: target,
                                                 name: message.senderName)
                            }
                        }
                    )
            }
            VStack(alignment: message.isSelf ? .trailing : .leading, spacing: 1) {
                if !message.isSelf, target.isGroup {
                    Text(message.senderName)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let quotedId {
                    Button { showQuote = true } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrowshape.turn.up.left.fill")
                                .font(.system(size: 8))
                            Text(quotedPreview)
                                .font(.system(size: 9))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(white: 0.26)))
                    }
                    .buttonStyle(.plain)
                }
                content
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(message.isSelf ? AnyShapeStyle(Theme.bubbleSelf)
                                                 : AnyShapeStyle(Theme.bubbleOther))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 0.6)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .onLongPressGesture(minimumDuration: 0.35) {
                        showActions = true
                    }
            }
            if !message.isSelf { Spacer(minLength: 20) }
        }
        .sheet(isPresented: $showActions) {
            MessageActionsSheet(message: message, target: target, preview: $preview)
                .environment(store)
        }
        .sheet(item: $preview) { item in
            MediaSheet(item: item)
        }
        .sheet(isPresented: $showQuote) {
            VStack(alignment: .leading, spacing: 6) {
                Text("回复详情")
                    .font(.system(size: 12, weight: .semibold))
                if let quotedId,
                   let hit = store.messages[target.id]?.first(where: { $0.id == quotedId }) {
                    Text((hit.isSelf ? "我" : hit.senderName) + "：" + hit.previewText)
                        .font(.system(size: 12))
                } else if let quotedId, let cached = store.quotedText(quotedId) {
                    Text(cached)
                        .font(.system(size: 12))
                } else {
                    Text("那条消息不在本地缓存里，往上看应该能找到。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Button("关闭") { showQuote = false }
                    .font(.system(size: 12))
            }
            .padding(8)
        }
    }

    private var quotedId: Int? {
        message.segments.first(where: { $0.type == "reply" })?.int("id")
    }

    private var quotedPreview: String {
        guard let quotedId else { return "回复" }
        if let hit = store.messages[target.id]?.first(where: { $0.id == quotedId }) {
            return "回复 " + (hit.isSelf ? "自己" : hit.senderName) + "：" + TextSanitizer.clean(hit.previewText)
        }
        if let cached = store.quotedText(quotedId) { return "回复 " + TextSanitizer.clean(cached) }
        return "回复了一条消息"
    }

    /// 对方头像用发送者，好友聊天直接用会话对象
    private var senderTarget: ChatTarget {
        if target.isGroup {
            return ChatTarget(kind: .friend, peerId: message.senderId,
                              name: message.senderName, detail: "")
        }
        return target
    }

    /// 自己发的语音：时长与转写都在本地表里，QQ 侧不返回
    private func voiceSeconds(_ segment: Segment) -> String {
        if let raw = segment.text("file"), let n = store.durations[raw.hashValue] { return "\(n)\"" }
        if let n = segment.int("duration") { return "\(n)\"" }
        return "语音"
    }

    @ViewBuilder
    private var content: some View {
        ForEach(Array(message.segments.enumerated()), id: \.offset) { _, segment in
            if segment.type == "text" {
                let cleaned = TextSanitizer.clean(segment.textBody)
                if !cleaned.isEmpty { segmentView(segment) }
            } else {
                segmentView(segment)
            }
        }
    }

    @ViewBuilder
    private func segmentView(_ segment: Segment) -> some View {
        switch segment.type {
        case "text":
            // 网关不支持 reply 段，会把它降级成字面 "[reply]"，这里吃掉
            Text(TextSanitizer.clean(segment.textBody))
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
        case "at":
            Text("@\(store.name(for: segment.atTarget))")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.yellow)
        case "face":
            if let id = segment.faceID, let url = store.faceURL(id) {
                FaceImage(url: url)
            } else {
                Text(Emoji.face(for: segment.faceID ?? 0))
                    .font(.system(size: 20))
            }
        case "image":
            AsyncThumb(urlProvider: { await store.imageURL(for: segment) })
                .contentShape(Rectangle())
                .onTapGesture {
                    Task {
                        if let url = await store.imageURL(for: segment) {
                            preview = MediaPreview(kind: .image, url: url)
                        }
                    }
                }
                .onLongPressGesture(minimumDuration: 0.4) { showActions = true }
        case "record":
            VStack(alignment: .leading, spacing: 3) {
                // 长按整块语音（含秒数/转写）都能弹动作表

                VoiceBar(fallback: voiceSeconds(segment),
                         loader: { await store.localRecordURL(for: segment) })
                if let heard = store.heard[message.id] {
                    Text(heard)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                } else if store.hearing.contains(message.id) {
                    Text("转写中…")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                } else if !message.isSelf {
                    Button {
                        Task { await store.transcribeRecord(for: segment, messageId: message.id) }
                    } label: {
                        Text("转文字")
                            .font(.system(size: 10))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(white: 0.24)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                showActions = true
            })
        case "video":
            Button {
                if let url = segment.videoURL {
                    preview = MediaPreview(kind: .video, url: url)
                }
            } label: {
                Label("视频", systemImage: "play.rectangle.fill")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
        case "reply":
            EmptyView()
        default:
            EmptyView()
        }
    }
}

/// 缩略图：加载完成前显示占位，避免列表跳动。
struct AsyncThumb: View {
    let urlProvider: () async -> URL?
    @State private var url: URL?
    @State private var failed = false

    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure:
                        placeholder(icon: "photo.badge.exclamationmark")
                    default:
                        ProgressView()
                    }
                }
            } else if failed {
                placeholder(icon: "photo.badge.exclamationmark")
            } else {
                ProgressView().task {
                    url = await urlProvider()
                    failed = (url == nil)
                }
            }
        }
        .frame(width: 118, height: 88)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func placeholder(icon: String) -> some View {
        ZStack {
            Color(white: 0.16)
            Image(systemName: icon).foregroundStyle(.secondary)
        }
    }
}

struct MediaPreview: Identifiable {
    enum Kind { case image, video, audio }
    let id = UUID()
    let kind: Kind
    let url: URL
}

enum Emoji {
    static func face(for id: Int) -> String {
        switch id {
        case 1: return "🙂"
        case 5: return "😊"
        case 6: return "😄"
        case 7: return "😁"
        case 12: return "😉"
        case 13: return "😍"
        case 14: return "😳"
        case 20: return "😭"
        case 21: return "😓"
        case 23: return "😅"
        case 24: return "😡"
        case 25: return "😱"
        case 26: return "😴"
        case 27: return "😏"
        case 28: return "😐"
        case 29: return "😶"
        case 30: return "😇"
        case 31: return "😷"
        case 32: return "🤔"
        case 33: return "😜"
        case 34: return "🙄"
        case 35: return "😤"
        case 178: return "🤣"
        case 179: return "😌"
        case 264: return "👍"
        case 265: return "👎"
        case 266: return "✌️"
        default: return "🙂"
        }
    }
}

/// 手表上没有 iOS 那种长按菜单，改成弹一个动作表
struct MessageActionsSheet: View {
    let message: ChatMessage
    let target: ChatTarget
    @Binding var preview: MediaPreview?
    @Environment(ChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                Text(message.previewText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    store.startQuote(message)
                    dismiss()
                } label: {
                    Label("引用", systemImage: "arrowshape.turn.up.left.fill")
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.borderedProminent)

                if !message.isSelf {
                    Button {
                        let target2 = target.isGroup
                            ? ChatTarget(kind: .friend, peerId: message.senderId,
                                         name: message.senderName, detail: "")
                            : target
                        Task { await store.poke(userId: message.senderId, in: target2) }
                        dismiss()
                    } label: {
                        Label("拍一拍", systemImage: "hand.wave.fill")
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.bordered)
                }

                if message.isSelf {
                    Button(role: .destructive) {
                        Task { await store.recall(message, in: target) }
                        dismiss()
                    } label: {
                        Label("撤回", systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 4)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
        }
    }
}


/// QQ 表情：从桥接取真实 gif，一次性加载成动图
struct FaceImage: View {
    let url: URL
    var size: CGFloat = 26

    var body: some View {
        GifView(url: url, size: size)
    }
}


/// 语音条：点一下就地播放，长按气泡出菜单
struct VoiceBar: View {
    let fallback: String
    let loader: () async -> URL?

    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var seconds: Double = 0
    @State private var progress: Double = 0

    private let tick = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    var body: some View {
        Button { toggle() } label: {
            // 进度条铺满整条气泡：静音看不到声音时，也能看出「在播」
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.10))
                    Capsule()
                        .fill(Color.accentColor.opacity(0.55))
                        .frame(width: max(0, min(1, progress)) * geo.size.width)
                    HStack(spacing: 6) {
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 11))
                        Image(systemName: "waveform")
                            .font(.system(size: 15))
                        Text(label)
                            .font(.system(size: 15, weight: .medium))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                }
            }
            .frame(width: 150, height: 34)
        }
        .buttonStyle(.plain)
        .task { await loadDuration() }
        .onReceive(tick) { _ in
            guard let player else { return }
            if player.isPlaying {
                let total = max(player.duration, 0.01)
                progress = min(1, player.currentTime / total)
            } else if playing {
                // 播完了：重置状态，别让「1/2"」和暂停图标留在界面上
                playing = false
                progress = 0
                player.currentTime = 0
            }
        }
    }

    private var label: String {
        if playing, let player, player.duration > 0 {
            return "\(Int(player.currentTime.rounded() + 0.5))/\(Int(player.duration.rounded() + 0.5))\""
        }
        if seconds > 0.4 { return "\(Int(seconds.rounded()))\"" }
        return fallback
    }

    private func loadDuration(retrying: Bool = false) async {
        guard seconds <= 0, let url = await loader() else {
            if !retrying {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                await loadDuration(retrying: true)
            }
            return
        }
        guard url.isFileURL else { return }
        let asset = AVURLAsset(url: url)
        if let d = try? await asset.load(.duration) {
            let value = CMTimeGetSeconds(d)
            if value.isFinite, value > 0 {
                await MainActor.run { seconds = value }
            }
        }
    }

    /// 全局只允许一条语音在播，切到别条时先停掉上一条
    private static var active: AVAudioPlayer?

    private func toggle() {
        if let player {
            if player.isPlaying {
                player.pause()
                playing = false
            } else {
                if player.currentTime >= player.duration - 0.05 { player.currentTime = 0; progress = 0 }
                player.play()
                playing = true
            }
            return
        }
        Task {
            guard let url = await loader() else { return }
            // AVAudioPlayer 只吃本地文件，远端地址会直接抛异常/崩
            guard url.isFileURL else { return }
            do {
                VoiceBar.active?.pause()
                let p = try AVAudioPlayer(contentsOf: url)
                p.prepareToPlay()
                VoiceBar.active = p
                let d = p.duration
                p.play()
                await MainActor.run {
                    player = p
                    playing = true
                    if seconds <= 0, d.isFinite, d > 0 { seconds = d }
                }
            } catch {
                await MainActor.run { playing = false }
            }
        }
    }
}
