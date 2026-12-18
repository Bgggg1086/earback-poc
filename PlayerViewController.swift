import UIKit
import AVFoundation

/// 演唱页：歌词逐行高亮 + 行内渐进填色 + 点歌词跳转 + 耳返开关/音量（记忆）
final class PlayerViewController: UIViewController, AVAudioPlayerDelegate {

    private let song: Song
    private let api = MusicAPI()
    private let engine = RemoteIOEngine()

    // 顶部信息
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()

    // 歌词
    private let lyricScroll = UIScrollView()
    private let stackView = UIStackView()
    private var lines: [LyricLine] = []
    private var labels: [UILabel] = []
    private var activeIndex = -1
    private var lastFilled = -1

    // 底部控制卡片
    private let card = UIView()
    private let timeLabel = UILabel()
    private let progressSlider = UISlider()
    private let playButton = UIButton(type: .system)
    private let earbackLabel = UILabel()
    private let earbackSwitch = UISwitch()
    private let earbackVolumeLabel = UILabel()
    private let earbackVolumeSlider = UISlider()
    private let earbackVolumeValue = UILabel()

    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var didFinish = false

    init(song: Song) {
        self.song = song
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
        timer = nil
        player?.stop()
        player = nil
        engine.stop()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "演唱"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemBackground
        buildUI()
        loadSong()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopAll()
    }

    // MARK: - UI

    private func buildUI() {
        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.text = song.title

        artistLabel.font = .systemFont(ofSize: 14)
        artistLabel.textColor = .secondaryLabel
        artistLabel.textAlignment = .center
        artistLabel.numberOfLines = 1
        artistLabel.text = song.artist

        lyricScroll.showsVerticalScrollIndicator = false
        lyricScroll.alwaysBounceVertical = true

        stackView.axis = .vertical
        stackView.alignment = .fill
        stackView.spacing = 16
        stackView.isLayoutMarginsRelativeArrangement = true
        stackView.layoutMargins = UIEdgeInsets(top: 150, left: 0, bottom: 150, right: 0)

        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 26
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

        earbackLabel.text = "耳返"
        earbackLabel.font = .systemFont(ofSize: 15, weight: .medium)
        earbackSwitch.onTintColor = Theme.accent
        earbackSwitch.isOn = EarbackPrefs.enabled
        earbackSwitch.accessibilityLabel = "耳返开关"
        earbackSwitch.addTarget(self, action: #selector(earbackToggled), for: .valueChanged)

        earbackVolumeLabel.text = "耳返音量"
        earbackVolumeLabel.font = .systemFont(ofSize: 13)
        earbackVolumeLabel.textColor = .secondaryLabel

        earbackVolumeSlider.minimumValue = 0
        earbackVolumeSlider.maximumValue = 2
        earbackVolumeSlider.value = EarbackPrefs.volume
        earbackVolumeSlider.minimumTrackTintColor = Theme.accent
        earbackVolumeSlider.accessibilityLabel = "耳返音量"
        earbackVolumeSlider.addTarget(self, action: #selector(volumeChanged), for: .valueChanged)

        earbackVolumeValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        earbackVolumeValue.textColor = .secondaryLabel
        earbackVolumeValue.textAlignment = .right
        earbackVolumeValue.text = String(format: "%.1f", EarbackPrefs.volume)

        view.addSubview(titleLabel)
        view.addSubview(artistLabel)
        view.addSubview(lyricScroll)
        lyricScroll.addSubview(stackView)
        view.addSubview(card)

        let cardViews: [UIView] = [
            timeLabel, progressSlider, playButton,
            earbackLabel, earbackSwitch,
            earbackVolumeLabel, earbackVolumeSlider, earbackVolumeValue
        ]
        for v in cardViews { card.addSubview(v) }

        let allViews: [UIView] = [titleLabel, artistLabel, lyricScroll, stackView, card] + cardViews
        for v in allViews { v.translatesAutoresizingMaskIntoConstraints = false }

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            artistLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            artistLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            lyricScroll.topAnchor.constraint(equalTo: artistLabel.bottomAnchor, constant: 4),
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

            timeLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            timeLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            timeLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            progressSlider.topAnchor.constraint(equalTo: timeLabel.bottomAnchor, constant: 4),
            progressSlider.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            progressSlider.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            playButton.topAnchor.constraint(equalTo: progressSlider.bottomAnchor, constant: 8),
            playButton.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 56),
            playButton.heightAnchor.constraint(equalToConstant: 56),

            earbackLabel.topAnchor.constraint(equalTo: playButton.bottomAnchor, constant: 12),
            earbackLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            earbackSwitch.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            earbackSwitch.centerYAnchor.constraint(equalTo: earbackLabel.centerYAnchor),

            earbackVolumeLabel.topAnchor.constraint(equalTo: earbackLabel.bottomAnchor, constant: 14),
            earbackVolumeLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            earbackVolumeLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),

            earbackVolumeSlider.leadingAnchor.constraint(equalTo: earbackVolumeLabel.trailingAnchor, constant: 10),
            earbackVolumeSlider.trailingAnchor.constraint(equalTo: earbackVolumeValue.leadingAnchor, constant: -8),
            earbackVolumeSlider.centerYAnchor.constraint(equalTo: earbackVolumeLabel.centerYAnchor),

            earbackVolumeValue.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            earbackVolumeValue.centerYAnchor.constraint(equalTo: earbackVolumeLabel.centerYAnchor),
            earbackVolumeValue.widthAnchor.constraint(equalToConstant: 34)
        ])

        // 首次进入若上次已关闭耳返，开关同步为关；引擎不启动
        if !EarbackPrefs.enabled {
            earbackSwitch.isOn = false
        }
    }

    private func setPlayIcon(_ name: String) {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = Theme.accent
        cfg.baseForegroundColor = .white
        cfg.image = UIImage(systemName: name,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .bold))
        playButton.configuration = cfg
        switch name {
        case "pause.fill": playButton.accessibilityLabel = "暂停"
        case "play.fill": playButton.accessibilityLabel = "播放"
        default: playButton.accessibilityLabel = "重唱"
        }
    }

    // MARK: - 加载歌曲

    private func loadSong() {
        setPlaceholder("正在获取歌曲…")
        api.play(song: song) { [weak self] result in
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
        if !info.title.isEmpty { titleLabel.text = info.title }
        let baseArtist = info.artist.isEmpty ? song.artist : info.artist
        artistLabel.text = info.src.isEmpty ? baseArtist : baseArtist + " · " + info.src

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
            let l = UILabel()
            l.text = line.text
            l.numberOfLines = 0
            l.textAlignment = .center
            l.font = .systemFont(ofSize: 16)
            l.textColor = .secondaryLabel
            l.isUserInteractionEnabled = true
            l.tag = i
            l.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(lyricTapped(_:))))
            stackView.addArrangedSubview(l)
            labels.append(l)
        }
    }

    // MARK: - 耳返控制

    private func startEarbackIfNeeded() {
        guard earbackSwitch.isOn, !engine.isRunning else { return }
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            do {
                try engine.start(speaker: false)
                engine.passthrough = true
                engine.volume = earbackVolumeSlider.value
            } catch {
                earbackSwitch.setOn(false, animated: true)
                let alert = UIAlertController(
                    title: "耳返启动失败",
                    message: "\(error)\n请检查麦克风权限；伴奏仍会正常播放。",
                    preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default))
                present(alert, animated: true)
            }
        case .undetermined:
            session.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if granted {
                        self.startEarbackIfNeeded()
                    } else {
                        self.earbackSwitch.setOn(false, animated: true)
                        EarbackPrefs.enabled = false
                    }
                }
            }
        case .denied:
            earbackSwitch.setOn(false, animated: true)
            EarbackPrefs.enabled = false
            let alert = UIAlertController(
                title: "麦克风未授权",
                message: "请到 系统设置 > Singing 打开麦克风权限后再开启耳返；伴奏仍可正常播放。",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        @unknown default:
            break
        }
    }

    @objc private func earbackToggled() {
        EarbackPrefs.enabled = earbackSwitch.isOn
        UISelectionFeedbackGenerator().selectionChanged()
        if earbackSwitch.isOn {
            if engine.isRunning {
                engine.passthrough = true
            } else {
                startEarbackIfNeeded()
            }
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

    /// 点歌词任意一行 → 直接跳到那一句（卡拉OK点唱机的“点哪唱哪”）
    @objc private func lyricTapped(_ g: UITapGestureRecognizer) {
        guard let p = player, let i = g.view?.tag, i >= 0, i < lines.count else { return }
        didFinish = false
        p.currentTime = lines[i].time
        if !p.isPlaying {
            p.play()
            setPlayIcon("pause.fill")
            startTimer()
        }
        progressSlider.value = Float(p.currentTime)
        updateLyrics(at: p.currentTime, force: true)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
        if !progressSlider.isTracking {
            progressSlider.value = Float(t)
        }
        timeLabel.text = timeText(t, p.duration)
        updateLyrics(at: t)
    }

    private func timeText(_ t: TimeInterval, _ d: TimeInterval) -> String {
        let cur = max(0, Int(t))
        let total = max(0, Int(d))
        return String(format: "%d:%02d / %d:%02d", cur / 60, cur % 60, total / 60, total % 60)
    }

    private func stopAll() {
        timer?.invalidate()
        timer = nil
        player?.stop()
        player = nil
        engine.stop()
    }

    // MARK: - 歌词同步

    private func updateLyrics(at t: TimeInterval, force: Bool = false) {
        guard !lines.isEmpty, labels.count == lines.count else { return }
        var idx = -1
        for i in 0..<lines.count {
            if lines[i].time <= t + 0.05 { idx = i } else { break }
        }
        if idx != activeIndex || force {
            activeIndex = idx
            lastFilled = -1
            refreshStyle()
            if idx >= 0 { scrollToActive() }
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
                label.font = UIFont.systemFont(ofSize: 20, weight: .semibold)
                label.textColor = .label
            } else {
                label.font = UIFont.systemFont(ofSize: 16, weight: .regular)
                label.textColor = i < activeIndex ? UIColor.tertiaryLabel : UIColor.secondaryLabel
                label.attributedText = nil
                label.text = lines[i].text
            }
        }
    }

    /// 激活行：已唱到的前缀用主文字色，未唱部分用次要色
    private func karaokeText(_ text: String, filled: Int) -> NSAttributedString {
        let font = UIFont.systemFont(ofSize: 20, weight: .semibold)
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
