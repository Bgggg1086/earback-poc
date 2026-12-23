import UIKit

/// 发现页（Melody · 参考网易云）：顶部分类 Tab + 三张推荐卡 + 歌单横滑 + 最近热播 + 迷你播放条
/// 听歌为主：点歌/歌单进听歌页（内有麦克风一键进唱）
final class HomeViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    /// 点「快速 K 歌」时通知 Tab 容器切到点歌页
    var onQuickStart: (() -> Void)?

    private let api = MusicAPI()
    private let table = UITableView(frame: .zero, style: .plain)

    fileprivate struct Playlist {
        let title: String
        let subtitle: String
        let kind: MusicAPI.PlaylistKind
        let theme: Int
        var songs: [Song] = []
    }
    fileprivate var playlists: [Playlist] = [
        Playlist(title: "每日推荐", subtitle: "今日限定好歌", kind: .hot, theme: 0),
        Playlist(title: "热歌榜", subtitle: "云音乐官方榜", kind: .hot, theme: 1),
        Playlist(title: "心动模式", subtitle: "红心歌曲随机", kind: .mine, theme: 2),
        Playlist(title: "周杰伦 · 全量", subtitle: "经典必听", kind: .hot, theme: 3),
        Playlist(title: "李志 · 304", subtitle: "独立民谣", kind: .lizhi, theme: 4),
        Playlist(title: "ccpiggycc 喜欢的", subtitle: "网易云精选", kind: .netease, theme: 5),
        Playlist(title: "音综现场", subtitle: "Live 现场", kind: .variety, theme: 6),
        Playlist(title: "新增补入", subtitle: "最近上架", kind: .extra, theme: 7)
    ]
    private var hotSongs: [Song] = []
    private var lastSong: Song?

    private enum Row { case banner, playlists, hotHeader, hot(Int), hotEmpty }
    private var rows: [Row] {
        var r: [Row] = [.banner, .playlists, .hotHeader]
        if hotSongs.isEmpty { r.append(.hotEmpty) }
        else { r.append(contentsOf: (0..<hotSongs.count).map { Row.hot($0) }) }
        return r
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "发现"
        view.backgroundColor = Theme2.bgDeep
        navigationController?.navigationBar.prefersLargeTitles = false

        table.dataSource = self
        table.delegate = self
        table.register(BannerCell.self, forCellReuseIdentifier: "banner")
        table.register(PlaylistStripCell.self, forCellReuseIdentifier: "strip")
        table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        table.backgroundColor = Theme2.bgDeep
        table.separatorStyle = .none
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 72
        table.contentInset = UIEdgeInsets(top: 8, left: 0, bottom: 100, right: 0)
        table.showsVerticalScrollIndicator = false
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        loadData()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        lastSong = RecentStore.last
        table.reloadData()
    }

    // MARK: - 数据
    /// 发现页数据：热播不再直接取 /api/hot（线上该榜前 30 首全是周杰伦），
    /// 改为多来源聚合 + 按歌手轮转限流，保证"最近热播"里各歌手均衡出现。
    private func loadData() {
        let sources: [MusicAPI.PlaylistKind] = [.hot, .extra, .variety, .netease, .lizhi, .mine]
        let lock = NSLock()
        var collected: [MusicAPI.PlaylistKind: [Song]] = [:]

        // 谁先回来就立即刷新，任何一个来源失败/超时都不拖累其他来源
        let refresh: () -> Void = { [weak self] in
            var snapshot: [MusicAPI.PlaylistKind: [Song]] = [:]
            lock.lock(); snapshot = collected; lock.unlock()
            DispatchQueue.main.async {
                guard let self = self else { return }
                let mixed = Self.mixedHot(from: snapshot)
                // 优先用多来源混排；若尚未混出结果，先用 /api/hot 兜底保证首页绝不空
                let fallback = (snapshot[.hot] ?? []).filter { !$0.isAccompaniment }
                let display = mixed.isEmpty ? Array(fallback.prefix(30)) : mixed
                if !display.isEmpty { self.hotSongs = display }
                // 每日推荐(0) = 多来源混排；热歌榜(1) = /api/hot 前 30 首，两者各自独立有内容
                if self.playlists.indices.contains(0) {
                    self.playlists[0].songs = mixed.isEmpty ? Array(fallback.prefix(30)) : mixed
                }
                if self.playlists.indices.contains(1) {
                    self.playlists[1].songs = Array(fallback.prefix(30))
                }
                self.table.reloadData()
            }
        }
        for kind in sources {
            api.playlist(kind) { result in
                if case .success(let list) = result, !list.isEmpty {
                    lock.lock(); collected[kind] = list; lock.unlock()
                    refresh()
                }
            }
        }
        // 其余歌单横滑卡片（心动模式 / 周杰伦专题 / 李志 / 网易云精选等）独立拉
        for i in playlists.indices {
            let kind = playlists[i].kind
            if i == 0 || i == 1 { continue }
            api.playlist(kind) { [weak self] result in
                if case .success(let list) = result {
                    let top = Array(list.prefix(60))
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        if i < self.playlists.count { self.playlists[i].songs = top }
                    }
                }
            }
        }
    }

    /// 多来源按歌手轮转混排：先把每首歌按歌手归类，再轮流从各歌手取一首，
    /// 单个歌手最多 2 首，直到凑够 30 首。这样周杰伦只占 2 首，其余来自不同歌手。
    private static func mixedHot(from collected: [MusicAPI.PlaylistKind: [Song]]) -> [Song] {
        let order: [MusicAPI.PlaylistKind] = [.hot, .variety, .extra, .netease, .lizhi, .mine]
        var byArtist: [String: [Song]] = [:]
        var artistOrder: [String] = []
        var seen = Set<String>()
        for kind in order {
            for s in collected[kind] ?? [] {
                guard !seen.contains(s.id), !s.isAccompaniment else { continue }
                seen.insert(s.id)
                let artist = s.artist.isEmpty ? "未知" : s.artist
                if byArtist[artist] == nil { artistOrder.append(artist) }
                byArtist[artist]?.append(s)
            }
        }
        var result: [Song] = []
        var used: [String: Int] = [:]
        var round = 0
        let maxPerArtist = 2
        while result.count < 30 {
            var addedThisRound = false
            for artist in artistOrder {
                guard result.count < 30, let songs = byArtist[artist], round < songs.count else { continue }
                if (used[artist] ?? 0) >= maxPerArtist { continue }
                result.append(songs[round])
                used[artist] = (used[artist] ?? 0) + 1
                addedThisRound = true
            }
            if !addedThisRound { break }
            round += 1
        }
        return result
    }

    private var allSongs: [Song] {
        var seen = Set<String>(); var out: [Song] = []
        for s in hotSongs where !seen.contains(s.id) { seen.insert(s.id); out.append(s) }
        for p in playlists {
            for s in p.songs where !seen.contains(s.id) { seen.insert(s.id); out.append(s) }
        }
        return out
    }

    private func openSong(_ song: Song, queue: [Song]? = nil) {
        let q = queue ?? allSongs
        navigationController?.pushViewController(ListeningViewController(song: song, queue: q.isEmpty ? [song] : q), animated: true)
    }

    private func openPlaylist(_ p: Playlist) {
        let vc = PlaylistDetailViewController(title: p.title, songs: p.songs)
        navigationController?.pushViewController(vc, animated: true)
    }

    // MARK: - 表格
    func numberOfSections(in tableView: UITableView) -> Int { 1 }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch rows[indexPath.row] {
        case .banner:
            let c = tableView.dequeueReusableCell(withIdentifier: "banner", for: indexPath) as! BannerCell
            c.onQuickStart = { [weak self] in self?.onQuickStart?() }
            return c
        case .playlists:
            let c = tableView.dequeueReusableCell(withIdentifier: "strip", for: indexPath) as! PlaylistStripCell
            c.configure(playlists)
            c.onTap = { [weak self] idx in
                guard let self = self, idx < self.playlists.count else { return }
                self.openPlaylist(self.playlists[idx])
            }
            // 卡片右下角播放圆钮：直接播放该歌单第一首（此前未绑定事件，点了没反应）
            c.onPlayAll = { [weak self] idx in
                guard let self = self, idx < self.playlists.count else { return }
                let p = self.playlists[idx]
                guard let first = p.songs.first else {
                    self.openPlaylist(p)
                    return
                }
                self.openSong(first, queue: p.songs)
            }
            return c
        case .hotHeader:
            let c = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
            var cfg = UIListContentConfiguration.cell()
            cfg.text = "推荐歌曲"
            cfg.textProperties.color = Theme2.textPrimary
            cfg.textProperties.font = UIFont.systemFont(ofSize: 18, weight: .semibold)
            c.contentConfiguration = cfg
            c.selectionStyle = .none
            c.backgroundColor = .clear
            return c
        case .hotEmpty:
            let c = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
            var cfg = UIListContentConfiguration.subtitleCell()
            cfg.text = "正在加载推荐歌曲…"
            cfg.textProperties.color = Theme2.textSecondary
            cfg.secondaryText = nil
            c.contentConfiguration = cfg
            c.selectionStyle = .none
            c.backgroundColor = .clear
            return c
        case .hot(let i):
            let c = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
            let s = hotSongs[i]
            c.backgroundColor = .clear
            c.selectionStyle = .none
            let row = SongRowView()
            row.configure(title: s.title, artist: s.artist, index: i, accent: i == 0)
            row.onPlay = { [weak self] in self?.openSong(s, queue: self?.hotSongs ?? []) }
            row.onSing = { [weak self] in
                self?.navigationController?.pushViewController(PlayerViewController(song: s), animated: true)
            }
            c.contentView.subviews.forEach { $0.removeFromSuperview() }
            row.translatesAutoresizingMaskIntoConstraints = false
            c.contentView.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: c.contentView.topAnchor, constant: 4),
                row.leadingAnchor.constraint(equalTo: c.contentView.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: c.contentView.trailingAnchor, constant: -16),
                row.bottomAnchor.constraint(equalTo: c.contentView.bottomAnchor, constant: -4)
            ])
            return c
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if case .hot(let i) = rows[indexPath.row], i < hotSongs.count {
            openSong(hotSongs[i], queue: hotSongs)
        }
    }
}

// MARK: - 顶部横幅（品牌 + 快速 K 歌）
private final class BannerCell: UITableViewCell {
    var onQuickStart: (() -> Void)?
    private let title = UILabel()
    private let sub = UILabel()
    private let btn = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = Theme2.bgElev
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        contentView.addSubview(card)

        title.text = "Melody"
        title.font = .systemFont(ofSize: 28, weight: .bold)
        title.textColor = Theme2.textPrimary
        sub.text = "听歌为主 · 想唱点麦克风"
        sub.font = .systemFont(ofSize: 13, weight: .regular)
        sub.textColor = Theme2.textSecondary

        var cfg = UIButton.Configuration.filled()
        cfg.title = "快速 K 歌"
        cfg.image = UIImage(systemName: "mic.fill")
        cfg.imagePadding = 6
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = Theme2.violet
        cfg.baseForegroundColor = .white
        btn.configuration = cfg
        btn.addTarget(self, action: #selector(tap), for: .touchUpInside)

        for v in [title, sub, btn] { v.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(v) }
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            title.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            title.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            sub.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            sub.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            btn.topAnchor.constraint(equalTo: sub.bottomAnchor, constant: 14),
            btn.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            btn.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func tap() { onQuickStart?() }
}

// MARK: - 歌单横滑
private final class PlaylistStripCell: UITableViewCell, UICollectionViewDataSource, UICollectionViewDelegate {
    var onTap: ((Int) -> Void)?
    var onPlayAll: ((Int) -> Void)?
    private var items: [HomeViewController.Playlist] = []
    private let cv: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.scrollDirection = .horizontal
        l.itemSize = CGSize(width: 130, height: 176)
        l.minimumLineSpacing = 12
        l.sectionInset = UIEdgeInsets(top: 4, left: 16, bottom: 4, right: 16)
        return UICollectionView(frame: .zero, collectionViewLayout: l)
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        cv.dataSource = self; cv.delegate = self
        cv.backgroundColor = .clear
        cv.showsHorizontalScrollIndicator = false
        cv.register(PLCells.self, forCellWithReuseIdentifier: "pl")
        cv.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cv)
        NSLayoutConstraint.activate([
            cv.topAnchor.constraint(equalTo: contentView.topAnchor),
            cv.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cv.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cv.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            cv.heightAnchor.constraint(equalToConstant: 190)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ items: [HomeViewController.Playlist]) { self.items = items; cv.reloadData() }

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
    func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        let c = cv.dequeueReusableCell(withReuseIdentifier: "pl", for: ip) as! PLCells
        let p = items[ip.item]
        c.configure(title: p.title, sub: p.subtitle, theme: p.theme, count: p.songs.count,
                    coverSong: p.songs.first)
        c.onPlay = { [weak self] in self?.onPlayAll?(ip.item) }
        return c
    }
    func collectionView(_ cv: UICollectionView, didSelectItemAt ip: IndexPath) { onTap?(ip.item) }
}

private final class PLCells: UICollectionViewCell {
    var onPlay: (() -> Void)?
    private let art = UIView()
    private let cover = UIImageView()
    private let name = UILabel()
    private let sub = UILabel()
    private let play = UIButton(type: .system)
    private var loadToken = 0
    private static var coverCache: [String: UIImage] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(art)
        art.translatesAutoresizingMaskIntoConstraints = false
        art.layer.cornerRadius = 12
        art.layer.cornerCurve = .continuous
        art.clipsToBounds = true
        let grad = CAGradientLayer()
        grad.frame = CGRect(x: 0, y: 0, width: 130, height: 130)
        grad.colors = [Theme2.violet.cgColor, Theme2.violetLt.cgColor]
        grad.startPoint = CGPoint(x: 0, y: 0); grad.endPoint = CGPoint(x: 1, y: 1)
        art.layer.insertSublayer(grad, at: 0)

        // 真实封面（异步加载，失败则露出渐变+音符兜底）
        cover.contentMode = .scaleAspectFill
        cover.clipsToBounds = true
        cover.alpha = 0
        cover.translatesAutoresizingMaskIntoConstraints = false
        art.addSubview(cover)

        let music = UIImageView(image: UIImage(systemName: "music.note"))
        music.tintColor = .white.withAlphaComponent(0.9)
        music.contentMode = .scaleAspectFit
        music.translatesAutoresizingMaskIntoConstraints = false
        art.addSubview(music)

        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.textColor = Theme2.textPrimary
        name.numberOfLines = 1
        sub.font = .systemFont(ofSize: 11, weight: .regular)
        sub.textColor = Theme2.textTertiary
        sub.numberOfLines = 1
        for v in [name, sub] { v.translatesAutoresizingMaskIntoConstraints = false; contentView.addSubview(v) }

        var cfg = UIButton.Configuration.filled()
        cfg.image = UIImage(systemName: "play.fill")
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = .white.withAlphaComponent(0.92)
        cfg.baseForegroundColor = .black
        play.configuration = cfg
        play.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        play.translatesAutoresizingMaskIntoConstraints = false
        art.addSubview(play)

        NSLayoutConstraint.activate([
            art.topAnchor.constraint(equalTo: contentView.topAnchor),
            art.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            art.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            art.heightAnchor.constraint(equalToConstant: 130),
            cover.topAnchor.constraint(equalTo: art.topAnchor),
            cover.leadingAnchor.constraint(equalTo: art.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: art.trailingAnchor),
            cover.bottomAnchor.constraint(equalTo: art.bottomAnchor),
            music.centerXAnchor.constraint(equalTo: art.centerXAnchor),
            music.centerYAnchor.constraint(equalTo: art.centerYAnchor),
            music.widthAnchor.constraint(equalToConstant: 44), music.heightAnchor.constraint(equalToConstant: 44),
            play.trailingAnchor.constraint(equalTo: art.trailingAnchor, constant: -8),
            play.bottomAnchor.constraint(equalTo: art.bottomAnchor, constant: -8),
            play.widthAnchor.constraint(equalToConstant: 30), play.heightAnchor.constraint(equalToConstant: 30),
            name.topAnchor.constraint(equalTo: art.bottomAnchor, constant: 8),
            name.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            name.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            sub.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2),
            sub.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            sub.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func playTapped() { onPlay?() }
    func configure(title: String, sub s: String, theme: Int, count: Int, coverSong: Song? = nil) {
        name.text = title
        sub.text = count > 0 ? "\(s) · \(count) 首" : s
        // 卡片渐变跟随当前皮肤：暖黄红 / 曜夜金 / 云村蓝，避免固定蓝橙紫与其他页割裂
        let a = SkinManager.palette.accent
        let b = SkinManager.palette.accentLt
        let deep = SkinManager.palette.playerTop
        let palettes: [(UIColor, UIColor)] = [
            (a, b), (b, a), (deep, a),
            (a, deep), (b, deep), (deep, b),
            (a, b), (deep, a)
        ]
        let pair = palettes[theme % palettes.count]
        if let grad = art.layer.sublayers?.first(where: { $0 is CAGradientLayer }) as? CAGradientLayer {
            grad.colors = [pair.0.cgColor, pair.1.cgColor]
        }
        play.layer.borderWidth = 1
        play.layer.borderColor = UIColor.white.withAlphaComponent(0.7).cgColor

        // 异步加载封面，失败保留渐变+音符兜底（卡片不再是空的）
        loadToken += 1
        let token = loadToken
        cover.alpha = 0
        guard let song = coverSong else { return }
        let ck = "\(song.id)|\(song.title)|\(song.artist)"
        if let cached = Self.coverCache[ck] {
            cover.image = cached; cover.alpha = 1; return
        }
        MusicAPI.shared.coverURL(title: song.title, artist: song.artist, songId: song.id) { [weak self] urlStr in
            guard let self = self, token == self.loadToken, let raw = urlStr,
                  let url = URL(string: raw.hasPrefix("http") ? raw : ServerConfig.base + raw) else { return }
            URLSession.shared.dataTask(with: url) { data, _, _ in
                guard let d = data, let img = UIImage(data: d) else { return }
                DispatchQueue.main.async {
                    guard token == self.loadToken else { return }
                    Self.coverCache[ck] = img
                    self.cover.image = img
                    UIView.animate(withDuration: 0.25) { self.cover.alpha = 1 }
                }
            }.resume()
        }
    }
}

// MARK: - 热播行
private final class SongRowView: UIView {
    var onPlay: (() -> Void)?
    var onSing: (() -> Void)?
    private let idx = UILabel()
    private let title = UILabel()
    private let artist = UILabel()
    private let playBtn = UIButton(type: .system)
    private let singBtn = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        idx.font = .systemFont(ofSize: 15, weight: .medium)
        idx.textColor = Theme2.textTertiary
        idx.textAlignment = .center
        idx.widthAnchor.constraint(equalToConstant: 24).isActive = true

        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = Theme2.textPrimary
        artist.font = .systemFont(ofSize: 12, weight: .regular)
        artist.textColor = Theme2.textTertiary

        let stack = UIStackView(arrangedSubviews: [title, artist])
        stack.axis = .vertical; stack.spacing = 3

        var pc = UIButton.Configuration.plain()
        pc.image = UIImage(systemName: "play.circle")
        pc.baseForegroundColor = Theme2.textSecondary
        playBtn.configuration = pc
        playBtn.addTarget(self, action: #selector(playT), for: .touchUpInside)

        var sc = UIButton.Configuration.filled()
        sc.title = "唱"
        sc.cornerStyle = .capsule
        sc.baseBackgroundColor = Theme2.violet
        sc.baseForegroundColor = .white
        sc.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
        singBtn.configuration = sc
        singBtn.addTarget(self, action: #selector(singT), for: .touchUpInside)

        let h = UIStackView(arrangedSubviews: [idx, stack, playBtn, singBtn])
        h.axis = .horizontal; h.alignment = .center; h.spacing = 10
        h.translatesAutoresizingMaskIntoConstraints = false
        addSubview(h)
        NSLayoutConstraint.activate([
            h.topAnchor.constraint(equalTo: topAnchor), h.leadingAnchor.constraint(equalTo: leadingAnchor),
            h.trailingAnchor.constraint(equalTo: trailingAnchor), h.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(title t: String, artist a: String, index i: Int, accent: Bool) {
        idx.text = "\(i + 1)"
        idx.textColor = accent ? Theme2.violet : Theme2.textTertiary
        title.text = t
        artist.text = a
    }
    @objc private func playT() { onPlay?() }
    @objc private func singT() { onSing?() }
}

// 注：PlaylistDetailViewController 统一定义在 PlaylistViewController.swift（支持 playlistID / 右滑移除），
// 这里原先的旧副本已删除，避免 invalid redeclaration（Xcode 27 编译错误）。
