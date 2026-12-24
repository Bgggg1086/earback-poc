import UIKit

/// 我的歌单：列出所有歌单（含"我喜欢的"），可新建/改名/删除；进入歌单可听/唱/移除歌曲。
final class PlaylistViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let store = FavStore.shared

    override func viewDidLoad() {
        super.viewDidLoad()
        hidesBottomBarWhenPushed = true
        title = "我的歌单"
        view.backgroundColor = Theme2.bgDeep
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .add,
                                                            target: self, action: #selector(createNew))
        table.dataSource = self
        table.delegate = self
        table.backgroundColor = Theme2.bgDeep
        table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        table.contentInset.bottom = 24
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(reload),
                                               name: FavStore.changed, object: nil)
    }

    @objc private func reload() { table.reloadData() }
    deinit { NotificationCenter.default.removeObserver(self) }

    func numberOfSections(in tableView: UITableView) -> Int { 2 }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : store.playlists.count
    }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? nil : "我的歌单"
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.textProperties.color = Theme2.textPrimary
        content.secondaryTextProperties.color = Theme2.textSecondary
        cell.accessoryType = .disclosureIndicator
        if indexPath.section == 0 {
            content.image = UIImage(systemName: "heart.fill")
            content.imageProperties.tintColor = .systemRed
            content.text = "我喜欢的"
            content.secondaryText = "\(store.favs.count) 首"
        } else {
            let p = store.playlists[indexPath.row]
            content.image = UIImage(systemName: "music.note.list")
            content.imageProperties.tintColor = Theme2.violet
            content.text = p.name
            content.secondaryText = "\(p.songs.count) 首"
        }
        cell.contentConfiguration = content
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            let vc = PlaylistDetailViewController(title: "我喜欢的", songs: store.favs)
            navigationController?.pushViewController(vc, animated: true)
        } else {
            let p = store.playlists[indexPath.row]
            let vc = PlaylistDetailViewController(title: p.name, songs: p.songs, playlistID: p.id)
            navigationController?.pushViewController(vc, animated: true)
        }
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 1 else { return nil }
        let p = store.playlists[indexPath.row]
        let rename = UIContextualAction(style: .normal, title: "改名") { [weak self] _, _, done in
            self?.rename(p); done(true)
        }
        rename.backgroundColor = Theme2.violet
        let del = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            self?.store.deletePlaylist(id: p.id); done(true)
        }
        return UISwipeActionsConfiguration(actions: [del, rename])
    }

    @objc private func createNew() {
        let a = UIAlertController(title: "新建歌单", message: nil, preferredStyle: .alert)
        a.addTextField { $0.placeholder = "歌单名，如：开车必听" }
        a.addAction(UIAlertAction(title: "创建", style: .default) { [weak self] _ in
            guard let name = a.textFields?.first?.text, !name.isEmpty else { return }
            _ = self?.store.createPlaylist(named: name)
        })
        a.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(a, animated: true)
    }

    private func rename(_ p: Playlist) {
        let a = UIAlertController(title: "重命名歌单", message: nil, preferredStyle: .alert)
        a.addTextField { $0.text = p.name }
        a.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            guard let name = a.textFields?.first?.text, !name.isEmpty else { return }
            self?.store.renamePlaylist(id: p.id, to: name)
        })
        a.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(a, animated: true)
    }
}

/// 歌单详情：歌曲列表 + 播放模式（顺序/随机/循环），右滑移除（"我喜欢的"右滑=取消收藏）
final class PlaylistDetailViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let titleText: String
    private var songs: [Song]
    private let playlistID: String?
    private let table = UITableView(frame: .zero, style: .plain)
    private let modeControl = UISegmentedControl(items: ["顺序", "随机", "循环"])
    /// 播放模式：0=列表顺序 1=列表随机 2=列表循环
    private var playModeIndex: Int {
        get { UserDefaults.standard.integer(forKey: "melody.playlistMode") }
        set { UserDefaults.standard.set(newValue, forKey: "melody.playlistMode") }
    }

    init(title: String, songs: [Song], playlistID: String? = nil) {
        self.titleText = title
        self.songs = songs
        self.playlistID = playlistID
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        hidesBottomBarWhenPushed = true
        title = titleText
        view.backgroundColor = Theme2.bgDeep

        modeControl.selectedSegmentIndex = playModeIndex
        modeControl.selectedSegmentTintColor = Theme2.violet
        modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(modeControl)

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = Theme2.bgDeep
        table.rowHeight = 64
        table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        table.contentInset.bottom = 24
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            modeControl.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            modeControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            modeControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            table.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 8),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    @objc private func modeChanged() {
        playModeIndex = modeControl.selectedSegmentIndex
    }

    /// 按当前模式组织播放队列：随机模式打乱顺序；循环模式与顺序一致（听歌页播完自动回到开头）
    private func orderedQueue(from songs: [Song], startingAt start: Int) -> [Song] {
        switch modeControl.selectedSegmentIndex {
        case 1:  // 随机：打乱，但把当前点播的歌放到第一位
            var shuffled = songs.shuffled()
            if let i = shuffled.firstIndex(where: { $0.id == songs[start].id }) {
                shuffled.remove(at: i)
                shuffled.insert(songs[start], at: 0)
            }
            return shuffled
        default:  // 顺序 / 循环
            return songs
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { songs.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        let s = songs[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = s.title
        content.secondaryText = s.artist
        content.textProperties.color = Theme2.textPrimary
        content.secondaryTextProperties.color = Theme2.textSecondary
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < songs.count else { return }
        let s = songs[indexPath.row]
        // 同步播放模式给听歌页：随机=shuffle(2)，顺序/循环=sequence(0，播完回到开头即列表循环)
        let mode = modeControl.selectedSegmentIndex == 1 ? 2 : 0
        UserDefaults.standard.set(mode, forKey: "melody.playMode")
        let queue = orderedQueue(from: songs, startingAt: indexPath.row)
        // 点哪首就播哪首：关闭「服务端无资源自动跳下一首」，避免点第一首却播了别的歌
        navigationController?.pushViewController(
            ListeningViewController(song: s, queue: queue, autoSkipOnFailure: false), animated: true)
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let s = songs[indexPath.row]
        let remove = UIContextualAction(style: .destructive, title: playlistID == nil ? "取消收藏" : "移出") { [weak self] _, _, done in
            guard let self = self else { done(false); return }
            if let pid = self.playlistID {
                FavStore.shared.remove(songID: s.id, from: pid)
            } else {
                _ = FavStore.shared.toggleFav(s)
            }
            self.songs.remove(at: indexPath.row)
            tableView.deleteRows(at: [indexPath], with: .automatic)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }
}

/// 最近播放：按时间倒序列出最近开唱/听过的歌
final class RecentSongsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    var onPick: ((Song) -> Void)?
    private var songs: [Song] = []
    private let table = UITableView(frame: .zero, style: .plain)

    override func viewDidLoad() {
        super.viewDidLoad()
        hidesBottomBarWhenPushed = true
        title = "最近播放"
        view.backgroundColor = Theme2.bgDeep
        if let last = RecentStore.last { songs = [last] }
        table.dataSource = self
        table.delegate = self
        table.backgroundColor = Theme2.bgDeep
        table.rowHeight = 60
        table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { max(songs.count, 1) }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        if songs.isEmpty {
            var c = UIListContentConfiguration.valueCell()
            c.text = "还没有播放记录"
            c.textProperties.color = Theme2.textSecondary
            cell.contentConfiguration = c
        } else {
            let s = songs[indexPath.row]
            var c = UIListContentConfiguration.subtitleCell()
            c.text = s.title; c.secondaryText = s.artist
            c.textProperties.color = Theme2.textPrimary
            c.secondaryTextProperties.color = Theme2.textSecondary
            cell.contentConfiguration = c
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < songs.count else { return }
        if let onPick = onPick { onPick(songs[indexPath.row]); navigationController?.popViewController(animated: true) }
        else { navigationController?.pushViewController(ListeningViewController(song: songs[indexPath.row], queue: songs), animated: true) }
    }
}
