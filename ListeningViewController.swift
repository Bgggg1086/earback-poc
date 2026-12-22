import UIKit
import AVFoundation

/// 听歌页（Melody · 参考网易云蓝调）：黑胶唱片 + 唱针 + 蓝色氛围 + 逐句歌词
/// 听为主：默认原唱，可切伴奏；右下角麦克风一键进唱
final class ListeningViewController: UIViewController, AVAudioPlayerDelegate {

    private let song: Song
    private var queue: [Song] = []

    private let api = MusicAPI()
    private let media = MediaStore.shared
    private let npc = NowPlayingCenter.shared

    private var source: SongSources?
    private var origPlayer: AVAudioPlayer?
    private var accPlayer: AVAudioPlayer?
    private var listeningOriginal = true
    private var lines: [LyricLine] = []
    private var activeIndex = -1
    private var timer: Timer?
    private var loadToken = 0
    private var lyricMode = false

    // UI
    private let bgGradient = CAGradientLayer()
    private let glow = UIView()
    private let vinyl = UIImageView()
    private let vinylLabel = UIImageView()
    private let tonearm = UIView()
    private let coverImage = UIImageView()

    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let tagLabel = UILabel()
    private let favBtn = UIButton(type: .system)
    private let commentBtn = UIButton(type: .system)
    private let downloadBtn = UIButton(type: .system)

    private let progress = UISlider()
    private let timeLabel = UILabel()
    private let qualityLabel = UILabel()
    private let prevBtn = UIButton(type: .system)
    private let playBtn = UIButton(type: .system)
    private let nextBtn = UIButton(type: .system)
    private let listBtn = UIButton(type: .system)
    private let loopBtn = UIButton(type: .system)

    private let toolDevice = UIButton(type: .system)
    private let toolFx = UIButton(type: .system)
    private let toolQuality = UIButton(type: .system)
    private let toolInfo = UIButton(type: .system)
    private let micFab = UIButton(type: .system)

    private let lyricScroll = UIScrollView()
    private let lyricStack = UIStackView()
    private var lyricLabels: [UILabel] = []

    private let loadingLabel = UILabel()
    private let topTitle = UILabel()
    private let downChevron = UIImageView()
    private let refreshBtn = UIButton(type: .system)

    init(song: Song, queue: [Song] = []) {
        self.song = song
        self.queue = queue.isEmpty ? [song] : queue
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme2.Player.bottom
        buildUI()
        load()
        registerRemote()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        bgGradient.frame = view.bounds
        vinyl.layer.cornerRadius = vinyl.bounds.width / 2
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate(); timer = nil
    }
    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: - UI
    private func buildUI() {
        view.layer.insertSublayer(bgGradient, at: 0)
        bgGradient.colors = [Theme2.Player.top.cgColor, Theme2.Player.mid.cgColor, Theme2.Player.bottom.cgColor]
        bgGradient.locations = [0, 0.42, 1]

        glow.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        glow.layer.cornerRadius = 150
        glow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glow)

        // 顶部
        downChevron.image = UIImage(systemName: "chevron.down")
        downChevron.tintColor = Theme2.Player.text
        topTitle.text = "私人推荐"
        topTitle.font = .systemFont(ofSize: 14, weight: .medium)
        topTitle.textColor = Theme2.Player.text
        var rc = UIButton.Configuration.plain()
        rc.image = UIImage(systemName: "arrow.clockwise")
        rc.baseForegroundColor = Theme2.Player.text
        refreshBtn.configuration = rc
        refreshBtn.addTarget(self, action: #selector(pullToRefresh), for: .touchUpInside)
        for v in [downChevron, topTitle, refreshBtn] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }

        loadingLabel.text = "正在准备音频…"
        loadingLabel.font = .systemFont(ofSize: 12)
        loadingLabel.textColor = Theme2.Player.sub
        loadingLabel.textAlignment = .center
        loadingLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loadingLabel)

        // 黑胶唱片
        vinyl.image = diskImage()
        vinyl.contentMode = .scaleAspectFill
        vinyl.layer.cornerRadius = 1
        vinyl.clipsToBounds = true
        vinyl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vinyl)

        vinylLabel.contentMode = .scaleAspectFill
        vinylLabel.layer.cornerRadius = 92
        vinylLabel.clipsToBounds = true
        vinylLabel.backgroundColor = Theme2.Player.mid
        vinylLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vinylLabel)

        // 唱针
        tonearm.backgroundColor = UIColor.clear
        tonearm.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tonearm)
        let pivot = UIView()
        pivot.backgroundColor = UIColor(white: 0.9, alpha: 1)
        pivot.layer.cornerRadius = 8
        pivot.translatesAutoresizingMaskIntoConstraints = false
        tonearm.addSubview(pivot)
        let arm = UIView()
        arm.backgroundColor = UIColor(white: 0.86, alpha: 1)
        arm.layer.cornerRadius = 4
        arm.translatesAutoresizingMaskIntoConstraints = false
        arm.transform = CGAffineTransform(rotationAngle: 0.42)
        tonearm.addSubview(arm)
        NSLayoutConstraint.activate([
            pivot.topAnchor.constraint(equalTo: tonearm.topAnchor),
            pivot.centerXAnchor.constraint(equalTo: tonearm.centerXAnchor),
            pivot.widthAnchor.constraint(equalToConstant: 16), pivot.heightAnchor.constraint(equalToConstant: 16),
            arm.topAnchor.constraint(equalTo: pivot.bottomAnchor, constant: 2),
            arm.centerXAnchor.constraint(equalTo: tonearm.centerXAnchor, constant: 22),
            arm.widthAnchor.constraint(equalToConstant: 8), arm.heightAnchor.constraint(equalToConstant: 108)
        ])

        // 歌曲信息
        tagLabel.text = "  Melody  ·  推荐  "
        tagLabel.font = .systemFont(ofSize: 11, weight: .medium)
        tagLabel.textColor = Theme2.Player.sub
        tagLabel.layer.borderWidth = 1
        tagLabel.layer.borderColor = Theme2.Player.faint.cgColor
        tagLabel.layer.cornerRadius = 10
        tagLabel.textAlignment = .center

        titleLabel.text = song.title
        titleLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.isUserInteractionEnabled = true
        titleLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleLyric)))

        artistLabel.text = song.artist
        artistLabel.font = .systemFont(ofSize: 13, weight: .regular)
        artistLabel.textColor = Theme2.Player.sub
        artistLabel.textAlignment = .center

        favBtn.setImage(UIImage(systemName: "heart"), for: .normal)
        commentBtn.setImage(UIImage(systemName: "bubble.left"), for: .normal)
        downloadBtn.setImage(UIImage(systemName: "arrow.down.to.line"), for: .normal)
        for b in [favBtn, commentBtn, downloadBtn] {
            b.tintColor = Theme2.Player.text
            b.translatesAutoresizingMaskIntoConstraints = false
        }
        favBtn.addTarget(self, action: #selector(favTapped), for: .touchUpInside)
        downloadBtn.addTarget(self, action: #selector(downloadTapped), for: .touchUpInside)
        commentBtn.addTarget(self, action: #selector(commentTapped), for: .touchUpInside)
        for v in [tagLabel, titleLabel, artistLabel] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }

        // 歌词（点击歌名切换显隐）
        lyricScroll.alpha = 0
        lyricScroll.isUserInteractionEnabled = false
        lyricScroll.translatesAutoresizingMaskIntoConstraints = false
        lyricStack.axis = .vertical
        lyricStack.alignment = .center
        lyricStack.spacing = 14
        lyricStack.translatesAutoresizingMaskIntoConstraints = false
        lyricScroll.addSubview(lyricStack)
        view.addSubview(lyricScroll)

        // 进度
        progress.minimumValue = 0
        progress.maximumValue = 1
        progress.isContinuous = false
        progress.minimumTrackTintColor = .white
        progress.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
        progress.setThumbImage(thumbImage(), for: .normal)
        progress.addTarget(self, action: #selector(progressChanged), for: .valueChanged)
        progress.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(progress)

        timeLabel.text = "0:00 / 0:00"
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = Theme2.Player.faint
        qualityLabel.text = "极高音质 · 清澈人声"
        qualityLabel.font = .systemFont(ofSize: 11, weight: .regular)
        qualityLabel.textColor = Theme2.Player.faint
        qualityLabel.textAlignment = .center
        for v in [timeLabel, qualityLabel] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }

        // 控制
        loopBtn.setImage(UIImage(systemName: "repeat"), for: .normal)
        prevBtn.setImage(UIImage(systemName: "backward.fill"), for: .normal)
        playBtn.setImage(UIImage(systemName: "pause.fill"), for: .normal)
        nextBtn.setImage(UIImage(systemName: "forward.fill"), for: .normal)
        listBtn.setImage(UIImage(systemName: "list.bullet"), for: .normal)
        for b in [loopBtn, prevBtn, playBtn, nextBtn, listBtn] {
            b.tintColor = Theme2.Player.text
            b.translatesAutoresizingMaskIntoConstraints = false
        }
        playBtn.backgroundColor = .white
        playBtn.layer.cornerRadius = 33
        playBtn.tintColor = Theme2.Player.bottom
        playBtn.imageView?.contentMode = .scaleAspectFit
        playBtn.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        prevBtn.addTarget(self, action: #selector(prevTapped), for: .touchUpInside)
        nextBtn.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        listBtn.addTarget(self, action: #selector(listTapped), for: .touchUpInside)
        refreshBtn.addTarget(self, action: #selector(pullToRefresh), for: .touchUpInside)

        // 工具栏
        toolDevice.setImage(UIImage(systemName: "rectangle.portrait"), for: .normal)
        toolFx.setImage(UIImage(systemName: "lightbulb"), for: .normal)
        toolQuality.setImage(UIImage(systemName: "waveform"), for: .normal)
        toolInfo.setImage(UIImage(systemName: "info.circle"), for: .normal)
        for b in [toolDevice, toolFx, toolQuality, toolInfo] {
            b.tintColor = Theme2.Player.faint
            b.translatesAutoresizingMaskIntoConstraints = false
            b.addTarget(self, action: #selector(toolTapped(_:)), for: .touchUpInside)
        }
        toolFx.tag = 1

        // 麦克风进唱
        micFab.setImage(UIImage(systemName: "mic.fill"), for: .normal)
        micFab.tintColor = .white
        micFab.backgroundColor = Theme2.violet
        micFab.layer.cornerRadius = 28
        micFab.layer.shadowColor = Theme2.violet.cgColor
        micFab.layer.shadowOpacity = 0.5
        micFab.layer.shadowRadius = 12
        micFab.layer.shadowOffset = CGSize(width: 0, height: 6)
        micFab.translatesAutoresizingMaskIntoConstraints = false
        micFab.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        view.addSubview(micFab)

        let controls = UIStackView(arrangedSubviews: [loopBtn, prevBtn, playBtn, nextBtn, listBtn])
        controls.axis = .horizontal; controls.alignment = .center; controls.distribution = .equalSpacing
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)

        let tools = UIStackView(arrangedSubviews: [toolDevice, toolFx, toolQuality, toolInfo])
        tools.axis = .horizontal; tools.alignment = .center; tools.distribution = .equalSpacing
        tools.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tools)

        let actions = UIStackView(arrangedSubviews: [favBtn, commentBtn, downloadBtn])
        actions.axis = .horizontal; actions.spacing = 36; actions.alignment = .center
        actions.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(actions)

        let H = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            glow.topAnchor.constraint(equalTo: view.topAnchor, constant: -60),
            glow.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            glow.widthAnchor.constraint(equalToConstant: 340), glow.heightAnchor.constraint(equalToConstant: 340),

            downChevron.topAnchor.constraint(equalTo: H.topAnchor, constant: 8),
            downChevron.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 22),
            downChevron.widthAnchor.constraint(equalToConstant: 18), downChevron.heightAnchor.constraint(equalToConstant: 18),
            topTitle.topAnchor.constraint(equalTo: H.topAnchor, constant: 8),
            topTitle.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            refreshBtn.topAnchor.constraint(equalTo: H.topAnchor, constant: 6),
            refreshBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            loadingLabel.topAnchor.constraint(equalTo: H.topAnchor, constant: 44),
            loadingLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            tonearm.topAnchor.constraint(equalTo: H.topAnchor, constant: 40),
            tonearm.centerXAnchor.constraint(equalTo: view.centerXAnchor, constant: -46),
            tonearm.widthAnchor.constraint(equalToConstant: 40), tonearm.heightAnchor.constraint(equalToConstant: 120),

            vinyl.topAnchor.constraint(equalTo: H.topAnchor, constant: 72),
            vinyl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            vinyl.widthAnchor.constraint(equalToConstant: 300), vinyl.heightAnchor.constraint(equalToConstant: 300),
            vinylLabel.centerXAnchor.constraint(equalTo: vinyl.centerXAnchor),
            vinylLabel.centerYAnchor.constraint(equalTo: vinyl.centerYAnchor),
            vinylLabel.widthAnchor.constraint(equalToConstant: 184), vinylLabel.heightAnchor.constraint(equalToConstant: 184),

            tagLabel.topAnchor.constraint(equalTo: vinyl.bottomAnchor, constant: 14),
            tagLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            titleLabel.topAnchor.constraint(equalTo: tagLabel.bottomAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 30),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -30),
            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            artistLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            actions.topAnchor.constraint(equalTo: artistLabel.bottomAnchor, constant: 14),
            actions.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            lyricScroll.topAnchor.constraint(equalTo: H.topAnchor, constant: 90),
            lyricScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            lyricScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            lyricScroll.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -70),
            lyricStack.topAnchor.constraint(equalTo: lyricScroll.topAnchor, constant: 90),
            lyricStack.leadingAnchor.constraint(equalTo: lyricScroll.leadingAnchor),
            lyricStack.trailingAnchor.constraint(equalTo: lyricScroll.trailingAnchor),
            lyricStack.bottomAnchor.constraint(equalTo: lyricScroll.bottomAnchor),
            lyricStack.widthAnchor.constraint(equalTo: lyricScroll.widthAnchor),

            progress.topAnchor.constraint(equalTo: actions.bottomAnchor, constant: 22),
            progress.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            progress.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            timeLabel.topAnchor.constraint(equalTo: progress.bottomAnchor, constant: 6),
            timeLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            timeLabel.widthAnchor.constraint(equalToConstant: 46),
            qualityLabel.topAnchor.constraint(equalTo: progress.bottomAnchor, constant: 6),
            qualityLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            timeLabel.trailingAnchor.constraint(equalTo: qualityLabel.leadingAnchor, constant: -8),

            controls.topAnchor.constraint(equalTo: progress.bottomAnchor, constant: 26),
            controls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            controls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            playBtn.widthAnchor.constraint(equalToConstant: 66), playBtn.heightAnchor.constraint(equalToConstant: 66),
            prevBtn.widthAnchor.constraint(equalToConstant: 32), nextBtn.widthAnchor.constraint(equalToConstant: 32),

            tools.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 18),
            tools.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            tools.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            tools.bottomAnchor.constraint(lessThanOrEqualTo: H.bottomAnchor, constant: -24),

            micFab.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            micFab.bottomAnchor.constraint(equalTo: H.bottomAnchor, constant: -28),
            micFab.widthAnchor.constraint(equalToConstant: 56), micFab.heightAnchor.constraint(equalToConstant: 56)
        ])
        refreshFavIcon(); updateDownloadIcon()
    }

    private func diskImage() -> UIImage {
        let s = CGSize(width: 300, height: 300)
        return UIGraphicsImageRenderer(size: s).image { ctx in
            UIColor(white: 0.06, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: s))
            for i in stride(from: 8, to: 148, by: 4) {
                UIColor(white: 0.12, alpha: 1).setStroke()
                let p = UIBezierPath(arcCenter: CGPoint(x: 150, y: 150), radius: CGFloat(i),
                                     startAngle: 0, endAngle: .pi * 2, clockwise: true)
                p.lineWidth = 1; p.stroke()
            }
        }
    }
    private func thumbImage() -> UIImage {
        return UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).image { ctx in
            UIColor.white.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 12, height: 12))
        }
    }

    // MARK: - 加载
    private func load() {
        loadToken += 1
        let token = loadToken
        loadingLabel.isHidden = false
        media.prepare(song: song, preferAcc: !listeningOriginal,
            progress: { [weak self] label, p in
                DispatchQueue.main.async {
                    guard let self = self, token == self.loadToken else { return }
                    self.loadingLabel.text = String(format: "正在准备 %@ %.0f%%", label, p * 100)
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
                        self.buildLyrics()
                        self.startPlayers(acc: ps.accLocal, orig: ps.origLocal)
                        self.npc.artwork(for: self.song, remoteURL: nil) { [weak self] img in
                            guard let self = self, let img = img else { return }
                            self.coverImage.image = img
                            self.vinylLabel.image = img
                            self.glow.backgroundColor = img.averageColor()?.withAlphaComponent(0.18)
                        }
                        self.showNowPlaying(elapsed: 0, playing: true)
                    }
                }
            }
    }

    private func buildLyrics() {
        lyricLabels.removeAll()
        lyricStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for l in lines {
            let lab = UILabel()
            lab.text = l.text
            lab.font = .systemFont(ofSize: 15, weight: .regular)
            lab.textColor = UIColor.white.withAlphaComponent(0.35)
            lab.textAlignment = .center
            lab.numberOfLines = 1
            lyricLabels.append(lab)
            lyricStack.addArrangedSubview(lab)
        }
    }

    private func startPlayers(acc: URL?, orig: URL?) {
        origPlayer = makePlayer(orig)
        accPlayer = makePlayer(acc)
        if origPlayer == nil { listeningOriginal = false }
        let p = currentPlayer()
        p?.volume = 1.0
        p?.play()
        setPlayIcon(playing: true)
        progress.maximumValue = Float(max(p?.duration ?? 1, 1))
        startTimer()
        startVinylSpin()
    }
    private func makePlayer(_ url: URL?) -> AVAudioPlayer? {
        guard let url = url else { return nil }
        do { let p = try AVAudioPlayer(contentsOf: url); p.delegate = self; p.prepareToPlay(); return p }
        catch { return nil }
    }
    private func currentPlayer() -> AVAudioPlayer? { listeningOriginal ? origPlayer : accPlayer }

    // MARK: - 播放控制
    @objc private func togglePlay() {
        guard let p = currentPlayer() else { return }
        if p.isPlaying { p.pause(); setPlayIcon(playing: false); stopVinylSpin() }
        else { p.play(); setPlayIcon(playing: true); startVinylSpin() }
        showNowPlaying(elapsed: p.currentTime, playing: p.isPlaying)
    }
    @objc private func prevTapped() {
        if let i = queue.firstIndex(where: { $0.id == song.id }), i > 0 { switchTo(queue[i - 1]); return }
        currentPlayer()?.currentTime = 0
    }
    @objc private func nextTapped() {
        if let i = queue.firstIndex(where: { $0.id == song.id }), i + 1 < queue.count { switchTo(queue[i + 1]); return }
        showShortToast("已经是最后一首")
    }
    private func switchTo(_ s: Song) {
        let vc = ListeningViewController(song: s, queue: queue)
        navigationController?.setViewControllers(
            (navigationController?.viewControllers.filter { !($0 is ListeningViewController) } ?? []) + [vc], animated: false)
    }
    @objc private func progressChanged() {
        guard let p = currentPlayer() else { return }
        p.currentTime = TimeInterval(progress.value)
        updateLyrics(at: p.currentTime)
        showNowPlaying(elapsed: p.currentTime, playing: p.isPlaying)
    }
    @objc private func toggleLyric() {
        lyricMode.toggle()
        UIView.animate(withDuration: 0.25) {
            self.lyricScroll.alpha = self.lyricMode ? 1 : 0
            self.lyricScroll.isUserInteractionEnabled = self.lyricMode
            self.vinyl.alpha = self.lyricMode ? 0.15 : 1
            self.vinylLabel.alpha = self.lyricMode ? 0.15 : 1
            self.tonearm.alpha = self.lyricMode ? 0 : 1
            self.tagLabel.alpha = self.lyricMode ? 0 : 1
        }
    }
    @objc private func listTapped() { showShortToast("队列共 \(queue.count) 首（上下首切换）") }
    @objc private func pullToRefresh() { load() }
    @objc private func commentTapped() { showShortToast("评论功能待开放") }
    @objc private func toolTapped(_ b: UIButton) {
        if b.tag == 1 { micTapped(); return }
        showShortToast("音效设置请在演唱页调音抽屉里调整")
    }

    // MARK: - 操作
    @objc private func micTapped() {
        navigationController?.pushViewController(PlayerViewController(song: song, forceOriginal: false), animated: true)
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
        showShortToast(pinned ? "已移出本地音乐" : "已下载整包，离线可听可唱")
    }

    // MARK: - 远程 / Now Playing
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
    @objc private func remotePause() { currentPlayer()?.pause(); setPlayIcon(playing: false); stopVinylSpin() }
    @objc private func remoteResume() { currentPlayer()?.play(); setPlayIcon(playing: true); startVinylSpin() }
    @objc private func remoteNext() { nextTapped() }
    @objc private func remotePrev() { prevTapped() }
    @objc private func remoteSeek(_ n: Notification) {
        guard let t = n.userInfo?["time"] as? TimeInterval else { return }
        currentPlayer()?.currentTime = t
        updateLyrics(at: t)
    }
    private func showNowPlaying(elapsed: TimeInterval, playing: Bool) {
        npc.show(song: song, elapsed: elapsed, duration: currentPlayer()?.duration ?? 0,
                 isPlaying: playing, artwork: vinylLabel.image)
    }

    // MARK: - 定时器 / 歌词 / 唱片
    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private func tick() {
        guard let p = currentPlayer() else { return }
        if !progress.isTracking { progress.value = Float(p.currentTime) }
        let d = Int(p.duration); let c = Int(p.currentTime)
        timeLabel.text = String(format: "%d:%02d", c / 60, c % 60) + " / " + String(format: "%d:%02d", d / 60, d % 60)
        updateLyrics(at: p.currentTime)
        npc.update(elapsed: p.currentTime, duration: p.duration, isPlaying: p.isPlaying)
    }
    private func updateLyrics(at t: TimeInterval) {
        guard !lines.isEmpty else { return }
        var idx = 0
        for (i, l) in lines.enumerated() where l.time <= t { idx = i }
        guard idx != activeIndex else { return }
        activeIndex = idx
        for (i, lab) in lyricLabels.enumerated() {
            let on = i == idx
            lab.font = .systemFont(ofSize: on ? 19 : 15, weight: on ? .semibold : .regular)
            lab.textColor = on ? .white : UIColor.white.withAlphaComponent(0.35)
        }
        if lyricMode, idx < lyricLabels.count {
            let lab = lyricLabels[idx]
            let target = CGPoint(x: 0, y: lab.frame.minY - lyricScroll.bounds.height / 2 + lab.frame.height / 2)
            lyricScroll.setContentOffset(target, animated: true)
        }
    }
    private func startVinylSpin() {
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.toValue = NSNumber(value: Double.pi * 2)
        anim.duration = 12
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        vinyl.layer.add(anim, forKey: "spin")
    }
    private func stopVinylSpin() { vinyl.layer.removeAnimation(forKey: "spin") }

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
        playBtn.setImage(UIImage(systemName: playing ? "pause.fill" : "play.fill"), for: .normal)
    }
    private func refreshFavIcon() {
        let on = FavStore.shared.isFav(song)
        favBtn.tintColor = on ? Theme2.Player.accentRed : Theme2.Player.text
        favBtn.setImage(UIImage(systemName: on ? "heart.fill" : "heart"), for: .normal)
    }
    private func updateDownloadIcon() {
        let on = media.isPinned(song: song)
        downloadBtn.tintColor = on ? Theme2.violetLt : Theme2.Player.text
    }
    private func showShortToast(_ text: String) {
        let l = UILabel()
        l.text = text; l.textColor = .white
        l.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textAlignment = .center
        l.layer.cornerRadius = 16; l.clipsToBounds = true
        l.frame = CGRect(x: 0, y: 0, width: 260, height: 40)
        l.center = CGPoint(x: view.center.x, y: view.bounds.height - 120)
        view.addSubview(l)
        UIView.animate(withDuration: 0.25, animations: { l.alpha = 1 }) { _ in
            UIView.animate(withDuration: 0.4, delay: 1.4, options: .curveEaseOut, animations: { l.alpha = 0 }) { _ in l.removeFromSuperview() }
        }
    }
}

// MARK: - UIImage 平均色（氛围光）
extension UIImage {
    func averageColor() -> UIColor? {
        guard let cg = cgImage else { return nil }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                 bytesPerRow: 0, space: space,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = ctx.data else { return nil }
        let p = data.assumingMemoryBound(to: UInt8.self)
        return UIColor(red: CGFloat(p[0]) / 255, green: CGFloat(p[1]) / 255,
                       blue: CGFloat(p[2]) / 255, alpha: 1)
    }
}
