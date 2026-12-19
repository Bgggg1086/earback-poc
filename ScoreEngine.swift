import Foundation

/// 句末评分引擎（体验版）
/// 当前按“响度 + 完整度 + 稳定性”给每句打分，不依赖参考旋律文件，每首歌都能出分。
/// 预留 feed(referenceF0:) 接口：将来服务端生成 melody.json 后可升级为音准对比评分。
/// 分数只反映演唱活跃度与投入程度，仅供娱乐，不是专业音准评判。
final class ScoreEngine {

    private var lineLevels: [Float] = []
    private var lineScores: [Int] = []
    private let lock = NSLock()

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
        let raw = 40.0 + completeness * 32.0 + loudness * 20.0 + stability * 8.0
        let score = Int(max(0, min(100, raw.rounded())))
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
        lock.unlock()
    }
}
