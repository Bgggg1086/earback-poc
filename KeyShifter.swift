import Foundation
import AVFoundation

/// 升降调：离线用 AVAudioUnitTimePitch 渲染变调后的伴奏（48k 单声道 CAF），
/// 播什么就导出什么；不改变时长，录音人声无需变调即与伴奏对齐。
enum KeyShifter {

    static let minShift = -6
    static let maxShift = 6

    static func label(_ k: Int) -> String {
        if k == 0 { return "原调" }
        return k > 0 ? "+\(k) 半音（升调）" : "\(k) 半音（降调）"
    }

    static func shortLabel(_ k: Int) -> String {
        if k == 0 { return "原调" }
        return k > 0 ? "+\(k)" : "\(k)"
    }

    static func keyDir() -> URL {
        let c = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return c.appendingPathComponent("Singing/key", isDirectory: true)
    }

    /// 给某首歌的伴奏取「变调后的本地文件」：原调直接返回源文件；非 0 调生成并缓存到 Caches/Singing/key/
    static func shiftedAcc(from src: URL, semitones: Int, cacheKey: String) -> URL? {
        let k = max(minShift, min(maxShift, semitones))
        if k == 0 { return src }
        let dir = keyDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sign = k >= 0 ? "p" : "m"
        let out = dir.appendingPathComponent("\(cacheKey)_\(sign)\(abs(k)).caf")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        return shift(from: src, semitones: k, to: out) ? out : nil
    }

    /// 离线变调并统一成 48k 单声道 CAF（与耳返/录音同采样率）
    static func shift(from src: URL, semitones: Int, to dst: URL) -> Bool {
        let k = max(-12, min(12, semitones))
        if k == 0 { return AudioIO.convertTo48kCAF(from: src, to: dst) }
        // 先统一 48k 单声道，变调输入输出帧数一致，便于整段渲染
        let tmpDir = dst.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let tmp = tmpDir.appendingPathComponent("keyin_\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard AudioIO.convertTo48kCAF(from: src, to: tmp) else { return false }
        guard let inFile = try? AVAudioFile(forReading: tmp) else { return false }
        let totalFrames = inFile.length
        guard totalFrames > 0 else { return false }

        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: false)!
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let tp = AVAudioUnitTimePitch()
        tp.pitch = Float(k * 100)
        tp.rate = 1.0
        tp.overlap = 8.0
        engine.attach(player)
        engine.attach(tp)
        engine.connect(player, to: tp, format: fmt)
        engine.connect(tp, to: engine.mainMixerNode, format: fmt)
        // 离线手动渲染模式下不要触碰 outputNode（会申请硬件输出，模拟器/无会话时直接抛异常）；
        // mainMixerNode 在 manualRenderingMode 下自动接到离线输出。

        do {
            try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)
            engine.prepare()
            try engine.start()
        } catch {
            return false
        }
        defer { engine.stop() }

        try? FileManager.default.removeItem(at: dst)
        guard let outFile = try? AVAudioFile(forWriting: dst, settings: fmt.settings, commonFormat: .pcmFormatFloat32, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else {
            return false
        }
        player.scheduleFile(inFile, at: nil, completionHandler: nil)
        player.play()

        // 多渲染 0.15s 吸收 TimePitch 处理延迟，尾音不截断
        let limit = totalFrames + AVAudioFramePosition(48000 * 15 / 100)
        var written: AVAudioFramePosition = 0
        var idleRounds = 0
        var guardCount = 0
        while written < limit && guardCount < 40000 {
            guardCount += 1
            let want = AVAudioFrameCount(min(4096, limit - written))
            do {
                let status = try engine.renderOffline(want, to: buffer)
                if status == .success {
                    if buffer.frameLength == 0 {
                        idleRounds += 1
                        if idleRounds > 4 { break }
                        continue
                    }
                    idleRounds = 0
                    try outFile.write(from: buffer)
                    written += AVAudioFramePosition(buffer.frameLength)
                } else if status == .error {
                    return false
                } else {
                    idleRounds += 1
                    if idleRounds > 6 { break }
                }
            } catch {
                return false
            }
        }
        return written > 0
    }
}
