import UIKit
import AVFoundation

/// 听歌页（听为主 + 小麦克风一键进唱）。
/// - 默认原唱；可切伴奏；交叉淡入淡出不从头
/// - 歌词逐句高亮（当前句大字 + 下一句小字），不做逐字填色
/// - ❤️收藏 / 下载到本地音乐 / 加歌单 / 麦克风进唱
final class ListeningViewController: UIViewController, AVAudioPlayerDelegate {

    private let song: Song
    private var queue: [Song] = []

    private let api = MusicAPI()
    private let media = MediaStore.shared
    private let npc = NowPlayingCenter.shared

    private var source: SongSources?
    private var origPlayer: AVAudioPlayer?
    private var accPlayer: AVAudioPlayer?
    /// 当前听的音源：true=原唱 false=伴奏
    private var listeningOriginal = true
    private var lines: [LyricLine] = []
    private var activeIndex = -1
    private var timer: Timer?
    private var loadToken = 0

    // UI
    private let ambient = AmbientBackground()
    private let coverView = UIImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let lyricCurrent = UILabel()
    private let lyricNext = UILabel()
    private let timeLabel = UILabel()
    private let progress = UISlider()
    private let prevBtn = UIButton(type: .system)
    private let playBtn = UIButton(type: .system)
    private let nextBtn = UIButton(type: .system)
    private var micBtn: UIButton = UIButton(type: .system)
    private var favBtn: UIButton = UIButton(type: .system)
    private var downloadBtn: UIButton = UIButton(type: .system)
    private var playlistBtn: UIButton = UIButton(type: .system)
    private var sourceBtn: UIButton = UIButton(type: .system)
    private let loadingLabel = UILabel()

    init(song: Song, queue: [Song] = []) {
        self.song = song
        self.queue = queue.isEmpty ? [song] : queue
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "正在播放"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = Theme2.bgDeep
        buildUI()
        load()
        registerRemote()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 离开听歌页不停止后台播放（让锁屏/车机继续），但停掉 UI 定时器
        timer?.invalidate(); timer = nil
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - UI

    private func buildUI() {
        ambient.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(ambient)

        coverView.contentMode = .scaleAspectFill
        coverView.layer.cornerRadius = 20
        coverView.layer.cornerCurve = .continuous
        coverView.clipsToBounds = true
        coverView.backgroundColor = Theme2.bgElev
        coverView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.textColor = Theme2.textPrimary
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.text = song.title

        artistLabel.font = .systemFont(ofSize: 14, weight: .medium)
        artistLabel.textColor = Theme2.textSecondary
        artistLabel.textAlignment = .center
        artistLabel.text = song.artist

        lyricCurrent.font = .systemFont(ofSize: 24, weight: .bold)
        lyricCurrent.textColor = .white
        lyricCurrent.textAlignment = .center
        lyricCurrent.numberOfLines = 2
        lyricCurrent.text = "♪"

        lyricNext.font = .systemFont(ofSize: 15, weight: .medium)
        lyricNext.textColor = Theme2.textTertiary
        lyricNext.textAlignment = .center
        lyricNext.numberOfLines = 2

        loadingLabel.font = .systemFont(ofSize: 13)
        loadingLabel.textColor = Theme2.textSecondary
        loadingLabel.textAlignment = .center
        loadingLabel.text = "正在准备音频…"

        progress.minimumValue = 0
        progress.maximumValue = 1
        progress.minimumTrackTintColor = Theme2.violet
        progress.maximumTrackTintColor = Theme2.glassBorder
        progress.isContinuous = false
        progress.addTarget(self, action: #selector(progressChanged), for: .valueChanged)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        timeLabel.textColor = Theme2.textSecondary
        timeLabel.textAlignment = .center
        timeLabel.text = "0:00 / 0:00"

        prevBtn.setImage(UIImage(systemName: "backward.fill"), for: .normal)
        playBtn.setImage(UIImage(systemName: "pause.circle.fill"), for: .normal)
        nextBtn.setImage(UIImage(systemName: "forward.fill"), for: .normal)
        for b in [prevBtn, playBtn, nextBtn] {
            b.tintColor = .white
            b.translatesAutoresizingMaskIntoConstraints = false
        }
        playBtn.transform = CGAffineTransform(scaleX: 1.6, y: 1.6)
        prevBtn.addTarget(self, action: #selector(prevTapped), for: .touchUpInside)
        playBtn.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        nextBtn.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)

        micBtn = PillButton(title: "唱这首歌", symbol: "mic.circle.fill")
        favBtn = PillButton(title: "收藏", symbol: "heart", filled: false)
        downloadBtn = PillButton(title: "下载", symbol: "arrow.down.circle", filled: false)
        playlistBtn = PillButton(title: "歌单", symbol: "music.note.list", filled: false)
        sourceBtn = PillButton(title: "伴奏", symbol: "waveform.path.ecg", filled: false)
        micBtn.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        favBtn.addTarget(self, action: #selector(favTapped), for: .touchUpInside)
        downloadBtn.addTarget(self, action: #selector(downloadTapped), for: .touchUpInside)
        playlistBtn.addTarget(self, action: #selector(playlistTapped), for: .touchUpInside)
        sourceBtn.addTarget(self, action: #selector(sourceTapped), for: .touchUpInside)

        let controls = UIStackView(arrangedSubviews: [prevBtn, playBtn, nextBtn])
        controls.axis = .horizontal
        controls.alignment = .center
        controls.distribution = .equalSpacing
        controls.spacing = 40
        controls.translatesAutoresizingMaskIntoConstraints = false

        let actions = UIStackView(arrangedSubviews: [favBtn, downloadBtn, playlistBtn, sourceBtn])
        actions.axis = .horizontal
        actions.alignment = .center
        actions.distribution = .equalSpacing
        actions.spacing = 8
        actions.translatesAutoresizingMaskIntoConstraints = false

        let lyricBox = UIStackView(arrangedSubviews: [lyricCurrent, lyricNext])
        lyricBox.axis = .vertical
        lyricBox.spacing = 10
        lyricBox.translatesAutoresizingMaskIntoConstraints = false

        let top = UIStackView(arrangedSubviews: [coverView, titleLabel, artistLabel])
        top.axis = .vertical
        top.alignment = .center
        top.spacing = 12
        top.translatesAutoresizingMaskIntoConstraints = false

        let root = UIStackView(arrangedSubviews: [top, loadingLabel, lyricBox, progress, timeLabel, controls, actions, micBtn])
        root.axis = .vertical
        root.alignment = .center
        root.spacing = 16
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)

        NSLayoutConstraint.activate([
            ambient.topAnchor.constraint(equalTo: view.topAnchor),
            ambient.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            ambient.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ambient.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            root.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            root.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),

            coverView.widthAnchor.constraint(equalToConstant: 240),
            coverView.heightAnchor.constraint(equalToConstant: 240),
            progress.widthAnchor.constraint(equalTo: root.widthAnchor),
            controls.widthAnchor.constraint(equalToConstant: 260),
            actions.widthAnchor.constraint(equalTo: root.widthAnchor),
            micBtn.widthAnchor.constraint(equalToConstant: 220)
        ])
        refreshFavIcon()
        updateDownloadIcon()
    }

    // MARK: - 加载

    private func load() {
        loadToken += 1
        let token = loadToken
        loadingLabel.isHidden = false
        loadingLabel.text = "正在准备音频…"
        media.prepare(song: song, preferAcc: !listeningOriginal,
                      progress: { [weak self] label, p in
            DispatchQueue.main.async {
                guard let self = self, token == self.loadToken else { return }
                self.loadingLabel.text = String(format: "正在下载%@ %.0f%%", label, p * 100)
            }
        }) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, token == self.loadToken else { return }
                self.loadingLabel.isHidden = true
                switch result {
                case .failure(let err):
                    self.loadingLabel.isHidden = false
                    self.loadingLabel.text = "加载失败：\(err.localizedDescription)"
                case .success(let ps):
                    self.source = ps.sources
                    self.lines = LRC.parse(ps.sources.lyric)
                    self.startPlayers(acc: ps.accLocal, orig: ps.origLocal)
                    self.npc.artwork(for: self.song, remoteURL: nil) { [weak self] img in
                        guard let self = self, let img = img else { return }
                        self.coverView.image = img
                        self.ambient.setTint(img.averageColor())
                    }
                    self.showNowPlaying(elapsed: 0, playing: true)
                }
            }
        }
    }

    private func startPlayers(acc: URL?, orig: URL?) {
        origPlayer = makePlayer(orig)
        accPlayer = makePlayer(acc)
        // 听歌默认原唱；没有原唱就退伴奏
        if origPlayer == nil { listeningOriginal = false }
        let p = currentPlayer()
        p?.volume = 1.0
        p?.play()
        setPlayIcon(playing: true)
        progress.maximumValue = Float(max(p?.duration ?? 1, 1))
        startTimer()
        refreshSourceIcon()
    }

    private func makePlayer(_ url: URL?) -> AVAudioPlayer? {
        guard let url = url else { return nil }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            return p
        } catch { return nil }
    }

    private func currentPlayer() -> AVAudioPlayer? { listeningOriginal ? origPlayer : accPlayer }

    // MARK: - 播放控制

    @objc private func togglePlay() {
        guard let p = currentPlayer() else { return }
        if p.isPlaying { p.pause(); setPlayIcon(playing: false) }
        else { p.play(); setPlayIcon(playing: true) }
        showNowPlaying(elapsed: p.currentTime, playing: p.isPlaying)
    }

    @objc private func prevTapped() {
        if let i = queue.firstIndex(where: { $0.id == song.id }), i > 0 {
            switchTo(queue[i - 1]); return
        }
        currentPlayer()?.currentTime = 0
    }

    @objc private func nextTapped() {
        if let i = queue.firstIndex(where: { $0.id == song.id }), i + 1 < queue.count {
            switchTo(queue[i + 1]); return
        }
        showShortToast("已经是最后一首")
    }

    private func switchTo(_ s: Song) {
        let vc = ListeningViewController(song: s, queue: queue)
        navigationController?.setViewControllers(
            (navigationController?.viewControllers.filter { !($0 is ListeningViewController) } ?? []) + [vc],
            animated: false)
    }

    @objc private func progressChanged() {
        guard let p = currentPlayer() else { return }
        p.currentTime = TimeInterval(progress.value)
        updateLyrics(at: p.currentTime)
        showNowPlaying(elapsed: p.currentTime, playing: p.isPlaying)
    }

    /// 原唱/伴奏交叉淡入淡出切换（不从头）
    @objc private func sourceTapped() {
        guard origPlayer != nil || accPlayer != nil else { return }
        let from = currentPlayer()
        listeningOriginal.toggle()
        if listeningOriginal && origPlayer == nil { listeningOriginal = false }
        if !listeningOriginal && accPlayer == nil { listeningOriginal = true }
        let to = currentPlayer()
        guard to != from else { return }
        to?.currentTime = from?.currentTime ?? 0
        to?.volume = 0
        to?.play()
        UIView.animate(withDuration: 0.12, animations: { to?.volume = 1.0 }) { _ in
            from?.pause()
        }
        setPlayIcon(playing: true)
        refreshSourceIcon()
        showNowPlaying(elapsed: to?.currentTime ?? 0, playing: true)
    }

    // MARK: - 操作按钮

    @objc private func micTapped() {
        let vc = PlayerViewController(song: song, forceOriginal: false)
        navigationController?.pushViewController(vc, animated: true)
    }

    @objc private func favTapped() {
        let added = FavStore.shared.toggleFav(song)
        refreshFavIcon()
        showShortToast(added ? "已加入我喜欢的" : "已取消收藏")
    }

    @objc private func downloadTapped() {
        let pinned = media.isPinned(song: song)
        media.setPinned(song: song, !pinned)
        updateDownloadIcon()
        showShortToast(pinned ? "已移出本地音乐" : "已存到本地音乐，离线可听可唱")
    }

    @objc private func playlistTapped() {
        let lists = FavStore.shared.playlists
        let sheet = UIAlertController(title: "加到歌单", message: nil, preferredStyle: .actionSheet)
        for p in lists {
            sheet.addAction(UIAlertAction(title: p.name, style: .default) { [weak self] _ in
                guard let self = self else { return }
                let ok = FavStore.shared.add(song: self.song, to: p.id)
                self.showShortToast(ok ? "已加入「\(p.name)」" : "已在这张歌单里")
            })
        }
        sheet.addAction(UIAlertAction(title: "新建歌单并加入", style: .default) { [weak self] _ in
            self?.promptNewPlaylist()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = playlistBtn
        present(sheet, animated: true)
    }

    private func promptNewPlaylist() {
        let a = UIAlertController(title: "新建歌单", message: "给歌单起个名字", preferredStyle: .alert)
        a.addTextField { $0.placeholder = "例如：开车必听" }
        a.addAction(UIAlertAction(title: "创建", style: .default) { [weak self] _ in
            guard let self = self, let name = a.textFields?.first?.text, !name.isEmpty else { return }
            let p = FavStore.shared.createPlaylist(named: name)
            _ = FavStore.shared.add(song: self.song, to: p.id)
            self.showShortToast("已建「\(name)」并加入")
        })
        a.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(a, animated: true)
    }

    // MARK: - 远程控制 / Now Playing

    private func registerRemote() {
        NowPlayingCenter.shared.registerCommands()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(remoteToggle), name: .singingTogglePlay, object: nil)
        nc.addObserver(self, selector: #selector(remotePause), name: .singingPause, object: nil)
        nc.addObserver(self, selector: #selector(remoteResume), name: .singingResume, object: nil)
        nc.addObserver(self, selector: #selector(remoteNext), name: .singingNextTrack, object: nil)
        nc.addObserver(self, selector: #selector(remotePrev), name: .singingPrevTrack, object: nil)
        nc.addObserver(self, selector: #selector(remoteSeek(_:)), name: .singingSeek, object: nil)
    }

    @objc private func remoteToggle() { togglePlay() }
    @objc private func remotePause() { currentPlayer()?.pause(); setPlayIcon(playing: false) }
    @objc private func remoteResume() { currentPlayer()?.play(); setPlayIcon(playing: true) }
    @objc private func remoteNext() { nextTapped() }
    @objc private func remotePrev() { prevTapped() }
    @objc private func remoteSeek(_ n: Notification) {
        guard let t = n.userInfo?["time"] as? TimeInterval else { return }
        currentPlayer()?.currentTime = t
        updateLyrics(at: t)
    }

    private func showNowPlaying(elapsed: TimeInterval, playing: Bool) {
        npc.show(song: song, elapsed: elapsed,
                 duration: currentPlayer()?.duration ?? 0,
                 isPlaying: playing, artwork: coverView.image)
    }

    // MARK: - 定时器 / 歌词

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard let p = currentPlayer() else { return }
        if !progress.isTracking { progress.value = Float(p.currentTime) }
        timeLabel.text = "\(fmt(p.currentTime)) / \(fmt(p.duration))"
        updateLyrics(at: p.currentTime)
        npc.update(elapsed: p.currentTime, duration: p.duration, isPlaying: p.isPlaying)
    }

    private func updateLyrics(at t: TimeInterval) {
        guard !lines.isEmpty else { return }
        var idx = 0
        for (i, l) in lines.enumerated() where l.time <= t { idx = i }
        guard idx != activeIndex else { return }
        activeIndex = idx
        lyricCurrent.text = lines[idx].text
        lyricNext.text = idx + 1 < lines.count ? lines[idx + 1].text : "—"
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, player === self.currentPlayer() else { return }
            if let i = self.queue.firstIndex(where: { $0.id == self.song.id }), i + 1 < self.queue.count {
                self.switchTo(self.queue[i + 1])
            }
        }
    }

    // MARK: - 小工具

    private func setPlayIcon(playing: Bool) {
        playBtn.setImage(UIImage(systemName: playing ? "pause.circle.fill" : "play.circle.fill"), for: .normal)
    }
    private func refreshFavIcon() {
        let on = FavStore.shared.isFav(song)
        favBtn.configuration?.title = on ? "已收藏" : "收藏"
        favBtn.tintColor = on ? Theme2.gold : Theme2.violetLt
    }
    private func updateDownloadIcon() {
        let on = media.isPinned(song: song)
        downloadBtn.configuration?.title = on ? "已下载" : "下载"
        downloadBtn.tintColor = on ? Theme2.gold : Theme2.violetLt
    }
    private func refreshSourceIcon() {
        sourceBtn.configuration?.title = listeningOriginal ? "原唱" : "伴奏"
    }
    private func fmt(_ t: TimeInterval) -> String {
        let s = max(0, Int(t)); return String(format: "%d:%02d", s / 60, s % 60)
    }
    private func showShortToast(_ text: String) {
        let l = UILabel()
        l.text = text
        l.textColor = .white
        l.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textAlignment = .center
        l.layer.cornerRadius = 16
        l.clipsToBounds = true
        l.frame = CGRect(x: 0, y: 0, width: 260, height: 40)
        l.center = CGPoint(x: view.center.x, y: view.bounds.height - 120)
        view.addSubview(l)
        UIView.animate(withDuration: 0.25, animations: { l.alpha = 1 }) { _ in
            UIView.animate(withDuration: 0.4, delay: 1.4, options: .curveEaseOut, animations: { l.alpha = 0 }) { _ in l.removeFromSuperview() }
        }
    }
}

// MARK: - UIImage 取平均色（氛围光）
extension UIImage {
    func averageColor() -> UIColor? {
        guard let cg = cgImage else { return nil }
        let w = 1, h = 1
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                 bytesPerRow: 0, space: space,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let p = data.assumingMemoryBound(to: UInt8.self)
        return UIColor(red: CGFloat(p[0]) / 255, green: CGFloat(p[1]) / 255,
                       blue: CGFloat(p[2]) / 255, alpha: 1)
    }
}
