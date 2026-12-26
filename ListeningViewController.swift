import UIKit
import AVFoundation

/// 听歌页（Melody · 参考网易云蓝调）：黑胶唱片 + 唱针 + 蓝色氛围 + 逐句歌词
/// 听为主：默认原唱，可切伴奏；右下角麦克风一键进唱
final class ListeningViewController: UIViewController, AVAudioPlayerDelegate {

    private let song: Song
    private var queue: [Song] = []
    /// 歌单页进入时开启：某首歌服务端无资源时自动跳到下一首可播的
    private var autoSkipOnFailure = false
    /// 本次自动跳过的次数，防止整张歌单都不可播时无限重建页面
    private var skipAttempts = 0

    private let api = MusicAPI()
    private let media = MediaStore.shared
    private let npc = NowPlayingCenter.shared
    private let store = AudioPlaybackStore.shared

    private var source: SongSources?
    private var origPlayer: AVAudioPlayer?
    private var accPlayer: AVAudioPlayer?
    private var listeningOriginal = true
    private var lines: [LyricLine] = []
    private var activeIndex = -1
    private var timer: Timer?
    private var loadToken = 0
    private var lyricMode = true   // 听歌默认显示实时滚动歌词
    private var lyricTopInset: NSLayoutConstraint?
    private var lyricBottomInset: NSLayoutConstraint?
    private var didInitialLyricScroll = false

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
    /// 演唱麦克风按钮（点进 K 歌页）
    private let singBtn = UIButton(type: .system)

    private let progress = UISlider()
    private let timeLabel = UILabel()
    private let qualityLabel = UILabel()
    private let prevBtn = UIButton(type: .system)
    private let playBtn = UIButton(type: .system)
    private let nextBtn = UIButton(type: .system)
    private let listBtn = UIButton(type: .system)
    private let loopBtn = UIButton(type: .system)

    private let lyricScroll = UIScrollView()
    private let lyricStack = UIStackView()
    private var lyricLabels: [UILabel] = []

    // 播放模式：顺序 / 单曲循环 / 随机（本页管理，切歌时传给下一页）
    private enum PlayMode: Int { case sequence = 0, single = 1, shuffle = 2 }
    private var playMode: PlayMode {
        get { PlayMode(rawValue: UserDefaults.standard.integer(forKey: "melody.playMode")) ?? .sequence }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "melody.playMode") }
    }

    private let loadingLabel = UILabel()
    private let topTitle = UILabel()
    private let backBtn = UIButton(type: .system)
    private let refreshBtn = UIButton(type: .system)

    init(song: Song, queue: [Song] = [], autoSkipOnFailure: Bool = false, skipAttempts: Int = 0) {
        self.song = song
        self.queue = queue.isEmpty ? [song] : queue
        self.autoSkipOnFailure = autoSkipOnFailure
        self.skipAttempts = skipAttempts
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        hidesBottomBarWhenPushed = true   // 点歌/听歌二级页隐藏底部功能栏，仅保留左上角返回键
        view.backgroundColor = Theme2.Player.bottom
        buildUI()
        applyLyricMode(animated: false)
        load()
        registerRemote()
        NotificationCenter.default.addObserver(self, selector: #selector(onPlaybackStateChanged),
                                               name: .audioPlaybackStateChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(onTrackFinished),
                                               name: .singingTrackFinished, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        bgGradient.frame = view.bounds
        vinyl.layer.cornerRadius = vinyl.bounds.width / 2
        // 歌词区上下留半个屏高，保证第一句/最后一句也能滚到正中
        let inset = max(120, lyricScroll.bounds.height / 2 - 30)
        if let t = lyricTopInset, abs(t.constant - inset) > 2 {
            t.constant = inset
            if let b = lyricBottomInset { b.constant = -inset }
            lyricScroll.layoutIfNeeded()
        }
    }

    /// 全屏深色听歌页：状态栏用浅色文字，避免被默认深色文字吞掉
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 离开听歌页时恢复导航栏，保证其它页面（如 K 歌页）正常显示返回栏
        navigationController?.setNavigationBarHidden(false, animated: animated)
        // 只停本页 UI 定时器；播放器由 AudioPlaybackStore 单例托管，退页后继续后台播放
        timer?.invalidate(); timer = nil
        // 退页后同步根控制器右上角的小光碟指示
        NotificationCenter.default.post(name: .audioPlaybackStateChanged, object: nil)
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 听歌页拉至屏幕最高点：隐藏系统导航栏（含大标题留白），让页面顶到状态栏，
        // 左上角返回键作为自定义按钮覆盖在深色听歌界面内部
        navigationItem.largeTitleDisplayMode = .never
        navigationController?.setNavigationBarHidden(true, animated: animated)
        // 从别页返回时，若单例里仍有正在播放的同一首歌，恢复 UI 定时器同步进度
        if store.currentPlayer?.isPlaying == true, store.song?.id == song.id {
            startTimer()
            updateLyrics(at: store.currentPlayer?.currentTime ?? 0)
        }
    }
    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func onPlaybackStateChanged() {
        guard isViewLoaded else { return }
        setPlayIcon(playing: store.isPlaying)
        if store.isPlaying { startVinylSpin() } else { stopVinylSpin() }
        showNowPlaying(elapsed: store.currentTime, playing: store.isPlaying)
    }

    // MARK: - UI
    private func buildUI() {
        view.layer.insertSublayer(bgGradient, at: 0)
        bgGradient.colors = [Theme2.Player.top.cgColor, Theme2.Player.mid.cgColor, Theme2.Player.bottom.cgColor]
        bgGradient.locations = [0, 0.42, 1]

        glow.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        glow.layer.cornerRadius = 150
        glow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glow)

        // 顶部：左上角返回键直接嵌在深色听歌界面内（不再浮在白色系统导航栏上）
        var bc = UIButton.Configuration.plain()
        bc.image = UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold))
        bc.baseForegroundColor = Theme2.Player.text
        bc.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        backBtn.configuration = bc
        backBtn.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        topTitle.text = "正在播放"
        topTitle.font = .systemFont(ofSize: 14, weight: .medium)
        topTitle.textColor = Theme2.Player.text
        var rc = UIButton.Configuration.plain()
        rc.image = UIImage(systemName: "arrow.clockwise")
        rc.baseForegroundColor = Theme2.Player.text
        refreshBtn.configuration = rc
        refreshBtn.addTarget(self, action: #selector(pullToRefresh), for: .touchUpInside)
        // 纯净播放页：去掉「私人推荐」刷新/推荐入口
        refreshBtn.isHidden = true
        for v in [backBtn, topTitle, refreshBtn] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }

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
        vinylLabel.layer.cornerRadius = 86
        vinylLabel.clipsToBounds = true
        // 无封面时保持透明，露出纯黑胶纹理，不显示首字占位图
        vinylLabel.backgroundColor = .clear
        vinylLabel.image = nil
        vinylLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vinylLabel)
        // 黑胶可点：歌词模式下点黑胶切回唱片视图，唱片模式下点黑胶切到歌词
        for disk in [vinyl, vinylLabel] {
            disk.isUserInteractionEnabled = true
            disk.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleLyric)))
        }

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
        // 纯净播放页：不显示「Melody · 推荐」标签
        tagLabel.isHidden = true
        tagLabel.text = "  Melody  ·  推荐  "
        tagLabel.font = .systemFont(ofSize: 11, weight: .medium)
        tagLabel.textColor = Theme2.Player.sub
        tagLabel.layer.borderWidth = 1
        tagLabel.layer.borderColor = Theme2.Player.faint.cgColor
        tagLabel.layer.cornerRadius = 10
        tagLabel.textAlignment = .center

        titleLabel.text = song.title
        titleLabel.font = .systemFont(ofSize: 21, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.isUserInteractionEnabled = true
        titleLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleLyric)))

        artistLabel.text = song.artist.isEmpty ? "Melody" : song.artist
        artistLabel.font = .systemFont(ofSize: 13, weight: .regular)
        artistLabel.textColor = Theme2.Player.sub
        artistLabel.textAlignment = .center

        // 黑胶下方只保留「演唱麦克风」与「收藏爱心」两个图标，删掉评论/下载
        singBtn.setImage(UIImage(systemName: "mic.circle"), for: .normal)
        favBtn.setImage(UIImage(systemName: "heart"), for: .normal)
        for b in [singBtn, favBtn] {
            b.tintColor = Theme2.Player.text
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 44).isActive = true
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true
            b.imageView?.contentMode = .scaleAspectFit
        }
        singBtn.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        favBtn.addTarget(self, action: #selector(favTapped), for: .touchUpInside)
        for v in [tagLabel, titleLabel, artistLabel] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }

        // 歌词（默认显示，点歌名或黑胶可切回唱片视图）
        lyricScroll.alpha = 1
        lyricScroll.isUserInteractionEnabled = true
        lyricScroll.showsVerticalScrollIndicator = false
        lyricScroll.translatesAutoresizingMaskIntoConstraints = false
        lyricStack.axis = .vertical
        lyricStack.alignment = .center
        lyricStack.spacing = 14
        lyricStack.translatesAutoresizingMaskIntoConstraints = false
        lyricScroll.addSubview(lyricStack)
        view.addSubview(lyricScroll)
        // 歌词区不整区加 tap：点某句会跳到该句时间（lyricLineTapped），
        // 切换唱片/歌词视图走点歌名或点黑胶，避免两种手势互相干扰。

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
        loopBtn.addTarget(self, action: #selector(loopTapped), for: .touchUpInside)
        prevBtn.setImage(UIImage(systemName: "backward.fill"), for: .normal)
        playBtn.setImage(UIImage(systemName: "pause.fill"), for: .normal)
        nextBtn.setImage(UIImage(systemName: "forward.fill"), for: .normal)
        listBtn.setImage(UIImage(systemName: "list.bullet"), for: .normal)
        for b in [loopBtn, prevBtn, playBtn, nextBtn, listBtn] {
            b.tintColor = Theme2.Player.text
            b.translatesAutoresizingMaskIntoConstraints = false
        }
        refreshLoopIcon()  // 放在统一 tint 之后，保留单曲/随机模式的高亮色
        playBtn.backgroundColor = .white
        playBtn.layer.cornerRadius = 33
        playBtn.tintColor = Theme2.Player.bottom
        playBtn.imageView?.contentMode = .scaleAspectFit
        playBtn.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        prevBtn.addTarget(self, action: #selector(prevTapped), for: .touchUpInside)
        nextBtn.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        listBtn.addTarget(self, action: #selector(listTapped), for: .touchUpInside)
        refreshBtn.addTarget(self, action: #selector(pullToRefresh), for: .touchUpInside)

        // 播放控制栏（最右 listBtn 点开歌曲列表）
        let controls = UIStackView(arrangedSubviews: [loopBtn, prevBtn, playBtn, nextBtn, listBtn])
        controls.axis = .horizontal; controls.alignment = .center; controls.distribution = .equalSpacing
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)

        // 演唱 + 收藏两个图标
        let actions = UIStackView(arrangedSubviews: [singBtn, favBtn])
        actions.axis = .horizontal; actions.spacing = 48; actions.alignment = .center
        actions.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(actions)

        let H = view.safeAreaLayoutGuide
        let topInset = lyricStack.topAnchor.constraint(equalTo: lyricScroll.contentLayoutGuide.topAnchor, constant: 90)
        let bottomInset = lyricStack.bottomAnchor.constraint(equalTo: lyricScroll.contentLayoutGuide.bottomAnchor, constant: -90)
        lyricTopInset = topInset
        lyricBottomInset = bottomInset
        NSLayoutConstraint.activate([
            glow.topAnchor.constraint(equalTo: view.topAnchor, constant: -60),
            glow.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            glow.widthAnchor.constraint(equalToConstant: 340), glow.heightAnchor.constraint(equalToConstant: 340),

            backBtn.topAnchor.constraint(equalTo: H.topAnchor, constant: -4),
            backBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            backBtn.widthAnchor.constraint(equalToConstant: 44), backBtn.heightAnchor.constraint(equalToConstant: 44),
            topTitle.topAnchor.constraint(equalTo: H.topAnchor, constant: 8),
            topTitle.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            refreshBtn.topAnchor.constraint(equalTo: H.topAnchor, constant: 6),
            refreshBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            // 歌名 + 歌手移到顶部居中完整显示（原来在黑胶下方，被 numberOfLines 压缩成半行）
            titleLabel.topAnchor.constraint(equalTo: topTitle.bottomAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 40),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -40),
            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            artistLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            loadingLabel.topAnchor.constraint(equalTo: artistLabel.bottomAnchor, constant: 8),
            loadingLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            tonearm.topAnchor.constraint(equalTo: artistLabel.bottomAnchor, constant: 24),
            tonearm.centerXAnchor.constraint(equalTo: view.centerXAnchor, constant: -46),
            tonearm.widthAnchor.constraint(equalToConstant: 40), tonearm.heightAnchor.constraint(equalToConstant: 110),

            vinyl.topAnchor.constraint(equalTo: artistLabel.bottomAnchor, constant: 42),
            vinyl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            vinyl.widthAnchor.constraint(equalToConstant: 280), vinyl.heightAnchor.constraint(equalToConstant: 280),
            vinylLabel.centerXAnchor.constraint(equalTo: vinyl.centerXAnchor),
            vinylLabel.centerYAnchor.constraint(equalTo: vinyl.centerYAnchor),
            vinylLabel.widthAnchor.constraint(equalToConstant: 172), vinylLabel.heightAnchor.constraint(equalToConstant: 172),

            tagLabel.topAnchor.constraint(equalTo: vinyl.bottomAnchor, constant: 12),
            tagLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            actions.topAnchor.constraint(equalTo: tagLabel.bottomAnchor, constant: 14),
            actions.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            // 歌词区从黑胶顶部开始，避开顶部歌名/歌手，保证标题始终可见
            lyricScroll.topAnchor.constraint(equalTo: vinyl.topAnchor),
            lyricScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            lyricScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            lyricScroll.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -70),
            // 歌词 stack 必须绑 contentLayoutGuide 才能撑开 contentSize 实现滚动；
            // 之前绑 scroll 的 frame，contentSize 永远等于可见高度，所以滚不动。
            topInset,
            lyricStack.leadingAnchor.constraint(equalTo: lyricScroll.contentLayoutGuide.leadingAnchor),
            lyricStack.trailingAnchor.constraint(equalTo: lyricScroll.contentLayoutGuide.trailingAnchor),
            bottomInset,
            lyricStack.widthAnchor.constraint(equalTo: lyricScroll.frameLayoutGuide.widthAnchor),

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

            controls.bottomAnchor.constraint(lessThanOrEqualTo: H.bottomAnchor, constant: -34)
        ])
        refreshFavIcon()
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
                        // 歌单模式：这首歌服务端无资源，自动跳到下一首可播的（最多尝试整张歌单）
                        if self.autoSkipOnFailure, self.skipAttempts < self.queue.count {
                            self.advanceOnFailure()
                        } else {
                            self.loadingLabel.isHidden = false
                            self.loadingLabel.text = "这首歌暂时无法播放：\(err.localizedDescription)"
                        }
                    case .success(let ps):
                        self.source = ps.sources
                        self.lines = LRC.parse(ps.sources.lyric)
                        self.buildLyrics()
                        self.startPlayers(acc: ps.accLocal, orig: ps.origLocal)
                        // 真实专辑封面：先查 /api/play 的 cover 字段，再取图；之前传 nil 导致永远显示占位图
                        self.loadRealCover(ps: ps)
                        self.showNowPlaying(elapsed: 0, playing: true)
                    }
                }
            }
    }

    /// 加载真实专辑封面：优先用歌单自带的 cover 直链，其次向服务端 /api/play 查询。
    /// 取不到封面时不显示首字占位图，中间保持纯黑胶纹理（用户不希望看到单个首字）。
    private func loadRealCover(ps: PreparedSong) {
        let token = loadToken
        // 优先用歌曲自带的封面直链（extra/netease/mine 歌单带 cover）
        let direct = song.cover.isEmpty ? nil : song.cover
        let applyImage: (UIImage) -> Void = { [weak self] img in
            guard let self = self, token == self.loadToken else { return }
            DispatchQueue.main.async {
                self.coverImage.image = img
                self.vinylLabel.image = img
                self.glow.backgroundColor = img.averageColor()?.withAlphaComponent(0.18)
                self.showNowPlaying(elapsed: self.currentPlayer()?.currentTime ?? 0,
                                    playing: self.currentPlayer()?.isPlaying ?? false)
            }
        }
        if let direct = direct, let url = URL(string: direct.hasPrefix("http") ? direct : ServerConfig.base + direct) {
            URLSession.shared.dataTask(with: url) { data, _, _ in
                guard let d = data, let img = UIImage(data: d) else { return }
                applyImage(img)
            }.resume()
            return
        }
        api.coverURL(title: self.song.title, artist: self.song.artist, songId: self.song.id) { [weak self] raw in
            guard let self = self, token == self.loadToken, let raw = raw, !raw.isEmpty else { return }
            let full = raw.hasPrefix("http") ? raw : ServerConfig.base + (raw.hasPrefix("/") ? raw : "/" + raw)
            guard let url = URL(string: full) else { return }
            URLSession.shared.dataTask(with: url) { data, _, _ in
                guard let d = data, let img = UIImage(data: d) else { return }
                applyImage(img)
            }.resume()
        }
    }

    private func buildLyrics() {
        lyricLabels.removeAll()
        lyricStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if lines.isEmpty {
            // 服务端部分歌曲（如李志、Live 现场）没有逐句歌词，给出友好提示而不是空白
            let tip = UILabel()
            tip.text = "这首歌暂无逐句歌词\n\n先专心听歌吧 ♫"
            tip.font = .systemFont(ofSize: 15, weight: .regular)
            tip.textColor = UIColor.white.withAlphaComponent(0.5)
            tip.textAlignment = .center
            tip.numberOfLines = 0
            lyricStack.addArrangedSubview(tip)
            activeIndex = -1
            didInitialLyricScroll = false
            return
        }
        for (i, l) in lines.enumerated() {
            let lab = UILabel()
            lab.text = l.text
            lab.font = .systemFont(ofSize: 15, weight: .regular)
            lab.textColor = UIColor.white.withAlphaComponent(0.35)
            lab.textAlignment = .center
            lab.numberOfLines = 1
            lab.isUserInteractionEnabled = true
            lab.tag = i
            lab.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(lyricLineTapped(_:))))
            lyricLabels.append(lab)
            lyricStack.addArrangedSubview(lab)
        }
        activeIndex = -1
        didInitialLyricScroll = false
        // 首屏即高亮当前句并滚到正中
        if lyricMode { updateLyrics(at: currentPlayer()?.currentTime ?? 0) }
    }

    /// 点某句歌词 → 跳到该句时间并高亮
    @objc private func lyricLineTapped(_ g: UITapGestureRecognizer) {
        guard let idx = g.view?.tag, idx < lines.count else { return }
        let t = lines[idx].time
        currentPlayer()?.currentTime = t
        progress.value = Float(t)
        updateLyrics(at: t)
        showNowPlaying(elapsed: t, playing: currentPlayer()?.isPlaying ?? false)
    }

    private func startPlayers(acc: URL?, orig: URL?) {
        origPlayer = makePlayer(orig)
        accPlayer = makePlayer(acc)
        if origPlayer == nil { listeningOriginal = false }
        let p = currentPlayer()
        p?.volume = 1.0
        p?.play()
        // 交给单例托管：退页/切 Tab 后播放器不被释放，音乐继续后台播放
        store.keep(orig: origPlayer, acc: accPlayer, song: song, queue: queue, preferOriginal: listeningOriginal)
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
    @objc private func togglePlay() { store.toggle() }

    /// 播放顺序按钮：顺序 → 单曲循环 → 随机，循环切换并持久化
    private func refreshLoopIcon() {
        let (icon, color): (String, UIColor) = {
            switch playMode {
            case .sequence: return ("repeat", Theme2.Player.text)
            case .single:   return ("repeat.1", Theme2.violetLt)
            case .shuffle:  return ("shuffle", Theme2.violetLt)
            }
        }()
        loopBtn.setImage(UIImage(systemName: icon), for: .normal)
        loopBtn.tintColor = color
    }
    @objc private func loopTapped() {
        let next: PlayMode
        switch playMode {
        case .sequence: next = .single
        case .single:   next = .shuffle
        case .shuffle:  next = .sequence
        }
        playMode = next
        refreshLoopIcon()
        let msg: String
        switch next {
        case .sequence: msg = "顺序播放"
        case .single:   msg = "单曲循环"
        case .shuffle:  msg = "随机播放"
        }
        showShortToast(msg)
    }

    /// 当前曲目自然播完：按播放模式决定循环 / 随机 / 顺序
    @objc private func onTrackFinished() {
        switch playMode {
        case .single:
            // 单曲循环：从头再播当前歌
            currentPlayer()?.currentTime = 0
            store.resume()
        case .shuffle:
            shuffleNext()
        case .sequence:
            if let i = queue.firstIndex(where: { $0.id == song.id }), i + 1 < queue.count {
                switchTo(queue[i + 1])
            } else {
                // 列表末尾：回到第一首，形成列表循环
                if let first = queue.first { switchTo(first) }
            }
        }
    }

    private func shuffleNext() {
        guard queue.count > 1 else {
            currentPlayer()?.currentTime = 0
            store.resume()
            return
        }
        var idx = Int.random(in: 0..<queue.count)
        if queue[idx].id == song.id { idx = (idx + 1) % queue.count }
        switchTo(queue[idx])
    }

    @objc private func prevTapped() {
        if let i = queue.firstIndex(where: { $0.id == song.id }), i > 0 { switchTo(queue[i - 1]); return }
        currentPlayer()?.currentTime = 0
    }
    @objc private func nextTapped() {
        if playMode == .shuffle { shuffleNext(); return }
        if let i = queue.firstIndex(where: { $0.id == song.id }), i + 1 < queue.count { switchTo(queue[i + 1]); return }
        showShortToast("已经是最后一首")
    }
    private func switchTo(_ s: Song) {
        let vc = ListeningViewController(song: s, queue: queue, autoSkipOnFailure: autoSkipOnFailure)
        navigationController?.setViewControllers(
            (navigationController?.viewControllers.filter { !($0 is ListeningViewController) } ?? []) + [vc], animated: false)
    }

    /// 服务端无资源时，按顺序跳到下一首歌继续尝试（自动跳过不可播的歌）
    private func advanceOnFailure() {
        guard let i = queue.firstIndex(where: { $0.id == song.id }) else {
            if let first = queue.first {
                let vc = ListeningViewController(song: first, queue: queue,
                                                 autoSkipOnFailure: true, skipAttempts: skipAttempts + 1)
                replaceWith(vc)
            }
            return
        }
        let nextIndex = (i + 1) % queue.count
        let vc = ListeningViewController(song: queue[nextIndex], queue: queue,
                                         autoSkipOnFailure: true, skipAttempts: skipAttempts + 1)
        replaceWith(vc)
    }
    private func replaceWith(_ vc: ListeningViewController) {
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
        applyLyricMode(animated: true)
    }

    /// 统一应用歌词/唱片视图切换（初始进入也走这里，保证初始值一致）
    private func applyLyricMode(animated: Bool) {
        let apply = {
            self.lyricScroll.alpha = self.lyricMode ? 1 : 0
            self.lyricScroll.isUserInteractionEnabled = self.lyricMode
            self.vinyl.alpha = self.lyricMode ? 0.18 : 1
            self.vinylLabel.alpha = self.lyricMode ? 0.18 : 1
            self.tonearm.alpha = self.lyricMode ? 0 : 1
            self.tagLabel.alpha = self.lyricMode ? 0 : 1
        }
        if animated { UIView.animate(withDuration: 0.25, animations: apply) }
        else { apply() }
        if lyricMode { updateLyrics(at: currentPlayer()?.currentTime ?? 0) }
    }
    /// 播放控制栏最右「列表」：弹出当前播放队列，点任意一首即切过去
    @objc private func listTapped() {
        let vc = QueueListViewController(songs: queue, currentID: song.id)
        vc.onPick = { [weak self, weak vc] picked in
            guard let self = self else { return }
            vc?.dismiss(animated: true) {
                self.navigationController?.pushViewController(
                    ListeningViewController(song: picked, queue: self.queue), animated: true)
            }
        }
        vc.modalPresentationStyle = .pageSheet
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(vc, animated: true)
    }
    @objc private func backTapped() {
        if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }
    @objc private func pullToRefresh() { load() }

    // MARK: - 操作
    @objc private func micTapped() {
        // 进演唱页前暂停听歌单例，避免演唱伴奏与听歌音频双份叠加
        store.pause()
        navigationController?.pushViewController(PlayerViewController(song: song, forceOriginal: false), animated: true)
    }
    @objc private func favTapped() {
        let added = FavStore.shared.toggleFav(song)
        refreshFavIcon()
        showShortToast(added ? "已加入我喜欢的" : "已取消收藏")
    }

    // MARK: - 远程 / Now Playing
    private func registerRemote() {
        NowPlayingCenter.shared.registerCommands()
        let nc = NotificationCenter.default
        // toggle/pause/resume/seek 由 AudioPlaybackStore 单例统一处理（退页后仍有效，避免双重响应）
        // 这里只保留上下首：切歌需要重建听歌页 UI
        nc.addObserver(self, selector: #selector(remoteNext), name: .singingNextTrack, object: nil)
        nc.addObserver(self, selector: #selector(remotePrev), name: .singingPrevTrack, object: nil)
    }
    @objc private func remoteNext() { nextTapped() }
    @objc private func remotePrev() { prevTapped() }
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
        let lineChanged = idx != activeIndex
        activeIndex = idx
        for (i, lab) in lyricLabels.enumerated() {
            guard i < lines.count else { return }
            let on = i == idx
            lab.font = .systemFont(ofSize: on ? 19 : 15, weight: on ? .semibold : .regular)
            lab.textColor = on ? .white : UIColor.white.withAlphaComponent(0.35)
            if on && !lines[i].words.isEmpty {
                // 逐字歌词：已唱到的字高亮白，未唱到的半透明，随播放进度实时刷新
                lab.attributedText = wordAttributedText(lines[i], at: t)
            } else {
                lab.attributedText = nil
                lab.text = lines[i].text
            }
        }
        if lineChanged && lyricMode, idx < lyricLabels.count {
            scrollLyricToActive(animated: didInitialLyricScroll)
            didInitialLyricScroll = true
        }
    }

    private func wordAttributedText(_ line: LyricLine, at t: TimeInterval) -> NSAttributedString {
        let font = UIFont.systemFont(ofSize: 19, weight: .semibold)
        let out = NSMutableAttributedString()
        for w in line.words {
            let sung = t >= w.time
            let color = sung ? UIColor.white : UIColor.white.withAlphaComponent(0.38)
            out.append(NSAttributedString(string: w.text, attributes: [
                .font: font, .foregroundColor: color
            ]))
        }
        return out
    }

    /// 当前句滚到歌词区正中（label 在 stack 里，convert 到 scroll 的 content 坐标）
    private func scrollLyricToActive(animated: Bool) {
        guard activeIndex >= 0, activeIndex < lyricLabels.count else { return }
        guard lyricScroll.bounds.height > 10 else { return }
        lyricScroll.layoutIfNeeded()
        let lab = lyricLabels[activeIndex]
        let centerInScroll = lab.convert(CGPoint(x: lab.bounds.midX, y: lab.bounds.midY), to: lyricScroll)
        let targetY = centerInScroll.y - lyricScroll.bounds.height / 2
        let maxY = max(0, lyricScroll.contentSize.height - lyricScroll.bounds.height)
        let clamped = max(0, min(maxY, targetY))
        if abs(lyricScroll.contentOffset.y - clamped) > 0.5 {
            lyricScroll.setContentOffset(CGPoint(x: 0, y: clamped), animated: animated)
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

// MARK: - 播放队列列表（听歌页最右「列表」点开）
private final class QueueListViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    var onPick: ((Song) -> Void)?
    private let songs: [Song]
    private let currentID: String
    private let table = UITableView(frame: .zero, style: .plain)
    private let header = UIView()
    private let titleLabel = UILabel()
    private let closeBtn = UIButton(type: .system)

    init(songs: [Song], currentID: String) {
        self.songs = songs
        self.currentID = currentID
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme2.bgDeep
        header.backgroundColor = Theme2.bgCard
        titleLabel.text = "播放列表 · \(songs.count) 首"
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = Theme2.textPrimary
        closeBtn.setTitle("关闭", for: .normal)
        closeBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        for v in [titleLabel, closeBtn] { v.translatesAutoresizingMaskIntoConstraints = false; header.addSubview(v) }

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = Theme2.bgDeep
        table.rowHeight = 58
        table.separatorColor = Theme2.glassBorder
        table.tableFooterView = UIView()
        table.register(UITableViewCell.self, forCellReuseIdentifier: "q")
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        view.addSubview(table)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 56),
            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            closeBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            table.topAnchor.constraint(equalTo: header.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    @objc private func closeTapped() { dismiss(animated: true) }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { songs.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "q", for: indexPath)
        Theme2.styleCell(cell)
        let s = songs[indexPath.row]
        var c = UIListContentConfiguration.subtitleCell()
        c.text = "\(indexPath.row + 1). \(s.title)"
        c.secondaryText = s.artist
        c.textProperties.color = s.id == currentID ? Theme2.violet : Theme2.textPrimary
        c.textProperties.font = .systemFont(ofSize: 15, weight: s.id == currentID ? .semibold : .regular)
        c.secondaryTextProperties.color = Theme2.textSecondary
        cell.contentConfiguration = c
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < songs.count else { return }
        onPick?(songs[indexPath.row])
    }
}
