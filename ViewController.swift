import UIKit
import QuartzCore

// MARK: - 品牌主题色（跟随当前皮肤；默认暖黄红=图标配色）

enum Theme {
    static var accent: UIColor { SkinManager.palette.accent }
}

/// 根控制器：底部五个 Tab —— 发现 / 点歌 / 已选 / 已录 / 我的
final class ViewController: UITabBarController {

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme2.bgDeep

        // 统一 TabBar 外观，跟随当前皮肤（亮色主题白底深字 / 深色主题深底白字）
        Theme2.applyBarAppearance(nav: nil, tab: tabBar)

        let home = HomeViewController()
        home.onQuickStart = { [weak self] in self?.openSearch() }

        let search = SearchViewController()
        let selected = SelectedSongsViewController()
        let recorded = RecordedSongsViewController()
        let profile = ProfileViewController()

        // (页面, 标题, 未选中图标, 选中图标)——选中态用填充版，与皮肤强调色呼应
        let items: [(UIViewController, String, String, String)] = [
            (home, "发现", "house", "house.fill"),
            (search, "点歌", "mic", "mic.fill"),
            (selected, "已选", "music.note.list", "music.note.list"),
            (recorded, "已录", "opticaldisc", "opticaldisc.fill"),
            (profile, "我的", "person.crop.circle", "person.crop.circle.fill")
        ]
        viewControllers = items.map { vc, tabTitle, icon, selIcon in
            let nav = UINavigationController(rootViewController: vc)
            // 点歌页关闭大标题：iOS 26/27 下「Tab 切换 + LargeTitle + 输入框」组合易触发系统级崩溃
            nav.navigationBar.prefersLargeTitles = (tabTitle != "点歌")
            Theme2.applyBarAppearance(nav: nav.navigationBar, tab: nil)
            let item = UITabBarItem(title: tabTitle,
                                    image: UIImage(systemName: icon),
                                    selectedImage: UIImage(systemName: selIcon))
            item.titlePositionAdjustment = UIOffset(horizontal: 0, vertical: -2)
            nav.tabBarItem = item
            return nav
        }

        // 启动：旧服务器配置迁移 → 读盘上的伴奏索引 → 后台刷新全量索引
        ServerConfig.migrateIfNeeded()
        AccIndex.loadFromDisk()
        MusicAPI.shared.loadAccIndex()

        // T1-1 音频会话/远程命令/后台播放初始化
        AudioSessionManager.shared.startObserving()
        AudioSessionManager.shared.activatePlayback()
        NowPlayingCenter.shared.registerCommands()
        // T2-1 拉取服务端收藏/歌单（失败静默，本地为准）
        FavStore.shared.pullServer()

        // T1-4 车机自动进入驾驶模式：USB CarPlay / 蓝牙
        NotificationCenter.default.addObserver(self, selector: #selector(carConnected),
                                               name: .singingCarConnected, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            if AudioSessionManager.shared.isCarRoute() { self?.carConnected() }
        }
        setupNowPlayingDisk()
    }

    @objc private func carConnected() {
        // 已连车机才进；已在驾驶模式则不重复
        guard presentedViewController == nil else { return }
        let driving = DrivingModeViewController()
        let nav = UINavigationController(rootViewController: driving)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    /// 从“发现”页的「快速 K 歌」跳到点歌页并弹出键盘
    private func openSearch() {
        guard let navs = viewControllers, navs.count > 1,
              let nav = navs[1] as? UINavigationController else { return }
        selectedIndex = 1
        // 等 Tab 切换与转场动画彻底结束后再尝试弹键盘，避免与系统转场抢第一响应者
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak nav] in
            guard let nav = nav, nav.view.window != nil,
                  let search = nav.viewControllers.first as? SearchViewController else { return }
            search.activateSearch()
        }
    }

    // MARK: - 播放中返回上层页：右上角旋转小光碟（点击回到播放页，暂停/停止自动隐藏）
    private let nowPlayingDisk = NowPlayingDiskButton()

    private func setupNowPlayingDisk() {
        nowPlayingDisk.isHidden = true
        nowPlayingDisk.addTarget(self, action: #selector(openNowPlayingPage), for: .touchUpInside)
        view.addSubview(nowPlayingDisk)
        view.bringSubviewToFront(nowPlayingDisk)
        NotificationCenter.default.addObserver(self, selector: #selector(syncNowPlayingDisk),
                                               name: .audioPlaybackStateChanged, object: nil)
        syncNowPlayingDisk()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let s: CGFloat = 34
        // 右上角、导航栏下方，避免遮挡各页面右上角原有按钮
        nowPlayingDisk.frame = CGRect(x: view.bounds.width - s - 12,
                                      y: view.safeAreaInsets.top + 52,
                                      width: s, height: s)
    }

    @objc private func syncNowPlayingDisk() {
        let playing = AudioPlaybackStore.shared.isPlaying
        nowPlayingDisk.isHidden = !playing
        if playing { nowPlayingDisk.startSpin() } else { nowPlayingDisk.stopSpin() }
    }

    @objc private func openNowPlayingPage() {
        let store = AudioPlaybackStore.shared
        guard let song = store.song,
              let nav = viewControllers?[selectedIndex] as? UINavigationController,
              !(nav.topViewController is ListeningViewController) else { return }
        nav.pushViewController(ListeningViewController(song: song, queue: store.queue), animated: true)
    }
}

/// 旋转黑胶小光碟：播放中返回上层页时显示，点击回到播放页
private final class NowPlayingDiskButton: UIButton {
    private let disc = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        disc.image = Self.makeDiskImage()
        disc.contentMode = .scaleAspectFill
        disc.layer.cornerRadius = 17
        disc.clipsToBounds = true
        disc.layer.borderWidth = 1.5
        disc.layer.borderColor = Theme.accent.cgColor
        addSubview(disc)
        accessibilityLabel = "正在播放，点击回到播放页"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        disc.frame = bounds
    }

    func startSpin() {
        guard disc.layer.animation(forKey: "npDiskSpin") == nil else { return }
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.toValue = NSNumber(value: Double.pi * 2)
        anim.duration = 3.0
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        disc.layer.add(anim, forKey: "npDiskSpin")
    }

    func stopSpin() {
        disc.layer.removeAnimation(forKey: "npDiskSpin")
    }

    private static func makeDiskImage() -> UIImage {
        let s: CGFloat = 68
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s)).image { _ in
            UIColor(white: 0.09, alpha: 1).setFill()
            UIBezierPath(arcCenter: CGPoint(x: s / 2, y: s / 2), radius: s / 2,
                         startAngle: 0, endAngle: .pi * 2, clockwise: true).fill()
            for r in stride(from: s / 2 - 4, through: s / 2 - 14, by: 4) {
                UIColor(white: 0.24, alpha: 0.7).setStroke()
                let p = UIBezierPath(arcCenter: CGPoint(x: s / 2, y: s / 2), radius: r,
                                     startAngle: 0, endAngle: .pi * 2, clockwise: true)
                p.lineWidth = 1
                p.stroke()
            }
            Theme.accent.setFill()
            UIBezierPath(arcCenter: CGPoint(x: s / 2, y: s / 2), radius: 11,
                         startAngle: 0, endAngle: .pi * 2, clockwise: true).fill()
            UIColor.white.setFill()
            UIBezierPath(arcCenter: CGPoint(x: s / 2, y: s / 2), radius: 2.5,
                         startAngle: 0, endAngle: .pi * 2, clockwise: true).fill()
        }
    }
}
