import Foundation

/// 实时耳返音效预设（16 款，全部免费、无 VIP 锁）
struct FXPreset {
    let id: String
    let name: String
    let tag: String        // 卡片副标题
    let wet: Float         // 混响湿度 0~1
    let room: Float        // 空间反馈 0~1（越大尾巴越长）
    let damping: Float     // 高频阻尼 0~1（越大越暖越闷）
    let tone: Float        // 音色倾斜 -1(暖) ~ +1(亮)
    let desc: String
}

enum FXPresetStore {
    /// 16 款自研预设（参数直接映射到 RemoteIO 实时效果链，录唱听到 = 导出得到）
    static let all: [FXPreset] = [
        FXPreset(id: "clean", name: "清唱", tag: "干声", wet: 0.0, room: 0.5, damping: 0.5, tone: 0.15,
                 desc: "不加混响，原汁原味干声直出"),
        FXPreset(id: "studio", name: "录音棚", tag: "推荐", wet: 0.22, room: 0.62, damping: 0.45, tone: 0.12,
                 desc: "干净贴耳的小空间反射，最像棚里监听"),
        FXPreset(id: "live", name: "现场", tag: "舞台", wet: 0.32, room: 0.72, damping: 0.35, tone: 0.05,
                 desc: "带一点舞台空间感，声音更立体"),
        FXPreset(id: "ktv", name: "KTV", tag: "经典", wet: 0.42, room: 0.82, damping: 0.30, tone: 0.0,
                 desc: "量贩 KTV 经典混响，响亮有包围感"),
        FXPreset(id: "hall", name: "大厅", tag: "宽广", wet: 0.50, room: 0.88, damping: 0.35, tone: -0.05,
                 desc: "宽阔大厅混响，适合大气抒情歌"),
        FXPreset(id: "ethereal", name: "空灵", tag: "仙气", wet: 0.60, room: 0.90, damping: 0.25, tone: 0.20,
                 desc: "长尾巴空灵混响，适合古风与吟唱"),
        FXPreset(id: "clear", name: "清澈", tag: "通透", wet: 0.18, room: 0.55, damping: 0.55, tone: 0.35,
                 desc: "提亮高频、少混响，声音干净通透"),
        FXPreset(id: "church", name: "教堂", tag: "圣洁", wet: 0.55, room: 0.93, damping: 0.20, tone: 0.0,
                 desc: "大而长的石造空间，尾音悠长"),
        FXPreset(id: "concert", name: "音乐厅", tag: "厅堂", wet: 0.45, room: 0.85, damping: 0.40, tone: 0.05,
                 desc: "音乐厅式自然残响，声场规整"),
        FXPreset(id: "piano", name: "琴房", tag: "小巧", wet: 0.30, room: 0.60, damping: 0.50, tone: 0.10,
                 desc: "小房间近场反射，细节清楚"),
        FXPreset(id: "warm", name: "温暖", tag: "磁性", wet: 0.34, room: 0.70, damping: 0.50, tone: -0.35,
                 desc: "压一点高频、突出中低频，声音更有磁性"),
        FXPreset(id: "folk", name: "民谣", tag: "弹唱", wet: 0.26, room: 0.64, damping: 0.45, tone: -0.10,
                 desc: "木吉他弹唱氛围，自然不抢人声"),
        FXPreset(id: "ancient", name: "古风", tag: "国风", wet: 0.48, room: 0.84, damping: 0.28, tone: 0.15,
                 desc: "空谷回响般的中长混响，适合戏腔古风"),
        FXPreset(id: "retro", name: "怀旧", tag: "老唱片", wet: 0.36, room: 0.76, damping: 0.62, tone: -0.25,
                 desc: "收窄高频、偏暖的老唱片质感"),
        FXPreset(id: "air", name: "空气感", tag: "呼吸", wet: 0.44, room: 0.80, damping: 0.22, tone: 0.45,
                 desc: "气声与高频更明显，贴耳呼吸感"),
        FXPreset(id: "dream", name: "梦境", tag: "飘渺", wet: 0.66, room: 0.92, damping: 0.18, tone: 0.10,
                 desc: "超长尾音 + 朦胧空气感，像在梦里唱")
    ]

    private static let selectKey = "fx_preset_id"

    static func preset(id: String?) -> FXPreset {
        if let id = id, let p = all.first(where: { $0.id == id }) { return p }
        return all[1]   // 默认「录音棚」
    }

    static var selectedId: String {
        get { preset(id: UserDefaults.standard.string(forKey: selectKey)).id }
        set { UserDefaults.standard.set(preset(id: newValue).id, forKey: selectKey) }
    }

    static var selected: FXPreset { preset(id: UserDefaults.standard.string(forKey: selectKey)) }

    /// 混响湿度手动覆盖（0~1）；nil = 用预设自带湿度。录唱与导出共用同一值
    private static let wetKey = "fx_wet_override"
    static var wetOverride: Float? {
        get {
            guard UserDefaults.standard.object(forKey: wetKey) != nil else { return nil }
            return Float(max(0, min(1, UserDefaults.standard.double(forKey: wetKey))))
        }
        set {
            if let v = newValue {
                UserDefaults.standard.set(Double(max(0, min(1, v))), forKey: wetKey)
            } else {
                UserDefaults.standard.removeObject(forKey: wetKey)
            }
        }
    }

    /// 当前生效的混响湿度（覆盖优先，否则预设值）
    static var effectiveWet: Float { wetOverride ?? selected.wet }
}

/// 实时人声效果处理器：6 路梳状 + 3 路全通混响（Freeverb 思路）+ 一阶音色倾斜。
/// 用于 RemoteIO 渲染回调（逐样本、预分配缓冲、无锁无分配）与离线导出（与耳返同一条链）。
final class VocalFXProcessor {

    private static let combCount = 6
    private static let combCap = 3000
    private static let combBase: [Int] = [1557, 1617, 1491, 1422, 1277, 1356]
    private static let apCount = 3
    private static let apCap = 800
    private static let apBase: [Int] = [225, 556, 441]

    private var combBuf = [Float](repeating: 0, count: combCount * combCap)
    private var combPos = [Int](repeating: 0, count: combCount)
    private var combLP = [Float](repeating: 0, count: combCount)
    private var apBuf = [Float](repeating: 0, count: apCount * apCap)
    private var apPos = [Int](repeating: 0, count: apCount)
    private var toneLP: Float = 0

    // 参数（由主线程写、音频线程读；Float 写入在 ARM 上不会撕裂）
    private var sWet: Float = 0.22
    private var sRoom: Float = 0.62
    private var sDamp: Float = 0.45
    private var sTone: Float = 0.12
    private var sEnabled: Bool = true

    init() {
        let p = FXPresetStore.selected
        apply(preset: p, wetOverride: nil)
    }

    func apply(preset: FXPreset, wetOverride: Float? = nil) {
        sWet = max(0, min(1, wetOverride ?? preset.wet))
        sRoom = max(0, min(1, preset.room))
        sDamp = max(0, min(1, preset.damping))
        sTone = max(-1, min(1, preset.tone))
    }

    func setWet(_ w: Float) { sWet = max(0, min(1, w)) }
    func setEnabled(_ on: Bool) { sEnabled = on }

    /// 逐样本处理（src 与 dst 可不同指针，也可相同）。输出未限幅，由引擎/导出统一 tanh。
    func process(src: UnsafePointer<Float>, dst: UnsafeMutablePointer<Float>, count: Int) {
        let wet = sEnabled ? sWet : 0
        let room = sRoom
        let damp = sDamp
        let tone = sTone

        let fb = 0.58 + 0.40 * room              // 0.5 -> 0.78 ; 0.93 -> 0.95
        let dampCoef = 0.52 + 0.36 * damp        // 越大越暗
        let delayScale = 0.55 + 0.72 * room
        let l0 = Int(Float(Self.combBase[0]) * delayScale)
        let l1 = Int(Float(Self.combBase[1]) * delayScale)
        let l2 = Int(Float(Self.combBase[2]) * delayScale)
        let l3 = Int(Float(Self.combBase[3]) * delayScale)
        let l4 = Int(Float(Self.combBase[4]) * delayScale)
        let l5 = Int(Float(Self.combBase[5]) * delayScale)
        let a0 = Int(Float(Self.apBase[0]) * delayScale)
        let a1 = Int(Float(Self.apBase[1]) * delayScale)
        let a2 = Int(Float(Self.apBase[2]) * delayScale)
        let toneOn = abs(tone) > 0.02
        let bright: Float = 1 + tone * 0.45
        let low: Float = 1 - tone * 0.20
        let lpA: Float = 0.25                     // 一阶低通分频点（约 2kHz @48k）
        let inv6: Float = 1.0 / 6.0

        var lp = toneLP
        var p0 = combPos[0], p1 = combPos[1], p2 = combPos[2], p3 = combPos[3], p4 = combPos[4], p5 = combPos[5]
        var lp0 = combLP[0], lp1 = combLP[1], lp2 = combLP[2], lp3 = combLP[3], lp4 = combLP[4], lp5 = combLP[5]
        var q0 = apPos[0], q1 = apPos[1], q2 = apPos[2]
        let cCap = Self.combCap
        let aCap = Self.apCap
        let fb1 = 1 - dampCoef

        for i in 0..<count {
            let x = src[i]
            var xf = x
            if toneOn {
                lp += (x - lp) * lpA
                let high = x - lp
                xf = lp * low + high * bright
            }
            if wet <= 0.001 {
                dst[i] = xf
                continue
            }
            // 6 路梳状（带阻尼低通反馈）
            var s: Float = 0
            var y = combBuf[p0]; lp0 = y * dampCoef + lp0 * fb1; combBuf[p0] = xf + lp0 * fb; p0 += 1; if p0 >= l0 { p0 = 0 }; s += y
            y = combBuf[cCap + p1]; lp1 = y * dampCoef + lp1 * fb1; combBuf[cCap + p1] = xf + lp1 * fb; p1 += 1; if p1 >= l1 { p1 = 0 }; s += y
            y = combBuf[2 * cCap + p2]; lp2 = y * dampCoef + lp2 * fb1; combBuf[2 * cCap + p2] = xf + lp2 * fb; p2 += 1; if p2 >= l2 { p2 = 0 }; s += y
            y = combBuf[3 * cCap + p3]; lp3 = y * dampCoef + lp3 * fb1; combBuf[3 * cCap + p3] = xf + lp3 * fb; p3 += 1; if p3 >= l3 { p3 = 0 }; s += y
            y = combBuf[4 * cCap + p4]; lp4 = y * dampCoef + lp4 * fb1; combBuf[4 * cCap + p4] = xf + lp4 * fb; p4 += 1; if p4 >= l4 { p4 = 0 }; s += y
            y = combBuf[5 * cCap + p5]; lp5 = y * dampCoef + lp5 * fb1; combBuf[5 * cCap + p5] = xf + lp5 * fb; p5 += 1; if p5 >= l5 { p5 = 0 }; s += y
            s *= inv6
            // 3 路全通弥散
            var ap = apBuf[q0]; var o = -s + ap; apBuf[q0] = s + ap * 0.5; q0 += 1; if q0 >= a0 { q0 = 0 }; s = o
            ap = apBuf[aCap + q1]; o = -s + ap; apBuf[aCap + q1] = s + ap * 0.5; q1 += 1; if q1 >= a1 { q1 = 0 }; s = o
            ap = apBuf[2 * aCap + q2]; o = -s + ap; apBuf[2 * aCap + q2] = s + ap * 0.5; q2 += 1; if q2 >= a2 { q2 = 0 }; s = o

            dst[i] = xf + s * wet * 0.92
        }

        toneLP = lp
        combPos[0] = p0; combPos[1] = p1; combPos[2] = p2; combPos[3] = p3; combPos[4] = p4; combPos[5] = p5
        combLP[0] = lp0; combLP[1] = lp1; combLP[2] = lp2; combLP[3] = lp3; combLP[4] = lp4; combLP[5] = lp5
        apPos[0] = q0; apPos[1] = q1; apPos[2] = q2
    }

    /// 离线整段渲染（导出用）：返回与输入等长的 FX 后人声（未限幅）
    func render(samples: [Float], preset: FXPreset, wetOverride: Float? = nil) -> [Float] {
        apply(preset: preset, wetOverride: wetOverride)
        sEnabled = true
        var out = [Float](repeating: 0, count: samples.count)
        guard !samples.isEmpty else { return out }
        let block = 1024
        samples.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                guard let sb = s.baseAddress, let db = d.baseAddress else { return }
                var i = 0
                while i < samples.count {
                    let n = min(block, samples.count - i)
                    process(src: sb + i, dst: db + i, count: n)
                    i += n
                }
            }
        }
        return out
    }
}

/// 混音音量等偏好（跨次记忆）
enum MixPrefs {
    private static let voiceKey = "mix_voice_vol"
    private static let accKey = "mix_acc_vol"

    /// 人声混音音量 0~1.5（默认 0.95）
    static var voiceVol: Float {
        get {
            let v = (UserDefaults.standard.object(forKey: voiceKey) as? Double) ?? 0.95
            return Float(max(0, min(1.5, v)))
        }
        set { UserDefaults.standard.set(Double(max(0, min(1.5, newValue))), forKey: voiceKey) }
    }

    /// 伴奏混音音量 0~1.0（默认 0.85）
    static var accVol: Float {
        get {
            let v = (UserDefaults.standard.object(forKey: accKey) as? Double) ?? 0.85
            return Float(max(0, min(1.0, v)))
        }
        set { UserDefaults.standard.set(Double(max(0, min(1.0, newValue))), forKey: accKey) }
    }
}
