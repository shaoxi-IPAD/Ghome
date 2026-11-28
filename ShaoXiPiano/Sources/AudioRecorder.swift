import Foundation
import AVFoundation

/// 16kHz 单声道 PCM 录音（对应 Android AudioRecord MIC 16000 MONO PCM_16BIT）
/// 注意：iOS 必须先配置并激活 AVAudioSession，否则 inputNode 格式为 0、tap 无数据。
final class AudioRecorder {
    private var engine: AVAudioEngine?
    private var pcmData: [Int16] = []
    private let lock = NSLock()

    /// 音量回调（0...1），主线程
    var onLevel: ((Float) -> Void)?

    /// 实时分块回调：每拿到一块 16k 单声道 PCM 就回调一次。
    /// 参数为 (本块采样, 本块在整段录音中的起始采样偏移)。
    /// 在音频线程调用，实现方需自行保证线程安全；用于「边录边识别弹到哪一列」。
    var onChunk: (([Int16], Int) -> Void)?

    /// 请求麦克风权限（首次会弹系统授权框）
    static func requestPermission(_ done: @escaping (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { ok in
            DispatchQueue.main.async { done(ok) }
        }
    }

    func start() throws {
        pcmData.removeAll()

        // 1) 录音会话：playAndRecord 允许边录边播（回听/标准答案）
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord,
                                mode: .measurement,
                                options: [.defaultToSpeaker, .allowBluetooth])
        try session.setPreferredSampleRate(16000)
        try session.setPreferredIOBufferDuration(0.05)
        try session.setActive(true)

        // 2) 引擎 + tap
        let eng = AVAudioEngine()
        let input = eng.inputNode
        var fmt = input.inputFormat(forBus: 0)
        if fmt.sampleRate <= 0 || fmt.channelCount == 0 {
            // 会话刚激活时偶尔取不到，退回一个可用格式
            fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        }

        input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] buf, _ in
            guard let self = self else { return }
            let converted = self.resampleTo16kMono(buf)
            guard !converted.isEmpty else { return }
            self.lock.lock()
            let offset = self.pcmData.count
            self.pcmData.append(contentsOf: converted)
            self.lock.unlock()

            // 实时定位：把本块连同其绝对偏移交给上层（在音频线程，需自行转线程）
            self.onChunk?(converted, offset)

            // RMS → 0...1（音量条）
            var sum = 0.0
            for v in converted { sum += Double(v) * Double(v) }
            let rms = (sum / Double(converted.count)).squareRoot() / 32768.0
            let level = Float(min(1.0, rms * 8))
            self.onLevel?(level)
        }

        eng.prepare()
        try eng.start()
        self.engine = eng
    }

    func stop() -> [Int16] {
        if let eng = engine {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
            engine = nil
        }
        // 录音结束释放会话，避免影响其它 App 播放
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        lock.lock()
        defer { lock.unlock() }
        return pcmData
    }

    /// 已录到的采样数（用于实时提示）
    var sampleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pcmData.count
    }

    var isRecording: Bool { engine != nil }

    /// AVAudioPCMBuffer → [Int16] @16kHz mono（线性插值重采样）
    private func resampleTo16kMono(_ buf: AVAudioPCMBuffer) -> [Int16] {
        guard let ch = buf.floatChannelData else { return [] }
        let srcRate = buf.format.sampleRate
        let frames = Int(buf.frameLength)
        if frames <= 0 || srcRate <= 0 { return [] }
        let channels = Int(buf.format.channelCount)

        var mono = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            var s: Float = 0
            for c in 0..<channels { s += ch[c][i] }
            mono[i] = s / Float(channels)
        }

        let ratio = 16000.0 / Double(srcRate)
        let outN = Int((Double(frames) * ratio).rounded())
        if outN <= 0 { return [] }

        var out = [Int16](repeating: 0, count: outN)
        for i in 0..<outN {
            let src = Double(i) / ratio
            var i0 = Int(src)
            if i0 < 0 { i0 = 0 }
            if i0 > frames - 1 { i0 = frames - 1 }
            let i1 = min(i0 + 1, frames - 1)
            let f = Float(src - Double(i0))
            let v = mono[i0] * (1 - f) + mono[i1] * f
            out[i] = Int16(max(-1, min(1, v)) * 32767)
        }
        return out
    }
}
