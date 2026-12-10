import AVFoundation
import SwiftUI

/// 录音 + 本地转写。watchOS 走「点击说话 → 再点停止」，录完能自己听一遍再决定发不发。
final class VoiceRecorder: NSObject, ObservableObject {
    @Published var recording = false
    @Published var seconds: Double = 0
    @Published var error: String?

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var fileURL: URL?

    func start() {
        stopPlayback()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default)
            try session.setActive(true)
        } catch {
            self.error = "麦克风打不开：\(error.localizedDescription)"
            return
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("watchqq-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32000
        ]
        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.record()
            self.recorder = recorder
            self.fileURL = url
            recording = true
            seconds = 0
            error = nil
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.seconds = self.recorder?.currentTime ?? 0
            }
        } catch {
            self.error = "录音失败：\(error.localizedDescription)"
        }
    }

    /// 停止录音（文件保留，方便试听与转写）
    func stop() {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recording = false
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func preview() {
        guard let url = fileURL else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.play()
            self.player = player
        } catch {
            self.error = "试听失败：\(error.localizedDescription)"
        }
    }

    func stopPlayback() {
        player?.stop()
        player = nil
    }

    /// 交给上层发送，返回 (base64, 秒数)
    func finish() -> (String, Int)? {
        stop()
        stopPlayback()
        guard let url = fileURL else { return nil }
        defer {
            try? FileManager.default.removeItem(at: url)
            fileURL = nil
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let duration = max(1, Int(seconds.rounded()))
        return (data.base64EncodedString(), duration)
    }

    func cancel() {
        stop()
        stopPlayback()
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
        fileURL = nil
    }
}

struct VoiceRecorderView: View {
    @StateObject private var recorder = VoiceRecorder()
    @Environment(\.dismiss) private var dismiss
    var onFinish: (String, Int) -> Void

    private var hasClip: Bool { !recorder.recording && recorder.seconds > 0 }

    var body: some View {
        VStack(spacing: 6) {
            Text(recorder.recording ? String(format: "%.1f 秒", recorder.seconds) : "点击说话")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(recorder.recording ? .red : .secondary)

            Button {
                if recorder.recording {
                    recorder.stop()
                } else {
                    recorder.start()
                }
            } label: {
                Image(systemName: recorder.recording ? "stop.circle.fill" : "mic.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(recorder.recording ? .red : .accentColor)
            }
            .buttonStyle(.plain)

            if let error = recorder.error {
                Text(error).font(.system(size: 10)).foregroundStyle(.red).lineLimit(2)
            }

            HStack(spacing: 6) {
                if hasClip {
                    small("试听") { recorder.preview() }
                                        small("重录") { recorder.cancel(); recorder.start() }
                }
                small("取消") {
                    recorder.cancel()
                    dismiss()
                }
            }

            if hasClip {
                Button {
                    if let (base64, seconds) = recorder.finish() {
                        onFinish(base64, seconds)
                    }
                    dismiss()
                } label: {
                    Text("发送")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .fill(Color.green.opacity(0.55))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .onDisappear { recorder.cancel() }
    }

    private func small(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color(white: 0.22)))
        }
        .buttonStyle(.plain)
    }
}
