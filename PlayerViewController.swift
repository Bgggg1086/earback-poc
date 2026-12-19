import UIKit
import AVFoundation

/// 演唱页：伴奏/原唱切换 + 歌词逐行高亮 + 录音（倒计时/红点/电平）+ 句末评分 + 耳返开关/音量
final class PlayerViewController: UIViewController, AVAudioPlayerDelegate {

    private let song: Song
    private let api = MusicAPI()
    private let engine = RemoteIOEngine()
    private let recorder = VocalRecorder()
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
    private enum RecState { case idle, countdown, recording }
    private var recState: RecState = .idle
    private var currentTakeId: String?
    private var countdownTimer: Timer?
    private var countdownLeft = 3
    private let countdownOverlay = UILabel()

    // 播放源
    private var preferAccompaniment = true
    private var forceOriginal: Bool
    private var currentInfo: PlayResult?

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
        countdownTimer?.invalidate()
        if recState == .recording { recorder.stop() }
        player?.stop()
        engine.recorder = nil
        engine.stop()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "演唱"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemBackground
        buildUI()
        loadSong(preferAccompaniment: !forceOriginal)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopAll()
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
        progressSlider.isContinuous = true
        progressSlider.minimumTrackTintColor = Theme.accent
        progressSlider.addTarget(self, action: #selector(seekChanged), for: .valueChanged)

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

        view.addSubview(titleLabel)
        view.addSubview(artistLabel)
        view.addSubview(sourceBadge)
        view.addSubview(scoreLabel)
        view.addSubview(lyricScroll)
        lyricScroll.addSubview(stackView)
        view.addSubview(card)
        view.addSubview(countdownOverlay)

        let cardViews: [UIView] = [
            timeLabel, progressSlider, playButton, sourceSwitch, singButton,
            recStatusLabel, levelView,
            earbackLabel, earbackSwitch,
            earbackVolumeLabel, earbackVolumeSlider, earbackVolumeValue
        ]
        for v in cardViews { card.addSubview(v) }
        levelView.addSubview(levelFill)

        let allViews: [UIView] = [titleLabel, artistLabel, sourceBadge, scoreLabel,
                                  lyricScroll, stackView, card, countdownOverlay] + cardViews + [levelFill]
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

            scoreLabel.topAnchor.constraint(equalTo: sourceBadge.bottomAnchor, constant: 3),
            scoreLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            scoreLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            lyricScroll.topAnchor.constraint(equalTo: scoreLabel.bottomAnchor, constant: 2),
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
            timeLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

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
            countdownOverlay.heightAnchor.constraint(equalToConstant: 140)
        ])
        levelWidth = levelFill.widthAnchor.constraint(equalTo: levelView.widthAnchor, multiplier: 0)
        levelWidth?.isActive = true

        if !EarbackPrefs.enabled { earbackSwitch.isOn = false }
        engine.recorder = recorder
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
        setPlaceholder("正在获取歌曲…")
        api.play(song: song, preferAccompaniment: prefer) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure(let err):
                    self.setPlaceholder("加载失败：\(err.localizedDescription)")
                case .success(let info):
                    self.handle(info)
                }
            }
        }
    }

    private func handle(_ info: PlayResult) {
        currentInfo = info
        if !info.title.isEmpty { titleLabel.text = info.title }
        // #11 副标题修正：只显示歌手，不再把音源名（咪咕等）当副标题
        artistLabel.text = info.artist.isEmpty ? song.artist : info.artist

        sourceBadge.isHidden = false
        if info.isAccompaniment {
            sourceBadge.text = " 伴奏·伴唱版 "
            sourceSwitch.selectedSegmentIndex = 0
        } else {
            sourceBadge.text = " 原唱 "
            sourceSwitch.selectedSegmentIndex = 1
        }

        let parsed = LRC.parse(info.lyric)
        if parsed.isEmpty {
            setPlaceholder("纯伴奏 · 暂无歌词\n点任意位置可拖动进度")
        } else {
            setLyrics(parsed)
        }

        guard let url = URL(string: info.url) else {
            timeLabel.text = "播放地址无效"
            return
        }
        timeLabel.text = "正在加载音频…"
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let data = data, !data.isEmpty else {
                    self.timeLabel.text = "音频下载失败"
                    return
                }
                do {
                    let p = try AVAudioPlayer(data: data)
                    p.delegate = self
                    p.prepareToPlay()
                    p.volume = 1.0
                    self.player = p
                    self.didFinish = false
                    self.progressSlider.minimumValue = 0
                    self.progressSlider.maximumValue = Float(max(p.duration, 0.1))
                    self.startEarbackIfNeeded()
                    p.play()
                    self.setPlayIcon("pause.fill")
                    self.startTimer()
                } catch {
                    self.timeLabel.text = "音频播放失败"
                }
            }
        }.resume()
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
        if recState == .recording { finishRecording(save: true) }
        stopAll()
        loadSong(preferAccompaniment: wantAcc)
    }

    // MARK: - 录音状态机

    @objc private func singTapped() {
        switch recState {
        case .idle: startCountdown()
        case .countdown: break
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
            message: "请到 系统设置 > Singing 打开麦克风权限后再开始唱。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    private func startCountdown() {
        checkMicPermissionThen { [weak self] in
            guard let self = self else { return }
            self.recState = .countdown
            self.countdownLeft = 3
            self.countdownOverlay.isHidden = false
            self.countdownOverlay.text = "3"
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            self.countdownTimer?.invalidate()
            self.countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.countdownTick()
            }
        }
    }

    @objc private func countdownTick() {
        countdownLeft -= 1
        if countdownLeft > 0 {
            countdownOverlay.text = "\(countdownLeft)"
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        } else {
            countdownTimer?.invalidate()
            countdownTimer = nil
            countdownOverlay.text = "开唱!"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.countdownOverlay.isHidden = true
                self?.beginRecording()
            }
        }
    }

    private func beginRecording() {
        guard let p = player else { return }
        p.currentTime = 0
        didFinish = false
        if !p.isPlaying { p.play(); setPlayIcon("pause.fill") }
        startTimer()

        currentTakeId = "\(Int(Date().timeIntervalSince1970))"
        if let tid = currentTakeId { try? recorder.start(takeId: tid) }
        scorer.reset()
        updateLyrics(at: 0, force: true)
        scorer.beginLine()

        recState = .recording
        var cfg = UIButton.Configuration.filled()
        cfg.title = "停止并保存"
        cfg.image = UIImage(systemName: "stop.circle.fill",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        cfg.imagePadding = 6
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = .systemGray
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 18)
        singButton.configuration = cfg
    }

    private func finishRecording(save: Bool) {
        guard recState == .recording else { return }
        let valid = recorder.stop()
        recState = .idle
        recStatusLabel.text = ""
        levelWidth?.constant = 0

        var cfg = UIButton.Configuration.filled()
        cfg.title = "再唱一遍"
        cfg.image = UIImage(systemName: "mic.circle.fill",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        cfg.imagePadding = 6
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = .systemRed
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 18)
        singButton.configuration = cfg

        if save && valid, let tid = currentTakeId {
            let meta = TakeMeta(
                takeId: tid,
                songId: song.id,
                title: song.title,
                artist: song.artist,
                startedAt: String(Int(Date().timeIntervalSince1970)),
                durationSec: recorder.durationSec(),
                sampleRate: 48000,
                isAccompaniment: currentInfo?.isAccompaniment ?? true,
                totalScore: scorer.average,
                grade: scorer.grade,
                lineScores: scorer.allScores)
            RecordingStore.saveMeta(meta)
            RecentStore.last = song
            showResult(score: scorer.average, grade: scorer.grade)
        } else if !valid {
            showShortToast("录制时间太短，未保存")
        }
    }

    private func showResult(score: Int, grade: String) {
        let alert = UIAlertController(
            title: "演唱完成 · \(grade)",
            message: "本次得分 \(score) 分\n录音已保存到「已录」，可试听或分享。",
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

    // MARK: - 播放控制

    @objc private func togglePlay() {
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
            setPlayIcon("play.fill")
        } else {
            p.play()
            setPlayIcon("pause.fill")
        }
    }

    @objc private func seekChanged() {
        guard let p = player else { return }
        didFinish = false
        p.currentTime = TimeInterval(progressSlider.value)
        updateLyrics(at: p.currentTime, force: true)
    }

    @objc private func lyricTapped(_ g: UITapGestureRecognizer) {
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
            if self.recState == .recording { self.finishRecording(save: true) }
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

        if recState == .recording {
            let level = recorder.currentLevel()
            recorder.resetPeak()
            levelWidth?.isActive = false
            levelWidth = levelFill.widthAnchor.constraint(equalTo: levelView.widthAnchor, multiplier: CGFloat(level))
            levelWidth?.isActive = true
            let sec = Int(recorder.durationSec())
            recStatusLabel.text = String(format: "● 正在录制 %02d:%02d", sec / 60, sec % 60)
            scorer.sample(level)
        }
    }

    private func timeText(_ t: TimeInterval, _ d: TimeInterval) -> String {
        let cur = max(0, Int(t))
        let total = max(0, Int(d))
        return String(format: "%d:%02d / %d:%02d", cur / 60, cur % 60, total / 60, total % 60)
    }

    private func stopAll() {
        timer?.invalidate()
        countdownTimer?.invalidate()
        timer = nil
        countdownTimer = nil
        if recState == .recording { recorder.stop() }
        recState = .idle
        player?.stop()
        player = nil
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
            if recState == .recording { scorer.beginLine() }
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

    private func scrollToActive() {
        guard activeIndex >= 0, activeIndex < labels.count else { return }
        view.layoutIfNeeded()
        let label = labels[activeIndex]
        let centerY = stackView.frame.minY + label.frame.midY
        var target = centerY - lyricScroll.bounds.height * 0.42
        let maxY = max(0, lyricScroll.contentSize.height - lyricScroll.bounds.height)
        target = max(0, min(maxY, target))
        lyricScroll.setContentOffset(CGPoint(x: 0, y: target), animated: true)
    }
}
