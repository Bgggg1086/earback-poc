import UIKit

/// 点歌页：顶部系统搜索栏 + 全部/伴奏筛选 + 结果列表（输入即搜，自动防抖）
final class SearchViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating, UISearchBarDelegate {

    private let api = MusicAPI()
    private let segmented = UISegmentedControl(items: ["全部", "伴奏"])
    private let table = UITableView(frame: .zero, style: .insetGrouped)

    private lazy var searchController: UISearchController = {
        let sc = UISearchController(searchResultsController: nil)
        sc.searchResultsUpdater = self
        sc.obscuresBackgroundDuringPresentation = false
        sc.searchBar.delegate = self
        sc.searchBar.placeholder = "歌名 / 歌手，如：晴天"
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
        view.backgroundColor = .systemGroupedBackground
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true

        segmented.selectedSegmentIndex = 0
        segmented.addTarget(self, action: #selector(scopeChanged), for: .valueChanged)
        segmented.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(segmented)

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .systemGroupedBackground
        table.rowHeight = 62
        table.keyboardDismissMode = .onDrag
        table.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        table.register(UITableViewCell.self, forCellReuseIdentifier: "song")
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

        refreshEmptyHint()
    }

    /// 从首页「快速 K 歌」进入：直接激活搜索框并弹键盘
    func activateSearch() {
        loadViewIfNeeded()
        searchController.isActive = true
        DispatchQueue.main.async { [weak self] in
            self?.searchController.searchBar.becomeFirstResponder()
        }
    }

    // MARK: - 搜索（输入即搜 + 0.35s 防抖，后发请求覆盖先发结果）

    func updateSearchResults(for searchController: UISearchController) {
        let q = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        pending?.cancel()

        guard !q.isEmpty else {
            requestToken += 1
            allSongs = []
            songs = []
            lastQuery = ""
            didSearch = false
            searchError = nil
            table.reloadData()
            refreshEmptyHint()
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

    @objc private func scopeChanged() {
        applyFilter()
    }

    private func applyFilter() {
        let onlyAccompaniment = segmented.selectedSegmentIndex == 1
        songs = onlyAccompaniment ? allSongs.filter { $0.isAccompaniment } : allSongs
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
            return "「\(lastQuery)」的结果里没有伴奏\n切到「全部」可以选原版跟唱"
        }
        return "输入歌名或歌手，边打字边出结果\n也可以搜“晴天 伴奏”这类带伴奏关键词的歌"
    }

    // MARK: - 表格

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        songs.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "song", for: indexPath)
        let s = songs[indexPath.row]

        var content = UIListContentConfiguration.subtitleCell()
        content.image = UIImage(systemName: s.isAccompaniment ? "music.mic" : "music.note")
        content.imageProperties.tintColor = s.isAccompaniment ? Theme.accent : .secondaryLabel
        content.imageProperties.maximumSize = CGSize(width: 30, height: 30)

        content.text = s.title
        let tagText = s.isAccompaniment ? "伴奏" : ""
        content.secondaryText = [tagText, s.artist, s.duration]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        content.textProperties.numberOfLines = 2
        content.textProperties.color = .label
        content.secondaryTextProperties.numberOfLines = 1
        content.secondaryTextProperties.color = .secondaryLabel

        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < songs.count else { return }
        let vc = PlayerViewController(song: songs[indexPath.row])
        navigationController?.pushViewController(vc, animated: true)
    }
}
