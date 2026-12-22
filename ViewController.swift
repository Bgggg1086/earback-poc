import UIKit

// MARK: - 品牌主题色（紫色复古话筒）

enum Theme {
    static let accent = UIColor { tc in
        tc.userInterfaceStyle == .dark
            ? UIColor(red: 0.64, green: 0.57, blue: 1.0, alpha: 1)
            : UIColor(red: 0.42, green: 0.33, blue: 0.93, alpha: 1)
    }
}

/// 根控制器：底部五个 Tab —— 发现 / 点歌 / 已选 / 已录 / 我的
final class ViewController: UITabBarController {

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        tabBar.tintColor = Theme.accent
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance

        let home = HomeViewController()
        home.onQuickStart = { [weak self] in self?.openSearch() }

        let search = SearchViewController()
        let selected = SelectedSongsViewController()
        let recorded = RecordedSongsViewController()
        let profile = ProfileViewController()

        let items: [(UIViewController, String, String)] = [
            (home, "发现", "house.fill"),
            (search, "点歌", "mic.fill"),
            (selected, "已选", "music.note.list"),
            (recorded, "已录", "opticaldisc"),
            (profile, "我的", "person.crop.circle")
        ]
        viewControllers = items.map { vc, tabTitle, icon in
            let nav = UINavigationController(rootViewController: vc)
            nav.navigationBar.prefersLargeTitles = true
            nav.navigationBar.tintColor = Theme.accent
            nav.tabBarItem = UITabBarItem(title: tabTitle,
                                          image: UIImage(systemName: icon),
                                          selectedImage: nil)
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

    /// 从“发现”页的「快速 K 歌」跳到点歌页并直接弹出键盘
    private func openSearch() {
        selectedIndex = 1
        guard let nav = viewControllers?[1] as? UINavigationController,
              let search = nav.viewControllers.first as? SearchViewController else { return }
        search.activateSearch()
    }
}
