import Foundation

/// 句末评分引擎（体验版）
/// 当前按“响度 + 完整度 + 稳定性”给每句打分，不依赖参考旋律文件，每首歌都能出分。
/// 预留 feed(referenceF0:) 接口：将来服务端生成 melody.json 后可升级为音准对比评分。
/// 分数只反映演唱活跃度与投入程度，仅供娱乐，不是专业音准评判。
final class ScoreEngine {

    private var lineLevels: [Float] = []
    private var lineScores: [Int] = []
    private let lock = NSLock()

    // 本句参考旋律（来自 MelodyStore.lineRef）+ 实时音高采样
    private var refFrames: [Float] = []
    private var refStart: Double = 0
    private var refHop: Double = 0
    private var pitchSamples: [(t: Double, midi: Float)] = []

    /// 开始新一句前设置该句的参考旋律帧（无参考传空数组即退回纯响度评分）
    func setReference(frames: [Float], start: Double, hop: Double) {
        lock.lock()
        refFrames = frames
        refStart = start
        refHop = hop
        pitchSamples.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    /// 每个 tick 采样一次实时音高（midi <= 40 或 >= 100 视为未检测到，忽略）
    func samplePitch(t: Double, midi: Float) {
        guard midi > 40, midi < 100 else { return }
        lock.lock()
        if pitchSamples.count < 600 { pitchSamples.append((t, midi)) }
        lock.unlock()
    }

    /// 音准 0~1：每个有效采样对照参考帧；八度折叠后按半音偏差给分
    private func pitchAccuracy() -> Float? {
        lock.lock()
        let frames = refFrames
        let start = refStart
        let hop = refHop
        let samples = pitchSamples
        lock.unlock()
        guard !frames.isEmpty, hop > 0.001, samples.count >= 4 else { return nil }
        var total: Float = 0
        var n = 0
        for s in samples {
            let idx = Int(((s.t - start) / hop).rounded())
            guard idx >= 0, idx < frames.count else { continue }
            let r = frames[idx]
            if r <= 0 { continue }
            var u = s.midi
            while u - r > 6 { u -= 12 }
            while r - u > 6 { u += 12 }
            let d = abs(u - r)
            let sc: Float = d <= 0.5 ? 1.0 : (d <= 1.0 ? 0.72 : (d <= 2.0 ? 0.35 : 0.0))
            total += sc
            n += 1
        }
        guard n >= 3 else { return nil }
        return total / Float(n)
    }

    /// 开始新一句：清空上一句的电平采样
    func beginLine() {
        lock.lock(); lineLevels.removeAll(keepingCapacity: true); lock.unlock()
    }

    /// 每个计时 tick（0.08s）采样一次当前麦克风电平
    func sample(_ level: Float) {
        lock.lock(); lineLevels.append(level); lock.unlock()
    }

    /// 句末结算：返回本句分 0~100；无采样返回 nil（不瞎给分）
    @discardableResult
    func finishLine() -> Int? {
        lock.lock()
        let levels = lineLevels
        lineLevels.removeAll(keepingCapacity: true)
        lock.unlock()
        guard levels.count >= 3 else { return nil }

        // 完整度：有声帧占比（阈值 0.02，过滤底噪）
        let voiced = levels.filter { $0 > 0.02 }
        let completeness = Float(voiced.count) / Float(levels.count)
        // 响度：有声帧平均电平，0.15 视为满
        let avg = voiced.isEmpty ? 0 : voiced.reduce(0, +) / Float(voiced.count)
        let loudness = min(1.0, avg / 0.15)
        // 稳定性：有声帧电平越平稳越好（1 - 归一化标准差）
        var stability: Float = 1.0
        if voiced.count > 1 {
            let m = avg
            let variance = voiced.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Float(voiced.count)
            stability = max(0, 1.0 - sqrt(variance) / 0.15)
        }

        // 基础 40 + 完整度 32 + 响度 20 + 稳定性 8
        let perfBase: Double = 40.0 + Double(completeness) * 32.0 + Double(loudness) * 20.0 + Double(stability) * 8.0
        var raw: Double = perfBase
        // 有参考旋律且采到用户音高 → 音准占 45%，演唱表现占 55%（真正的音准打分）
        if let acc = pitchAccuracy() {
            let perfPart: Double = raw * 0.55
            let pitchPart: Double = Double(acc) * 45.0
            raw = perfPart + pitchPart
        }
        let clamped: Double = max(0.0, min(100.0, raw.rounded()))
        let score: Int = Int(clamped)
        lock.lock(); lineScores.append(score); lock.unlock()
        return score
    }

    /// 已评句数
    var scoredCount: Int { lock.lock(); defer { lock.unlock() }; return lineScores.count }

    /// 累计平均分（总分）
    var average: Int {
        lock.lock(); defer { lock.unlock() }
        guard !lineScores.isEmpty else { return 0 }
        return Int((Double(lineScores.reduce(0, +)) / Double(lineScores.count)).rounded())
    }

    /// 所有句分（写入 meta）
    var allScores: [Int] { lock.lock(); defer { lock.unlock() }; return lineScores }

    /// 等级
    var grade: String {
        let a = average
        if a >= 93 { return "SSS" }
        if a >= 88 { return "SS" }
        if a >= 80 { return "S" }
        if a >= 70 { return "A" }
        if a >= 60 { return "B" }
        return "C"
    }

    /// 分数文案
    static func label(for score: Int) -> String {
        if score >= 95 { return "完美 · Perfect" }
        if score >= 85 { return "优秀 · Excellent" }
        if score >= 70 { return "不错 · Good" }
        return "加油 · Keep going"
    }

    func reset() {
        lock.lock()
        lineLevels.removeAll(keepingCapacity: true)
        lineScores.removeAll(keepingCapacity: true)
        pitchSamples.removeAll(keepingCapacity: true)
        refFrames.removeAll(keepingCapacity: true)
        refStart = 0
        refHop = 0
        lock.unlock()
    }
}
