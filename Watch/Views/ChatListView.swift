import SwiftUI

struct ChatListView: View {
    @Environment(ChatStore.self) private var store
    @State private var toast: String?
    @State private var showErrorDetail = false

    private var connected: Bool { store.stateText.contains("已连接") }
    private var connecting: Bool { store.stateText.contains("连接") && !connected }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()

                VStack(spacing: 0) {
                    if store.targets.isEmpty {
                        emptyState
                    } else {
                        list.padding(.top, 30)
                    }
                }
                .overlay(alignment: .top) {
                    header
                        .padding(.horizontal, 8)
                        .padding(.top, -18)
                        .background(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.035, green: 0.047, blue: 0.062),
                                    Color(red: 0.035, green: 0.047, blue: 0.062).opacity(0.88),
                                    Color(red: 0.035, green: 0.047, blue: 0.062).opacity(0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .ignoresSafeArea(edges: .top)
                        )
                }
            }
            .navigationTitle("")
            .navigationDestination(for: ChatTarget.self) { target in
                ConversationView(target: target)
            }
            .sheet(isPresented: $showErrorDetail) { errorSheet }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.7)))
                        .foregroundStyle(.white)
                        .padding(.bottom, 6)
                        .transition(.opacity)
                }
            }
        }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            Text("消息")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            statusChip
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
    }

    private var statusChip: some View {
        Button {
            Task { await store.connect() }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(connected ? Theme.success : (connecting ? Theme.warning : Theme.danger))
                    .frame(width: 5, height: 5)
                    .opacity(connecting ? 0.45 : 1)
                Text(connected ? "在线" : (connecting ? "连接中" : "未连接"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.surface))
            .overlay(Capsule().stroke(Theme.hairline, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.2), value: store.stateText)
    }

    // MARK: - 列表

    private var list: some View {
        List {
            Section {
                ForEach(store.sortedTargets) { target in
                    NavigationLink(value: target) {
                        row(target)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button {
                            store.togglePin(target)
                        } label: {
                            Label(store.pinned.contains(target.id) ? "取消置顶" : "置顶",
                                  systemImage: store.pinned.contains(target.id) ? "pin.slash.fill" : "pin.fill")
                        }
                        .tint(.orange)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable {
            await store.refreshTargets()
        }
    }

    // MARK: - 空状态

    private var emptyState: some View {
        VStack(spacing: 7) {
            Spacer(minLength: 0)

            Image(systemName: store.errorText == nil ? "antenna.radiowaves.left.and.right" : "wifi.exclamationmark")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(Theme.accent.opacity(0.85))
                .symbolRenderingMode(.hierarchical)

            Text(store.targets.isEmpty && store.errorText != nil ? "连不上网关" : "正在连接…")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)

            if let error = store.errorText {
                Text(error.components(separatedBy: "\n").first ?? "")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.danger)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                Button {
                    showErrorDetail = true
                } label: {
                    Text("查看完整错误")
                        .font(.system(size: 10))
                        .underline()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
            } else {
                Text(store.stateText)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
            }

            Button {
                Task { await store.connect() }
            } label: {
                Text("重新连接")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accentDeep)
            .clipShape(Capsule())

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
    }

    private var errorSheet: some View {
        NavigationStack {
            ScrollView {
                Text(store.errorText ?? store.stateText)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
            .navigationTitle("")
        }
    }

    static func ago(_ date: Date?) -> String {
        guard let date else { return "" }
        let diff = Date().timeIntervalSince(date)
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(Int(diff / 60)) 分钟前" }
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            return f.string(from: date)
        }
        if cal.isDateInYesterday(date) { return "昨天" }
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f.string(from: date)
    }

    private func row(_ target: ChatTarget) -> some View {
        HStack(spacing: 8) {
            AvatarView(target: target, size: 30)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) {
                    Text(target.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if store.pinned.contains(target.id) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.orange.opacity(0.9))
                    }
                }
                Text(store.lastPreview[target.id] ?? target.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 2)

            VStack(alignment: .trailing, spacing: 3) {
                Text(ChatListView.ago(store.lastActivity[target.id]))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textSecondary)
                if let count = store.unread[target.id], count > 0 {
                    Text("\(min(count, 99))")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Theme.danger))
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func flash(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            withAnimation { toast = nil }
        }
    }
}
