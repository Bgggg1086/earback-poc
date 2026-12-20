import Foundation
import AVFoundation

/// 音频工具：任意格式 → 48k 单声道 Float32、CAF 写盘、简易混响、人声+伴奏混音导出 MP3
enum AudioIO {
    static let sr: Double = 48000

    /// 读任意音频（mp3/m4a/caf…）为 48k 单声道 Float32 采样
    static func readMono48k(url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let srcFormat = file.processingFormat
        guard file.length > 0 else { return [] }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: srcFormat, to: target) else { return nil }

        let chunk: AVAudioFrameCount = 4096
        guard let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: chunk),
              let dstBuf = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 8192) else { return nil }

        var out: [Float] = []
        out.reserveCapacity(Int(Double(file.length) / srcFormat.sampleRate * sr) + 4096)

        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            do {
                try file.read(into: srcBuf, frameCount: chunk)
            } catch {
                outStatus.pointee = .endOfStream
                return nil
            }
            if srcBuf.frameLength == 0 {
                outStatus.pointee = .endOfStream
                return nil
            }
            outStatus.pointee = .haveData
            return srcBuf
        }

        var guardCount = 0
        while guardCount < 200000 {
            guardCount += 1
            dstBuf.frameLength = 0
            var err: NSError?
            let status = converter.convert(to: dstBuf, error: &err, withInputFrom: inputBlock)
            if dstBuf.frameLength > 0, let ch = dstBuf.floatChannelData {
                out.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: Int(dstBuf.frameLength)))
            }
            if status == .error { break }
            if status == .endOfStream { break }
            if status == .inputRanDry && dstBuf.frameLength == 0 { break }
        }
        return out.isEmpty ? nil : out
    }

    /// 写 48k 单声道 Float32 CAF
    @discardableResult
    static func writeCAF(_ samples: [Float], to url: URL) -> Bool {
        try? FileManager.default.removeItem(at: url)
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, channels: 1, interleaved: false)!
        guard let file = try? AVAudioFile(forWriting: url, settings: fmt.settings, commonFormat: .pcmFormatFloat32, interleaved: false) else { return false }
        var idx = 0
        let chunk = 8192
        while idx < samples.count {
            let n = min(chunk, samples.count - idx)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { return false }
            buf.frameLength = AVAudioFrameCount(n)
            if let ch = buf.floatChannelData {
                samples.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress { ch[0].update(from: base + idx, count: n) }
                }
            }
            do { try file.write(from: buf) } catch { return false }
            idx += n
        }
        return true
    }

    /// 写 AAC M4A（便于分享；失败时调用方退回 CAF）
    @discardableResult
    static func writeM4A(_ samples: [Float], to url: URL) -> Bool {
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sr,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 128000
        ]
        guard let file = try? AVAudioFile(forWriting: url, settings: settings) else { return false }
        let fmt = file.processingFormat
        var idx = 0
        let chunk = 4096
        while idx < samples.count {
            let n = min(chunk, samples.count - idx)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { return false }
            buf.frameLength = AVAudioFrameCount(n)
            if let ch = buf.floatChannelData {
                for i in 0..<n { ch[0][i] = samples[idx + i] }
            }
            do { try file.write(from: buf) } catch { return false }
            idx += n
        }
        return true
    }

    /// 任意音频转 48k 单声道 CAF（实时试听 / 重唱伴奏用）
    @discardableResult
    static func convertTo48kCAF(from src: URL, to dst: URL) -> Bool {
        guard let samples = readMono48k(url: src), !samples.isEmpty else { return false }
        return writeCAF(samples, to: dst)
    }

    /// 简易混响（4 路梳状 + 3 路全通，Freeverb 思路），返回已混合干声的结果
    static func reverb(_ dry: [Float], wet: Float) -> [Float] {
        let w = max(0, min(1, wet))
        let n = dry.count
        guard n > 0 else { return dry }
        if w <= 0.001 { return dry }

        let combDelays = [1557, 1617, 1491, 1422, 1277, 1356]
        let allpassDelays = [225, 556, 441]
        var tail = [Float](repeating: 0, count: n)

        for d in combDelays {
            var buf = [Float](repeating: 0, count: d)
            var idx = 0
            var lp: Float = 0
            for i in 0..<n {
                let x = dry[i]
                let y = buf[idx]
                lp = y * 0.72 + lp * 0.28
                buf[idx] = x + lp * 0.78
                idx += 1
                if idx >= d { idx = 0 }
                tail[i] += y
            }
        }
        let scale: Float = 1.0 / Float(combDelays.count)
        for i in 0..<n { tail[i] *= scale }

        for d in allpassDelays {
            var buf = [Float](repeating: 0, count: d)
            var idx = 0
            for i in 0..<n {
                let x = tail[i]
                let y = buf[idx]
                let o = -x + y
                buf[idx] = x + y * 0.5
                idx += 1
                if idx >= d { idx = 0 }
                tail[i] = o
            }
        }

        var out = dry
        let gain = w * 0.9
        for i in 0..<n {
            out[i] = tanh(dry[i] + tail[i] * gain)
        }
        return out
    }

    /// 导出混音：人声（加混响）+ 伴奏，编码为 MP3（LAME 128kbps）
    @discardableResult
    static func exportMix(accURL: URL?, vocal: [Float], reverbWet: Float, to outURL: URL) -> Bool {
        guard !vocal.isEmpty else { return false }
        let voc = reverb(vocal, wet: reverbWet)
        let acc: [Float]? = accURL.flatMap { readMono48k(url: $0) }
        let n = max(voc.count, acc?.count ?? 0)
        guard n > 0 else { return false }
        var mix = [Float](repeating: 0, count: n)
        for i in 0..<voc.count { mix[i] += voc[i] * 0.95 }
        if let acc = acc {
            for i in 0..<acc.count { mix[i] += acc[i] * 0.85 }
        }
        for i in 0..<n { mix[i] = tanh(mix[i]) }
        return MP3Encoder.encode(samples: mix, sampleRate: Int(sr), bitrate: 128, to: outURL)
    }
}

// MARK: - 实时混响试听（伴奏 + 人声 + AVAudioUnitReverb）

final class TakeMixPlayer {
    private let engine = AVAudioEngine()
    private let accNode = AVAudioPlayerNode()
    private let vocNode = AVAudioPlayerNode()
    private let reverb = AVAudioUnitReverb()
    private var graphBuilt = false
    private var accFile: AVAudioFile?
    private var vocFile: AVAudioFile?
    private var reverbWet: Float = 0
    private(set) var isPlaying = false

    var hasAccompaniment: Bool { accFile != nil }
    var totalDuration: Double {
        guard let v = vocFile else { return 0 }
        return Double(v.length) / AudioIO.sr
    }

    /// 载入 48k 单声道 CAF 的伴奏/人声（伴奏可空）
    @discardableResult
    func load(accURL: URL?, vocalURL: URL) -> Bool {
        stop()
        guard let vf = try? AVAudioFile(forReading: vocalURL) else { return false }
        vocFile = vf
        if let a = accURL { accFile = try? AVAudioFile(forReading: a) } else { accFile = nil }
        buildGraph()
        applyReverb()
        return true
    }

    private func buildGraph() {
        guard !graphBuilt else { return }
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioIO.sr, channels: 1, interleaved: false)!
        engine.attach(accNode)
        engine.attach(vocNode)
        engine.attach(reverb)
        engine.connect(accNode, to: engine.mainMixerNode, format: fmt)
        engine.connect(vocNode, to: reverb, format: fmt)
        engine.connect(reverb, to: engine.mainMixerNode, format: fmt)
        reverb.loadFactoryPreset(.mediumRoom)
        graphBuilt = true
    }

    func setReverb(_ wet: Float) {
        reverbWet = max(0, min(1, wet))
        applyReverb()
    }

    private func applyReverb() {
        reverb.wetDryMix = reverbWet * 100
    }

    /// 从头或指定时间开始试听（含当前混响）
    func play(from time: TimeInterval = 0) {
        stopPlayback()
        guard let vf = vocFile else { return }
        let sr = AudioIO.sr
        let start = AVAudioFramePosition(max(0, time) * sr)
        guard start < vf.length else { return }

        let sess = AVAudioSession.sharedInstance()
        try? sess.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try? sess.setActive(true)

        schedule(node: vocNode, file: vf, start: start)
        if let af = accFile, start < af.length {
            schedule(node: accNode, file: af, start: start)
        }
        engine.prepare()
        do { try engine.start() } catch { return }
        vocNode.play()
        if accFile != nil { accNode.play() }
        isPlaying = true
    }

    private func schedule(node: AVAudioPlayerNode, file: AVAudioFile, start: AVAudioFramePosition) {
        let count = AVAudioFrameCount(file.length - start)
        guard count > 0 else { return }
        node.scheduleSegment(file, startingFrame: start, frameCount: count, at: nil, completionHandler: nil)
    }

    func stopPlayback() {
        vocNode.stop()
        accNode.stop()
        if engine.isRunning { engine.stop() }
        isPlaying = false
    }

    func stop() {
        stopPlayback()
        vocFile = nil
        accFile = nil
    }
}
