import UIKit

/// 发现页：品牌主卡（开始唱歌）+ 继续开唱 + 四位歌手各 10 首热门点唱
final class HomeViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    /// 点「快速 K 歌」时通知 Tab 容器切到点歌页
    var onQuickStart: (() -> Void)?

    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let api = MusicAPI()

    /// 热门点唱：四位歌手 × 每人 10 首（顺序即展示顺序）
    private static let hotArtists = ["周杰伦", "王力宏", "陈奕迅", "林俊杰"]
    private static let perArtist = 10

    private struct HotGroup {
        let artist: String
        let songs: [Song]
    }

    private var hotGroups: [HotGroup] = []
    private var hotState: HotState = .loading
    private var lastSong: Song?

    private enum HotState { case loading, loaded, failed }

    private enum Section {
        case hero
        case recent
        case hot(HotGroup)
        case hotPlaceholder
    }

    private var hasRecent: Bool { lastSong != nil }

    private var sections: [Section] {
        var out: [Section] = [.hero]
        if hasRecent { out.append(.recent) }
        switch hotState {
        case .loading, .failed:
            out.append(.hotPlaceholder)
        case .loaded:
            out.append(contentsOf: hotGroups.map { Section.hot($0) })
        }
        return out
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "发现"
        view.backgroundColor = .systemGroupedBackground

        table.dataSource = self
        table.delegate = self
        table.register(HeroCell.self, forCellReuseIdentifier: "hero")
        table.register(UITableViewCell.self, forCellReuseIdentifier: "song")
        table.backgroundColor = .systemGroupedBackground
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 64
        table.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        // #12 底部留白，避免最后一行被 TabBar 遮挡
        table.contentInset.bottom = 24

        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(pullToRefresh), for: .valueChanged)
        table.refreshControl = refresh

        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        loadHot()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        lastSong = RecentStore.last
        table.reloadData()
    }

    // MARK: - 数据

    private func loadHot() {
        if hotGroups.isEmpty { hotState = .loading }
        table.reloadData()
        fetchHot(artistIndex: 0, collected: [])
    }

    /// 依次请求四位歌手的热门歌单，各取前 10 首
    private func fetchHot(artistIndex: Int, collected: [HotGroup]) {
        guard artistIndex < Self.hotArtists.count else {
            DispatchQueue.main.async {
                self.hotGroups = collected
                self.hotState = collected.isEmpty ? .failed : .loaded
                self.table.reloadData()
                self.table.refreshControl?.endRefreshing()
            }
            return
        }
        let artist = Self.hotArtists[artistIndex]
        api.hot(artist: artist) { [weak self] result in
            var next = collected
            if case .success(let list) = result, !list.isEmpty {
                next.append(HotGroup(artist: artist, songs: Array(list.prefix(Self.perArtist))))
            }
            DispatchQueue.main.async {
                self?.fetchHot(artistIndex: artistIndex + 1, collected: next)
            }
        }
    }

    @objc private func pullToRefresh() {
        loadHot()
    }

    /// 以听为主：点歌进听歌页（内有麦克风一键进唱）
    private func open(_ song: Song) {
        let hotSongs = hotGroups.flatMap { $0.songs }
        let q = hotSongs.isEmpty ? [song] : hotSongs
        navigationController?.pushViewController(ListeningViewController(song: song, queue: q), animated: true)
    }

    /// 继续开唱：直接进演唱页
    private func openSing(_ song: Song) {
        navigationController?.pushViewController(PlayerViewController(song: song), animated: true)
    }

    // MARK: - 表格

    func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .hero, .recent, .hotPlaceholder: return 1
        case .hot(let g): return g.songs.count
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .hero: return nil
        case .recent: return "继续开唱"
        case .hot(let g): return "\(g.artist) · 热门十首"
        case .hotPlaceholder: return "热门点唱"
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let sec = sections[indexPath.section]

        if case .hero = sec {
            let cell = tableView.dequeueReusableCell(withIdentifier: "hero", for: indexPath) as! HeroCell
            cell.onQuickStart = { [weak self] in self?.onQuickStart?() }
            return cell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: "song", for: indexPath)
        cell.accessoryView = nil
        cell.accessoryType = .disclosureIndicator
        cell.selectionStyle = .default

        var content = UIListContentConfiguration.subtitleCell()
        content.imageProperties.tintColor = Theme.accent
        content.textProperties.numberOfLines = 2
        content.secondaryTextProperties.numberOfLines = 2
        content.secondaryTextProperties.color = .secondaryLabel

        switch sec {
        case .recent:
            let s = lastSong
            content.image = UIImage(systemName: "clock.arrow.circlepath")
            content.text = s?.title ?? ""
            let artist = s?.artist ?? ""
            content.secondaryText = artist.isEmpty ? "点一下回到上次那首歌" : artist + " · 点一下回到上次那首歌"

        case .hot(let g):
            let s = g.songs[indexPath.row]
            content.image = UIImage(systemName: "music.note")
            content.text = s.title
            content.secondaryText = s.artist

        case .hotPlaceholder:
            if hotState == .loading {
                content.image = nil
                content.text = "正在加载热门点唱…"
                content.secondaryText = nil
                cell.accessoryType = .none
                cell.selectionStyle = .none
            } else {
                content.image = UIImage(systemName: "arrow.clockwise")
                content.text = "加载失败，点这里重试"
                content.secondaryText = "请检查网络，或到“我的”里看看服务器配置"
                cell.accessoryType = .none
            }

        default:
            break
        }

        cell.contentConfiguration = content
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section] {
        case .recent:
            if let s = lastSong { openSing(s) }
        case .hot(let g):
            if indexPath.row < g.songs.count { open(g.songs[indexPath.row]) }
        case .hotPlaceholder:
            if hotState == .failed { loadHot() }
        default:
            break
        }
    }
}

// MARK: - 首页主卡片（开始唱歌）

private final class HeroCell: UITableViewCell {

    var onQuickStart: (() -> Void)?

    private let card = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let waveIcon = UIImageView()
    private let startButton = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        backgroundView = UIView()
        backgroundView?.backgroundColor = .clear
        selectedBackgroundView = UIView()
        selectedBackgroundView?.backgroundColor = .clear
        selectionStyle = .none
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func build() {
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 24
        card.layer.cornerCurve = .continuous
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.08
        card.layer.shadowRadius = 14
        card.layer.shadowOffset = CGSize(width: 0, height: 6)

        titleLabel.text = "开始唱歌"
        titleLabel.font = .systemFont(ofSize: 26, weight: .bold)
        titleLabel.textColor = .label

        subtitleLabel.text = "伴奏 · 实时耳返 · 逐句歌词 · 句末评分"
        subtitleLabel.font = .systemFont(ofSize: 14, weight: .regular)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.numberOfLines = 0

        waveIcon.image = UIImage(systemName: "waveform",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 46, weight: .regular))
        waveIcon.tintColor = Theme.accent.withAlphaComponent(0.8)
        waveIcon.contentMode = .scaleAspectFit

        var cfg = UIButton.Configuration.filled()
        cfg.title = "快速 K 歌"
        cfg.image = UIImage(systemName: "mic.fill",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        cfg.imagePadding = 6
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = Theme.accent
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 22)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
            return out
        }
        startButton.configuration = cfg
        startButton.addTarget(self, action: #selector(startTapped), for: .touchUpInside)

        contentView.addSubview(card)
        for v in [titleLabel, subtitleLabel, waveIcon, startButton] {
            card.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        card.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),

            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -22),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -136),

            waveIcon.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            waveIcon.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            waveIcon.widthAnchor.constraint(equalToConstant: 80),
            waveIcon.heightAnchor.constraint(equalToConstant: 56),

            startButton.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 12),
            startButton.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            startButton.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -22),
            startButton.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20)
        ])
    }

    @objc private func startTapped() {
        onQuickStart?()
    }
}
