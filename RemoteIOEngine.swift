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
    /// 录音出口预分配缓冲（避免音频线程堆分配）
    private var recordBuf = [Float](repeating: 0, count: 4096)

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

    /// 实时人声效果链：预分配到 FixedBuffer，音频线程逐样本处理（无锁无分配）
    let fx = VocalFXProcessor()
    var fxEnabled = true

    /// 新版 6 大能力 DSP 链（降噪/AGC/EQ/压缩/混响）。nil = 走旧 fx（兼容阶段一测量与老逻辑）
    /// 演唱页开唱时注入并 apply 云端下发的配置；测量模式自动绕过。
    let dsp = VocalDSPChain()
    var useAdvancedDSP = false
    /// 是否录「处理后」人声（默认 false = 录降噪+AGC后的干净干声，导出再套链）
    var recordProcessed = false

    /// 外放回声消除：外放时禁止 mic 直通（否则啸叫），并让系统 AEC 介入
    private var speakerMode = false
    /// 实时音高跟踪（主线程 start/stop，回调里只做降采样拷贝）
    var pitchTracker: PitchTracker?

    /// 录音出口：由演唱页注入。音频回调里只把原始麦克风样本拷进去（不乘耳返音量）。
    var recorder: VocalRecorder?

    // MARK: - 边录边实时混音（双轨并行）
    /// 预解码的伴奏 PCM（48k mono），演唱时常驻内存；nil = 不启用实时混音。
    /// 4 分钟约 46MB，进演唱页才解码，退出即释放。
    private var accSamples: [Float]?
    /// 伴奏游标：与 AVAudioPlayer 时钟对齐，音频回调里按帧推进。
    private var accCursor: Int = 0
    /// 混音里的伴奏增益 / 人声增益（与离线 ExportKit.renderMix 一致）
    var accMixVolume: Float = MixPrefs.accVol
    var voiceMixVolume: Float = MixPrefs.voiceVol
    /// 成品混音轨出口：录「伴奏+人声」混好的成品（recorder 仍录人声干轨）
    var mixRecorder: VocalRecorder?
    /// 混音缓冲（预分配，音频线程零分配）
    private var mixBuf = [Float](repeating: 0, count: 4096)
    /// 打开后：耳返输出 = 伴奏+人声成品；系统 AVAudioPlayer 必须静音避免双份伴奏
    private(set) var liveMixEnabled = false

    /// 装载伴奏 PCM 并开启实时混音（演唱开始时调用，解码已在后台完成）
    func enableLiveMix(acc: [Float], at songTime: Double) {
        guard !acc.isEmpty else { return }
        accSamples = acc
        accCursor = max(0, min(Int(songTime * sampleRate), acc.count))
        liveMixEnabled = true
    }

    /// 关闭实时混音并释放伴奏 PCM（演唱结束/取消）
    func disableLiveMix() {
        liveMixEnabled = false        // 先关标志，音频回调不再碰 accSamples
        accSamples = nil
        accCursor = 0
    }

    /// 主线程校正伴奏游标（拖动进度/时钟漂移），偏差 > 60ms 才动，避免卡顿
    func syncAccCursor(to songTime: Double) {
        guard liveMixEnabled, let n = accSamples?.count, n > 0 else { return }
        let want = Int(max(0, songTime) * sampleRate)
        if abs(want - accCursor) > 2880 { accCursor = max(0, min(want, n)) }
    }

    /// 引擎是否在运行
    var isRunning: Bool { ioUnit != nil }

    // MARK: - 会话配置

    private func configureSession(speaker: Bool) throws {
        let s = AVAudioSession.sharedInstance()
        var opts: AVAudioSession.CategoryOptions = []
        if speaker { opts.insert(.defaultToSpeaker) }
        if speaker {
            // 外放：用 voiceChat 让系统 AEC 介入，避免麦克风二次采集伴奏造成回声/啸叫
            // 代价：系统处理会抬高延迟，所以外放场景本来就不追求 50ms 硬耳返
            try s.setCategory(.playAndRecord, mode: .voiceChat, options: opts)
            speakerMode = true
        } else {
            // 有线耳机 + .measurement 关闭系统 AEC/NS/AGC，是低延迟硬耳返的正确模式
            try s.setCategory(.playAndRecord, mode: .measurement, options: opts)
            speakerMode = false
        }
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
        guard let ioData = ioData else { return noErr }
        let e: RemoteIOEngine = Unmanaged<RemoteIOEngine>.fromOpaque(refCon).takeUnretainedValue()
        guard let unit = e.ioUnit else { return noErr }
        let n = Int(frames)

        // 从输入总线 1 采集到预分配缓冲
        e.inputSamples.withUnsafeMutableBytes { raw in
            var abl = AudioBufferList()
            abl.mNumberBuffers = 1
            withUnsafeMutablePointer(to: &abl.mBuffers) { b in
                b.pointee.mNumberChannels = 1
                b.pointee.mDataByteSize = UInt32(n) * 4
                b.pointee.mData = raw.baseAddress
            }
            AudioUnitRender(unit, flags, ts, 1, frames, &abl)
        }
        e.handle(frames: n, ioData: ioData)
        return noErr
    }

    private func handle(frames: Int, ioData: UnsafeMutablePointer<AudioBufferList>?) {
        guard let ioData = ioData else { return }
        let bufCount = Int(ioData.pointee.mNumberBuffers)
        // Xcode 27 / Swift 6.2: 用 withUnsafeMutablePointer 固定 mBuffers 地址，
        // 避免把 &ioData.pointee.mBuffers 逃逸进 UnsafeMutableBufferPointer。
        withUnsafeMutablePointer(to: &ioData.pointee.mBuffers) { bufs in
            let outBufs = UnsafeMutableBufferPointer(start: bufs, count: bufCount)

        if isMeasuring {
            // 输出参考序列，同时把同一时间窗的输入存进 capture
            for i in 0..<frames {
                let idx = burstCursor + i
                let v: Float = idx < burst.count ? burst[idx] : 0
                for bi in 0..<bufCount {
                    if let p = bufs[bi].mData?.assumingMemoryBound(to: Float.self) { p[i] = v }
                }
            }
            burstCursor += frames
            capture.append(contentsOf: inputSamples[0..<frames])
            if capture.count >= 19200 { finishMeasurement() }
            return
        }

        let isRecordingNow = recorder?.isRecording == true
        let isMixRecordingNow = isRecordingNow && mixRecorder?.isRecording == true
        let mixOn = liveMixEnabled && accSamples != nil
        // 确保预分配缓冲够大（正常 2ms=96 帧，4096 足够；极端情况扩容不常发生）
        if recordBuf.count < frames { recordBuf = [Float](repeating: 0, count: frames) }
        if mixBuf.count < frames { mixBuf = [Float](repeating: 0, count: frames) }

        inputSamples.withUnsafeBufferPointer { inBuf in
            guard let inP = inBuf.baseAddress,
                  let outP = outBufs[0].mData?.assumingMemoryBound(to: Float.self) else { return }
            if useAdvancedDSP {
                // 新链：mic -> 降噪->AGC->EQ->压缩->混响 -> 耳返
                // 录音出口：默认录「降噪+AGC后的干净干声」（EQ/压缩/混响前，导出再套链避免重复混响）
                recordBuf.withUnsafeMutableBufferPointer { pb in
                    dsp.process(src: inP, dst: outP, count: frames,
                                toRecord: isRecordingNow ? pb.baseAddress : nil)
                }
            } else if fxEnabled {
                // 旧链（阶段一，兼容测量/老逻辑）
                fx.process(src: inP, dst: outP, count: frames)
                if isRecordingNow {
                    for i in 0..<frames { recordBuf[i] = inP[i] }
                }
            } else {
                for i in 0..<frames { outP[i] = inP[i] }
                if isRecordingNow {
                    for i in 0..<frames { recordBuf[i] = inP[i] }
                }
            }

            if mixOn {
                // 边录边混音：伴奏 PCM（游标推进） + 处理后人声，按 MixPrefs 比例相加。
                // 这一路同时送耳返（听到的=成品）与成品混音轨；人声干轨仍单独写。
                let av = accMixVolume
                let vv = voiceMixVolume
                let vol = volume
                accSamples!.withUnsafeBufferPointer { accBuf in
                    guard let accP = accBuf.baseAddress else { return }
                    let n = accBuf.count
                    for i in 0..<frames {
                        let idx = accCursor + i
                        let a = idx < n ? accP[idx] * av : 0
                        let v = outP[i] * vv
                        let m = softClip(a + v)
                        mixBuf[i] = m
                        // 外放时仍有 AEC；混音成品照常进耳返，但外放直通关闭避免啸叫
                        outP[i] = speakerMode ? 0 : softClip(m * vol)
                    }
                }
                accCursor += frames
            } else {
                let vol = volume
                // 外放时禁止 mic 直通（voiceChat 模式 AEC 已介入，直通会啸叫）
                let pass = passthrough && !speakerMode
                for i in 0..<frames {
                    outP[i] = pass ? softClip(outP[i] * vol) : 0
                }
            }
            // 多 buffer 兜底（单声道只有一路，但按布局完整拷贝）
            if bufCount > 1 {
                for bi in 1..<bufCount {
                    if let p = bufs[bi].mData?.assumingMemoryBound(to: Float.self) {
                        for i in 0..<frames { p[i] = outP[i] }
                    }
                }
            }
            }
        }
        // 实时音高跟踪：喂原始麦克风样本（FX 前），不影响耳返输出
        pitchTracker?.feed(inputSamples, count: frames)
        // 双轨落盘：干轨（人声，供逐句重录）+ 成品轨（伴奏+人声，可直接分享）
        // 注意：闭包内的 isRecordingNow/isMixRecordingNow 在此作用域不可见，需重新取值
        let recordingNow = recorder?.isRecording == true
        if recordingNow, let rec = recorder {
            let src = useAdvancedDSP ? recordBuf : inputSamples
            rec.write(src, count: frames)
        }
        if recordingNow && mixRecorder?.isRecording == true, let mr = mixRecorder {
            mr.write(mixBuf, count: frames)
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
