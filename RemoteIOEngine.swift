import Foundation
import AudioToolbox
import AVFoundation

enum EngineError: Error {
    case noComponent
    case cantCreate
    case badStatus(OSStatus)
}

/// 阶段一最小耳返引擎：RemoteIO 双工，采集回调直通写回播放缓冲。
/// 这是整个 K 歌 App 的真实耳返路径，后续效果链就插在 handle(input:) 里。
final class RemoteIOEngine {

    private var ioUnit: AudioUnit?
    private let sampleRate: Double = 48000
    private var inputSamples = [Float](repeating: 0, count: 4096)

    // 客观回环测量
    private var burst: [Float] = []
    private var burstCursor = 0
    private var capture: [Float] = []
    private var isMeasuring = false

    // 对外可读的 OS 报告延迟
    private(set) var inputLatencyMs: Double = 0
    private(set) var outputLatencyMs: Double = 0
    private(set) var ioBufferMs: Double = 0
    var estimatedRoundTripMs: Double { inputLatencyMs + outputLatencyMs + ioBufferMs }

    var onMeasurement: ((Double) -> Void)?

    // 产品路径参数
    var passthrough = true   // true =  mic 直通耳返；测量时自动关掉避免啸叫
    var volume: Float = 1.0  // 耳返增益（0~3，软限幅防爆音）

    /// 录音出口：由演唱页注入。音频回调里只把原始麦克风样本拷进去（不乘耳返音量）。
    var recorder: VocalRecorder?

    /// 引擎是否在运行
    var isRunning: Bool { ioUnit != nil }

    // MARK: - 会话配置

    private func configureSession(speaker: Bool) throws {
        let s = AVAudioSession.sharedInstance()
        var opts: AVAudioSession.CategoryOptions = []
        if speaker { opts.insert(.defaultToSpeaker) }
        // .measurement 关闭系统 AEC/NS/AGC，是低延迟耳返的正确模式
        try s.setCategory(.playAndRecord, mode: .measurement, options: opts)
        try s.setPreferredSampleRate(sampleRate)
        try s.setPreferredIOBufferDuration(0.002)   // 请求 2ms，实际值下面读回
        try s.setActive(true)
        ioBufferMs = s.ioBufferDuration * 1000
        inputLatencyMs = s.inputLatency * 1000
        outputLatencyMs = s.outputLatency * 1000
    }

    // MARK: - 启动 / 停止

    /// speaker = false：产品路径，戴有线耳机听自己
    /// speaker = true ：客观测量，用扬声器发声让麦克风回收
    func start(speaker: Bool) throws {
        try configureSession(speaker: speaker)

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_RemoteIO,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &desc) else { throw EngineError.noComponent }

        var unit: AudioUnit?
        let st1 = AudioComponentInstanceNew(comp, &unit)
        guard st1 == noErr, let u = unit else { throw EngineError.badStatus(st1) }
        ioUnit = u

        // 打开麦克风输入总线（element 1），输出总线默认已开
        var one: UInt32 = 1
        let st2 = AudioUnitSetProperty(u,
                                       kAudioOutputUnitProperty_EnableIO,
                                       kAudioUnitScope_Input, 1,
                                       &one, UInt32(MemoryLayout<UInt32>.size))
        guard st2 == noErr else { throw EngineError.badStatus(st2) }

        // 单声道 Float32 48k：最短路径，避免采样率转换带来的额外延迟
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0)
        let sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        _ = AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &asbd, sz)
        _ = AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &asbd, sz)

        // 关键：录播共用同一个渲染回调
        var cb = AURenderCallbackStruct(inputProc: renderCallback,
                                        inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        let st3 = AudioUnitSetProperty(u, kAudioUnitProperty_SetRenderCallback,
                                       kAudioUnitScope_Input, 0,
                                       &cb, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        guard st3 == noErr else { throw EngineError.badStatus(st3) }

        let st4 = AudioUnitInitialize(u)
        guard st4 == noErr else { throw EngineError.badStatus(st4) }
        let st5 = AudioOutputUnitStart(u)
        guard st5 == noErr else { throw EngineError.badStatus(st5) }
    }

    func stop() {
        if let u = ioUnit {
            AudioOutputUnitStop(u)
            AudioUnitUninitialize(u)
            AudioComponentInstanceDispose(u)
            ioUnit = nil
        }
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    deinit { stop() }

    // MARK: - 客观回环测量

    /// 发一段 5ms 伪随机噪声，同时录 400ms，用互相关找峰值 -> 真实往返样本数
    func measure() {
        guard ioUnit != nil else { return }
        capture.removeAll(keepingCapacity: true)
        var seq = [Float]()
        for _ in 0..<240 { seq.append(Float.random(in: -1...1) * 0.5) }
        burst = seq
        burstCursor = 0
        isMeasuring = true
    }

    // MARK: - 渲染回调

    private let renderCallback: AURenderCallback = { refCon, flags, ts, bus, frames, ioData in
        // Xcode 27 / iOS 27 SDK: refCon 是非 Optional 的 UnsafeMutableRawPointer，
        // 不能再写 `guard let refCon = refCon`（会报 conditional binding 错误）。
        // 直接解引用；ioData 交给 handle(...) 按 Optional 处理，兼容不同 SDK 的签名。
        let e: RemoteIOEngine = Unmanaged<RemoteIOEngine>.fromOpaque(refCon).takeUnretainedValue()
        guard let unit = e.ioUnit else { return noErr }
        let n = Int(frames)

        // 从输入总线 1 采集到预分配缓冲
        e.inputSamples.withUnsafeMutableBytes { raw in
            var abl = AudioBufferList()
            abl.mNumberBuffers = 1
            let bufs = UnsafeMutableBufferPointer<AudioBuffer>(start: &abl.mBuffers, count: 1)
            bufs[0].mNumberChannels = 1
            bufs[0].mDataByteSize = UInt32(n) * 4
            bufs[0].mData = raw.baseAddress
            AudioUnitRender(unit, flags, ts, 1, frames, &abl)
        }
        e.handle(frames: n, ioData: ioData)
        return noErr
    }

    private func handle(frames: Int, ioData: UnsafeMutablePointer<AudioBufferList>?) {
        guard let ioData = ioData else { return }
        let outBufs = UnsafeMutableBufferPointer<AudioBuffer>(
            start: &ioData.pointee.mBuffers,
            count: Int(ioData.pointee.mNumberBuffers))

        if isMeasuring {
            // 输出参考序列，同时把同一时间窗的输入存进 capture
            for i in 0..<frames {
                let idx = burstCursor + i
                let v: Float = idx < burst.count ? burst[idx] : 0
                for b in outBufs {
                    if let p = b.mData?.assumingMemoryBound(to: Float.self) { p[i] = v }
                }
            }
            burstCursor += frames
            capture.append(contentsOf: inputSamples[0..<frames])
            if capture.count >= 19200 { finishMeasurement() }
            return
        }

        // 产品路径：mic -> 效果插入点 -> 耳返输出
        // 增益上限提到 3×，用 tanh 软限幅替代硬钳位，避免削顶失真
        for i in 0..<frames {
            let raw = inputSamples[i] * volume
            let v = passthrough ? softClip(raw) : 0
            for b in outBufs {
                if let p = b.mData?.assumingMemoryBound(to: Float.self) { p[i] = v }
            }
        }
        // 录音：把原始麦克风样本（未乘耳返增益）拷给录音器；回调里只 memcpy
        if let rec = recorder, rec.isRecording {
            rec.write(inputSamples, count: frames)
        }
    }

    /// tanh 软限幅：小信号近似线性放大，大信号平滑压到 ±1，不削顶
    private func softClip(_ x: Float) -> Float {
        return tanh(x)
    }

    private func finishMeasurement() {
        isMeasuring = false
        let ref = burst
        let cap = capture
        // 互相关放到主线程算，别阻塞音频线程
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            var bestLag = 0
            var best: Float = -Float.greatestFiniteMagnitude
            if cap.count > ref.count {
                for lag in 0...(cap.count - ref.count) {
                    var sum: Float = 0
                    for i in 0..<ref.count { sum += cap[lag + i] * ref[i] }
                    if sum > best { best = sum; bestLag = lag }
                }
            }
            let ms = Double(bestLag) / self.sampleRate * 1000
            self.onMeasurement?(ms)
        }
    }
}
