import ImageIO
import SwiftUI
import UIKit

/// GIF 动图：watchOS 的 Image/AsyncImage 都不会播放多帧图，
/// 这里用 CGImageSource 把帧拆出来，再用 TimelineView 手动轮播。
struct GifView: View {
    let url: URL
    var size: CGFloat = 26
    var loops: Bool = true

    @State private var frames: [UIImage] = []
    @State private var delay: Double = 0.1

    var body: some View {
        Group {
            if frames.count > 1 {
                TimelineView(.periodic(from: .now, by: delay)) { timeline in
                    let step = Int(timeline.date.timeIntervalSinceReferenceDate / delay)
                    let index = loops ? step % frames.count : min(step, frames.count - 1)
                    Image(uiImage: frames[index])
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(width: size, height: size)
                }
            } else if let first = frames.first {
                Image(uiImage: first)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                ProgressView()
                    .frame(width: size, height: size)
                    .scaleEffect(0.5)
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        if let cached = GifCache.shared.frames(for: url) {
            frames = cached.frames
            delay = cached.delay
            return
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
        let decoded = GifCodec.decode(data)
        frames = decoded.frames
        delay = decoded.delay
        GifCache.shared.store(url, decoded)
    }
}

enum GifCodec {
    static func decode(_ data: Data) -> (frames: [UIImage], delay: Double) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return ([], 0.1)
        }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else {
            guard let image = UIImage(data: data) else { return ([], 0.1) }
            return ([image], 0.1)
        }
        var frames: [UIImage] = []
        var totalDelay = 0.0
        for index in 0..<count {
            guard let cg = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            frames.append(UIImage(cgImage: cg))
            totalDelay += frameDelay(source, index)
        }
        let delay = frames.isEmpty ? 0.1 : max(0.05, totalDelay / Double(frames.count))
        return (frames, delay)
    }

    private static func frameDelay(_ source: CGImageSource, _ index: Int) -> Double {
        guard
            let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
            let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        else { return 0.1 }
        let unclamped = gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double
        let clamped = gif[kCGImagePropertyGIFDelayTime] as? Double
        let value = unclamped ?? clamped ?? 0.1
        return value < 0.02 ? 0.1 : value
    }
}

final class GifCache {
    static let shared = GifCache()
    private var storage: [String: (frames: [UIImage], delay: Double)] = [:]
    private let lock = NSLock()

    func frames(for url: URL) -> (frames: [UIImage], delay: Double)? {
        lock.lock(); defer { lock.unlock() }
        return storage[url.absoluteString]
    }

    func store(_ url: URL, _ value: (frames: [UIImage], delay: Double)) {
        lock.lock(); defer { lock.unlock() }
        if storage.count > 80 { storage.removeAll() }
        storage[url.absoluteString] = value
    }
}
