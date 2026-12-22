import Foundation

// ============================================================================
// VocalChainConfig.swift
// 录音演唱 · 音效链参数配置结构
//
// 架构原则（务必遵守）：
//   AI 只在「离线 / 准实时」阶段做特征分析与参数决策，产出本文件定义的 JSON；
//   DSP 引擎（VocalDSPChain）在音频线程实时执行，只读取已经解析好的数值，
//   绝不在音频回调里跑任何模型 / 网络 / 分配内存。
//
// 数据流：
//   云端 Python 分析 → VocalChainConfig(JSON) → 端上解码 → VocalDSPChain.apply(config)
//   → RemoteIO 渲染回调里逐样本实时处理
// ============================================================================

/// 实时降噪档位
enum DenoiseLevel: String, Codable, CaseIterable {
    case off    = "off"     // 不降噪（原生直通，延迟最低）
    case light  = "light"   // 轻度：高通去隆隆声 + 温和噪声门（日常室内）
    case deep   = "deep"    // 深度：自适应噪声估计 + 谱减 + 强噪声门（嘈杂环境）

    var label: String {
        switch self {
        case .off: return "无"
        case .light: return "轻度"
        case .deep: return "深度"
        }
    }
    /// userDefaults 顺序索引
    var index: Int { DenoiseLevel.allCases.firstIndex(of: self) ?? 0 }
}

/// 耳返模式（硬耳返优先，软耳返兜底）
enum MonitorMode: String, Codable {
    case hardware   // 有线耳机 + RemoteIO 直通（目标 <50ms，实测 18.3ms）
    case software   // 蓝牙 / 外放：AVAudioEngine 软返听，牺牲延迟换兼容
    case auto       // 自动：检测路由，优先硬，失败回落软

    var label: String {
        switch self {
        case .hardware: return "硬耳返"
        case .software: return "软耳返"
        case .auto: return "自动"
        }
    }
}

/// 均衡器 6 段参数（每段增益 dB，中心频率固定）
struct EQBandGain: Codable, Equatable {
    var low60: Float      // 60Hz  低频/隆隆
    var low250: Float     // 250Hz 低频厚度
    var mid1k: Float      // 1kHz  中频/人声主体
    var mid3k: Float      // 3kHz  临场/清晰度
    var high8k: Float     // 8kHz  齿音/亮度
    var high12k: Float    // 12kHz 空气感

    static let flat = EQBandGain(low60: 0, low250: 0, mid1k: 0, mid3k: 0, high8k: 0, high12k: 0)

    /// 线性插值（智能音效 / NL 调音微调时用）
    func lerp(_ other: EQBandGain, t: Float) -> EQBandGain {
        func m(_ a: Float, _ b: Float) -> Float { a + (b - a) * t }
        return EQBandGain(low60: m(low60, other.low60), low250: m(low250, other.low250),
                          mid1k: m(mid1k, other.mid1k), mid3k: m(mid3k, other.mid3k),
                          high8k: m(high8k, other.high8k), high12k: m(high12k, other.high12k))
    }
}

/// 均衡器预设
enum EQPreset: String, Codable, CaseIterable {
    case pop        = "流行"
    case blues      = "蓝调"
    case jazz       = "爵士"
    case electronic = "电子"
    case sweetGirl  = "甜美女声"
    case warmMale   = "磁性男声"
    case rap        = "说唱炸场"

    /// 6 段增益（dB）—— 出自云端音色库，端上直接用
    var bands: EQBandGain {
        switch self {
        case .pop:        return EQBandGain(low60: -1, low250: 0,  mid1k: 1,  mid3k: 2,  high8k: 2,  high12k: 1)
        case .blues:      return EQBandGain(low60: 2,  low250: 3,  mid1k: 0,  mid3k: -1, high8k: -2, high12k: -2)
        case .jazz:       return EQBandGain(low60: 1,  low250: 2,  mid1k: 1,  mid3k: 1,  high8k: 0,  high12k: 1)
        case .electronic: return EQBandGain(low60: 4,  low250: 1,  mid1k: -1, mid3k: 2,  high8k: 3,  high12k: 3)
        case .sweetGirl:  return EQBandGain(low60: -3, low250: -1, mid1k: 1,  mid3k: 3,  high8k: 4,  high12k: 3)
        case .warmMale:   return EQBandGain(low60: 3,  low250: 4,  mid1k: 2,  mid3k: -1, high8k: -2, high12k: -3)
        case .rap:        return EQBandGain(low60: 5,  low250: 2,  mid1k: -2, mid3k: 3,  high8k: 3,  high12k: 1)
        }
    }
}

/// 压缩器参数（门限 / 压缩比 / 增益）
struct CompressorParams: Codable, Equatable {
    var thresholdDB: Float = -18   // 门限 dB（-60 ~ 0）
    var ratio: Float = 3.0         // 压缩比（1 ~ 20）
    var makeupDB: Float = 0        // 补偿增益 dB（-12 ~ +12）
    var attackMs: Float = 10       // 起音（ms）
    var releaseMs: Float = 120     // 释放（ms）

    static let `default` = CompressorParams()
    static let transparent = CompressorParams(thresholdDB: -24, ratio: 2, makeupDB: 1, attackMs: 20, releaseMs: 180)
    static let vocal = CompressorParams(thresholdDB: -18, ratio: 4, makeupDB: 3, attackMs: 8, releaseMs: 100)
    static let rap = CompressorParams(thresholdDB: -14, ratio: 8, makeupDB: 4, attackMs: 5, releaseMs: 80)
}

/// 混响场景预设
enum ReverbPreset: String, Codable, CaseIterable {
    case studio     = "录音棚"
    case ktvRoom    = "KTV小房间"
    case hall       = "大礼堂"
    case church     = "教堂"
    case concert    = "音乐厅"

    /// wet=干湿比, room=空间大小, damp=高频阻尼(越大越闷), predelay=预延迟ms
    var params: (wet: Float, room: Float, damp: Float, predelayMs: Float) {
        switch self {
        case .studio:  return (0.18, 0.45, 0.55, 12)
        case .ktvRoom: return (0.38, 0.60, 0.40, 18)
        case .hall:    return (0.52, 0.82, 0.35, 32)
        case .church:  return (0.62, 0.95, 0.22, 48)
        case .concert: return (0.44, 0.78, 0.42, 26)
        }
    }
}

/// AGC 自动增益控制配置
struct AGCConfig: Codable, Equatable {
    var enabled: Bool = true
    var targetDB: Float = -16      // 目标电平 dBFS
    var maxGainDB: Float = 12      // 最大增益（防止过度放大底噪）
    var attackMs: Float = 15
    var releaseMs: Float = 250

    static let `default` = AGCConfig()
}

/// 自适应混响曲线：逐句强度（0~1），云端根据伴奏频谱密度 + 节奏速度生成
/// 数组下标 = 歌词句号；主歌收小、副歌加大
struct AdaptiveReverbCurve: Codable {
    var enabled: Bool = false
    var perLineWet: [Float] = []   // 每句混响强度系数（乘到基础 wet 上）
    var bpm: Float = 0             // 检测到的伴奏速度（供 UI 展示）
    var density: Float = 0         // 频谱密度（供 UI 展示）

    func wet(forLine line: Int, baseWet: Float) -> Float {
        guard enabled, !perLineWet.isEmpty else { return baseWet }
        let k = perLineWet[min(max(0, line), perLineWet.count - 1)]
        return max(0, min(1, baseWet * k))
    }
}

/// 修音版本（音准 + 节奏微调，生成两份供对比，默认修音版）
enum VocalVersion: String, Codable, CaseIterable {
    case tuned  = "修音版"
    case raw    = "原声版"

    var label: String { rawValue }
}

/// 修音参数（云端分析 → 端上标记，实际修音在云端离线渲染成两个音频文件）
struct TuneParams: Codable {
    var pitchStrength: Float = 0.6   // 音准修正强度 0~1
    var rhythmStrength: Float = 0.3  // 节奏对齐强度 0~1
    var scale: String = "natural_major" // 用于音准吸附的调式
    var keyRoot: Int = 0             // 根音（半音偏移，0=C）
    var defaultVersion: VocalVersion = .tuned
}

/// 自然语言调音请求（用户口语 → 云端 Agent 映射为参数）
struct NLTuningRequest: Codable {
    let text: String                 // "像在浴室里唱" / "帮我调亮一点"
    let current: VocalChainConfig    // 当前参数，便于增量调整
}

/// 完整音效链配置 —— AI 下发的顶层 JSON，端上解码后一次 apply
struct VocalChainConfig: Codable {
    var denoise: DenoiseLevel = .light
    var agc: AGCConfig = .default
    var monitor: MonitorMode = .auto
    var monitorGain: Float = 1.0     // 耳返音量 0~3
    var eqPreset: EQPreset = .pop
    var eqBands: EQBandGain? = nil   // nil = 用 eqPreset 自带；非 nil = 智能/NL 微调后的精确值
    var compressor: CompressorParams = .vocal
    var reverbPreset: ReverbPreset = .ktvRoom
    var reverbWet: Float = 0.38      // 干湿比 0~1（可微调，覆盖预设）
    var adaptiveReverb: AdaptiveReverbCurve = AdaptiveReverbCurve()
    var tune: TuneParams = TuneParams()
    var activeVersion: VocalVersion = .tuned
    var smartSoundID: String? = nil  // "smart" = 智能音效；否则为固定预设 id

    /// 默认配置（固定预设兜底）
    static let `default` = VocalChainConfig()

    /// 从云端下发的 JSON 解码
    static func from(json: Data) -> VocalChainConfig? {
        try? JSONDecoder().decode(VocalChainConfig.self, from: json)
    }

    /// 序列化（NL 调音请求带上当前配置）
    func json() -> Data? { try? JSONEncoder().encode(self) }
}

/// 清唱特征（云端分析产出，供智能音效推荐 & UI 展示）
struct VocalFeatures: Codable {
    var pitchMidi: Float          // 平均基频（MIDI）
    var pitchRange: Float         // 音域跨度（半音）
    var formants: [Float]         // 前 3 共振峰 F1/F2/F3
    var dynamicRangeDB: Float     // 动态范围
    var sibilance: Float          // 齿音程度 0~1
    var brightness: Float         // 明亮度 0~1
    var breathiness: Float        // 气声程度 0~1

    /// 人声类型标签（女高音/女低音/男高音/男低音/中性）
    var voiceType: String {
        if pitchMidi >= 72 { return "女高音" }
        if pitchMidi >= 65 { return "女中音" }
        if pitchMidi >= 60 { return "男高音" }
        return "男低音"
    }
}
