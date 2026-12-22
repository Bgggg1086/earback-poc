import UIKit
import AVFoundation

// MARK: - 已选歌曲页（#7）
/// 行布局：左歌名+歌手，右「唱」「听」按钮 + 「···」(分享/删除)。顶部显示占用容量。
final class SelectedSongsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private var items: [SelectedSong] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "已选歌曲"
        view.backgroundColor = .systemGroupedBackground
        table.dataSource = self
        table.delegate = self
        table.register(SelectedCell.self, forCellReuseIdentifier: "sel")
        table.rowHeight = 68
        table.backgroundColor = .systemGroupedBackground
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

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "sel", for: indexPath) as! SelectedCell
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
        artistLabel.font = .systemFont(ofSize: 12)
        artistLabel.textColor = .secondaryLabel
        singBtn.setTitle("唱", for: .normal)
        listenBtn.setTitle("听", for: .normal)
        moreBtn.setTitle("···", for: .normal)
        for b in [singBtn, listenBtn] {
            var c = UIButton.Configuration.tinted()
            c.cornerStyle = .capsule
            c.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
            b.configuration = c
        }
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
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
        view.backgroundColor = .systemGroupedBackground
        table.dataSource = self
        table.delegate = self
        table.register(RecGroupCell.self, forCellReuseIdentifier: "rec")
        table.register(UITableViewCell.self, forCellReuseIdentifier: "recEmpty")
        table.backgroundColor = .systemGroupedBackground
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

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if groups.isEmpty {
            let cell = tableView.dequeueReusableCell(withIdentifier: "recEmpty", for: indexPath)
            cell.textLabel?.text = "还没有录音"
            cell.detailTextLabel?.text = "去演唱页点「开始唱」，唱完自动存到这里"
            cell.imageView?.image = UIImage(systemName: "mic.slash")
            cell.accessoryType = .none
            cell.selectionStyle = .none
            return cell
        }
        let g = groups[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "rec", for: indexPath) as! RecGroupCell
        // 歌名后面带时间（最近一版录制时间）
        cell.configure(title: g.title, timeText: RecordedSongsViewController.displayDate(g.takes.first?.startedAt ?? ""),
                       artist: g.artist, count: g.takes.count)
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

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator

        icon.image = UIImage(systemName: "music.mic")
        icon.tintColor = Theme.accent
        icon.contentMode = .scaleAspectFit

        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.numberOfLines = 1
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        timeLabel.textColor = .secondaryLabel
        timeLabel.numberOfLines = 1
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        subLabel.font = .systemFont(ofSize: 12)
        subLabel.textColor = .secondaryLabel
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
            icon.widthAnchor.constraint(equalToConstant: 24),
            icon.heightAnchor.constraint(equalToConstant: 24),
            textStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            textStack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            textStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, timeText: String, artist: String, count: Int) {
        titleLabel.text = title
        timeLabel.text = timeText
        let who = artist.isEmpty ? "" : "\(artist) · "
        subLabel.text = "\(who)已录 \(count) 版 · 点开逐句编辑"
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
        view.backgroundColor = .systemGroupedBackground
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "take")
        table.backgroundColor = .systemGroupedBackground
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
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { takes.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "take", for: indexPath)
        let t = takes[indexPath.row]
        let date = displayDate(t.startedAt)
        let score = t.totalScore.map { "\($0)分" } ?? "未评分"
        let mix = FileManager.default.fileExists(atPath: RecordingStore.mixURL(takeId: t.takeId).path) ? " · 已存MP3" : ""
        cell.textLabel?.text = "\(date) · \(Int(t.durationSec))秒"
        cell.detailTextLabel?.text = "\(score) · \(t.isAccompaniment ? "伴唱版" : "清唱")\(mix) · 点开逐句编辑"
        cell.imageView?.image = UIImage(systemName: "slider.horizontal.3")
        cell.imageView?.tintColor = Theme.accent
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        // 点某一版 → 进入逐句编辑页（不再直接播放）
        let t = takes[indexPath.row]
        let vc = TakeEditorViewController(meta: t)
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
