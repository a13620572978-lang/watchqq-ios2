import SwiftUI
import Foundation
import PhotosUI

struct ComposerBar: View {
    @Binding var draft: String
    var onSend: (String) -> Void
    var onSticker: () -> Void
    var onRecord: () -> Void
    var onSendImage: (Data) -> Void
    var quotingText: String? = nil
    var onCancelQuote: () -> Void = {}
    var members: [GroupMember] = []
    var onMention: (GroupMember) -> Void = { _ in }

    @FocusState private var focused: Bool
    @State private var expanded = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var wantsInput = false
    @State private var showMentions = false

    var body: some View {
        VStack(spacing: 2) {
            if let quotingText {
                HStack(spacing: 4) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 9))
                    Text(quotingText)
                        .font(.system(size: 10))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Button {
                        onCancelQuote()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color(white: 0.24))
                .foregroundStyle(.secondary)
            }
            bar
        }
        .sheet(isPresented: $showMentions) { mentionSheet }
    }

    private var bar: some View {
        Group {
            if expanded {
                HStack(spacing: 4) {
                    Button {
                        focused = false
                        draft = ""
                        expanded = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)

                    if !members.isEmpty {
                        Button { showMentions = true } label: {
                            Image(systemName: "at")
                                .font(.system(size: 14))
                                .frame(width: 24, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                    }

                    TextField("", text: $draft)
                        .focused($focused)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .submitLabel(.send)
                        .onSubmit { flush() }
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .onAppear {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
                        }



                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
            } else {
                // 收起态只保留一排图标：不占输入框空间，点击键盘图标再展开输入
                HStack(spacing: 12) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Image(systemName: "photo")
                            .font(.system(size: 14))
                            .frame(width: 28, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button(action: onSticker) {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 14))
                            .frame(width: 28, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button(action: onRecord) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 14))
                            .frame(width: 28, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        expanded = true
                        wantsInput = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { focused = true }
                    } label: {
                        Image(systemName: "keyboard")
                            .font(.system(size: 14))
                            .frame(width: 28, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 0)
            }
        }
        .onChange(of: quotingText) { _, value in
            guard value != nil else { return }
            expanded = true
            wantsInput = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { focused = true }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    onSendImage(data)
                }
                pickerItem = nil
            }
        }
    }

    private var mentionSheet: some View {
        NavigationStack {
            List(members) { member in
                Button {
                    showMentions = false
                    onMention(member)
                } label: {
                    HStack(spacing: 6) {
                        AvatarView(target: ChatTarget(kind: .friend, peerId: member.userId,
                                                     name: member.display, detail: ""), size: 20)
                        Text(member.display)
                            .font(.system(size: 13))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
            }
            .navigationTitle("选择要 @ 的人")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showMentions = false }
                }
            }
        }
    }

    private func flush() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onSend(text)
        draft = ""
        expanded = false
        focused = false
    }
}
