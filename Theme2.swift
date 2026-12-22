import UIKit

/// 曜夜 Obsidian 设计系统（高端付费质感）。
/// 与旧版 `Theme` 共存：新页面/改造页面用 Theme2，逐步替换系统默认控件。
enum Theme2 {
    // 背景层
    static let bgDeep   = UIColor(red: 0.02, green: 0.024, blue: 0.031, alpha: 1) // #050608
    static let bgCard   = UIColor(red: 0.043, green: 0.051, blue: 0.071, alpha: 1) // #0B0D12
    static let bgElev   = UIColor(red: 0.09, green: 0.10, blue: 0.14, alpha: 1)

    // 品牌色（跟随当前皮肤；默认暖黄红=图标配色）
    static var violet: UIColor   { SkinManager.palette.accent }
    static var violetLt: UIColor { SkinManager.palette.accentLt }
    static let gold     = UIColor(red: 0.902, green: 0.784, blue: 0.541, alpha: 1) // #E6C88A 香槟金：导唱ON

    // 文字
    static let textPrimary   = UIColor.white
    static let textSecondary = UIColor.white.withAlphaComponent(0.62)
    static let textTertiary  = UIColor.white.withAlphaComponent(0.38)

    // 玻璃
    static let glassFill   = UIColor.white.withAlphaComponent(0.06)
    static let glassBorder = UIColor.white.withAlphaComponent(0.10)

    /// 播放页配色（跟随当前皮肤；默认暖深红棕，跟随图标黄红）
    enum Player {
        static var top    : UIColor { SkinManager.palette.playerTop }
        static var mid    : UIColor { SkinManager.palette.playerMid }
        static var bottom : UIColor { SkinManager.palette.playerBottom }
        static var text   : UIColor { SkinManager.palette.onDarkText }
        static let sub    = UIColor(white: 0.72, alpha: 1)
        static let faint  = UIColor(white: 0.55, alpha: 1)
        static var accentRed : UIColor { SkinManager.palette.accent }
        static func gradientLayer(_ bounds: CGRect) -> CAGradientLayer {
            let l = CAGradientLayer()
            l.frame = bounds
            l.colors = [top.cgColor, mid.cgColor, bottom.cgColor]
            l.locations = [0, 0.42, 1]
            l.startPoint = CGPoint(x: 0.5, y: 0)
            l.endPoint = CGPoint(x: 0.5, y: 1)
            return l
        }
    }

    static var brandGradient: [UIColor] { [violet, violetLt] }

    /// 电光紫渐变 CAGradientLayer
    static func brandGradientLayer(_ bounds: CGRect) -> CAGradientLayer {
        let l = CAGradientLayer()
        l.frame = bounds
        l.colors = [violet.cgColor, violetLt.cgColor]
        l.startPoint = CGPoint(x: 0, y: 0)
        l.endPoint = CGPoint(x: 1, y: 1)
        l.cornerRadius = 20
        l.cornerCurve = .continuous
        return l
    }

    /// 给按钮套渐变背景（异步拿到 bounds 后调用）
    static func applyBrandGradient(to button: UIButton) {
        button.layer.sublayers?.removeAll { $0 is CAGradientLayer }
        let g = CAGradientLayer()
        g.frame = button.bounds
        g.colors = [violet.cgColor, violetLt.cgColor]
        g.startPoint = CGPoint(x: 0, y: 0.5)
        g.endPoint = CGPoint(x: 1, y: 0.5)
        g.cornerRadius = button.layer.cornerRadius
        button.layer.insertSublayer(g, at: 0)
    }
}

/// 深色玻璃卡片
final class GlassCard: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }
    required init?(coder: NSCoder) { super.init(coder: coder); setup() }
    private func setup() {
        backgroundColor = Theme2.glassFill
        layer.cornerRadius = 20
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = Theme2.glassBorder.cgColor
    }
}

/// 胶囊按钮（曜夜风格）
final class PillButton: UIButton {
    convenience init(title: String, symbol: String? = nil, filled: Bool = true) {
        self.init(type: .system)
        var cfg = filled ? UIButton.Configuration.filled() : UIButton.Configuration.tinted()
        cfg.title = title
        if let s = symbol {
            cfg.image = UIImage(systemName: s,
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        }
        cfg.imagePadding = 6
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 18)
        if filled {
            cfg.baseBackgroundColor = Theme2.violet
            cfg.baseForegroundColor = .white
        } else {
            cfg.baseForegroundColor = Theme2.violetLt
        }
        configuration = cfg
        translatesAutoresizingMaskIntoConstraints = false
    }
}

/// 封面取色氛围光背景（底部渐变 + 顶部柔光）
final class AmbientBackground: UIView {
    private let glow = UIView()
    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Theme2.bgDeep
        gradient.colors = [Theme2.bgDeep.cgColor, Theme2.bgCard.cgColor]
        gradient.frame = bounds
        layer.insertSublayer(gradient, at: 0)
        glow.backgroundColor = Theme2.violet.withAlphaComponent(0.16)
        glow.layer.cornerRadius = 140
        glow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glow)
        NSLayoutConstraint.activate([
            glow.topAnchor.constraint(equalTo: topAnchor, constant: -80),
            glow.centerXAnchor.constraint(equalTo: centerXAnchor),
            glow.widthAnchor.constraint(equalToConstant: 320),
            glow.heightAnchor.constraint(equalToConstant: 320)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = bounds
    }

    /// 用封面主色刷新氛围光
    func setTint(_ color: UIColor?) {
        glow.backgroundColor = (color ?? Theme2.violet).withAlphaComponent(0.18)
    }
}
