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
        case .warm:     return "暖白底 + 黄红点缀（默认）"
        case .obsidian: return "曜夜黑 + 香槟金"
        case .cloud:    return "云村浅蓝 + 红点缀"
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
/// 关键：页面背景 / 卡片 / 文字 三层必须成对配套，避免「深色底 + 系统白 cell + 白字」看不清。
struct ColorPalette {
    // 品牌强调
    let accent: UIColor      // 品牌强调色（按钮/滑块/选中态）
    let accentLt: UIColor    // 辅助浅色
    // 播放页渐变（始终深色，营造沉浸感）
    let playerTop: UIColor
    let playerMid: UIColor
    let playerBottom: UIColor
    let glow: UIColor        // 氛围光（封面取色兜底）
    let onDarkText: UIColor  // 深色底上的主文字
    // 音高线
    let pitchRef: UIColor    // 音高线·原唱参考线（默认黄 #FFCF3F）
    let pitchUser: UIColor   // 音高线·我唱的实时线（默认红 #E0483F）
    // 页面级语义色（三套皮肤差异的核心）
    let pageBg: UIColor       // 页面底色
    let cardBg: UIColor       // 列表卡片 / cell 背景
    let elevBg: UIColor       // 凸起卡片（横幅 / 工具条）
    let textPrimary: UIColor  // 主文字
    let textSecondary: UIColor// 次文字
    let textTertiary: UIColor // 弱化文字 / 序号
    let separator: UIColor    // 分隔线
    let isDark: Bool          // 是否深色主题（决定状态栏样式）

    static let warmPalette = ColorPalette(
        accent: UIColor(red: 0.878, green: 0.282, blue: 0.247, alpha: 1),   // #E0483F 图标红
        accentLt: UIColor(red: 1.000, green: 0.812, blue: 0.247, alpha: 1), // #FFCF3F 图标黄
        playerTop: UIColor(red: 0.290, green: 0.173, blue: 0.133, alpha: 1),    // #4A2C22
        playerMid: UIColor(red: 0.184, green: 0.106, blue: 0.078, alpha: 1),    // #2F1B14
        playerBottom: UIColor(red: 0.071, green: 0.031, blue: 0.024, alpha: 1), // #120806
        glow: UIColor(red: 1.000, green: 0.812, blue: 0.247, alpha: 1),
        onDarkText: UIColor(white: 0.985, alpha: 1),
        pitchRef: UIColor(red: 1.000, green: 0.812, blue: 0.247, alpha: 1),
        pitchUser: UIColor(red: 0.878, green: 0.282, blue: 0.247, alpha: 1),
        // 暖白底（默认）：浅灰暖白 + 白卡片 + 深色字，配合黄红强调色
        pageBg: UIColor(red: 0.965, green: 0.961, blue: 0.949, alpha: 1), // #F6F5F2
        cardBg: .white,
        elevBg: UIColor(red: 0.945, green: 0.933, blue: 0.914, alpha: 1), // #F1EEE9
        textPrimary: UIColor(red: 0.110, green: 0.105, blue: 0.098, alpha: 1),   // #1C1B19
        textSecondary: UIColor(red: 0.420, green: 0.404, blue: 0.380, alpha: 1), // #6B675F
        textTertiary: UIColor(red: 0.620, green: 0.600, blue: 0.573, alpha: 1),  // #9E998F
        separator: UIColor(red: 0.898, green: 0.886, blue: 0.871, alpha: 1),     // #E5E2DE
        isDark: false
    )

    static let obsidianPalette = ColorPalette(
        accent: UIColor(red: 0.902, green: 0.784, blue: 0.541, alpha: 1),   // #E6C88A 香槟金
        accentLt: UIColor(red: 0.960, green: 0.870, blue: 0.690, alpha: 1),
        playerTop: UIColor(red: 0.090, green: 0.095, blue: 0.120, alpha: 1),
        playerMid: UIColor(red: 0.043, green: 0.051, blue: 0.071, alpha: 1),
        playerBottom: UIColor(red: 0.020, green: 0.024, blue: 0.031, alpha: 1),
        glow: UIColor(red: 0.902, green: 0.784, blue: 0.541, alpha: 1),
        onDarkText: UIColor.white,
        pitchRef: UIColor(red: 0.960, green: 0.870, blue: 0.690, alpha: 1),
        pitchUser: UIColor(red: 0.950, green: 0.480, blue: 0.360, alpha: 1),
        // 曜夜黑金：深底 + 深灰卡片 + 白字，cell 背景由 Theme2 显式设置
        pageBg: UIColor(red: 0.043, green: 0.051, blue: 0.071, alpha: 1), // #0B0D12
        cardBg: UIColor(red: 0.098, green: 0.110, blue: 0.142, alpha: 1), // #191C24
        elevBg: UIColor(red: 0.137, green: 0.149, blue: 0.184, alpha: 1), // #23262F
        textPrimary: UIColor(white: 0.97, alpha: 1),
        textSecondary: UIColor(white: 0.72, alpha: 1),
        textTertiary: UIColor(white: 0.48, alpha: 1),
        separator: UIColor(white: 1, alpha: 0.10),
        isDark: true
    )

    static let cloudPalette = ColorPalette(
        accent: UIColor(red: 0.878, green: 0.282, blue: 0.247, alpha: 1),   // #E0483F
        accentLt: UIColor(red: 1.000, green: 0.812, blue: 0.247, alpha: 1),
        playerTop: UIColor(red: 0.227, green: 0.337, blue: 0.439, alpha: 1),
        playerMid: UIColor(red: 0.145, green: 0.251, blue: 0.333, alpha: 1),
        playerBottom: UIColor(red: 0.059, green: 0.133, blue: 0.192, alpha: 1),
        glow: UIColor(red: 0.55, green: 0.70, blue: 0.85, alpha: 1),
        onDarkText: UIColor(white: 0.92, alpha: 1),
        pitchRef: UIColor(red: 1.000, green: 0.812, blue: 0.247, alpha: 1),
        pitchUser: UIColor(red: 0.878, green: 0.282, blue: 0.247, alpha: 1),
        // 云村浅蓝：浅蓝灰底 + 白卡片 + 深色字
        pageBg: UIColor(red: 0.941, green: 0.953, blue: 0.969, alpha: 1), // #F0F3F7
        cardBg: .white,
        elevBg: UIColor(red: 0.910, green: 0.929, blue: 0.949, alpha: 1),
        textPrimary: UIColor(red: 0.106, green: 0.133, blue: 0.169, alpha: 1), // #1B222B
        textSecondary: UIColor(red: 0.400, green: 0.443, blue: 0.498, alpha: 1),
        textTertiary: UIColor(red: 0.596, green: 0.631, blue: 0.678, alpha: 1),
        separator: UIColor(red: 0.878, green: 0.898, blue: 0.922, alpha: 1),
        isDark: false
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
