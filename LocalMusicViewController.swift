import UIKit

/// 本地音乐页（我的 → 本地音乐）：列出用户主动下载的歌曲（pinned，LRU 不淘汰）。
/// 顶部显示占用容量；每行 歌名+歌手 / 唱·听 / ···（只删本地文件，列表可重新下载）。
/// 飞行模式可听可唱。
final class LocalMusicViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let media = MediaStore.shared
    private var songs: [Song] = []

    private enum Section: Int { case summary, songs }

    override func viewDidLoad() {
        super.viewDidLoad()
        hidesBottomBarWhenPushed = true
        title = "本地音乐"
        view.backgroundColor = Theme2.bgDeep
        navigationItem.largeTitleDisplayMode = .never

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = Theme2.bgDeep
        table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        table.register(LocalSongCell.self, forCellReuseIdentifier: "localsong")
        table.rowHeight = 68
        table.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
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
                                               name: .mediaCacheChanged, object: nil)
        reload()
    }

    @objc private func reload() {
        songs = media.pinnedSongs()
        table.reloadData()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: - 表格

    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) ?? .songs {
        case .summary: return 1
        case .songs: return songs.isEmpty ? 1 : songs.count
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section) ?? .songs {
        case .summary:
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            let st = media.stats()
            var content = UIListContentConfiguration.subtitleCell()
            content.text = "共 \(songs.count) 首 · 已用 \(formattedBytes(st.bytes))"
            content.secondaryText = "离线可听可唱；这些歌不会被自动清理"
            content.textProperties.color = Theme2.textPrimary
            content.secondaryTextProperties.color = Theme2.textSecondary
            content.image = UIImage(systemName: "internaldrive")
            content.imageProperties.tintColor = Theme2.violet
            cell.contentConfiguration = content
            cell.selectionStyle = .none
            return cell

        case .songs:
            if songs.isEmpty {
                let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
                var content = UIListContentConfiguration.subtitleCell()
                content.text = "还没有下载的歌"
                content.secondaryText = "在听歌页点「下载」，歌曲会存到这里，飞行模式也能用"
                content.textProperties.color = Theme2.textSecondary
                cell.contentConfiguration = content
                cell.selectionStyle = .none
                return cell
            }
            let cell = tableView.dequeueReusableCell(withIdentifier: "localsong", for: indexPath) as! LocalSongCell
            let s = songs[indexPath.row]
            let hasAcc = media.localURL(song: s, kind: .acc) != nil
            cell.configure(title: s.title, artist: s.artist, hasAcc: hasAcc)
            cell.onSing = { [weak self] in
                guard let self = self else { return }
                self.navigationController?.pushViewController(PlayerViewController(song: s), animated: true)
            }
            cell.onListen = { [weak self] in
                guard let self = self else { return }
                self.navigationController?.pushViewController(
                    ListeningViewController(song: s, queue: self.songs), animated: true)
            }
            cell.onMore = { [weak self] in
                self?.showMore(s, at: indexPath)
            }
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .songs, indexPath.row < songs.count else { return }
        navigationController?.pushViewController(
            ListeningViewController(song: songs[indexPath.row], queue: songs), animated: true)
    }

    private func showMore(_ s: Song, at indexPath: IndexPath) {
        let sheet = UIAlertController(title: s.title, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "唱（伴奏 + 耳返）", style: .default) { [weak self] _ in
            self?.navigationController?.pushViewController(PlayerViewController(song: s), animated: true)
        })
        sheet.addAction(UIAlertAction(title: "听原唱", style: .default) { [weak self] _ in
            self?.navigationController?.pushViewController(
                ListeningViewController(song: s, queue: self?.songs ?? [s]), animated: true)
        })
        sheet.addAction(UIAlertAction(title: "删除本地文件（列表保留，可重新下载）", style: .destructive) { [weak self] _ in
            self?.media.removeLocal(song: s)
            self?.media.setPinned(song: s, false)
            self?.showShortToast("已删除本地文件")
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = table
        sheet.popoverPresentationController?.sourceRect = table.rectForRow(at: indexPath)
        present(sheet, animated: true)
    }

    private func formattedBytes(_ b: Int64) -> String {
        if b < 1024 * 1024 { return "\(b / 1024) KB" }
        if b < 1024 * 1024 * 1024 { return String(format: "%.0f MB", Double(b) / 1024 / 1024) }
        return String(format: "%.1f GB", Double(b) / 1024 / 1024 / 1024)
    }

    private func showShortToast(_ text: String) {
        let l = UILabel()
        l.text = text; l.textColor = .white
        l.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textAlignment = .center; l.layer.cornerRadius = 16; l.clipsToBounds = true
        l.frame = CGRect(x: 0, y: 0, width: 280, height: 40)
        l.center = CGPoint(x: view.center.x, y: view.bounds.height - 120)
        view.addSubview(l)
        UIView.animate(withDuration: 0.25) { l.alpha = 1 } completion: { _ in
            UIView.animate(withDuration: 0.4, delay: 1.4, options: .curveEaseOut) { l.alpha = 0 } completion: { _ in l.removeFromSuperview() }
        }
    }
}

// MARK: - 本地歌曲行
private final class LocalSongCell: UITableViewCell {
    var onSing: (() -> Void)?
    var onListen: (() -> Void)?
    var onMore: (() -> Void)?

    private let titleLabel = UILabel()
    private let subLabel = UILabel()
    private let singBtn = UIButton(type: .system)
    private let listenBtn = UIButton(type: .system)
    private let moreBtn = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = Theme2.textPrimary
        titleLabel.numberOfLines = 1
        subLabel.font = .systemFont(ofSize: 12)
        subLabel.textColor = Theme2.textSecondary
        subLabel.numberOfLines = 1
        singBtn.setTitle("唱", for: .normal)
        listenBtn.setTitle("听", for: .normal)
        moreBtn.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        for b in [singBtn, listenBtn, moreBtn] {
            var c = UIButton.Configuration.tinted()
            c.cornerStyle = .capsule
            c.baseForegroundColor = Theme2.violetLt
            c.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
            b.configuration = c
        }
        singBtn.addTarget(self, action: #selector(sing), for: .touchUpInside)
        listenBtn.addTarget(self, action: #selector(listen), for: .touchUpInside)
        moreBtn.addTarget(self, action: #selector(more), for: .touchUpInside)

        let text = UIStackView(arrangedSubviews: [titleLabel, subLabel])
        text.axis = .vertical; text.spacing = 3
        let btns = UIStackView(arrangedSubviews: [singBtn, listenBtn, moreBtn])
        btns.axis = .horizontal; btns.spacing = 6
        let root = UIStackView(arrangedSubviews: [text, btns])
        root.axis = .horizontal; root.alignment = .center; root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, artist: String, hasAcc: Bool) {
        titleLabel.text = title
        subLabel.text = (hasAcc ? "有伴奏 · " : "仅原唱 · ") + artist
    }
    @objc private func sing() { onSing?() }
    @objc private func listen() { onListen?() }
    @objc private func more() { onMore?() }
}
