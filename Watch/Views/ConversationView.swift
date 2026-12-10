import SwiftUI

struct ConversationView: View {
    let target: ChatTarget
    @Environment(ChatStore.self) private var store
    @State private var draft = ""
    /// watchOS 同一个视图只能挂一个 sheet，两个 isPresented 会互相顶掉（录音器打不开就是这个）
    private enum Panel: String, Identifiable {
        case stickers, recorder
        var id: String { rawValue }
    }
    @State private var panel: Panel?

    private var list: [ChatMessage] { store.messages[target.id] ?? [] }

    struct Row: Identifiable {
        var msg: ChatMessage
        var count: Int
        var id: Int { msg.id }
    }

    /// 连续相同内容（同一句话被多人复读）折叠成一条，右侧标 +N
    private var rows: [Row] {
        var out: [Row] = []
        for message in list {
            let text = plainText(message)
            if !text.isEmpty,
               let last = out.last,
               plainText(last.msg) == text,
               abs(message.timestamp.timeIntervalSince(last.msg.timestamp)) < 120 {
                out[out.count - 1].count += 1
            } else {
                out.append(Row(msg: message, count: 1))
            }
        }
        return out
    }

    private func plainText(_ message: ChatMessage) -> String {
        message.segments.filter { $0.type == "text" }
            .compactMap { $0.textBody }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    Button {
                        Task { await store.loadHistory(for: target, older: true) }
                    } label: {
                        Text(store.loading.contains(target.id) ? "载入中…" : "更早的消息")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)

                    ForEach(rows, id: \.msg.id) { row in
                        HStack(alignment: .bottom, spacing: 3) {
                            MessageBubble(message: row.msg, target: target)
                                .id(row.msg.id)
                            if row.count > 1 {
                                Text("+\(row.count - 1)")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color(white: 0.22)))
                                    .padding(.bottom, 2)
                            }
                        }
                    }
                }
                .padding(.horizontal, 3)
                .padding(.bottom, 4)
            }
            .onChange(of: list.count) { _, _ in
                guard let last = list.last else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
            .onAppear {
                if let last = list.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .overlay {
            if let banner = store.pokeBanner {
                Text(banner)
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.ultraThinMaterial)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(.white.opacity(0.18), lineWidth: 0.8)
                            )
                    )
                    .padding(.horizontal, 10)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .animation(.easeOut(duration: 0.16), value: store.pokeBanner)
        .background(Theme.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            ComposerBar(draft: $draft,
                        onSend: { text in
                            draft = ""
                            Task { await store.send(text: text, to: target) }
                        },
                        onSticker: { panel = .stickers },
                        onRecord: { panel = .recorder },
                        onSendImage: { data in
                            Task { await store.sendImage(data: data, to: target) }
                        },
                        quotingText: store.quotingText,
                        onCancelQuote: { store.clearQuote() },
                        members: store.members[target.id] ?? [],
                        onMention: { member in
                            Task { await store.sendMention(uid: member.userId, name: member.display, to: target) }
                        })
        }
        .task { await store.enter(target) }
        .onDisappear { store.leave() }
        .navigationTitle(target.name)
        .sheet(item: $panel) { which in
            switch which {
            case .stickers:
                StickerPanel(faceURL: { store.faceURL($0) },
                    onPickFace: { faceId in
                        panel = nil
                        Task { await store.send(face: faceId, to: target) }
                    },
                    onPickSticker: { url in
                        panel = nil
                        Task { await store.sendSticker(url: url, to: target) }
                    },
                    loadStickers: { await store.stickerPool() }
                )
            case .recorder:
                VoiceRecorderView { base64, seconds in
                    panel = nil
                    Task { await store.sendVoice(base64: base64, duration: seconds, to: target) }
                }
            }
        }
    }
}
