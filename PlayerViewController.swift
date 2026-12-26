import UIKit
import AVFoundation
import Photos

/// 演唱页：伴奏/原唱切换 + 歌词逐行高亮 + 录音（倒计时/红点/电平）+ 句末评分 + 耳返开关/音量
final class PlayerViewController: UIViewController, AVAudioPlayerDelegate {

    private let song: Song
    private let api = MusicAPI()
    private let engine = RemoteIOEngine()
    private let recorder = VocalRecorder()          // 干轨：人声，供逐句重录
    private let mixRecorder = VocalRecorder()       // 成品轨：伴奏+人声，录完即成品
    private var decodedAcc: [Float]?                // 预解码伴奏 PCM（演唱时常驻内存）
    private var liveMixActive = false               // 实时混音是否真正生效（生效才静音系统播放器）
    private let scorer = ScoreEngine()

    // 顶部信息
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let sourceBadge = UILabel()     // 伴奏/原唱 标识
    private let scoreLabel = UILabel()      // 累计分

    // 歌词
    private let lyricScroll = UIScrollView()
    private let stackView = UIStackView()
    private var lines: [LyricLine] = []
    private var labels: [UILabel] = []
    private var bubbleLabels: [UILabel] = []   // 每句右侧分数气泡
    private var activeIndex = -1
    private var lastFilled = -1

    // 底部控制卡片
    private let card = UIView()
    private let timeLabel = UILabel()
    private let progressSlider = UISlider()
    private let playButton = UIButton(type: .system)
    private let sourceSwitch = UISegmentedControl(items: ["伴奏", "原唱"])
    private let singButton = UIButton(type: .system)
    private let recStatusLabel = UILabel()
    private let levelView = UIView()
    private let levelFill = UIView()
    private var levelWidth: NSLayoutConstraint?
    private let earbackLabel = UILabel()
    private let earbackSwitch = UISwitch()
    private let earbackVolumeLabel = UILabel()
    private let earbackVolumeSlider = UISlider()
    private let earbackVolumeValue = UILabel()

    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var didFinish = false

    // 录音状态
    private enum RecState { case idle, preroll, recording }
    private var recState: RecState = .idle
    private var currentTakeId: String?
    private let countdownOverlay = UILabel()
    private let skipIntroButton = UIButton(type: .system)

    // 演唱准备 / 前奏流程
    private var recorderStarted = false
    private var recStartOffset: TimeInterval = 0   // 人声录音从歌曲第几秒开始（前面补静音对齐）
    private var firstLineTime: TimeInterval = 0

    // 播放源
    private var preferAccompaniment = true
    private var forceOriginal: Bool
    private var currentSources: SongSources?
    private var currentLyricRaw: String = ""
    private var currentPlayedAcc = false
    private var loadToken = 0
    private let media = MediaStore.shared

    // 阶段六：实时音高线 / 音准打分 / 返听调音
    private let pitchTracker = PitchTracker()
    private var melody: Melody?
    private let pitchLine = PitchLineView()
    private let liveScoreLabel = UILabel()
    private let liveBar = UIProgressView(progressViewStyle: .bar)
    private let fxButton = UIButton(type: .system)
    private let videoButton = UIButton(type: .system)   // 录制视频入口（图1）
    private var videoSession: VideoRecordingSession?
    private var videoConfig = VocalChainConfig.default
    private var isVideoRecording = false
    private var wetOverride: Float?
    private var liveAccum: Float = 0
    private var liveCount: Int = 0

    // T1-3 导唱（原唱伴唱叠加轨）：伴奏为主时钟，原唱叠加进监听、不进录音
    private var guidePlayer: AVAudioPlayer?
    private var guideOn = false
    private var guideAvailable = false
    private var guideBlockReason = ""
    private var guideRealignTimer: Timer?
    private var npcTick = 0

    init(song: Song, forceOriginal: Bool = false) {
        self.song = song
        self.forceOriginal = forceOriginal
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
        guideRealignTimer?.invalidate()
        if recState != .idle && recorderStarted { _ = recorder.stop(); _ = mixRecorder.stop() }
        engine.disableLiveMix()
        player?.stop()
        engine.recorder = nil
        engine.mixRecorder = nil
        engine.stop()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "演唱"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = Theme2.bgDeep
        buildUI()
        // T1-1 音频会话 + 后台播放 + Now Playing + 远程命令
        AudioSessionManager.shared.startObserving()
        NowPlayingCenter.shared.registerCommands()
        registerRemoteCommands()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "导唱:关", style: .plain, target: self, action: #selector(toggleGuide))
        loadSong(preferAccompaniment: !forceOriginal)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopAll()
        // 离开演唱页：结束歌词卡；若不是切到驾驶模式，清空 Now Playing 并切回听歌 category
        if #available(iOS 16.1, *) { LiveActivityBridge.shared.end() }
        NowPlayingCenter.shared.clear()
        NotificationCenter.default.removeObserver(self)
        let isDriving = navigationController?.topViewController is DrivingModeViewController
        if !isDriving { AudioSessionManager.shared.activatePlayback() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard lyricScroll.bounds.height > 0 else { return }
        // 上下留出至少半个歌词屏高度，保证第一句/最后一句也能滚到正中间
        let inset = max(120, lyricScroll.bounds.height / 2 - 30)
        if abs(stackView.layoutMargins.top - inset) > 2 {
            stackView.layoutMargins = UIEdgeInsets(top: inset, left: 0, bottom: inset, right: 0)
            lyricScroll.layoutIfNeeded()
            scrollToActive(animated: false)
        }
    }

    // MARK: - UI

    private func buildUI() {
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.text = song.title

        artistLabel.font = .systemFont(ofSize: 13)
        artistLabel.textColor = .secondaryLabel
        artistLabel.textAlignment = .center
        artistLabel.numberOfLines = 1
        artistLabel.text = song.artist

        sourceBadge.font = .systemFont(ofSize: 11, weight: .semibold)
        sourceBadge.textColor = .white
        sourceBadge.backgroundColor = Theme.accent
        sourceBadge.layer.cornerRadius = 8
        sourceBadge.textAlignment = .center
        sourceBadge.text = " 伴奏 "
        sourceBadge.isHidden = true

        scoreLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        scoreLabel.textColor = Theme.accent
        scoreLabel.textAlignment = .center
        scoreLabel.text = "累计得分 0 分 · 已评 0 句"

        liveScoreLabel.font = .systemFont(ofSize: 11, weight: .medium)
        liveScoreLabel.textColor = .secondaryLabel
        liveScoreLabel.textAlignment = .center
        liveScoreLabel.text = "实时音准 — · 开始唱后显示"

        liveBar.progressTintColor = Theme.accent
        liveBar.trackTintColor = UIColor.tertiarySystemFill
        liveBar.progress = 0

        var fxCfg = UIButton.Configuration.tinted()
        fxCfg.title = "调音"
        fxCfg.image = UIImage(systemName: "slider.horizontal.3",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        fxCfg.imagePadding = 4
        fxCfg.cornerStyle = .capsule
        fxCfg.baseForegroundColor = Theme.accent
        fxCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        fxButton.configuration = fxCfg
        fxButton.addTarget(self, action: #selector(fxTapped), for: .touchUpInside)

        // 录制视频入口（图1）：录像时仍可选择音效
        var vidCfg = UIButton.Configuration.tinted()
        vidCfg.title = "录视频"
        vidCfg.image = UIImage(systemName: "video",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        vidCfg.imagePadding = 4
        vidCfg.cornerStyle = .capsule
        vidCfg.baseForegroundColor = Theme.accent
        vidCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        videoButton.configuration = vidCfg
        videoButton.addTarget(self, action: #selector(videoTapped), for: .touchUpInside)
        pitchLine.melody = nil

        lyricScroll.showsVerticalScrollIndicator = false
        lyricScroll.alwaysBounceVertical = true

        stackView.axis = .vertical
        stackView.alignment = .fill
        stackView.spacing = 16
        stackView.isLayoutMarginsRelativeArrangement = true
        stackView.layoutMargins = UIEdgeInsets(top: 130, left: 0, bottom: 130, right: 0)

        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 24
        card.layer.cornerCurve = .continuous

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        timeLabel.textColor = .secondaryLabel
        timeLabel.text = "0:00 / 0:00"
        timeLabel.textAlignment = .center

        progressSlider.minimumValue = 0
        progressSlider.maximumValue = 1
        // T1-2 进度条修复：拖动时只更新文字、不碰 player.currentTime；松手才 seek 一次
        progressSlider.isContinuous = false
        progressSlider.minimumTrackTintColor = Theme.accent
        progressSlider.addTarget(self, action: #selector(seekPreview), for: .valueChanged)
        progressSlider.addTarget(self, action: #selector(seekCommitted), for: .touchUpInside)
        progressSlider.addTarget(self, action: #selector(seekCommitted), for: .touchUpOutside)

        playButton.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        setPlayIcon("pause.fill")

        sourceSwitch.selectedSegmentIndex = 0
        sourceSwitch.addTarget(self, action: #selector(sourceChanged), for: .valueChanged)

        var singCfg = UIButton.Configuration.filled()
        singCfg.title = "开始唱"
        singCfg.image = UIImage(systemName: "mic.circle.fill",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        singCfg.imagePadding = 6
        singCfg.cornerStyle = .capsule
        singCfg.baseBackgroundColor = .systemRed
        singCfg.baseForegroundColor = .white
        singCfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 18)
        singButton.configuration = singCfg
        singButton.addTarget(self, action: #selector(singTapped), for: .touchUpInside)

        recStatusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        recStatusLabel.textColor = .systemRed
        recStatusLabel.textAlignment = .center

        levelView.backgroundColor = UIColor.tertiarySystemFill
        levelView.layer.cornerRadius = 3
        levelFill.backgroundColor = .systemGreen
        levelFill.layer.cornerRadius = 3

        countdownOverlay.font = .systemFont(ofSize: 80, weight: .bold)
        countdownOverlay.textColor = .white
        countdownOverlay.isUserInteractionEnabled = false
        countdownOverlay.textAlignment = .center
        countdownOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        countdownOverlay.layer.cornerRadius = 20
        countdownOverlay.isHidden = true

        earbackLabel.text = "耳返"
        earbackLabel.font = .systemFont(ofSize: 15, weight: .medium)
        earbackSwitch.onTintColor = Theme.accent
        earbackSwitch.isOn = EarbackPrefs.enabled
        earbackSwitch.addTarget(self, action: #selector(earbackToggled), for: .valueChanged)

        earbackVolumeLabel.text = "耳返音量 ×"
        earbackVolumeLabel.font = .systemFont(ofSize: 13)
        earbackVolumeLabel.textColor = .secondaryLabel

        earbackVolumeSlider.minimumValue = 0
        earbackVolumeSlider.maximumValue = EarbackPrefs.maxVolume
        earbackVolumeSlider.value = EarbackPrefs.volume
        earbackVolumeSlider.minimumTrackTintColor = Theme.accent
        earbackVolumeSlider.addTarget(self, action: #selector(volumeChanged), for: .valueChanged)

        earbackVolumeValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        earbackVolumeValue.textColor = .secondaryLabel
        earbackVolumeValue.textAlignment = .right
        earbackVolumeValue.text = String(format: "%.1f", EarbackPrefs.volume)

        var skipCfg = UIButton.Configuration.filled()
        skipCfg.title = "跳过前奏"
        skipCfg.image = UIImage(systemName: "forward.end.fill",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
        skipCfg.imagePlacement = .trailing
        skipCfg.imagePadding = 5
        skipCfg.cornerStyle = .capsule
        skipCfg.baseBackgroundColor = .secondarySystemBackground
        skipCfg.baseForegroundColor = Theme.accent
        skipCfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        skipIntroButton.configuration = skipCfg
        skipIntroButton.layer.shadowColor = UIColor.black.cgColor
        skipIntroButton.layer.shadowOpacity = 0.12
        skipIntroButton.layer.shadowRadius = 8
        skipIntroButton.layer.shadowOffset = CGSize(width: 0, height: 2)
        skipIntroButton.isHidden = true
        skipIntroButton.addTarget(self, action: #selector(skipIntroTapped), for: .touchUpInside)

        view.addSubview(titleLabel)
        view.addSubview(artistLabel)
        view.addSubview(sourceBadge)
        view.addSubview(pitchLine)
        view.addSubview(scoreLabel)
        view.addSubview(liveScoreLabel)
        view.addSubview(liveBar)
        view.addSubview(lyricScroll)
        lyricScroll.addSubview(stackView)
        view.addSubview(card)
        view.addSubview(skipIntroButton)
        view.addSubview(countdownOverlay)

        let cardViews: [UIView] = [
            timeLabel, fxButton, videoButton, progressSlider, playButton, sourceSwitch, singButton,
            recStatusLabel, levelView,
            earbackLabel, earbackSwitch,
            earbackVolumeLabel, earbackVolumeSlider, earbackVolumeValue
        ]
        for v in cardViews { card.addSubview(v) }
        levelView.addSubview(levelFill)

        let allViews: [UIView] = [titleLabel, artistLabel, sourceBadge, pitchLine, scoreLabel,
                                  liveScoreLabel, liveBar, lyricScroll, stackView, card,
                                  skipIntroButton, countdownOverlay] + cardViews + [levelFill]
        for v in allViews { v.translatesAutoresizingMaskIntoConstraints = false }

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 4),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 56),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -56),

            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            artistLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            artistLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            sourceBadge.topAnchor.constraint(equalTo: artistLabel.bottomAnchor, constant: 3),
            sourceBadge.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            pitchLine.topAnchor.constraint(equalTo: sourceBadge.bottomAnchor, constant: 4),
            pitchLine.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            pitchLine.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            pitchLine.heightAnchor.constraint(equalToConstant: 54),

            scoreLabel.topAnchor.constraint(equalTo: pitchLine.bottomAnchor, constant: 2),
            scoreLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            scoreLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            liveScoreLabel.topAnchor.constraint(equalTo: scoreLabel.bottomAnchor, constant: 1),
            liveScoreLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            liveScoreLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            liveBar.topAnchor.constraint(equalTo: liveScoreLabel.bottomAnchor, constant: 1),
            liveBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            liveBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            liveBar.heightAnchor.constraint(equalToConstant: 4),

            lyricScroll.topAnchor.constraint(equalTo: liveBar.bottomAnchor, constant: 4),
            lyricScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            lyricScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            lyricScroll.bottomAnchor.constraint(equalTo: card.topAnchor, constant: -6),

            stackView.topAnchor.constraint(equalTo: lyricScroll.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: lyricScroll.contentLayoutGuide.bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: lyricScroll.contentLayoutGuide.leadingAnchor, constant: 24),
            stackView.trailingAnchor.constraint(equalTo: lyricScroll.contentLayoutGuide.trailingAnchor, constant: -24),
            stackView.widthAnchor.constraint(equalTo: lyricScroll.frameLayoutGuide.widthAnchor, constant: -48),

            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            card.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),

            timeLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            timeLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            timeLabel.trailingAnchor.constraint(lessThanOrEqualTo: fxButton.leadingAnchor, constant: -6),

            fxButton.trailingAnchor.constraint(equalTo: videoButton.leadingAnchor, constant: -6),
            fxButton.centerYAnchor.constraint(equalTo: timeLabel.centerYAnchor),
            videoButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            videoButton.centerYAnchor.constraint(equalTo: timeLabel.centerYAnchor),

            progressSlider.topAnchor.constraint(equalTo: timeLabel.bottomAnchor, constant: 2),
            progressSlider.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            progressSlider.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            playButton.topAnchor.constraint(equalTo: progressSlider.bottomAnchor, constant: 4),
            playButton.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 44),
            playButton.heightAnchor.constraint(equalToConstant: 44),

            sourceSwitch.topAnchor.constraint(equalTo: playButton.bottomAnchor, constant: 6),
            sourceSwitch.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            sourceSwitch.widthAnchor.constraint(equalToConstant: 180),

            singButton.topAnchor.constraint(equalTo: sourceSwitch.bottomAnchor, constant: 8),
            singButton.centerXAnchor.constraint(equalTo: card.centerXAnchor),

            recStatusLabel.topAnchor.constraint(equalTo: singButton.bottomAnchor, constant: 6),
            recStatusLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            recStatusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            levelView.topAnchor.constraint(equalTo: recStatusLabel.bottomAnchor, constant: 4),
            levelView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            levelView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            levelView.heightAnchor.constraint(equalToConstant: 6),

            earbackLabel.topAnchor.constraint(equalTo: levelView.bottomAnchor, constant: 10),
            earbackLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            earbackSwitch.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            earbackSwitch.centerYAnchor.constraint(equalTo: earbackLabel.centerYAnchor),

            earbackVolumeLabel.topAnchor.constraint(equalTo: earbackLabel.bottomAnchor, constant: 10),
            earbackVolumeLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            earbackVolumeLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),

            earbackVolumeSlider.leadingAnchor.constraint(equalTo: earbackVolumeLabel.trailingAnchor, constant: 8),
            earbackVolumeSlider.trailingAnchor.constraint(equalTo: earbackVolumeValue.leadingAnchor, constant: -8),
            earbackVolumeSlider.centerYAnchor.constraint(equalTo: earbackVolumeLabel.centerYAnchor),

            earbackVolumeValue.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            earbackVolumeValue.centerYAnchor.constraint(equalTo: earbackVolumeLabel.centerYAnchor),
            earbackVolumeValue.widthAnchor.constraint(equalToConstant: 30),

            countdownOverlay.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            countdownOverlay.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            countdownOverlay.widthAnchor.constraint(equalToConstant: 140),
            countdownOverlay.heightAnchor.constraint(equalToConstant: 140),

            skipIntroButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            skipIntroButton.bottomAnchor.constraint(equalTo: card.topAnchor, constant: -10)
        ])
        levelWidth = levelFill.widthAnchor.constraint(equalTo: levelView.widthAnchor, multiplier: 0)
        levelWidth?.isActive = true

        if !EarbackPrefs.enabled { earbackSwitch.isOn = false }
        engine.recorder = recorder
        engine.mixRecorder = mixRecorder
        engine.pitchTracker = pitchTracker
        wetOverride = FXPresetStore.wetOverride
        engine.fx.apply(preset: FXPresetStore.selected, wetOverride: wetOverride)
    }

    private func setPlayIcon(_ name: String) {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = Theme.accent
        cfg.baseForegroundColor = .white
        cfg.image = UIImage(systemName: name,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold))
        playButton.configuration = cfg
    }

    // MARK: - 加载歌曲

    private func loadSong(preferAccompaniment prefer: Bool) {
        preferAccompaniment = prefer
        deactivateLiveMix()
        decodedAcc = nil
        loadToken += 1
        let token = loadToken
        let kindLabel = prefer ? "伴奏" : "原唱"
        setPlaceholder("正在准备\(kindLabel)…")
        timeLabel.text = "正在获取歌曲…"

        // 点「唱」：整包（伴奏+原唱+歌词）全部下载到本地音乐后才开唱；本地已有则秒开不重复下。
        // 听原唱（forceOriginal）仍用普通 prepare，原唱就绪即播，不阻塞。
        let onProgress: (String, Double) -> Void = { [weak self] label, p in
            DispatchQueue.main.async {
                guard let self = self, token == self.loadToken else { return }
                self.timeLabel.text = String(format: "正在下载整包·%@ %.0f%%（完成才能开唱）", label, p * 100)
            }
        }
        let onDone: (Result<PreparedSong, Error>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, token == self.loadToken else { return }
                switch result {
                case .failure(let err):
                    self.setPlaceholder("加载失败：\(err.localizedDescription)")
                    self.timeLabel.text = "加载失败"
                case .success(let ps):
                    self.apply(ps, preferAcc: prefer)
                }
            }
        }
        if prefer {
            media.prepareForSinging(song: song, progress: onProgress, completion: onDone)
        } else {
            media.prepare(song: song, preferAcc: false, progress: onProgress, completion: onDone)
        }
    }

    /// 本地缓存就绪：显示来源标识 + 歌词，播放本地文件（不再每次联网下载）
    private func apply(_ ps: PreparedSong, preferAcc: Bool) {
        currentSources = ps.sources
        currentLyricRaw = ps.sources.lyric
        if !ps.sources.title.isEmpty { titleLabel.text = ps.sources.title }
        artistLabel.text = ps.sources.artist.isEmpty ? song.artist : ps.sources.artist

        let parsed = LRC.parse(ps.sources.lyric)
        if parsed.isEmpty {
            setPlaceholder("暂无歌词\n点任意位置可拖动进度")
        } else {
            setLyrics(parsed)
        }

        sourceBadge.isHidden = false
        let wantsAcc = preferAcc
        var local: URL?
        if wantsAcc {
            if let a = ps.accLocal {
                local = a
                currentPlayedAcc = true
                sourceBadge.text = " 伴奏 · \(ps.sources.accSource ?? "伴唱版") "
                sourceSwitch.selectedSegmentIndex = 0
            } else {
                // 曲库里没有真实伴奏：明确告知，绝不拿「KTV版伴奏」假条目或原唱冒充伴奏
                local = ps.origLocal
                currentPlayedAcc = false
                preferAccompaniment = false
                sourceBadge.text = " 原唱 · 暂无伴奏 "
                sourceSwitch.selectedSegmentIndex = 1
                showShortToast("这首歌暂无真伴奏，先播放原唱")
            }
        } else {
            local = ps.origLocal ?? ps.accLocal
            currentPlayedAcc = false
            sourceBadge.text = " 原唱 "
            sourceSwitch.selectedSegmentIndex = 1
        }

        guard let url = local else {
            timeLabel.text = "音频尚未就绪，请重试"
            return
        }
        // 阶段六：从原唱本地文件提取目标旋律（本机 YIN，落盘缓存），供音高线 + 音准打分
        if let orig = ps.origLocal {
            let melKey = song.id.isEmpty ? song.title : song.id
            MelodyStore.ensure(origURL: orig, key: melKey) { [weak self] m in
                guard let self = self else { return }
                self.melody = m
                self.pitchLine.melody = m
            }
        }
        // T1-3 导唱准备：伴奏 + 原唱都在本地，且该曲目通过对齐校验，才允许导唱
        guideAvailable = false
        guideBlockReason = ""
        if !currentPlayedAcc {
            guideBlockReason = "当前在播原唱，切到伴奏后才能开导唱"
        } else if ps.origLocal == nil {
            guideBlockReason = "原唱还没下载好，稍等一下再开导唱"
        } else if !GuideAlignment.isVerified(song) {
            guideBlockReason = "这首歌暂无校验通过的导唱，暂不能用"
        } else if let orig = ps.origLocal {
            do {
                let g = try AVAudioPlayer(contentsOf: orig)
                g.prepareToPlay()
                g.volume = 0
                guidePlayer = g
                guideAvailable = true
            } catch {
                guidePlayer = nil
                guideBlockReason = "导唱音频加载失败，请重试"
            }
        }
        playLocal(url)
    }

    private func playLocal(_ url: URL) {
        player?.stop()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            p.volume = MixPrefs.accVol
            player = p
            didFinish = false
            progressSlider.minimumValue = 0
            progressSlider.maximumValue = Float(max(p.duration, 0.1))
            // T1-1 演唱用 playAndRecord（带 defaultToSpeaker，不带蓝牙 HFP）
            AudioSessionManager.shared.activateRecord()
            startEarbackIfNeeded()
            p.play()
            // 导唱轨从 0 一起起播
            if guideOn, let g = guidePlayer { g.currentTime = 0; g.volume = 0.85; g.play() }
            setPlayIcon("pause.fill")
            startTimer()
            timeLabel.text = timeText(0, p.duration)
            updateLyrics(at: 0, force: true)
            PlaybackQueue.shared.ensureSingle(song)
            showNowPlayingInfo()
        } catch {
            timeLabel.text = "音频播放失败，请重试"
        }
    }

    private func clearStack() {
        for v in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        labels.removeAll()
        bubbleLabels.removeAll()
        activeIndex = -1
        lastFilled = -1
    }

    private func setPlaceholder(_ text: String) {
        lines = []
        clearStack()
        let l = UILabel()
        l.text = text
        l.textAlignment = .center
        l.font = .systemFont(ofSize: 16)
        l.textColor = .secondaryLabel
        l.numberOfLines = 0
        stackView.addArrangedSubview(l)
    }

    private func setLyrics(_ newLines: [LyricLine]) {
        lines = newLines
        clearStack()
        for (i, line) in newLines.enumerated() {
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 8

            let l = UILabel()
            l.text = line.text
            l.numberOfLines = 0
            l.textAlignment = .center
            l.font = .systemFont(ofSize: 16)
            l.textColor = .secondaryLabel
            l.isUserInteractionEnabled = true
            l.tag = i
            l.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(lyricTapped(_:))))

            let bubble = UILabel()
            bubble.font = .systemFont(ofSize: 11, weight: .bold)
            bubble.textColor = .white
            bubble.backgroundColor = Theme.accent
            bubble.layer.cornerRadius = 7
            bubble.textAlignment = .center
            bubble.isHidden = true
            bubble.setContentCompressionResistancePriority(.required, for: .horizontal)

            row.addArrangedSubview(l)
            row.addArrangedSubview(bubble)
            stackView.addArrangedSubview(row)
            labels.append(l)
            bubbleLabels.append(bubble)
        }
    }

    // MARK: - 伴奏/原唱切换

    @objc private func sourceChanged() {
        let wantAcc = sourceSwitch.selectedSegmentIndex == 0
        guard wantAcc != preferAccompaniment else { return }
        if recState != .idle { finishRecording(save: recState == .recording) }
        stopAll()
        loadSong(preferAccompaniment: wantAcc)
    }

    // MARK: - 录音状态机（前奏准备提示 + 跳过前奏 + 倒数开唱）

    @objc private func singTapped() {
        switch recState {
        case .idle: armRecording()
        case .preroll: cancelArmed()
        case .recording: finishRecording(save: true)
        }
    }

    private func checkMicPermissionThen(_ action: @escaping () -> Void) {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            action()
        case .undetermined:
            session.requestRecordPermission { granted in
                DispatchQueue.main.async { if granted { action() } }
            }
        case .denied:
            showMicDenied()
        @unknown default:
            break
        }
    }

    private func showMicDenied() {
        let alert = UIAlertController(
            title: "麦克风未授权",
            message: "请到 系统设置 > Melody 打开麦克风权限后再开始唱。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    private func setSingButton(title: String, color: UIColor) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        let iconName = (title == "停止并保存") ? "stop.circle.fill" : "mic.circle.fill"
        cfg.image = UIImage(systemName: iconName,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        cfg.imagePadding = 6
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = color
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 18)
        singButton.configuration = cfg
    }

    /// 是否插了耳机/蓝牙音频（外放模式下耳返容易啸叫，开唱前提示）
    private func headphonesPlugged() -> Bool {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType }
        let ok: [AVAudioSession.Port] = [.headphones, .usbAudio, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .airPlay]
        return outs.contains { ok.contains($0) }
    }

    /// 点「开始唱」：先检查麦克风权限与耳机，再从头发前奏；到第一句前 3 秒自动倒数并开始录人声
    private func armRecording() {
        checkMicPermissionThen { [weak self] in
            guard let self = self, self.player != nil else { return }
            if !self.headphonesPlugged() {
                let a = UIAlertController(
                    title: "建议戴有线耳机",
                    message: "耳返会把你自己的声音实时放回耳朵。外放容易啸叫，也听不清实时音高与音准，请插上有线耳机再唱。",
                    preferredStyle: .alert)
                a.addAction(UIAlertAction(title: "继续唱", style: .default) { _ in self.startArmFlow() })
                a.addAction(UIAlertAction(title: "取消", style: .cancel))
                self.present(a, animated: true)
                return
            }
            self.startArmFlow()
        }
    }

    private func startArmFlow() {
        guard let p = self.player else { return }
        // 边录边实时混音：后台预解码伴奏 PCM，前奏期间完成，不阻塞 UI
        prepareLiveMixPCM()
        recState = .preroll
        recorderStarted = false
        recStartOffset = 0
        currentTakeId = "\(Int(Date().timeIntervalSince1970))"
        firstLineTime = lines.first?.time ?? 0
        scorer.reset()
        progressSlider.isEnabled = false
        playButton.isEnabled = false
        playButton.alpha = 0.35
        didFinish = false
        // 阶段六：启动实时音高跟踪 + 音高线，应用当前返听预设
        wetOverride = FXPresetStore.wetOverride
        engine.fx.apply(preset: FXPresetStore.selected, wetOverride: wetOverride)
        pitchTracker.start()
        pitchLine.isRecording = true
        pitchLine.startFresh()
        pitchLine.melody = melody
        liveAccum = 0
        liveCount = 0
        liveBar.progress = 0
        liveScoreLabel.text = "实时音准 — · 准备中"
        p.currentTime = 0
        if !p.isPlaying { p.play() }
        setPlayIcon("pause.fill")
        startTimer()
        setSingButton(title: "取消", color: .systemGray)
        recStatusLabel.textColor = .systemOrange
        recStatusLabel.text = "准备中…"
        countdownOverlay.isHidden = false
        updateLyrics(at: 0, force: true)
        updateSkipButton(at: 0)
        prerollTick(at: 0)
    }

    /// 前奏/倒数阶段每帧刷新（t = 当前歌曲时间）
    private func prerollTick(at t: TimeInterval) {
        let lead = max(0, firstLineTime)
        let recAt = max(0, lead - 3.0)

        if !recorderStarted && t >= recAt - 0.03 {
            startRecorderNow(at: t)
        }

        if recorderStarted {
            let remain = lead - t
            countdownOverlay.isHidden = false
            if remain > 0.03 {
                let n = max(1, min(3, Int(ceil(remain))))
                let txt = "\(n)"
                if countdownOverlay.text != txt {
                    countdownOverlay.font = .systemFont(ofSize: 84, weight: .heavy)
                    countdownOverlay.text = txt
                    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                }
                recStatusLabel.textColor = .systemOrange
                recStatusLabel.text = "准备开唱…\(n) 秒后第一句"
            } else {
                // 第一句时间到：进入正式录音并显示「开唱!」
                recState = .recording
                countdownOverlay.font = .systemFont(ofSize: 46, weight: .heavy)
                countdownOverlay.text = "开唱!"
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                recStatusLabel.textColor = .systemRed
                recStatusLabel.text = "● 正在录制"
                setSingButton(title: "停止并保存", color: .systemRed)
                skipIntroButton.isHidden = true
                scorer.beginLine()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                    guard let self = self, self.recState == .recording else { return }
                    self.countdownOverlay.isHidden = true
                }
            }
        } else {
            // 还在前奏：明确告诉用户在等前奏，并且可以一次跳到第一句前 3 秒
            countdownOverlay.isHidden = false
            countdownOverlay.font = .systemFont(ofSize: 28, weight: .bold)
            countdownOverlay.text = "前奏中"
            let sec = max(0, Int(ceil(recAt - t)))
            recStatusLabel.textColor = .systemOrange
            recStatusLabel.text = "准备开唱 · 前奏还有 \(sec) 秒（可点「跳过前奏」）"
        }
    }

    /// 后台预解码伴奏 PCM。整首约 46MB，进演唱页后、前奏期间解码完成。
    private func prepareLiveMixPCM() {
        liveMixActive = false
        decodedAcc = nil
        let token = loadToken
        guard let accURL = MediaStore.shared.localURL(song: song, kind: .acc) else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let samples = AudioIO.readMono48k(url: accURL)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, token == self.loadToken else { return }
                self.decodedAcc = samples
                // 前奏很短时录音可能已启动：此时补装伴奏并切到实时混音
                if self.recState != .idle, self.recorderStarted { self.activateLiveMixIfReady() }
            }
        }
    }

    /// 伴奏就绪时切入实时混音：装伴奏、静音系统播放器（伴奏改由 RemoteIO 输出，避免双份）
    private func activateLiveMixIfReady() {
        guard !liveMixActive, recorderStarted, let acc = decodedAcc, !acc.isEmpty else { return }
        engine.accMixVolume = MixPrefs.accVol
        engine.voiceMixVolume = MixPrefs.voiceVol
        engine.enableLiveMix(acc: acc, at: recStartOffset)
        player?.volume = 0
        // 导唱轨也走系统播放器，关闭导唱避免与混音里的伴奏打架（导唱本来就只在监听）
        if guideOn { guidePlayer?.volume = 0 }
        liveMixActive = true
    }

    /// 停止混音但保留解码缓存（seek 后会立即用新起点重新启用）
    private func deactivateLiveMix() {
        if liveMixActive {
            engine.disableLiveMix()
            player?.volume = MixPrefs.accVol
            if guideOn { guidePlayer?.volume = 0.85 }
        }
        liveMixActive = false
    }

    private func startRecorderNow(at songTime: TimeInterval) {
        guard let tid = currentTakeId else { return }
        do {
            try recorder.start(takeId: tid)
            // 成品轨：伴奏+人声实时混音（48k mono CAF），录完即可转 MP3
            try mixRecorder.start(at: RecordingStore.liveMixURL(takeId: tid))
            recStartOffset = max(0, songTime)
            recorderStarted = true
            activateLiveMixIfReady()
        } catch {
            recorderStarted = false
            recStatusLabel.text = "录音启动失败：\(error.localizedDescription)"
        }
    }

    /// 全程可用的「跳过前奏」：直接跳到第一句前 3 秒；录唱中点击则立即开始倒数
    @objc private func skipIntroTapped() {
        guard let p = player, let first = lines.first?.time, first > 3.2 else { return }
        let target = max(0, first - 3.0)
        if recState == .idle {
            didFinish = false
            p.currentTime = target
            progressSlider.value = Float(target)
            if !p.isPlaying { p.play(); setPlayIcon("pause.fill"); startTimer() }
            updateLyrics(at: target, force: true)
            updateSkipButton(at: target)
            recStatusLabel.textColor = .secondaryLabel
            recStatusLabel.text = "已跳到第一句前 3 秒"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self = self, self.recState == .idle else { return }
                if self.recStatusLabel.text == "已跳到第一句前 3 秒" { self.recStatusLabel.text = "" }
            }
        } else if recState == .preroll && !recorderStarted {
            p.currentTime = target
        }
    }

    private func updateSkipButton(at t: TimeInterval) {
        guard let first = lines.first?.time, first > 3.2 else {
            skipIntroButton.isHidden = true
            return
        }
        let recAt = max(0, first - 3.0)
        let canShow = (recState == .idle || (recState == .preroll && !recorderStarted)) && t < recAt - 0.15
        skipIntroButton.isHidden = !canShow
    }

    /// 前奏/倒数中点击「取消」：不保存，清理临时录音
    private func cancelArmed() {
        countdownOverlay.isHidden = true
        skipIntroButton.isHidden = true
        pitchTracker.stop()
        pitchLine.isRecording = false
        liveScoreLabel.text = "实时音准 — · 开始唱后显示"
        liveBar.progress = 0
        if recorderStarted {
            _ = recorder.stop()
            _ = mixRecorder.stop()
            recorderStarted = false
        }
        deactivateLiveMix()
        decodedAcc = nil
        if let tid = currentTakeId { RecordingStore.remove(takeId: tid) }
        currentTakeId = nil
        recState = .idle
        progressSlider.isEnabled = true
        playButton.isEnabled = true
        playButton.alpha = 1
        // 取消后停在开头，避免伴奏继续放
        if let p = player {
            p.pause()
            p.currentTime = 0
            progressSlider.value = 0
            timeLabel.text = timeText(0, p.duration)
            setPlayIcon("play.fill")
            updateLyrics(at: 0, force: true)
        }
        recStatusLabel.textColor = .systemRed
        recStatusLabel.text = "已取消演唱"
        levelWidth?.isActive = false
        levelWidth = levelFill.widthAnchor.constraint(equalTo: levelView.widthAnchor, multiplier: 0)
        levelWidth?.isActive = true
        setSingButton(title: "开始唱", color: .systemRed)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self = self, self.recState == .idle, self.recStatusLabel.text == "已取消演唱" else { return }
            self.recStatusLabel.text = ""
        }
        updateSkipButton(at: player?.currentTime ?? 0)
    }

    private func finishRecording(save: Bool) {
        guard recState != .idle else { return }
        let wasRecording = recState == .recording
        let hadData = recorderStarted ? recorder.stop() : false
        let hadMixData = recorderStarted ? mixRecorder.stop() : false
        let recDur = recorder.durationSec()
        let totalDur = recStartOffset + recDur
        let tid = currentTakeId

        recState = .idle
        recorderStarted = false
        deactivateLiveMix()
        pitchTracker.stop()
        pitchLine.isRecording = false
        liveScoreLabel.text = "实时音准 — · 已停唱"
        countdownOverlay.isHidden = true
        skipIntroButton.isHidden = true
        progressSlider.isEnabled = true
        playButton.isEnabled = true
        playButton.alpha = 1
        recStatusLabel.textColor = .systemRed
        recStatusLabel.text = ""
        levelWidth?.isActive = false
        levelWidth = levelFill.widthAnchor.constraint(equalTo: levelView.widthAnchor, multiplier: 0)
        levelWidth?.isActive = true
        setSingButton(title: "再唱一遍", color: .systemRed)

        if save && wasRecording && hadData && totalDur >= 3.0, let tid = tid {
            // 跳过前奏时录音从第一句前 3 秒才开始，前面补静音保持与整首歌时间轴对齐
            if recStartOffset > 0.05 {
                RecordingStore.padLeadingSilence(takeId: tid, seconds: recStartOffset)
                // 成品轨补真伴奏，与干轨对齐
                if hadMixData {
                    RecordingStore.padLiveMixLeadingAcc(takeId: tid, seconds: recStartOffset,
                                                        accURL: MediaStore.shared.localURL(song: song, kind: .acc))
                }
            }
            let meta = TakeMeta(
                takeId: tid,
                songId: song.id,
                title: song.title,
                artist: song.artist,
                startedAt: String(Int(Date().timeIntervalSince1970)),
                durationSec: totalDur,
                sampleRate: 48000,
                isAccompaniment: currentPlayedAcc,
                totalScore: scorer.average,
                grade: scorer.grade,
                lineScores: scorer.allScores,
                lyricRaw: currentLyricRaw,
                lineStarts: lines.map { $0.time },
                reverb: Double(wetOverride ?? FXPresetStore.selected.wet),
                fxPresetId: FXPresetStore.selected.id,
                cover: song.cover.isEmpty ? nil : song.cover)
            RecordingStore.saveMeta(meta)
            // 边录边混音的成品轨：录完直接转 MP3（无需再离线 renderMix），失败时回退旧导出链
            if hadMixData {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    guard let self = self else { return }
                    if RecordingStore.exportLiveMixToMP3(takeId: tid) == nil {
                        // 成品轨不可用时，用干轨 + 伴奏离线渲染兜底
                        let vocal = RecordingStore.readWorkVocal(takeId: tid) ?? []
                        let mixed = ExportKit.renderMix(accURL: MediaStore.shared.localURL(song: self.song, kind: .acc),
                                                        vocal: vocal, preset: FXPresetStore.selected,
                                                        wet: Float(meta.reverb ?? 0),
                                                        voiceVol: MixPrefs.voiceVol, accVol: MixPrefs.accVol)
                        if !mixed.isEmpty { _ = MP3Encoder.encode(samples: mixed, sampleRate: 48000, bitrate: 128, to: RecordingStore.mixURL(takeId: tid)) }
                    }
                }
            }
            RecentStore.last = song
            showResult(score: scorer.average, grade: scorer.grade)
        } else {
            if let tid = tid { RecordingStore.remove(takeId: tid) }
            if save && wasRecording && hadData && totalDur < 3.0 {
                showShortToast("录制时间太短，未保存")
            } else if !save || !wasRecording {
                recStatusLabel.text = "已取消演唱"
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    if self?.recState == .idle { self?.recStatusLabel.text = "" }
                }
            } else {
                showShortToast("没有录到声音，未保存")
            }
        }
        currentTakeId = nil
    }

    private func showResult(score: Int, grade: String) {
        let alert = UIAlertController(
            title: "演唱完成 · \(grade)",
            message: "本次得分 \(score) 分\n录音已保存到「已录」：点进去可逐句重唱、调混响、导出 MP3 128K / WAV 无损（都带 LRC 歌词 + 封面）分享。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道啦", style: .default))
        present(alert, animated: true)
    }

    private func showShortToast(_ text: String) {
        recStatusLabel.text = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.recStatusLabel.text = ""
        }
    }

    // MARK: - 耳返控制

    private func startEarbackIfNeeded() {
        guard earbackSwitch.isOn, !engine.isRunning else { return }
        if case .granted = AVAudioSession.sharedInstance().recordPermission {
            do {
                try engine.start(speaker: false)
                engine.passthrough = true
                engine.volume = earbackVolumeSlider.value
                engine.fxEnabled = true
                engine.fx.apply(preset: FXPresetStore.selected, wetOverride: wetOverride)
            } catch {
                earbackSwitch.setOn(false, animated: true)
            }
        }
    }

    @objc private func earbackToggled() {
        EarbackPrefs.enabled = earbackSwitch.isOn
        if earbackSwitch.isOn {
            if engine.isRunning { engine.passthrough = true } else { startEarbackIfNeeded() }
        } else {
            engine.passthrough = false
        }
    }

    @objc private func volumeChanged() {
        let v = earbackVolumeSlider.value
        engine.volume = v
        EarbackPrefs.volume = v
        earbackVolumeValue.text = String(format: "%.1f", v)
    }

    /// 返听调音抽屉：16 款免费预设 + 混响湿度 + 耳返/伴奏音量，实时生效
    // MARK: - 录制视频（图1）：录像时可选音效
    @objc private func videoTapped() {
        if isVideoRecording {
            stopVideoRecording()
            return
        }
        VideoRecordingSession.requestPermissions { [weak self] ok in
            guard let self = self else { return }
            if !ok {
                self.showShortToast("需要相机和麦克风权限才能录制视频")
                return
            }
            DispatchQueue.main.async { self.showVideoFXPicker() }
        }
    }

    /// 录像前选择音效（复用 16 款预设 + 智能音效入口），套用到录像音效链
    private func showVideoFXPicker() {
        let sheet = UIAlertController(title: "录制视频 · 选择音效",
                                      message: "选好后点「开始录像」，演唱音效会套用到视频声音里",
                                      preferredStyle: .actionSheet)
        for preset in FXPresetStore.all.prefix(8) {
            sheet.addAction(UIAlertAction(title: "\(preset.name) · \(preset.tag)", style: .default) { [weak self] _ in
                self?.startVideoRecording(preset: preset)
            })
        }
        sheet.addAction(UIAlertAction(title: "智能音效（AI推荐）", style: .default) { [weak self] _ in
            self?.startVideoRecording(preset: nil)
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = videoButton
        present(sheet, animated: true)
    }

    private func startVideoRecording(preset: FXPreset?) {
        let session = VideoRecordingSession()
        self.videoSession = session
        // 套用音效（与演唱共用同一套配置）
        var cfg = VocalChainConfig.default
        if let p = preset {
            cfg.reverbWet = p.wet
            cfg.reverbPreset = ReverbPreset.allCases.first { $0.rawValue == p.name } ?? .ktvRoom
        } else {
            cfg.smartSoundID = "smart"
        }
        videoConfig = cfg
        session.apply(config: cfg)
        // 摄像头预览铺在歌词区上方（半透明小窗，不挡主流程）
        let preview = UIView(frame: CGRect(x: view.bounds.width - 132, y: 100, width: 116, height: 154))
        preview.layer.cornerRadius = 12
        preview.clipsToBounds = true
        preview.tag = 9527
        preview.layer.borderWidth = 2
        preview.layer.borderColor = Theme.accent.cgColor
        view.addSubview(preview)
        session.preparePreview(in: preview)
        do {
            try session.startRecording()
            isVideoRecording = true
            var cfgBtn = videoButton.configuration ?? UIButton.Configuration.tinted()
            cfgBtn.title = "停止录像"
            videoButton.configuration = cfgBtn
            showShortToast("录像中 · 音效已套用，再点「停止录像」完成")
        } catch {
            showShortToast("录像启动失败：\(error.localizedDescription)")
        }
    }

    private func stopVideoRecording() {
        guard let session = videoSession else { return }
        view.viewWithTag(9527)?.removeFromSuperview()
        isVideoRecording = false
        var cfgBtn = videoButton.configuration ?? UIButton.Configuration.tinted()
        cfgBtn.title = "录视频"
        videoButton.configuration = cfgBtn
        session.stopRecording { [weak self] videoURL in
            guard let self = self, let videoURL = videoURL else {
                self?.showShortToast("视频保存失败")
                return
            }
            self.showShortToast("视频已录好，正在合成伴奏+音效…")
            // 用现有 ExportKit 生成混音音频（伴奏 + 人声 + 当前音效），再合成进视频
            self.buildVideoMixAudio { mixURL in
                if let mixURL = mixURL {
                    session.muxAudio(audioURL: mixURL) { finalURL in
                        if let finalURL = finalURL {
                            self.saveVideoToAlbum(finalURL)
                        } else {
                            self.showShortToast("音画合成失败，视频已存本地")
                        }
                    }
                } else {
                    self.showShortToast("混音失败，视频已存本地（无声）")
                }
            }
        }
    }

    /// 生成用于视频的混音音频（伴奏 + 人声 + 音效），写临时 m4a
    private func buildVideoMixAudio(completion: @escaping (URL?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var vocal: [Float] = []
            if let takeId = self.currentTakeId {
                vocal = RecordingStore.readWorkVocal(takeId: takeId) ?? []
                if vocal.isEmpty { vocal = AudioIO.readMono48k(url: RecordingStore.vocalURL(takeId: takeId)) ?? [] }
            }
            // 没录人声（只按了录视频）时用等长静音占位，保证 renderMix 仍输出纯伴奏音轨，视频不无声
            if vocal.isEmpty, let accURL = MediaStore.shared.localURL(song: self.song, kind: .acc),
               let accSamples = AudioIO.readMono48k(url: accURL) {
                vocal = [Float](repeating: 0, count: accSamples.count)
            }
            let accURL = MediaStore.shared.localURL(song: self.song, kind: .acc)
            let preset = FXPresetStore.selected
            let mixed = ExportKit.renderMix(accURL: accURL, vocal: vocal, preset: preset,
                                            wet: self.videoConfig.reverbWet,
                                            voiceVol: MixPrefs.voiceVol, accVol: MixPrefs.accVol)
            guard !mixed.isEmpty else { DispatchQueue.main.async { completion(nil) }; return }
            let out = VideoRecordingSession.documentsVideosDir().appendingPathComponent("video_mix.wav")
            let ok = ExportKit.writeWAV(mixed, to: out)
            DispatchQueue.main.async { completion(ok ? out : nil) }
        }
    }

    private func saveVideoToAlbum(_ url: URL) {
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }) { success, _ in
            DispatchQueue.main.async {
                self.showShortToast(success ? "视频已存到相册（含伴奏+音效）" : "视频已存本地，未能写入相册")
            }
        }
    }

    @objc private func fxTapped() {
        let vc = FaderDrawerViewController()
        vc.onPreset = { [weak self] preset, wet in
            guard let self = self else { return }
            FXPresetStore.selectedId = preset.id
            FXPresetStore.wetOverride = wet
            self.wetOverride = wet
            self.engine.fx.apply(preset: preset, wetOverride: wet)
        }
        vc.onWet = { [weak self] wet in
            FXPresetStore.wetOverride = wet
            self?.wetOverride = wet
            self?.engine.fx.apply(preset: FXPresetStore.selected, wetOverride: wet)
        }
        vc.onEarVol = { [weak self] v in
            EarbackPrefs.volume = v
            self?.earbackVolumeSlider.value = v
            self?.earbackVolumeValue.text = String(format: "%.1f", v)
            self?.engine.volume = v
        }
        vc.onAccVol = { [weak self] v in
            MixPrefs.accVol = v
            guard let self = self else { return }
            if self.liveMixActive {
                self.engine.accMixVolume = v     // 实时混音总线：拖动即生效
            } else {
                self.player?.volume = v
            }
        }
        vc.onVoiceVol = { [weak self] v in
            MixPrefs.voiceVol = v
            guard let self = self else { return }
            if self.liveMixActive {
                self.engine.voiceMixVolume = v     // 实时混音总线：拖动即生效
            }
        }
        vc.onKeyChange = { [weak self] semis in
            guard let self = self else { return }
            if self.recState != .idle {
                self.showShortToast("录制中不能变调，请先结束本次录音")
                return
            }
            self.applyKeyShift(semis)
        }
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(vc, animated: true)
    }

    // MARK: - 播放控制

    @objc private func togglePlay() {
        guard recState == .idle else { return }
        guard let p = player else { return }
        if didFinish {
            didFinish = false
            p.currentTime = 0
            p.play()
            setPlayIcon("pause.fill")
            updateLyrics(at: 0, force: true)
            startTimer()
            return
        }
        if p.isPlaying {
            p.pause()
            guidePlayer?.pause()
            setPlayIcon("play.fill")
        } else {
            p.play()
            if guideOn { guidePlayer?.play() }
            setPlayIcon("pause.fill")
        }
        showNowPlayingInfo()
    }

    /// 拖动中：只更新标签预览，绝不赋值 currentTime（避免每步 seek 导致卡死）
    @objc private func seekPreview() {
        guard let p = player else { return }
        let t = TimeInterval(progressSlider.value)
        timeLabel.text = timeText(t, p.duration)
    }

    /// 松手提交：一次跳到目标位置。录制中弹确认，从指定位置继续唱。
    @objc private func seekCommitted() {
        guard let p = player else { return }
        let target = TimeInterval(progressSlider.value)
        if recState == .idle {
            didFinish = false
            p.currentTime = target
            updateLyrics(at: target, force: true)
            syncGuideVocal(to: target)   // 导唱轨同步
            showNowPlayingInfo()
            return
        }
        // 录制中拖动：弹确认，从 mm:ss 继续唱
        let mmss = String(format: "%d:%02d", Int(target) / 60, Int(target) % 60)
        let a = UIAlertController(title: "从 \(mmss) 继续唱？",
                                  message: "当前录音会保留，伴奏跳到 \(mmss) 后接着录；前面的部分仍是原样。",
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
            self?.progressSlider.value = Float(p.currentTime)
            self?.timeLabel.text = self?.timeText(p.currentTime, p.duration) ?? ""
        })
        a.addAction(UIAlertAction(title: "继续唱", style: .default) { [weak self] _ in
            guard let self = self else { return }
            self.didFinish = false
            p.currentTime = target
            self.seekRecordingTimeline(to: target)
            self.updateLyrics(at: target, force: true)
            self.syncGuideVocal(to: target)
            self.showNowPlayingInfo()
        })
        present(a, animated: true)
    }

    /// 录制中 seek：结束当前录音段、记录新起点偏移（时间轴允许空洞，保存时按段拼接）
    private func seekRecordingTimeline(to target: TimeInterval) {
        if recorderStarted {
            _ = recorder.stop()
            _ = mixRecorder.stop()
            recorderStarted = false
        }
        deactivateLiveMix()
        recStartOffset = target
        if recState != .idle {
            startRecorderNow(at: target)
        }
    }

    @objc private func lyricTapped(_ g: UITapGestureRecognizer) {
        guard recState == .idle else { return }
        guard let p = player, let i = g.view?.tag, i >= 0, i < lines.count else { return }
        didFinish = false
        p.currentTime = lines[i].time
        if !p.isPlaying { p.play(); setPlayIcon("pause.fill"); startTimer() }
        progressSlider.value = Float(p.currentTime)
        updateLyrics(at: p.currentTime, force: true)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.didFinish = true
            self.timer?.invalidate()
            self.timer = nil
            let d = player.duration
            self.progressSlider.value = Float(d)
            self.timeLabel.text = self.timeText(d, d)
            self.updateLyrics(at: d + 100, force: true)
            self.setPlayIcon("arrow.counterclockwise")
            self.skipIntroButton.isHidden = true
            self.countdownOverlay.isHidden = true
            if self.recState != .idle { self.finishRecording(save: self.recState == .recording) }
        }
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard let p = player else { return }
        let t = p.currentTime
        if !progressSlider.isTracking { progressSlider.value = Float(t) }
        timeLabel.text = timeText(t, p.duration)
        updateLyrics(at: t)
        updateSkipButton(at: t)
        // 实时混音：定期把伴奏游标对齐播放器时钟（导航/中断后防止漂移）
        if liveMixActive { engine.syncAccCursor(to: t) }

        // 阶段六：实时音高线推进（播放头 = 歌曲当前时间）
        let latest = pitchTracker.latest()
        if recState != .idle {
            pitchLine.appendUser(t: t, midi: latest.midi)
        }
        pitchLine.update(time: t)

        switch recState {
        case .preroll:
            prerollTick(at: t)
        case .recording:
            let level = recorder.currentLevel()
            recorder.resetPeak()
            levelWidth?.isActive = false
            levelWidth = levelFill.widthAnchor.constraint(equalTo: levelView.widthAnchor, multiplier: CGFloat(level))
            levelWidth?.isActive = true
            let sec = Int(recorder.durationSec())
            recStatusLabel.text = String(format: "● 正在录制 %02d:%02d", sec / 60, sec % 60)
            scorer.sample(level)
            scorer.samplePitch(t: t, midi: latest.midi)
            refreshLiveScore(at: t, midi: latest.midi)
        case .idle:
            break
        }

        // T1-1 Now Playing 进度：每 ~1s 更新一次（tick 是 0.08s），并同步歌词 Live Activity
        npcTick += 1
        if npcTick >= 12 {
            npcTick = 0
            NowPlayingCenter.shared.update(elapsed: t, duration: p.duration, isPlaying: p.isPlaying)
            if #available(iOS 16.1, *) {
                let (cur, nxt) = currentLyricTexts()
                LiveActivityBridge.shared.update(song: song, currentLine: cur, nextLine: nxt,
                                                  elapsed: t, duration: p.duration,
                                                  guideOn: guideOn, isPlaying: p.isPlaying)
            }
        }
    }

    private func timeText(_ t: TimeInterval, _ d: TimeInterval) -> String {
        let cur = max(0, Int(t))
        let total = max(0, Int(d))
        return String(format: "%d:%02d / %d:%02d", cur / 60, cur % 60, total / 60, total % 60)
    }

    private func stopAll() {
        timer?.invalidate()
        timer = nil
        if recState != .idle, let tid = currentTakeId {
            if recorderStarted { _ = recorder.stop(); _ = mixRecorder.stop() }
            RecordingStore.remove(takeId: tid)
        }
        deactivateLiveMix()
        recState = .idle
        recorderStarted = false
        currentTakeId = nil
        pitchTracker.stop()
        pitchLine.isRecording = false
        countdownOverlay.isHidden = true
        skipIntroButton.isHidden = true
        progressSlider.isEnabled = true
        playButton.isEnabled = true
        playButton.alpha = 1
        player?.stop()
        player = nil
        // T1-3 导唱清理
        guidePlayer?.stop()
        guidePlayer = nil
        stopGuideRealign()
        engine.recorder = nil
        engine.stop()
    }

    // MARK: - 歌词同步 + 句末评分

    private func updateLyrics(at t: TimeInterval, force: Bool = false) {
        guard !lines.isEmpty, labels.count == lines.count else { return }
        var idx = -1
        for i in 0..<lines.count {
            if lines[i].time <= t + 0.05 { idx = i } else { break }
        }
        if idx != activeIndex || force {
            // 句末：给上一句打分并弹气泡
            if recState == .recording, activeIndex >= 0, activeIndex < bubbleLabels.count {
                if let s = scorer.finishLine() {
                    let b = bubbleLabels[activeIndex]
                    b.text = "\(s)"
                    b.isHidden = false
                    scoreLabel.text = "累计得分 \(scorer.average) 分 · 已评 \(scorer.scoredCount) 句"
                }
            }
            activeIndex = idx
            lastFilled = -1
            refreshStyle()
            if idx >= 0 { scrollToActive() }
            if recState == .recording {
                scorer.beginLine()
                primeScorerRef(idx)
                liveAccum = 0
                liveCount = 0
            }
        }
        guard idx >= 0 else { return }
        let line = lines[idx]
        let nextT: TimeInterval = idx + 1 < lines.count ? lines[idx + 1].time : line.time + 3.0
        let span = max(0.4, nextT - line.time)
        let frac = max(0.0, min(1.0, (t - line.time) / span))
        let filled = Int((Double(line.text.count) * frac).rounded(.down))
        if filled != lastFilled || force {
            lastFilled = filled
            labels[idx].attributedText = karaokeText(line.text, filled: filled)
        }
    }

    /// 给当前句设置参考旋律（供本句音准打分）
    private func primeScorerRef(_ idx: Int) {
        guard idx >= 0, idx < lines.count else { return }
        let start = lines[idx].time
        let end: Double = idx + 1 < lines.count ? lines[idx + 1].time : start + 4.0
        if let ref = MelodyStore.lineRef(melody: melody, lineStart: start, lineEnd: end) {
            scorer.setReference(frames: ref.frames, start: ref.start, hop: ref.hop)
        } else {
            scorer.setReference(frames: [], start: 0, hop: 0)
        }
    }

    /// 实时音准：当前时刻用户音高 vs 参考旋律（八度折叠），0~1；无参考/未检测到返回 nil
    private func livePitchScore(at t: Double, midi: Float) -> Float? {
        guard midi > 40, midi < 100, let mel = melody, mel.hopMs > 0, !mel.frames.isEmpty else { return nil }
        let hop = Double(mel.hopMs) / 1000.0
        let idx = Int((t / hop).rounded())
        guard idx >= 0, idx < mel.frames.count else { return nil }
        let r = mel.frames[idx]
        guard r > 0 else { return nil }
        var u = midi
        while u - r > 6 { u -= 12 }
        while r - u > 6 { u += 12 }
        let d = abs(u - r)
        if d <= 0.5 { return 1.0 }
        if d <= 1.0 { return 0.72 }
        if d <= 2.0 { return 0.35 }
        return 0.0
    }

    private func refreshLiveScore(at t: Double, midi: Float) {
        guard recState == .recording else { return }
        if let s = livePitchScore(at: t, midi: midi) {
            liveAccum += s
            liveCount += 1
        }
        let pct = liveCount > 0 ? Int((liveAccum / Float(liveCount)) * 100) : -1
        if pct >= 0 {
            liveScoreLabel.text = "当前句实时音准 \(pct)% · 句末结算进总分"
            liveBar.setProgress(Float(pct) / 100.0, animated: false)
        } else if melody == nil {
            liveScoreLabel.text = "实时音准 — · 正在提取原唱旋律…"
        } else {
            liveScoreLabel.text = "实时音准 — · 对着黄线唱"
        }
    }

    private func refreshStyle() {
        for (i, label) in labels.enumerated() {
            if i == activeIndex {
                label.font = UIFont.systemFont(ofSize: 19, weight: .semibold)
                label.textColor = .label
            } else {
                label.font = UIFont.systemFont(ofSize: 15, weight: .regular)
                label.textColor = i < activeIndex ? UIColor.tertiaryLabel : UIColor.secondaryLabel
                label.attributedText = nil
                label.text = lines[i].text
            }
        }
    }

    /// 激活行：已唱到的前缀用主文字色，未唱部分用次要色
    private func karaokeText(_ text: String, filled: Int) -> NSAttributedString {
        let font = UIFont.systemFont(ofSize: 19, weight: .semibold)
        let attr = NSMutableAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: UIColor.secondaryLabel
        ])
        let n = max(0, min(filled, text.count))
        if n > 0 {
            let end = text.index(text.startIndex, offsetBy: n)
            let prefix = String(text[text.startIndex..<end])
            attr.addAttribute(.foregroundColor, value: UIColor.label,
                              range: NSRange(location: 0, length: prefix.utf16.count))
        }
        return attr
    }

    /// 当前唱到的那一句始终滚到歌词屏正中间（label 在行 stack 里，必须 convert 到 stackView 坐标）
    private func scrollToActive(animated: Bool = true) {
        guard activeIndex >= 0, activeIndex < labels.count else { return }
        guard lyricScroll.bounds.height > 10 else { return }
        view.layoutIfNeeded()
        lyricScroll.layoutIfNeeded()
        let label = labels[activeIndex]
        let inStack = label.convert(CGPoint(x: label.bounds.midX, y: label.bounds.midY), to: stackView)
        let contentY = stackView.frame.minY + inStack.y
        let target = contentY - lyricScroll.bounds.height / 2
        let maxY = max(0, lyricScroll.contentSize.height - lyricScroll.bounds.height)
        let clamped = max(0, min(maxY, target))
        if abs(lyricScroll.contentOffset.y - clamped) > 0.5 {
            lyricScroll.setContentOffset(CGPoint(x: 0, y: clamped), animated: animated)
        }
    }
}

// MARK: - T1-1 后台播放 / Now Playing / 车机远程命令
extension PlayerViewController {
    func registerRemoteCommands() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(remoteToggle), name: .singingTogglePlay, object: nil)
        nc.addObserver(self, selector: #selector(remotePause), name: .singingPause, object: nil)
        nc.addObserver(self, selector: #selector(remoteResume), name: .singingResume, object: nil)
        nc.addObserver(self, selector: #selector(remoteNext), name: .singingNextTrack, object: nil)
        nc.addObserver(self, selector: #selector(remotePrev), name: .singingPrevTrack, object: nil)
        nc.addObserver(self, selector: #selector(remoteSeek(_:)), name: .singingSeek, object: nil)
    }

    @objc private func remoteToggle() { if recState == .idle { togglePlay() } }
    @objc private func remotePause() {
        player?.pause(); guidePlayer?.pause(); setPlayIcon("play.fill"); showNowPlayingInfo()
    }
    @objc private func remoteResume() {
        player?.play()
        if guideOn { guidePlayer?.play() }
        setPlayIcon("pause.fill"); showNowPlayingInfo()
    }
    @objc private func remoteNext() {
        guard let s = PlaybackQueue.shared.next() else { return }
        loadDifferentSong(s)
    }
    @objc private func remotePrev() {
        guard let s = PlaybackQueue.shared.previous() else { return }
        loadDifferentSong(s)
    }
    @objc private func remoteSeek(_ n: Notification) {
        guard recState == .idle, let t = n.userInfo?["time"] as? TimeInterval, let p = player else { return }
        p.currentTime = t
        progressSlider.value = Float(t)
        updateLyrics(at: t, force: true)
        syncGuideVocal(to: t)
    }

    /// 车机切歌：本页无法原地换 song（song 是 let），退回导航栈重新进
    private func loadDifferentSong(_ s: Song) {
        let vc = PlayerViewController(song: s)
        var stack = navigationController?.viewControllers ?? []
        if !stack.isEmpty { stack[stack.count - 1] = vc }
        navigationController?.setViewControllers(stack, animated: false)
    }

    func showNowPlayingInfo() {
        guard let p = player else { return }
        NowPlayingCenter.shared.show(song: song, elapsed: p.currentTime, duration: p.duration,
                                     isPlaying: p.isPlaying)
        // 歌词 Live Activity：当前句 + 下一句（按句更新）
        if #available(iOS 16.1, *) {
            let (cur, nxt) = currentLyricTexts()
            LiveActivityBridge.shared.start(song: song, currentLine: cur, nextLine: nxt,
                                            elapsed: p.currentTime, duration: p.duration,
                                            guideOn: guideOn)
        }
    }

    private func currentLyricTexts() -> (String, String) {
        let cur = activeIndex >= 0 && activeIndex < lines.count ? lines[activeIndex].text : song.title
        let nxt = activeIndex + 1 < lines.count ? lines[activeIndex + 1].text : ""
        return (cur, nxt)
    }
}

// MARK: - T1-3 导唱（原唱伴唱，跟伴奏进度、不进录音）
extension PlayerViewController {
    @objc private func toggleGuide() {
        guard guideAvailable, guidePlayer != nil else {
            showShortToast(guideBlockReason.isEmpty ? "这首歌暂无校验通过的导唱，暂不能用" : guideBlockReason)
            return
        }
        guideOn.toggle()
        navigationItem.rightBarButtonItem?.title = guideOn ? "导唱:开" : "导唱:关"
        navigationItem.rightBarButtonItem?.tintColor = guideOn ? Theme2.gold : .systemBlue
        sourceBadge.text = guideOn ? " 伴奏 + 导唱 " : (currentPlayedAcc ? " 伴奏 " : " 原唱 ")
        if guideOn {
            syncGuideVocal(to: player?.currentTime ?? 0)
            guidePlayer?.volume = 0
            guidePlayer?.play()
            UIView.animate(withDuration: 0.1) { self.guidePlayer?.volume = 0.85 }  // 默认 100%：近似原声
            startGuideRealign()
        } else {
            UIView.animate(withDuration: 0.1, animations: { self.guidePlayer?.volume = 0 }) { _ in
                self.guidePlayer?.pause()
            }
            stopGuideRealign()
        }
    }

    /// 导唱轨对齐到伴奏进度（打开时 / seek 后调用）
    func syncGuideVocal(to t: TimeInterval) {
        guard guideOn, let g = guidePlayer else { return }
        let dur = g.duration
        let target = max(0, t + GuideAlignment.offset(for: song))
        g.currentTime = max(0, min(target, dur > 0 ? dur - 0.05 : target))
        if player?.isPlaying == true && !g.isPlaying { g.play() }
    }

    /// 每 1s 检查偏差 >80ms 则重对齐（防止两轨时钟漂移）
    private func startGuideRealign() {
        stopGuideRealign()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self, self.guideOn, let p = self.player, let g = self.guidePlayer else { return }
            let target = max(0, p.currentTime + GuideAlignment.offset(for: self.song))
            if abs(g.currentTime - target) > 0.08 {
                g.currentTime = max(0, min(target, g.duration > 0 ? g.duration - 0.05 : target))
            }
        }
        RunLoop.main.add(t, forMode: .common)
        guideRealignTimer = t
    }
    private func stopGuideRealign() {
        guideRealignTimer?.invalidate(); guideRealignTimer = nil
    }
}

/// 导唱对齐校验表：只放行"伴奏与原唱同源、对得上"的曲目。
/// 表文件 acc_alignment.json 可选（由离线互相关校验生成）；表内按记录判定，
/// 表外按伴奏来源做同源兜底，避免把 QQ 官方伴奏 / 原曲分离伴奏误杀。
enum GuideAlignment {
    private static let records: [String: [String: Any]] = {
        guard let url = Bundle.main.url(forResource: "acc_alignment", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var out: [String: [String: Any]] = [:]
        for it in arr { if let id = it["id"] as? String { out[id] = it } }
        return out
    }()
    // 兜底词表（表外曲目才用）：第三方翻奏/铃声/儿歌伴奏等明显非原版来源
    private static let disallowedSources = ["铃声", "翻唱", "纯音乐", "钢琴曲", "钢琴", "儿童",
                                            "宝宝巴士", "八音盒", "DJ彼岸", "星辞99", "厚土小姐", "李添兵", "张笑添"]
    /// 查记录：优先按归一化歌名（与 AccIndex.normalized 一致），再兼容 song.id
    private static func record(_ song: Song) -> [String: Any]? {
        let key = AccIndex.normalized(song.title)
        if !key.isEmpty, let r = records[key] { return r }
        return records[song.id]
    }
    static func isVerified(_ song: Song) -> Bool {
        if let rec = record(song) { return (rec["verified"] as? Bool) ?? true }
        let src = AccIndex.source(for: song.title) ?? ""
        return !disallowedSources.contains { src.contains($0) }
    }
    static func offset(for song: Song) -> TimeInterval {
        if let rec = record(song), let v = rec["offset"] as? NSNumber { return v.doubleValue }
        return 0
    }
}

// MARK: - T2-4 升降调（离线渲染变调伴奏，不改变时长，人声无需变调即对齐）
extension PlayerViewController {
    private func applyKeyShift(_ semis: Int) {
        guard let accURL = media.localURL(song: song, kind: .acc) else {
            showShortToast("这首歌没有伴奏，无法变调")
            return
        }
        let wasPlaying = player?.isPlaying ?? false
        let pos = player?.currentTime ?? 0
        if semis == 0 {
            // 回到原调：直接播原始伴奏缓存
            do {
                let p = try AVAudioPlayer(contentsOf: accURL)
                p.delegate = self
                p.volume = MixPrefs.accVol
                p.prepareToPlay()
                player = p
                p.currentTime = pos
                if wasPlaying { p.play() }
                sourceBadge.text = " 伴奏 · 原调 "
            } catch { showShortToast("变调恢复失败") }
            return
        }
        let cacheKey = AccIndex.normalized(song.title) + "|\(semis)"
        guard let shifted = KeyShifter.shiftedAcc(from: accURL, semitones: semis, cacheKey: cacheKey) else {
            showShortToast("变调渲染失败，请重试")
            return
        }
        do {
            let p = try AVAudioPlayer(contentsOf: shifted)
            p.delegate = self
            p.volume = MixPrefs.accVol
            p.prepareToPlay()
            player = p
            p.currentTime = min(pos, p.duration)
            if wasPlaying { p.play() }
            sourceBadge.text = " 伴奏 · \(KeyShifter.shortLabel(semis)) "
            showShortToast("已变调：\(KeyShifter.label(semis))")
        } catch { showShortToast("变调播放失败") }
    }
}
