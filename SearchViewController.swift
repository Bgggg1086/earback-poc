import UIKit

/// 点歌页：保守实现（iOS 26/27 稳定性加固版）
/// - 不使用 UISearchController / UISegmentedControl / insetGrouped / UIBackgroundConfiguration
///   / table.backgroundView 等 iOS 26 重构过的系统控件组合，绕开 Tab 切换时的系统级闪退。
/// - 全部使用最基础 UIKit 组件 + 纯 AutoLayout，功能不变：搜索、全部/伴奏/原唱筛选、热门歌手、+选、点行进听歌。
final class SearchViewController: UIViewController, UITextFieldDelegate, UITableViewDataSource, UITableViewDelegate {

    private let api = MusicAPI()
    private let searchField = UITextField()
    private let scopeBar = UIView()
    private var scopeButtons: [UIButton] = []
    private let table = UITableView(frame: .zero, style: .plain)
    private let emptyHint = UILabel()
    private let artistBar = UIScrollView()
    private let artistStack = UIStackView()
    private let hotArtists = ["周杰伦", "林俊杰", "陈奕迅", "王力宏", "薛之谦",
                              "毛不易", "刘德华", "张学友", "邓紫棋", "五月天"]

    private var allSongs: [Song] = []
    private var songs: [Song] = []
    private var scope = 0   // 0 全部 / 1 伴奏 / 2 原唱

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

        // 独立搜索框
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

        // 全部 / 伴奏 / 原唱：用普通按钮替代 UISegmentedControl（iOS 26 该控件已重构，风险高）
        scopeBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scopeBar)
        let titles = ["全部", "伴奏", "原唱"]
        for (i, t) in titles.enumerated() {
            let b = UIButton(type: .system)
            b.setTitle(t, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
            b.layer.cornerRadius = 13
            b.layer.borderWidth = 1
            b.clipsToBounds = true
            b.tag = i
            b.addTarget(self, action: #selector(scopeTapped(_:)), for: .touchUpInside)
            scopeButtons.append(b)
            scopeBar.addSubview(b)
        }
        updateScopeStyle()

        // 表格（plain 样式，不设 backgroundView）
        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.rowHeight = 68
        table.keyboardDismissMode = .onDrag
        table.separatorColor = Theme2.glassBorder
        table.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        table.tableFooterView = UIView()
        table.register(SongRowCell.self, forCellReuseIdentifier: "song")
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)

        // 空状态提示：独立 label，不挂 table.backgroundView
        emptyHint.numberOfLines = 0
        emptyHint.textAlignment = .center
        emptyHint.font = .systemFont(ofSize: 15)
        emptyHint.textColor = Theme2.textSecondary
        emptyHint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyHint)

        // 热门歌手横向条（必须先加到 view 层级，否则下方与 scopeBar/view 的约束会因无共同祖先抛 CoreAutoLayout 异常）
        view.addSubview(artistBar)
        buildArtistBar()

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            searchField.heightAnchor.constraint(equalToConstant: 40),

            scopeBar.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            scopeBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            scopeBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            scopeBar.heightAnchor.constraint(equalToConstant: 32),

            artistBar.topAnchor.constraint(equalTo: scopeBar.bottomAnchor, constant: 10),
            artistBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            artistBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            artistBar.heightAnchor.constraint(equalToConstant: 40),

            table.topAnchor.constraint(equalTo: artistBar.bottomAnchor, constant: 6),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyHint.topAnchor.constraint(equalTo: table.topAnchor, constant: 60),
            emptyHint.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            emptyHint.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32)
        ])
        table.contentInset.bottom = 24
        refreshEmptyHint()

        // 伴奏索引：进点歌页时拉一次（有落盘缓存则秒开）
        MusicAPI.shared.loadAccIndex()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = scopeBar.bounds.width
        let gap: CGFloat = 8
        let bw = max(0, (w - gap * 2) / 3)
        for b in scopeButtons {
            b.frame = CGRect(x: CGFloat(b.tag) * (bw + gap), y: 0, width: bw, height: scopeBar.bounds.height)
        }
    }

    private func updateScopeStyle() {
        for b in scopeButtons {
            let on = b.tag == scope
            b.backgroundColor = on ? Theme2.violet : Theme2.bgCard
            b.setTitleColor(on ? .white : Theme2.textSecondary, for: .normal)
            b.layer.borderColor = (on ? Theme2.violet : Theme2.glassBorder).cgColor
        }
    }

    @objc private func scopeTapped(_ b: UIButton) {
        scope = b.tag
        updateScopeStyle()
        applyFilter()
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

        for (idx, name) in hotArtists.enumerated() {
            let b = UIButton(type: .system)
            b.setTitle(name, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
            b.tintColor = Theme2.violet
            b.backgroundColor = Theme2.bgCard
            b.layer.cornerRadius = 15
            b.layer.borderWidth = 1
            b.layer.borderColor = Theme2.violet.withAlphaComponent(0.35).cgColor
            b.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
            b.clipsToBounds = true
            b.tag = idx
            b.addTarget(self, action: #selector(artistTapped(_:)), for: .touchUpInside)
            artistStack.addArrangedSubview(b)
        }

        // UIScrollView 用 contentLayoutGuide / frameLayoutGuide，避免与滚动视图边界约束冲突
        NSLayoutConstraint.activate([
            artistStack.topAnchor.constraint(equalTo: artistBar.contentLayoutGuide.topAnchor),
            artistStack.bottomAnchor.constraint(equalTo: artistBar.contentLayoutGuide.bottomAnchor),
            artistStack.leadingAnchor.constraint(equalTo: artistBar.contentLayoutGuide.leadingAnchor, constant: 20),
            artistStack.trailingAnchor.constraint(equalTo: artistBar.contentLayoutGuide.trailingAnchor, constant: -20),
            artistStack.heightAnchor.constraint(equalTo: artistBar.frameLayoutGuide.heightAnchor)
        ])
    }

    @objc private func artistTapped(_ b: UIButton) {
        guard b.tag >= 0 && b.tag < hotArtists.count else { return }
        let name = hotArtists[b.tag]
        searchField.text = name
        pending?.cancel()
        runSearch(name)
        searchField.resignFirstResponder()
    }

    /// 「快速 K 歌」入口：仅让搜索框成为第一响应者，必须等视图已入窗口
    func activateSearch() {
        guard isViewLoaded, view.window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.view.window != nil else { return }
            self.searchField.becomeFirstResponder()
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

    private func applyFilter() {
        switch scope {
        case 1:
            songs = allSongs.filter { !$0.isAccompaniment && AccIndex.url(for: $0.title) != nil }
        case 2:
            songs = allSongs.filter { !$0.isAccompaniment }
        default:
            songs = allSongs
        }
        table.reloadData()
        refreshEmptyHint()
    }

    // MARK: - 空状态

    private func refreshEmptyHint() {
        emptyHint.isHidden = !songs.isEmpty
        emptyHint.text = emptyText()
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
        guard indexPath.row < songs.count,
              let cell = tableView.dequeueReusableCell(withIdentifier: "song", for: indexPath) as? SongRowCell
        else { return UITableViewCell() }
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
        addBtn.tintColor = Theme2.violet
        addBtn.backgroundColor = Theme2.bgCard
        addBtn.layer.cornerRadius = 12
        addBtn.layer.borderWidth = 1
        addBtn.layer.borderColor = Theme2.violet.withAlphaComponent(0.4).cgColor
        addBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 11, bottom: 6, right: 11)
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
