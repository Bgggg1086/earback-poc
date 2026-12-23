import UIKit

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
}
