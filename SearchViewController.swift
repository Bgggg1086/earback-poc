import UIKit

/// 点歌页：顶部系统搜索栏 + 全部/伴奏/原唱筛选 + 结果列表（行内 唱/听/+选）
final class SearchViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating, UISearchBarDelegate {

    private let api = MusicAPI()
    private let segmented = UISegmentedControl(items: ["全部", "伴奏", "原唱"])
    private let table = UITableView(frame: .zero, style: .insetGrouped)

    private lazy var searchController: UISearchController = {
        let sc = UISearchController(searchResultsController: nil)
        sc.searchResultsUpdater = self
        sc.obscuresBackgroundDuringPresentation = false
        sc.searchBar.delegate = self
        sc.searchBar.placeholder = "搜索歌曲、歌手"
        sc.searchBar.tintColor = Theme2.violetLt
        sc.searchBar.autocapitalizationType = .none
        sc.searchBar.autocorrectionType = .no
        sc.searchBar.returnKeyType = .search
        return sc
    }()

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
        view.backgroundColor = Theme2.bgDeep
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true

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

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            segmented.topAnchor.constraint(equalTo: safe.topAnchor, constant: 6),
            segmented.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            segmented.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            table.topAnchor.constraint(equalTo: segmented.bottomAnchor, constant: 2),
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

    func activateSearch() {
        loadViewIfNeeded()
        searchController.isActive = true
        DispatchQueue.main.async { [weak self] in
            self?.searchController.searchBar.becomeFirstResponder()
        }
    }

    // MARK: - 搜索

    func updateSearchResults(for searchController: UISearchController) {
        let q = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
        let q = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        pending?.cancel()
        runSearch(q)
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
        return "输入歌名或歌手，边打字边出结果\n搜到后点「唱」用伴奏，点「听」听原唱"
    }

    // MARK: - 表格

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { songs.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "song", for: indexPath) as! SongRowCell
        let s = songs[indexPath.row]
        let hasAcc = !s.isAccompaniment && AccIndex.url(for: s.title) != nil
        cell.configure(title: s.title, artist: s.artist, duration: s.duration, hasAcc: hasAcc,
                       isFakeAcc: s.isAccompaniment && !hasAcc)

        cell.onSing = { [weak self] in
            guard let self = self else { return }
            self.navigationController?.pushViewController(PlayerViewController(song: s), animated: true)
        }
        cell.onListen = { [weak self] in
            guard let self = self else { return }
            // 听：进听歌页（听为主 + 麦克风一键进唱）
            let vc = ListeningViewController(song: s, queue: self.songs)
            self.navigationController?.pushViewController(vc, animated: true)
        }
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
        navigationController?.pushViewController(PlayerViewController(song: songs[indexPath.row]), animated: true)
    }
}

private final class SongRowCell: UITableViewCell {
    var onSing: (() -> Void)?
    var onListen: (() -> Void)?
    var onAdd: (() -> Void)?

    private let titleLabel = UILabel()
    private let subLabel = UILabel()
    private let singBtn = UIButton(type: .system)
    private let listenBtn = UIButton(type: .system)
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

        singBtn.setTitle("唱", for: .normal)
        listenBtn.setTitle("听", for: .normal)
        addBtn.setImage(UIImage(systemName: "plus.circle"), for: .normal)
        for b in [singBtn, listenBtn, addBtn] {
            var c = UIButton.Configuration.tinted()
            c.cornerStyle = .capsule
            c.baseForegroundColor = Theme2.violetLt
            c.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 11, bottom: 4, trailing: 11)
            b.configuration = c
        }
        var sc = UIButton.Configuration.filled()
        sc.title = "唱"
        sc.cornerStyle = .capsule
        sc.baseBackgroundColor = Theme2.violet
        sc.baseForegroundColor = .white
        sc.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
        singBtn.configuration = sc
        singBtn.addTarget(self, action: #selector(sing), for: .touchUpInside)
        listenBtn.addTarget(self, action: #selector(listen), for: .touchUpInside)
        addBtn.addTarget(self, action: #selector(add), for: .touchUpInside)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        let btnStack = UIStackView(arrangedSubviews: [singBtn, listenBtn, addBtn])
        btnStack.axis = .horizontal
        btnStack.spacing = 5
        let root = UIStackView(arrangedSubviews: [textStack, btnStack])
        root.axis = .horizontal
        root.alignment = .center
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
        ])
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, artist: String, duration: String, hasAcc: Bool, isFakeAcc: Bool = false) {
        titleLabel.text = title
        let prefix = hasAcc ? "有伴奏 · " : (isFakeAcc ? "无真伴奏 · " : "")
        subLabel.text = prefix + [artist, duration].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    @objc private func sing() { onSing?() }
    @objc private func listen() { onListen?() }
    @objc private func add() { onAdd?() }
}
