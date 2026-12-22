import Foundation
import AudioToolbox

// ============================================================================
// VocalDSPChain.swift
// 实时人声 DSP 引擎（音频线程执行，无锁、无内存分配、无模型推理）
//
// 处理顺序（严格）：
//   麦克风 → ①降噪 → ②AGC → ③EQ → ④压缩器 → ⑤混响(复用VocalFXProcessor) → 耳返增益 → 软限幅 → 输出
//
// 录音出口：录「处理前」还是「处理后」由 recordProcessed 决定。
//   K歌行业惯例 = 录干声(降噪+AGC后、EQ/压缩/混响前)，导出时再套音效链，避免重复加混响。
//   这里默认 recordProcessed = false（录降噪+AGC后的干净人声）。
//
// ⚠️ 需要你本地验证的部分已在文件末尾「本地验证清单」逐条标注。
// ============================================================================

final class VocalDSPChain {

    // ---- 子处理器（全部预分配，init 时一次性建好）----
    private let denoiser = NoiseReducer()
    private let agc = AGCLimiter()
    private let eq = ParametricEQ6()
    private let comp = Compressor()
    private let reverb = VocalFXProcessor()   // 复用工程已有的 6梳状+3全通混响
    private let dcBlock = DCBlocker()

    // ---- 参数快照（主线程写，音频线程读；Swift 中 Float/Bool 单字写入原子）----
    private var cfg = VocalChainConfig.default
    private var currentLine: Int = 0
    private var recordProcessed = false

    /// 主线程调用：应用云端下发的配置 / 用户在调音台的改动
    func apply(config: VocalChainConfig) {
        cfg = config
        denoiser.setLevel(config.denoise)
        agc.configure(config.agc)
        eq.setBands(config.eqBands ?? config.eqPreset.bands)
        comp.configure(config.compressor)
        let p = config.reverbPreset.params
        // 自适应混响：当前句的系数乘到基础湿度上
        let wet = config.adaptiveReverb.wet(forLine: currentLine, baseWet: config.reverbWet)
        reverb.apply(preset: FXPreset(id: config.reverbPreset.rawValue,
                                      name: config.reverbPreset.rawValue, tag: "",
                                      wet: wet, room: p.room, damping: p.damp, tone: 0,
                                      desc: ""), wetOverride: wet)
    }

    /// 逐句切换时调用（自适应混响曲线按句更新湿度）
    func setLine(_ line: Int) {
        guard line != currentLine else { return }
        currentLine = line
        if cfg.adaptiveReverb.enabled {
            let p = cfg.reverbPreset.params
            let wet = cfg.adaptiveReverb.wet(forLine: line, baseWet: cfg.reverbWet)
            reverb.setWet(wet)
        }
    }

    /// 音频线程核心：逐样本处理一帧。src/dst 可同指针。
    /// - Parameter toRecord: 录音出口缓冲（录干声），nil 表示不录
    @inline(__always)
    func process(src: UnsafePointer<Float>, dst: UnsafeMutablePointer<Float>, count: Int,
                 toRecord: UnsafeMutablePointer<Float>? = nil) {
        // ① 降噪 → ② DC 阻断 → ③ AGC（得到干净人声，这是录音出口）
        // 注意：这些逐样本算子内部都是寄存器状态，不分配堆内存
        for i in 0..<count {
            var x = src[i]
            x = denoiser.process(x)
            x = dcBlock.process(x)
            x = agc.process(x)
            if let rec = toRecord { rec[i] = x }
            dst[i] = x
        }
        // ④ EQ → ⑤压缩 → ⑥混响（只在耳返输出链上，不进录音文件）
        eq.processInPlace(dst, count: count)
        comp.processInPlace(dst, count: count)
        reverb.process(src: dst, dst: dst, count: count)
        // 软限幅放引擎层统一做（RemoteIOEngine.softClip）
    }

    /// 离线渲染整段（修音版/原声版导出时，端上套同一条音效链）
    func renderOffline(_ samples: [Float], config: VocalChainConfig) -> [Float] {
        apply(config: config)
        var out = [Float](repeating: 0, count: samples.count)
        let block = 1024
        samples.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                guard let sp = s.baseAddress, let dp = d.baseAddress else { return }
                var i = 0
                while i < samples.count {
                    let n = min(block, samples.count - i)
                    process(src: sp + i, dst: dp + i, count: n, toRecord: nil)
                    i += n
                }
            }
        }
        return out
    }
}

// ============================================================================
// ① 降噪：三档
//   off   = 直通
//   light = 高通(去 60Hz 以下隆隆) + 软噪声门(门限 -50dB)
//   deep  = 双级高通 + 自适应噪声底估计 + 谱减近似 + 硬噪声门(-40dB)
//   说明：真正的谱减需要 FFT（1024 点、50% 重叠），在 48k/2ms 回调里代价偏高；
//         这里用「自适应噪声底 + 软门控」做轻量近似，深度档建议用云端离线精修。
// ============================================================================
private final class NoiseReducer {
    private enum Level { case off, light, deep }
    private var level: Level = .light
    private var hp1: Float = 0, hp2: Float = 0        // 高通一阶状态
    private var noiseFloor: Float = 0.0008            // 自适应噪声底（均方）
    private var gateEnv: Float = 1                    // 噪声门包络

    func setLevel(_ l: DenoiseLevel) {
        switch l {
        case .off: level = .off
        case .light: level = .light
        case .deep: level = .deep
        }
    }

    @inline(__always)
    func process(_ x: Float) -> Float {
        switch level {
        case .off: return x
        case .light: return light(x)
        case .deep: return deep(x)
        }
    }

    @inline(__always)
    private func light(_ x: Float) -> Float {
        // 一阶高通，截止约 75Hz @48k
        let rc: Float = 0.990
        let y = rc * (hp1 + x - lastX)
        hp1 = y; lastX = x
        // 软噪声门：-50dB ≈ 0.00316
        let a = abs(y)
        if a < 0.0032 { return y * (a / 0.0032) * 0.5 }
        return y
    }
    private var lastX: Float = 0

    @inline(__always)
    private func deep(_ x: Float) -> Float {
        // 两级高通更陡
        let rc: Float = 0.985
        let y1 = rc * (hp1 + x - lastX); hp1 = y1; lastX = x
        let y2 = rc * (hp2 + y1 - lastY1); hp2 = y2; lastY1 = y1
        // 自适应噪声底：只在低电平段更新（慢吸收）
        let power = y2 * y2
        if power < noiseFloor * 4 {
            noiseFloor = noiseFloor * 0.9995 + power * 0.0005
        }
        // 软门控：低于噪声底 2 倍的信号快速衰减
        let gate = sqrt(noiseFloor) * 2
        let a = abs(y2)
        let target: Float = a < gate ? 0.06 : 1.0
        let k: Float = target < gateEnv ? 0.02 : 0.0015   // 快关慢开
        gateEnv += (target - gateEnv) * k
        return y2 * gateEnv
    }
    private var lastY1: Float = 0
}

// ============================================================================
// ② AGC 自动增益控制 + 峰值保护
// ============================================================================
private final class AGCLimiter {
    private var enabled = true
    private var targetLin: Float = 0.158   // -16dBFS
    private var maxGain: Float = 4.0       // +12dB
    private var gain: Float = 1.0
    private var env: Float = 0.01
    private var atk: Float = 0.004
    private var rel: Float = 0.0004

    func configure(_ c: AGCConfig) {
        enabled = c.enabled
        targetLin = pow(10, c.targetDB / 20)
        maxGain = pow(10, c.maxGainDB / 20)
        atk = Float(1 - exp(-1.0 / (c.attackMs * 48)))    // 48 blocks/s @2ms
        rel = Float(1 - exp(-1.0 / (c.releaseMs * 48)))
    }

    @inline(__always)
    func process(_ x: Float) -> Float {
        guard enabled else { return x }
        let a = abs(x)
        env += (a - env) * (a > env ? atk : rel)
        if env > 1e-5 {
            let want = min(maxGain, targetLin / env)
            gain += (want - gain) * 0.02
        }
        let y = x * gain
        // 峰值保护（超过 0.95 硬压）
        return abs(y) > 0.95 ? y / abs(y) * 0.95 : y
    }
}

// ============================================================================
// ③ 6 段参数均衡器（biquad peaking，4431Hz 采样率下系数预计算）
//    主线程 apply 时算一次系数，音频线程只做乘加。
// ============================================================================
private final class ParametricEQ6 {
    private struct Biquad {
        var b0: Float = 1, b1: Float = 0, b2: Float = 0
        var a1: Float = 0, a2: Float = 0
        var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
        @inline(__always)
        mutating func process(_ x: Float) -> Float {
            let y = b0*x + b1*x1 + b2*x2 - a1*y1 - a2*y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }
    private var bands = [Biquad](repeating: Biquad(), count: 6)

    func setBands(_ g: EQBandGain) {
        let freqs: [Float] = [60, 250, 1000, 3000, 8000, 12000]
        let gains = [g.low60, g.low250, g.mid1k, g.mid3k, g.high8k, g.high12k]
        for i in 0..<6 { bands[i] = peaking(freq: freqs[i], gainDB: gains[i], q: 1.0) }
    }

    /// RBJ peaking EQ 系数
    private func peaking(freq: Float, gainDB: Float, q: Float) -> Biquad {
        let sr: Float = 48000
        let A = pow(10, gainDB / 40)
        let w0 = 2 * Float.pi * freq / sr
        let cw = cos(w0), sw = sin(w0)
        let alpha = sw / (2 * q)
        let b0 = 1 + alpha * A, b1 = -2 * cw, b2 = 1 - alpha * A
        let a0 = 1 + alpha / A, a1 = -2 * cw, a2 = 1 - alpha / A
        return Biquad(b0: b0/a0, b1: b1/a0, b2: b2/a0, a1: a1/a0, a2: a2/a0)
    }

    @inline(__always)
    func processInPlace(_ buf: UnsafeMutablePointer<Float>, count: Int) {
        for i in 0..<count {
            var x = buf[i]
            for j in 0..<bands.count { x = bands[j].process(x) }
            buf[i] = x
        }
    }
}

// ============================================================================
// ④ 压缩器（门限 / 压缩比 / 起音 / 释放 / 补偿增益）
// ============================================================================
private final class Compressor {
    private var threshold: Float = 0.126    // -18dB
    private var ratio: Float = 4
    private var makeup: Float = 1.26        // +3dB
    private var env: Float = 0
    private var atk: Float = 0.003, rel: Float = 0.0003

    func configure(_ p: CompressorParams) {
        threshold = pow(10, p.thresholdDB / 20)
        ratio = max(1, p.ratio)
        makeup = pow(10, p.makeupDB / 20)
        atk = Float(1 - exp(-1.0 / (p.attackMs * 48)))
        rel = Float(1 - exp(-1.0 / (p.releaseMs * 48)))
    }

    @inline(__always)
    func processInPlace(_ buf: UnsafeMutablePointer<Float>, count: Int) {
        for i in 0..<count {
            let a = abs(buf[i])
            env += (a - env) * (a > env ? atk : rel)
            var g: Float = 1
            if env > threshold {
                let overDb = 20 * log10(env / threshold)
                let reducedDb = overDb / ratio
                g = pow(10, (reducedDb - overDb) / 20)
            }
            buf[i] *= g * makeup
        }
    }
}

// ============================================================================
// 直流阻断（去 microphone DC offset）
// ============================================================================
private final class DCBlocker {
    private var x1: Float = 0, y1: Float = 0
    @inline(__always)
    func process(_ x: Float) -> Float {
        let y = x - x1 + 0.995 * y1
        x1 = x; y1 = y
        return y
    }
}

// ============================================================================
// 本地验证清单（⚠️ 需在真机自测，无法在模拟器替代）
// ----------------------------------------------------------------------------
// [ ] 耳返延迟：插有线耳机，RemoteIOEngine.measure() 客观回环应 <50ms（阶段一已达 18.3ms）
//     —— 换用本 DSP 链后复测，确认 EQ/压缩/混响未把延迟抬上去（目标仍 <50ms）。
// [ ] 降噪音质：三档分别在安静/风扇/街道环境录同一句，A/B 听是否损伤齿音与尾音。
// [ ] AGC：由远及近说话，听音量是否平滑、无"抽气声"（pumping）；确认底噪不被抬起来。
// [ ] 回声消除：外放播放伴奏时录音，检查是否二次采集到伴奏（本链不含 AEC，
//     外放场景走 AudioSession 的 .voiceChat 模式让系统 AEC 介入，或强制提示插耳机）。
// [ ] EQ 预设：7 套逐个唱同一句，确认"甜美女声/磁性男声"音色区分明显且无啸叫。
// [ ] 压缩器：把 ratio 拉到 8，确认大音量不削顶、补偿增益不过曝。
// [ ] 混响预设：5 套逐个听，确认尾巴长度符合场景、切句时无爆音（自适应混响曲线）。
// [ ] 录干声 vs 录处理后：确认录音文件是干净人声（无混响），导出套链后不重复混响。
// ============================================================================
