import UIKit
import AVFoundation

// MARK: - 已选歌曲页（#7）
/// 行布局：左歌名+歌手，右「唱」「听」按钮 + 「···」(分享/删除)。顶部显示占用容量。
final class SelectedSongsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private var items: [SelectedSong] = []
    private let media = MediaStore.shared

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "已选歌曲"
        view.backgroundColor = Theme2.bgDeep
        table.dataSource = self
        table.delegate = self
        table.register(SelectedCell.self, forCellReuseIdentifier: "sel")
        table.rowHeight = 68
        table.backgroundColor = Theme2.bgDeep
        table.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        // #12 底部留白，避免最后一行被 TabBar 遮挡
        table.contentInset.bottom = 24
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        items = SelectedStore.all
        table.reloadData()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        "共 \(items.count) 首 · 已选歌曲保存在本机，随时可唱"
    }

    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard let h = view as? UITableViewHeaderFooterView else { return }
        h.textLabel?.textColor = Theme2.textSecondary
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "sel", for: indexPath) as! SelectedCell
        Theme2.styleCell(cell)
        let item = items[indexPath.row]
        cell.configure(title: item.title, artist: item.artist, isAcc: item.tag == "伴奏")
        cell.onSing = { [weak self] in
            guard let self = self else { return }
            self.navigationController?.pushViewController(PlayerViewController(song: item.asSong), animated: true)
        }
        cell.onListen = { [weak self] in
            guard let self = self else { return }
            let vc = PlayerViewController(song: item.asSong, forceOriginal: true)
            self.navigationController?.pushViewController(vc, animated: true)
        }
        cell.onMore = { [weak self] in
            guard let self = self else { return }
            self.showMore(item: item, at: indexPath)
        }
        return cell
    }

    private func showMore(item: SelectedSong, at indexPath: IndexPath) {
        let sheet = UIAlertController(title: item.title, message: nil, preferredStyle: .actionSheet)
        // 下载完整包：原唱 + 伴奏 + 歌词全部缓存到本地音乐，下载完才能离线唱
        sheet.addAction(UIAlertAction(title: "下载完整包（原唱+伴奏+歌词）", style: .default) { [weak self] _ in
            self?.downloadFullPackage(item: item)
        })
        sheet.addAction(UIAlertAction(title: "分享歌曲链接", style: .default) { [weak self] _ in
            let text = "\(item.title) - \(item.artist)\n\(ServerConfig.base)/?sharecode=\(ServerConfig.shareCode)"
            let av = UIActivityViewController(activityItems: [text], applicationActivities: nil)
            self?.present(av, animated: true)
        })
        sheet.addAction(UIAlertAction(title: "从已选移除", style: .destructive) { [weak self] _ in
            SelectedStore.remove(id: item.id)
            self?.items = SelectedStore.all
            self?.table.reloadData()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = table
        sheet.popoverPresentationController?.sourceRect = table.rectForRow(at: indexPath)
        present(sheet, animated: true)
    }

    /// 下载整包：用 prepareForSinging 拉齐原唱+伴奏+歌词并 pin 到本地音乐，带进度提示。
    private func downloadFullPackage(item: SelectedSong) {
        let hud = UIAlertController(title: "下载完整包", message: "正在准备…", preferredStyle: .alert)
        present(hud, animated: true)
        let song = item.asSong
        media.prepareForSinging(song: song, progress: { label, p in
            DispatchQueue.main.async { hud.message = String(format: "%@ %.0f%%", label, p * 100) }
        }) { [weak self] result in
            DispatchQueue.main.async {
                hud.dismiss(animated: true) {
                    let alert = UIAlertController(title: nil, message: nil, preferredStyle: .alert)
                    switch result {
                    case .success:
                        alert.title = "下载完成"
                        alert.message = "「\(item.title)」原唱、伴奏、歌词已存入本地音乐，可离线听/唱。"
                    case .failure(let err):
                        alert.title = "下载失败"
                        alert.message = err.localizedDescription
                    }
                    alert.addAction(UIAlertAction(title: "好", style: .default))
                    self?.present(alert, animated: true)
                }
            }
        }
    }
}

private final class SelectedCell: UITableViewCell {
    var onSing: (() -> Void)?
    var onListen: (() -> Void)?
    var onMore: (() -> Void)?

    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let singBtn = UIButton(type: .system)
    private let listenBtn = UIButton(type: .system)
    private let moreBtn = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = Theme2.textPrimary
        artistLabel.font = .systemFont(ofSize: 12)
        artistLabel.textColor = Theme2.textSecondary
        singBtn.setTitle("唱", for: .normal)
        listenBtn.setTitle("听", for: .normal)
        moreBtn.setTitle("···", for: .normal)
        for b in [singBtn, listenBtn] {
            var c = UIButton.Configuration.tinted()
            c.cornerStyle = .capsule
            c.baseForegroundColor = Theme2.violet
            c.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
            b.configuration = c
            b.layer.cornerRadius = 12
            b.layer.borderWidth = 1
            b.layer.borderColor = Theme2.violet.withAlphaComponent(0.4).cgColor
            b.clipsToBounds = true
        }
        moreBtn.setTitleColor(Theme2.textSecondary, for: .normal)
        singBtn.addTarget(self, action: #selector(sing), for: .touchUpInside)
        listenBtn.addTarget(self, action: #selector(listen), for: .touchUpInside)
        moreBtn.addTarget(self, action: #selector(more), for: .touchUpInside)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, artistLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        let btnStack = UIStackView(arrangedSubviews: [singBtn, listenBtn, moreBtn])
        btnStack.axis = .horizontal
        btnStack.spacing = 6
        let root = UIStackView(arrangedSubviews: [textStack, btnStack])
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

    func configure(title: String, artist: String, isAcc: Bool) {
        titleLabel.text = title
        artistLabel.text = artist.isEmpty ? (isAcc ? "伴奏" : "") : artist
    }
    @objc private func sing() { onSing?() }
    @objc private func listen() { onListen?() }
    @objc private func more() { onMore?() }
}

// MARK: - 已录歌曲页（#4 #9）第一层：按歌聚合
final class RecordedSongsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private var groups: [(key: String, title: String, artist: String, takes: [TakeMeta])] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "已录"
        view.backgroundColor = Theme2.bgDeep
        table.dataSource = self
        table.delegate = self
        table.register(RecGroupCell.self, forCellReuseIdentifier: "rec")
        table.register(UITableViewCell.self, forCellReuseIdentifier: "recEmpty")
        table.backgroundColor = Theme2.bgDeep
        table.rowHeight = 68
        table.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        table.contentInset.bottom = 24
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        groups = RecordingStore.grouped()
        table.reloadData()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { max(1, groups.count) }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let mb = Double(RecordingStore.usedBytes()) / 1024 / 1024
        return "共 \(groups.count) 首 · 已用 \(String(format: "%.0f", mb)) MB"
    }

    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard let h = view as? UITableViewHeaderFooterView else { return }
        h.textLabel?.textColor = Theme2.textSecondary
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if groups.isEmpty {
            let cell = tableView.dequeueReusableCell(withIdentifier: "recEmpty", for: indexPath)
            Theme2.styleCell(cell)
            cell.textLabel?.text = "还没有录音"
            cell.textLabel?.textColor = Theme2.textPrimary
            cell.detailTextLabel?.text = "去演唱页点「开始唱」，唱完自动存到这里"
            cell.detailTextLabel?.textColor = Theme2.textSecondary
            cell.imageView?.image = UIImage(systemName: "mic.slash")
            cell.imageView?.tintColor = Theme2.violet
            cell.accessoryType = .none
            cell.selectionStyle = .none
            return cell
        }
        let g = groups[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "rec", for: indexPath) as! RecGroupCell
        Theme2.styleCell(cell)
        // 歌名后面带时间（最近一版录制时间）
        cell.configure(title: g.title, timeText: RecordedSongsViewController.displayDate(g.takes.first?.startedAt ?? ""),
                       artist: g.artist, count: g.takes.count,
                       songId: g.takes.first?.songId ?? "", takes: g.takes)
        return cell
    }

    static func displayDate(_ s: String) -> String {
        guard let t = Double(s) else { return s }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < groups.count else { return }
        let g = groups[indexPath.row]
        let vc = TakeListViewController(title: g.title, artist: g.artist, takes: g.takes)
        navigationController?.pushViewController(vc, animated: true)
    }
}

// MARK: - 已录分组行（歌名 + 时间）

private final class RecGroupCell: UITableViewCell {
    private let titleLabel = UILabel()
    private let timeLabel = UILabel()
    private let subLabel = UILabel()
    private let icon = UIImageView()

    /// 专辑封面内存缓存（歌名|歌手 -> 图），避免每次进已录页重复下载
    private static var coverCache: [String: UIImage] = [:]
    private var loadToken = 0

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator

        icon.contentMode = .scaleAspectFill
        icon.clipsToBounds = true
        icon.layer.cornerRadius = 6
        icon.backgroundColor = Theme.accent.withAlphaComponent(0.16)
        icon.image = Self.placeholder("♪")

        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = Theme2.textPrimary
        titleLabel.numberOfLines = 1
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        timeLabel.textColor = Theme2.textTertiary
        timeLabel.numberOfLines = 1
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        subLabel.font = .systemFont(ofSize: 12)
        subLabel.textColor = Theme2.textSecondary
        subLabel.numberOfLines = 1

        let topRow = UIStackView(arrangedSubviews: [titleLabel, timeLabel])
        topRow.axis = .horizontal
        topRow.alignment = .firstBaseline
        topRow.spacing = 8
        let textStack = UIStackView(arrangedSubviews: [topRow, subLabel])
        textStack.axis = .vertical
        textStack.spacing = 3

        for v in [icon, textStack] {
            contentView.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 44),
            icon.heightAnchor.constraint(equalToConstant: 44),
            textStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            textStack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            textStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, timeText: String, artist: String, count: Int, songId: String, takes: [TakeMeta]) {
        titleLabel.text = title
        timeLabel.text = timeText
        let who = artist.isEmpty ? "" : "\(artist) · "
        subLabel.text = "\(who)已录 \(count) 版 · 点开逐句编辑"

        // 首字占位（先用歌名首字 / 已录封面兜底）
        let ch = title.first.map { String($0) } ?? "♪"
        let cacheKey = "\(title)|\(artist)"
        if let cached = Self.coverCache[cacheKey] {
            icon.image = cached
        } else {
            icon.image = Self.placeholder(ch)
        }

        // 异步取真实专辑封面（已录作品封面优先：导出时生成的 cover.jpg）
        loadToken += 1
        let token = loadToken
        let localCover = RecordingStore.takeDir(takeId: takes.first?.takeId ?? "").appendingPathComponent("cover.jpg")
        if FileManager.default.fileExists(atPath: localCover.path),
           let img = UIImage(contentsOfFile: localCover.path) {
            icon.image = img
            Self.coverCache[cacheKey] = img
            return
        }
        // 线上封面：按歌名+歌手取 /api/play 的 cover 字段
        MusicAPI.shared.coverURL(title: title, artist: artist, songId: songId) { [weak self] urlStr in
            guard let self = self, token == self.loadToken else { return }
            guard let raw = urlStr,
                  let url = URL(string: raw.hasPrefix("http") ? raw : ServerConfig.base + raw) else { return }
            URLSession.shared.dataTask(with: url) { data, _, _ in
                guard let d = data, let img = UIImage(data: d) else { return }
                DispatchQueue.main.async {
                    guard token == self.loadToken else { return }
                    Self.coverCache[cacheKey] = img
                    self.icon.image = img
                }
            }.resume()
        }
    }

    /// 首字渐变占位图
    private static func placeholder(_ ch: String) -> UIImage {
        let size: CGFloat = 88
        let r = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return r.image { ctx in
            let grad = CAGradientLayer()
            grad.frame = CGRect(x: 0, y: 0, width: size, height: size)
            grad.colors = [SkinManager.palette.accent.cgColor, SkinManager.palette.accentLt.cgColor]
            grad.startPoint = CGPoint(x: 0, y: 0); grad.endPoint = CGPoint(x: 1, y: 1)
            grad.render(in: ctx.cgContext)
            (ch as NSString).draw(in: CGRect(x: 0, y: 14, width: size, height: size),
                withAttributes: [.font: UIFont.systemFont(ofSize: 44, weight: .bold),
                                 .foregroundColor: UIColor.white,
                                 .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = .center; return p }()])
        }
    }
}

// MARK: - 已录第二层：某歌的录音版本列表 → 点开逐句编辑
final class TakeListViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, AVAudioPlayerDelegate {

    private let titleText: String
    private let artistText: String
    private var takes: [TakeMeta]
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private var player: AVAudioPlayer?

    init(title: String, artist: String, takes: [TakeMeta]) {
        self.titleText = title
        self.artistText = artist
        self.takes = takes
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { player?.stop(); player = nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = titleText
        view.backgroundColor = Theme2.bgDeep
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "take")
        table.backgroundColor = Theme2.bgDeep
        table.rowHeight = 60
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        table.contentInset.bottom = 24
        // 右上角 ✎：编辑当前这首歌「每一次录音」的标题信息
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "square.and.pencil"),
            style: .plain, target: self, action: #selector(editTakeInfoTapped))
    }

    /// 右上角 ✎：弹出选择要编辑哪一版 → 编辑该版标题/说明/标签
    @objc private func editTakeInfoTapped() {
        guard !takes.isEmpty else { return }
        let sheet = UIAlertController(title: "编辑录音信息", message: "选择要编辑的版本", preferredStyle: .actionSheet)
        for (idx, t) in takes.enumerated() {
            let label = "\(idx + 1). \(RecordedSongsViewController.displayDate(t.startedAt)) · \(t.totalScore.map{"\($0)分"} ?? "未评分")"
            sheet.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in
                self?.showTakeInfoEditor(t)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(sheet, animated: true)
    }

    /// 编辑某一版标题/说明/标签（拼两个输入框 + 标签）
    private func showTakeInfoEditor(_ take: TakeMeta) {
        let vc = UIViewController()
        vc.title = "编辑录音信息"
        vc.view.backgroundColor = Theme2.bgDeep
        vc.navigationItem.largeTitleDisplayMode = .never

        let titleTF = UITextField()
        titleTF.borderStyle = .roundedRect
        titleTF.placeholder = "作品标题"
        titleTF.text = take.customTitle ?? take.title
        let noteTF = UITextField()
        noteTF.borderStyle = .roundedRect
        noteTF.placeholder = "作品说明 / 文案"
        noteTF.text = take.note
        let tagsTF = UITextField()
        tagsTF.borderStyle = .roundedRect
        tagsTF.placeholder = "标签（空格分隔）"
        tagsTF.text = take.tags

        let stack = UIStackView(arrangedSubviews: [titleTF, noteTF, tagsTF])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor, constant: -20)
        ])
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(title: "保存", style: .done, target: nil, action: nil)
        vc.navigationItem.rightBarButtonItem?.primaryAction = UIAction(title: "保存") { [weak self] _ in
            guard let self = self else { return }
            var m = take
            let t = titleTF.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            m.customTitle = t.isEmpty || t == take.title ? nil : t
            let n = noteTF.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            m.note = n.isEmpty ? nil : n
            let g = tagsTF.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            m.tags = g.isEmpty ? nil : g
            m.infoEditedAt = String(Date().timeIntervalSince1970)
            RecordingStore.saveMeta(m)
            if let i = self.takes.firstIndex(where: { $0.takeId == take.takeId }) {
                self.takes[i] = m
            }
            self.table.reloadData()
            self.navigationController?.popViewController(animated: true)
        }
        navigationController?.pushViewController(vc, animated: true)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { takes.count }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        takes.isEmpty ? nil : "改名/说明：右上角 ✎　·　分享/删除：在某一版上向左滑动"
    }

    func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        guard let f = view as? UITableViewHeaderFooterView else { return }
        f.textLabel?.textColor = Theme2.textTertiary
    }

    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard let h = view as? UITableViewHeaderFooterView else { return }
        h.textLabel?.textColor = Theme2.textSecondary
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "take", for: indexPath)
        Theme2.styleCell(cell)
        let t = takes[indexPath.row]
        let date = displayDate(t.startedAt)
        let score = t.totalScore.map { "\($0)分" } ?? "未评分"
        let mix = FileManager.default.fileExists(atPath: RecordingStore.mixURL(takeId: t.takeId).path) ? " · 已存MP3" : ""
        if let custom = t.customTitle, !custom.isEmpty {
            cell.textLabel?.text = custom
            cell.detailTextLabel?.text = "\(date) · \(score) · \(t.note ?? (t.tags ?? ""))\(mix)"
        } else {
            cell.textLabel?.text = "\(date) · \(Int(t.durationSec))秒"
            cell.detailTextLabel?.text = "\(score) · \(t.isAccompaniment ? "伴唱版" : "清唱")\(mix) · 点开逐句编辑"
        }
        cell.textLabel?.textColor = Theme2.textPrimary
        cell.detailTextLabel?.textColor = Theme2.textSecondary
        cell.imageView?.image = UIImage(systemName: "slider.horizontal.3")
        cell.imageView?.tintColor = Theme.accent
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < takes.count else { return }
        let t = takes[indexPath.row]
        // 闪退防护：录音目录被删/文件缺失时不要进编辑页（编辑页 prepareAudio 会拿到坏路径）
        let dir = RecordingStore.takeDir(takeId: t.takeId)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            let a = UIAlertController(title: "录音文件已不存在",
                                      message: "这一版的本机文件已被删除，无法编辑。可左滑这一行删除记录。",
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "好", style: .default))
            present(a, animated: true)
            return
        }
        let vc = MixingEditorViewController(meta: t)
        navigationController?.pushViewController(vc, animated: true)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let t = takes[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            RecordingStore.remove(takeId: t.takeId)
            self?.takes = RecordingStore.grouped().first(where: { $0.key == (t.songId.isEmpty ? "\(t.title)|\(t.artist)" : t.songId) })?.takes ?? []
            self?.table.reloadData()
            done(true)
        }
        let share = UIContextualAction(style: .normal, title: "分享") { [weak self] _, _, done in
            // 分享固定为 MP3：无混音时后台即时生成，再弹分享面板
            guard let self = self else { done(false); return }
            DispatchQueue.global(qos: .userInitiated).async {
                let url = RecordingStore.ensureMP3(takeId: t.takeId)
                DispatchQueue.main.async {
                    guard let url = url, FileManager.default.fileExists(atPath: url.path) else {
                        let a = UIAlertController(title: "MP3 生成失败",
                                                  message: "请点进该版本，点「保存混音」后再分享",
                                                  preferredStyle: .alert)
                        a.addAction(UIAlertAction(title: "好", style: .default))
                        self.present(a, animated: true)
                        done(false)
                        return
                    }
                    let av = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                    av.popoverPresentationController?.sourceView = self.view
                    self.present(av, animated: true)
                    done(true)
                }
            }
        }
        return UISwipeActionsConfiguration(actions: [delete, share])
    }

    private func play(take: TakeMeta) {
        player?.stop()
        let url = RecordingStore.vocalURL(takeId: take.takeId)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            player = try AVAudioPlayer(contentsOf: url)
            player?.delegate = self
            player?.prepareToPlay()
            player?.play()
        } catch {
            let alert = UIAlertController(title: "播放失败", message: "\(error)", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { }

    private func displayDate(_ s: String) -> String {
        guard let t = Double(s) else { return s }
        let d = Date(timeIntervalSince1970: t)
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)
    }
}
