import SwiftUI

/// 三个标签页：常用表情 / 表情包（收藏 + 最近聊天图片）/ 全部 QQ 表情（分页加载）
struct StickerPanel: View {
    var faceURL: (Int) -> URL? = { _ in nil }
    var onPickFace: (Int) -> Void
    var onPickSticker: (String) -> Void
    var loadStickers: () async -> [String]

    @State private var mode = 0
    @State private var stickers: [String] = []
    @State private var loading = false
    @State private var loaded = false
    /// 全部表情一次只铺 60 个，滚到底再加载，不然 272 个动图会一起请求把网络打死
    @State private var visibleCount = 60

    private let faces: [Int] = [1, 5, 6, 7, 12, 13, 14, 20, 21, 23, 24, 25,
                                26, 27, 28, 29, 30, 31, 32, 33, 34, 35,
                                178, 179, 264, 265, 266]

    private let allFaces: [Int] = Array(1...272)
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 3) {
                tab("常用", 0)
                tab("表情包", 1)
                tab("全部", 2)
            }

            switch mode {
            case 0: faceGrid
            case 2: allFaceGrid
            default: stickerGrid
            }
        }
        .navigationTitle("表情")
    }

    private func tab(_ title: String, _ index: Int) -> some View {
        Button {
            mode = index
        } label: {
            Text(title)
                .font(.system(size: 12, weight: mode == index ? .semibold : .regular))
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color(white: mode == index ? 0.30 : 0.16))
                )
        }
        .buttonStyle(.plain)
    }

    private var faceGrid: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 4) {
                ForEach(faces, id: \.self) { id in
                    cell(id)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var allFaceGrid: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 4) {
                ForEach(allFaces.prefix(visibleCount), id: \.self) { id in
                    cell(id)
                }
            }
            .padding(.horizontal, 4)

            if visibleCount < allFaces.count {
                Button {
                    visibleCount = min(allFaces.count, visibleCount + 60)
                } label: {
                    Text("加载更多（\(visibleCount)/\(allFaces.count)）")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(white: 0.18))
                        )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 4)
            }
        }
    }

    private func cell(_ id: Int) -> some View {
        Button {
            onPickFace(id)
        } label: {
            Group {
                if let url = faceURL(id) {
                    GifView(url: url, size: 30)
                } else {
                    Text(Emoji.face(for: id)).font(.system(size: 18))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(white: 0.18))
            )
        }
        .buttonStyle(.plain)
    }

    private var stickerGrid: some View {
        ScrollView {
            if loading && stickers.isEmpty {
                ProgressView().padding(.top, 18)
            } else if stickers.isEmpty {
                VStack(spacing: 6) {
                    Text("没拿到表情包").font(.system(size: 12))
                    Text("要电脑端桥接在线").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .padding(.top, 16)
            } else {
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(stickers, id: \.self) { url in
                        Button {
                            onPickSticker(url)
                        } label: {
                            Group {
                                if let link = URL(string: url) {
                                    GifView(url: link, size: 40)
                                } else {
                                    Image(systemName: "photo").foregroundStyle(.secondary)
                                }
                            }
                            .frame(height: 42)
                            .frame(maxWidth: .infinity)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(white: 0.18))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
        .task {
            guard !loaded else { return }
            loaded = true
            loading = true
            stickers = await loadStickers()
            loading = false
        }
    }
}
