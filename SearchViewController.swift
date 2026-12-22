import UIKit

/// 点歌页：独立搜索输入框 + 热门歌手 + 全部/伴奏/原唱筛选 + 结果列表（点行进听歌，行内 +选）
/// 彻底移除 UISearchController：iOS 26 下与 TabBar 切换、LargeTitle、键盘第一响应同时发生时
/// 会触发系统级崩溃（点「点歌」/「快速K歌」秒退）。改用普通 UITextField，零系统搜索控制器依赖。
final class SearchViewController: UIViewController, UITextFieldDelegate, UITableViewDataSource, UITableViewDelegate {

    private let api = MusicAPI()
    private let searchField = UITextField()
    private let segmented = UISegmentedControl(items: ["全部", "伴奏", "原唱"])
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let artistBar = UIScrollView()
    private let artistStack = UIStackView()
    private let hotArtists = ["周杰伦", "林俊杰", "陈奕迅", "王力宏", "薛之谦",
                              "毛不易", "刘德华", "张学友", "邓紫棋", "五月天"]

    private var allSongs: [Song] = []
    private var songs: [Song] = []

    private var pending: DispatchWorkItem?
    private var requestToken = 0
    private var lastQuery = ""
    private var didSearch = false
    private var searchError: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "点歌"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = Theme2.bgDeep

        // 独立搜索框（不挂 navigationItem.searchController，避免系统搜索控制器崩溃）
        searchField.placeholder = "搜索歌曲、歌手"
        searchField.font = .systemFont(ofSize: 15)
        searchField.textColor = Theme2.textPrimary
        searchField.backgroundColor = Theme2.bgCard
        searchField.layer.cornerRadius = 12
        searchField.layer.borderWidth = 1
        searchField.layer.borderColor = Theme2.glassBorder.cgColor
        searchField.clipsToBounds = true
        searchField.autocapitalizationType = .none
        searchField.autocorrectionType = .no
        searchField.returnKeyType = .search
        searchField.clearButtonMode = .whileEditing
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(searchTextChanged), for: .editingChanged)
        let icon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
        icon.tintColor = Theme2.textSecondary
        icon.contentMode = .center
        icon.frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        searchField.leftView = icon
        searchField.leftViewMode = .always
        searchField.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(searchField)

        segmented.selectedSegmentIndex = 0
        segmented.selectedSegmentTintColor = Theme2.violet
        segmented.addTarget(self, action: #selector(scopeChanged), for: .valueChanged)
        segmented.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(segmented)

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.rowHeight = 68
        table.keyboardDismissMode = .onDrag
        table.separatorColor = Theme2.glassBorder
        table.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        table.register(SongRowCell.self, forCellReuseIdentifier: "song")
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)

        // 热门歌手横向条
        buildArtistBar()

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            searchField.heightAnchor.constraint(equalToConstant: 40),

            segmented.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            segmented.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            segmented.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            artistBar.topAnchor.constraint(equalTo: segmented.bottomAnchor, constant: 10),
            artistBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            artistBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            artistBar.heightAnchor.constraint(equalToConstant: 40),

            table.topAnchor.constraint(equalTo: artistBar.bottomAnchor, constant: 6),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        // #12 底部留白，避免最后一行被 TabBar 遮挡
        table.contentInset.bottom = 24
        refreshEmptyHint()

        // 伴奏索引：进点歌页时拉一次（有落盘缓存则秒开）
        MusicAPI.shared.loadAccIndex()
    }

    // MARK: - 热门歌手
    private func buildArtistBar() {
        artistBar.showsHorizontalScrollIndicator = false
        artistBar.translatesAutoresizingMaskIntoConstraints = false
        artistStack.axis = .horizontal
        artistStack.spacing = 8
        artistStack.alignment = .center
        artistStack.translatesAutoresizingMaskIntoConstraints = false
        artistBar.addSubview(artistStack)

        let tip = UILabel()
        tip.text = "热门歌手"
        tip.font = .systemFont(ofSize: 12, weight: .semibold)
        tip.textColor = Theme2.textSecondary
        artistStack.addArrangedSubview(tip)

        for name in hotArtists {
            let b = UIButton(type: .system)
            var c = UIButton.Configuration.tinted()
            c.title = name
            c.cornerStyle = .capsule
            c.baseForegroundColor = Theme2.violet
            c.background = UIBackgroundConfiguration.clear()
            c.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
            b.configuration = c
            b.layer.cornerRadius = 15
            b.layer.borderWidth = 1
            b.layer.borderColor = Theme2.violet.withAlphaComponent(0.35).cgColor
            b.clipsToBounds = true
            b.tag = hotArtists.firstIndex(of: name) ?? 0
            b.addTarget(self, action: #selector(artistTapped(_:)), for: .touchUpInside)
            artistStack.addArrangedSubview(b)
        }

        NSLayoutConstraint.activate([
            artistStack.topAnchor.constraint(equalTo: artistBar.topAnchor),
            artistStack.bottomAnchor.constraint(equalTo: artistBar.bottomAnchor),
            artistStack.leadingAnchor.constraint(equalTo: artistBar.leadingAnchor, constant: 20),
            artistStack.trailingAnchor.constraint(equalTo: artistBar.trailingAnchor, constant: -20),
            artistStack.heightAnchor.constraint(equalTo: artistBar.heightAnchor)
        ])
    }

    @objc private func artistTapped(_ b: UIButton) {
        guard b.tag < hotArtists.count else { return }
        let name = hotArtists[b.tag]
        searchField.text = name
        pending?.cancel()
        runSearch(name)
        searchField.resignFirstResponder()
    }

    /// 「快速 K 歌」入口：只让普通输入框成为第一响应者，不做任何搜索控制器激活
    func activateSearch() {
        loadViewIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.searchField.becomeFirstResponder()
        }
    }

    // MARK: - 搜索

    @objc private func searchTextChanged() {
        let q = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        pending?.cancel()

        guard !q.isEmpty else {
            requestToken += 1
            allSongs = []; songs = []; lastQuery = ""
            didSearch = false; searchError = nil
            table.reloadData(); refreshEmptyHint()
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.runSearch(q) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        let q = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        pending?.cancel()
        runSearch(q)
        return true
    }

    private func runSearch(_ q: String) {
        requestToken += 1
        let token = requestToken
        lastQuery = q
        api.search(q) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, token == self.requestToken else { return }
                self.didSearch = true
                switch result {
                case .failure(let err):
                    self.searchError = "搜索失败：\(err.localizedDescription)"
                    self.allSongs = []
                case .success(let list):
                    self.searchError = nil
                    self.allSongs = list
                }
                self.applyFilter()
            }
        }
    }

    @objc private func scopeChanged() { applyFilter() }

    private func applyFilter() {
        switch segmented.selectedSegmentIndex {
        case 1:
            // 伴奏：只收「伴奏库真实存在」的；标题带「KTV版伴奏」的咪咕条目实测是原唱文件（假伴奏），一律排除
            songs = allSongs.filter { !$0.isAccompaniment && AccIndex.url(for: $0.title) != nil }
        case 2:  // 原唱：不带伴奏关键词
            songs = allSongs.filter { !$0.isAccompaniment }
        default:
            songs = allSongs
        }
        table.reloadData()
        refreshEmptyHint()
    }

    // MARK: - 空状态

    private func refreshEmptyHint() {
        if songs.isEmpty {
            let hint = UILabel()
            hint.numberOfLines = 0
            hint.textAlignment = .center
            hint.font = .systemFont(ofSize: 15)
            hint.textColor = .secondaryLabel
            hint.text = emptyText()
            table.backgroundView = hint
            table.backgroundView?.isHidden = false
        } else {
            table.backgroundView?.isHidden = true
        }
    }

    private func emptyText() -> String {
        if let err = searchError { return err }
        if didSearch && !lastQuery.isEmpty {
            if allSongs.isEmpty {
                return "没有找到「\(lastQuery)」\n换个关键词试试，比如只搜歌名或歌手"
            }
            return "这个分类下没有歌\n切到「全部」看看"
        }
        return "输入歌名或歌手，边打字边出结果\n点歌曲直接听歌，想唱在听歌页点麦克风"
    }

    // MARK: - 表格

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { songs.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard indexPath.row < songs.count else { return UITableViewCell() }
        let cell = tableView.dequeueReusableCell(withIdentifier: "song", for: indexPath) as! SongRowCell
        Theme2.styleCell(cell)
        let s = songs[indexPath.row]
        let hasAcc = !s.isAccompaniment && AccIndex.url(for: s.title) != nil
        cell.configure(title: s.title, artist: s.artist, duration: s.duration, hasAcc: hasAcc,
                       isFakeAcc: s.isAccompaniment && !hasAcc)

        cell.onAdd = { [weak self] in
            guard let self = self else { return }
            let added = SelectedStore.add(s)
            let h = UIAlertController(title: added ? "已加入已选" : "已在已选里",
                                      message: nil, preferredStyle: .alert)
            h.addAction(UIAlertAction(title: "好", style: .default))
            self.present(h, animated: true)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < songs.count else { return }
        // 点歌曲直接进听歌页；要唱在听歌页点右上角麦克风进入
        let vc = ListeningViewController(song: songs[indexPath.row], queue: songs)
        navigationController?.pushViewController(vc, animated: true)
    }
}

private final class SongRowCell: UITableViewCell {
    var onAdd: (() -> Void)?

    private let titleLabel = UILabel()
    private let subLabel = UILabel()
    private let addBtn = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = Theme2.textPrimary
        titleLabel.numberOfLines = 1
        subLabel.font = .systemFont(ofSize: 12)
        subLabel.textColor = Theme2.textSecondary
        subLabel.numberOfLines = 1

        addBtn.setImage(UIImage(systemName: "plus.circle"), for: .normal)
        var c = UIButton.Configuration.tinted()
        c.cornerStyle = .capsule
        c.baseForegroundColor = Theme2.violet
        c.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 11, bottom: 6, trailing: 11)
        addBtn.configuration = c
        addBtn.layer.cornerRadius = 12
        addBtn.layer.borderWidth = 1
        addBtn.layer.borderColor = Theme2.violet.withAlphaComponent(0.4).cgColor
        addBtn.clipsToBounds = true
        addBtn.addTarget(self, action: #selector(add), for: .touchUpInside)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        let root = UIStackView(arrangedSubviews: [textStack, addBtn])
        root.axis = .horizontal
        root.alignment = .center
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, artist: String, duration: String, hasAcc: Bool, isFakeAcc: Bool = false) {
        titleLabel.text = title
        let prefix = hasAcc ? "有伴奏 · " : (isFakeAcc ? "无真伴奏 · " : "")
        subLabel.text = prefix + [artist, duration].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    @objc private func add() { onAdd?() }
}
