import UIKit

/// 多套换肤架构（预留扩展点）
/// - 默认「暖黄红」跟随 App 图标（黄底 #FFCF3F + 红 M #E0483F）
/// - 另内置「曜夜黑金」「网易云蓝」两套，可在 我的 → 主题换肤 切换
/// - 加新皮肤只需：在 Skin 枚举加 case + 在 ColorPalette 加一份色板，无需改各页面布局
enum Skin: String, CaseIterable {
    case warm       = "暖黄红"
    case obsidian   = "曜夜黑金"
    case cloud      = "网易云蓝"

    /// 一句话说明（设置页展示）
    var desc: String {
        switch self {
        case .warm:     return "跟随图标 · 黄底红 M（默认）"
        case .obsidian: return "高端深色 · 香槟金"
        case .cloud:    return "旧版蓝调氛围"
        }
    }

    /// 当前皮肤色板
    var palette: ColorPalette {
        switch self {
        case .warm:     return .warmPalette
        case .obsidian: return .obsidianPalette
        case .cloud:    return .cloudPalette
        }
    }
}

/// 一套皮肤的全部取色（集中管理，页面只认语义色，不认具体色值）
struct ColorPalette {
    let accent: UIColor      // 品牌强调色（按钮/滑块/选中态）
    let accentLt: UIColor    // 辅助浅色
    let playerTop: UIColor   // 播放页渐变上
    let playerMid: UIColor
    let playerBottom: UIColor
    let glow: UIColor        // 氛围光（封面取色兜底）
    let onDarkText: UIColor  // 深色底上的主文字
    let pitchRef: UIColor    // 音高线·原唱参考线（默认黄 #FFCF3F）
    let pitchUser: UIColor   // 音高线·我唱的实时线（默认红 #E0483F）

    static let warmPalette = ColorPalette(
        accent: UIColor(red: 0.878, green: 0.282, blue: 0.247, alpha: 1),   // #E0483F 图标红
        accentLt: UIColor(red: 1.000, green: 0.812, blue: 0.247, alpha: 1), // #FFCF3F 图标黄
        playerTop: UIColor(red: 0.290, green: 0.173, blue: 0.133, alpha: 1),    // #4A2C22
        playerMid: UIColor(red: 0.184, green: 0.106, blue: 0.078, alpha: 1),    // #2F1B14
        playerBottom: UIColor(red: 0.071, green: 0.031, blue: 0.024, alpha: 1), // #120806
        glow: UIColor(red: 1.000, green: 0.812, blue: 0.247, alpha: 1),
        onDarkText: UIColor(white: 0.985, alpha: 1),
        pitchRef: UIColor(red: 1.000, green: 0.812, blue: 0.247, alpha: 1),  // 原唱=黄
        pitchUser: UIColor(red: 0.878, green: 0.282, blue: 0.247, alpha: 1)  // 我唱=红
    )

    static let obsidianPalette = ColorPalette(
        accent: UIColor(red: 0.902, green: 0.784, blue: 0.541, alpha: 1),   // #E6C88A 香槟金
        accentLt: UIColor(red: 0.960, green: 0.870, blue: 0.690, alpha: 1),
        playerTop: UIColor(red: 0.090, green: 0.095, blue: 0.120, alpha: 1),
        playerMid: UIColor(red: 0.043, green: 0.051, blue: 0.071, alpha: 1),
        playerBottom: UIColor(red: 0.020, green: 0.024, blue: 0.031, alpha: 1),
        glow: UIColor(red: 0.902, green: 0.784, blue: 0.541, alpha: 1),
        onDarkText: UIColor.white,
        pitchRef: UIColor(red: 0.960, green: 0.870, blue: 0.690, alpha: 1),  // 原唱=浅金
        pitchUser: UIColor(red: 0.950, green: 0.480, blue: 0.360, alpha: 1)  // 我唱=暖红（与金区分）
    )

    static let cloudPalette = ColorPalette(
        accent: UIColor(red: 0.878, green: 0.282, blue: 0.247, alpha: 1),   // #E0483F
        accentLt: UIColor(red: 1.000, green: 0.812, blue: 0.247, alpha: 1),
        playerTop: UIColor(red: 0.227, green: 0.337, blue: 0.439, alpha: 1), // #3A5670
        playerMid: UIColor(red: 0.145, green: 0.251, blue: 0.333, alpha: 1), // #254055
        playerBottom: UIColor(red: 0.059, green: 0.133, blue: 0.192, alpha: 1), // #0F2231
        glow: UIColor(red: 0.55, green: 0.70, blue: 0.85, alpha: 1),
        onDarkText: UIColor(white: 0.92, alpha: 1),
        pitchRef: UIColor(red: 1.000, green: 0.812, blue: 0.247, alpha: 1),  // 原唱=黄
        pitchUser: UIColor(red: 0.878, green: 0.282, blue: 0.247, alpha: 1)  // 我唱=红
    )
}

extension Notification.Name {
    static let skinChanged = Notification.Name("melody.skin.changed")
}

/// 当前皮肤：持久化 + 全局通知；Theme / Theme2 的语义色都从这里取
enum SkinManager {
    private static let key = "melody_skin"

    static var current: Skin {
        get { Skin(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .warm }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            NotificationCenter.default.post(name: .skinChanged, object: nil)
        }
    }

    static var palette: ColorPalette { current.palette }
}
