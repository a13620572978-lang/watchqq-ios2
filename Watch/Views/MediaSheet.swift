import AVFoundation
import AVKit
import SwiftUI

/// 图片缩放 / 视频播放 / 语音播放，都放在一个薄的 sheet 里。
struct MediaSheet: View {
    let item: MediaPreview
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 6) {
            switch item.kind {
            case .image:
                ZoomableImage(url: item.url)
            case .video:
                VideoPlayer(player: AVPlayer(url: item.url))
                    .ignoresSafeArea()
            case .audio:
                AudioPlayerView(url: item.url)
            }

        }
    }
}

private struct AudioPlayerView: View {
    let url: URL
    @State private var player = AVPlayer()

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 52))
                .foregroundStyle(.cyan)
            HStack(spacing: 12) {
                Button {
                    player.play()
                } label: {
                    Image(systemName: "play.fill")
                }
                Button {
                    player.pause()
                } label: {
                    Image(systemName: "pause.fill")
                }
            }
            .buttonStyle(.plain)
        }
        .onAppear {
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
        }
        .onDisappear {
            player.pause()
        }
    }
}


/// 表冠缩放图片：数码表冠调节倍数，双击回到 1x
struct ZoomableImage: View {
    let url: URL
    @State private var scale: Double = 1
    @State private var offset: CGSize = .zero
    @State private var dragging: CGSize = .zero
    @FocusState private var crownFocused: Bool

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .scaleEffect(scale)
                            .offset(x: offset.width + dragging.width, y: offset.height + dragging.height)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture()
                                    .onChanged { dragging = $0.translation }
                                    .onEnded { value in
                                        offset.width += value.translation.width
                                        offset.height += value.translation.height
                                        dragging = .zero
                                    }
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(.easeOut(duration: 0.15)) {
                                    scale = 1
                                    offset = .zero
                                }
                            }
                    case .failure:
                        Text("图片加载失败").font(.system(size: 12))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    default:
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .clipped()
#if os(watchOS)
            .focusable(true)
            .focused($crownFocused)
            .focusEffectDisabled()
            .digitalCrownRotation($scale, from: 1, through: 6, by: 0.08,
                                  sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: false)
            .onAppear { crownFocused = true }
#else
            .gesture(MagnificationGesture()
                .onChanged { value in scale = min(6, max(1, value)) }
                .onEnded { _ in })
#endif

            HStack(spacing: 6) {
                Text(String(format: "%.1fx", scale))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { scale = 1; offset = .zero }
                } label: {
                    Text("复位").font(.system(size: 10))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
