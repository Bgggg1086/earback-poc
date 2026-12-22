import UIKit
import AVFoundation

/// 逐句编辑页：点某一句「重唱」→ 3 秒倒计时 → 伴奏从该句前 1 秒起播并开始录这一句 → 替换原句并重拼人声；
/// 混响滑杆实时改变试听效果；「保存混音」导出 MP3 供分享。
final class TakeEditorViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, AVAudioPlayerDelegate {

    private enum Stage { case idle, countdown, preroll, recording }

    private var meta: TakeMeta
    private let song: Song
    private let deleteOnExit: Bool

    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let header = UIView()
    private let headerTitle = UILabel()
    private let headerSub = UILabel()
    private let card = UIView()
    private let playBtn = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let reverbLabel = UILabel()
    private let reverbSlider = UISlider()
    private let reverbValue = UILabel()
    private let formatPicker = UISegmentedControl(items: ["MP3 128K", "WAV 无损"])
    private let saveBtn = UIButton(type: .system)
    private let shareBtn = UIButton(type: .system)

    private var lyricLines: [LyricLine] = []
    private var lineStarts: [Double] = []
    private var scores: [Int?] = []
    private var reverbWet: Float = 0
    private var hasMix = false
    private var exportFmt: ExportFormat = .mp3
    private var lastExport: ExportResult?

    // 音频
    private let mixPlayer = TakeMixPlayer()
    private let engine = RemoteIOEngine()
    private let recorder = VocalRecorder()
    private var accWorkURL: URL?
    private var vocalWorkURL: URL?
    private var segmentsReady = false
    private var accPlayer: AVAudioPlayer?

    // 试听状态
    private var previewTimer: Timer?
    private var previewStart: Date?
    private var previewFrom: Double = 0
    private var previewDur: Double = 0

    // 重唱状态
    private var stage: Stage = .idle
    private var retakeLine: Int?
    private var retakeWin: (segment: Int, start: Double, end: Double)?
    private var retakeTimer: Timer?
    private var retakeStartDate: Date?
    private var countdownTimer: Timer?
    private let countdownLabel = UILabel()   // 3-2-1 大字倒计时
    private var pendingRetake: (line: Int, win: (segment: Int, start: Double, end: Double))?

    // 重录片段：标准音参考线 + 实时音准评分（与演唱页同款）
    private let pitchLine = PitchLineView()
    private let retakeScoreLabel = UILabel()
    private let scorer = ScoreEngine()
    private var pitchTracker: PitchTracker?
    private var melody: Melody?
    private var liveAccum: Float = 0
    private var liveCount: Int = 0

    init(meta: TakeMeta, deleteOnExit: Bool = false) {
        self.meta = meta
        self.deleteOnExit = deleteOnExit
        self.song = Song(id: meta.songId, title: meta.title, artist: meta.artist,
                         duration: "", album: "", src: "", tag: "")
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        retakeTimer?.invalidate()
        countdownTimer?.invalidate()
        previewTimer?.invalidate()
        pitchTracker?.stop()
        engine.pitchTracker = nil
        engine.recorder = nil
        engine.stop()
        mixPlayer.stop()
        accPlayer?.stop()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "逐句编辑"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = Theme2.bgDeep
        reverbWet = Float(meta.reverb ?? 0)
        hasMix = FileManager.default.fileExists(atPath: RecordingStore.mixURL(takeId: meta.takeId).path)
        setupLyric()
        buildUI()
        prepareMedia()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopPreview()
        if stage != .idle { cancelRetake() }
        persistEdits()
    }

    // MARK: - UI

    private func buildUI() {
        table.dataSource = self
        table.delegate = self
        table.register(LineEditorCell.self, forCellReuseIdentifier: "line")
        table.register(UITableViewCell.self, forCellReuseIdentifier: "hint")
        table.backgroundColor = Theme2.bgDeep
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 56
        table.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        table.tableHeaderView = makeHeader()
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)

        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        buildPlayButton()
        playBtn.addTarget(self, action: #selector(playTapped), for: .touchUpInside)

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 2
        statusLabel.text = "正在准备编辑…"

        reverbLabel.text = "混响"
        reverbLabel.font = .systemFont(ofSize: 14, weight: .medium)

        reverbSlider.minimumValue = 0
        reverbSlider.maximumValue = 1
        reverbSlider.value = reverbWet
        reverbSlider.minimumTrackTintColor = Theme.accent
        reverbSlider.addTarget(self, action: #selector(reverbChanged), for: .valueChanged)

        reverbValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        reverbValue.textColor = .secondaryLabel
        reverbValue.textAlignment = .right
        reverbValue.text = "\(Int((reverbWet * 100).rounded()))%"

        formatPicker.selectedSegmentIndex = 0
        formatPicker.addTarget(self, action: #selector(formatChanged), for: .valueChanged)

        var saveCfg = UIButton.Configuration.filled()
        saveCfg.title = "保存混音"
        saveCfg.image = UIImage(systemName: "square.and.arrow.down",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        saveCfg.imagePadding = 5
        saveCfg.cornerStyle = .capsule
        saveCfg.baseBackgroundColor = Theme.accent
        saveCfg.baseForegroundColor = .white
        saveCfg.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
        saveBtn.configuration = saveCfg
        saveBtn.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)

        var shareCfg = UIButton.Configuration.tinted()
        shareCfg.title = "分享"
        shareCfg.image = UIImage(systemName: "square.and.arrow.up",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        shareCfg.imagePadding = 5
        shareCfg.cornerStyle = .capsule
        shareCfg.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
        shareBtn.configuration = shareCfg
        shareBtn.addTarget(self, action: #selector(shareTapped), for: .touchUpInside)

        let views: [UIView] = [playBtn, statusLabel, reverbLabel, reverbSlider, reverbValue, formatPicker, saveBtn, shareBtn]
        for v in views { card.addSubview(v); v.translatesAutoresizingMaskIntoConstraints = false }
        table.translatesAutoresizingMaskIntoConstraints = false

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: safe.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: card.topAnchor, constant: -4),

            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            card.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),

            playBtn.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            playBtn.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            playBtn.widthAnchor.constraint(equalToConstant: 42),
            playBtn.heightAnchor.constraint(equalToConstant: 42),

            statusLabel.centerYAnchor.constraint(equalTo: playBtn.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: playBtn.trailingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),

            reverbLabel.topAnchor.constraint(equalTo: playBtn.bottomAnchor, constant: 10),
            reverbLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            reverbLabel.widthAnchor.constraint(equalToConstant: 34),

            reverbValue.centerYAnchor.constraint(equalTo: reverbLabel.centerYAnchor),
            reverbValue.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            reverbValue.widthAnchor.constraint(equalToConstant: 46),

            reverbSlider.centerYAnchor.constraint(equalTo: reverbLabel.centerYAnchor),
            reverbSlider.leadingAnchor.constraint(equalTo: reverbLabel.trailingAnchor, constant: 8),
            reverbSlider.trailingAnchor.constraint(equalTo: reverbValue.leadingAnchor, constant: -8),

            formatPicker.topAnchor.constraint(equalTo: reverbSlider.bottomAnchor, constant: 8),
            formatPicker.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            formatPicker.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),

            saveBtn.topAnchor.constraint(equalTo: formatPicker.bottomAnchor, constant: 8),
            saveBtn.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            saveBtn.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),

            shareBtn.centerYAnchor.constraint(equalTo: saveBtn.centerYAnchor),
            shareBtn.leadingAnchor.constraint(equalTo: saveBtn.trailingAnchor, constant: 10),
            shareBtn.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -16)
        ])

        // 3-2-1 倒计时大字（覆盖全屏，默认隐藏）
        countdownLabel.font = .systemFont(ofSize: 96, weight: .bold)
        countdownLabel.textColor = .white
        countdownLabel.textAlignment = .center
        countdownLabel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        countdownLabel.layer.cornerRadius = 24
        countdownLabel.layer.cornerCurve = .continuous
        countdownLabel.clipsToBounds = true
        countdownLabel.isHidden = true
        countdownLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(countdownLabel)
        NSLayoutConstraint.activate([
            countdownLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            countdownLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            countdownLabel.widthAnchor.constraint(equalToConstant: 180),
            countdownLabel.heightAnchor.constraint(equalToConstant: 180)
        ])

        // 重唱时的标准音参考线 + 实时音准分（与演唱页同款，放在最上方，重唱时才显示）
        pitchLine.isHidden = true
        pitchLine.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pitchLine)
        retakeScoreLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        retakeScoreLabel.textColor = Theme.accent
        retakeScoreLabel.textAlignment = .center
        retakeScoreLabel.text = "标准音参考 · 实时音准 —"
        retakeScoreLabel.isHidden = true
        retakeScoreLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(retakeScoreLabel)
        NSLayoutConstraint.activate([
            pitchLine.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            pitchLine.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            pitchLine.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            pitchLine.heightAnchor.constraint(equalToConstant: 54),
            retakeScoreLabel.topAnchor.constraint(equalTo: pitchLine.bottomAnchor, constant: 2),
            retakeScoreLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            retakeScoreLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])

        updatePlayIcon(false)
    }

    private func makeHeader() -> UIView {
        header.frame = CGRect(x: 0, y: 0, width: 0, height: 78)
        headerTitle.font = .systemFont(ofSize: 19, weight: .bold)
        headerTitle.numberOfLines = 2
        headerTitle.text = meta.title
        headerSub.font = .systemFont(ofSize: 12)
        headerSub.textColor = .secondaryLabel
        headerSub.numberOfLines = 2
        let total = meta.totalScore.map { "总分 \($0) · \(meta.grade ?? "")" } ?? "未评分"
        let d = displayDate(meta.startedAt)
        headerSub.text = "\(meta.artist) · \(d) · \(Int(meta.durationSec))秒 · \(total)\n点任意一句「重唱」→ 3 秒倒计时 → 从这句前 1 秒起录；下方选格式导出（MP3 128K / WAV 无损）+ LRC + 封面"
        for v in [headerTitle, headerSub] {
            header.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            headerTitle.topAnchor.constraint(equalTo: header.topAnchor, constant: 6),
            headerTitle.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            headerTitle.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            headerSub.topAnchor.constraint(equalTo: headerTitle.bottomAnchor, constant: 4),
            headerSub.leadingAnchor.constraint(equalTo: headerTitle.leadingAnchor),
            headerSub.trailingAnchor.constraint(equalTo: headerTitle.trailingAnchor)
        ])
        return header
    }

    private func buildPlayButton() {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = Theme.accent
        cfg.baseForegroundColor = .white
        cfg.image = UIImage(systemName: "play.fill",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        playBtn.configuration = cfg
    }

    private func updatePlayIcon(_ playing: Bool) {
        var cfg = playBtn.configuration ?? UIButton.Configuration.filled()
        cfg.image = UIImage(systemName: playing ? "stop.fill" : "play.fill",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        playBtn.configuration = cfg
    }

    private func setStatus(_ text: String) {
        statusLabel.text = text
    }

    private func showAlert(_ text: String) {
        let a = UIAlertController(title: "提示", message: text, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default))
        present(a, animated: true)
    }

    // MARK: - 歌词与数据

    private func setupLyric() {
        let raw = meta.lyricRaw ?? ""
        lyricLines = LRC.parse(raw)
        if let ls = meta.lineStarts, lyricLines.isEmpty == false, ls.count >= lyricLines.count {
            lineStarts = Array(ls.prefix(lyricLines.count))
        } else {
            lineStarts = lyricLines.map { $0.time }
        }
        let old = meta.lineScores ?? []
        scores = (0..<lyricLines.count).map { $0 < old.count && old[$0] > 0 ? old[$0] : nil }
    }

    private func persistEdits() {
        meta.reverb = Double(reverbWet)
        meta.lineStarts = lineStarts
        meta.lineScores = scores.map { $0 ?? 0 }
        RecordingStore.updateMeta(meta)
    }

    // MARK: - 准备音频

    private func prepareMedia() {
        setStatus("正在准备编辑…")
        MediaStore.shared.prepare(song: song, preferAcc: true, progress: { [weak self] label, p in
            DispatchQueue.main.async {
                guard let self = self, self.stage == .idle else { return }
                self.setStatus(String(format: "正在下载%@ %.0f%%", label, p * 100))
            }
        }) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                var accSrc: URL?
                if case .success(let ps) = result {
                    accSrc = ps.accLocal ?? ps.origLocal
                    // 重唱标准音参考：从原唱提取旋律（本机 YIN，落盘缓存），供音高线+实时音准
                    if let orig = ps.origLocal {
                        let key = self.song.id.isEmpty ? self.song.title : self.song.id
                        MelodyStore.ensure(origURL: orig, key: key) { [weak self] m in
                            DispatchQueue.main.async { self?.melody = m }
                        }
                    }
                    // 老录音没存歌词 → 用接口补上，才能按句重唱
                    if (self.meta.lyricRaw ?? "").isEmpty, !ps.sources.lyric.isEmpty {
                        self.meta.lyricRaw = ps.sources.lyric
                        self.meta.title = ps.sources.title.isEmpty ? self.meta.title : ps.sources.title
                        self.meta.artist = ps.sources.artist.isEmpty ? self.meta.artist : ps.sources.artist
                        self.setupLyric()
                        self.table.reloadData()
                        RecordingStore.updateMeta(self.meta)
                    }
                }
                self.prepareAudioFiles(accSource: accSrc)
            }
        }
    }

    private func prepareAudioFiles(accSource: URL?) {
        let takeId = meta.takeId
        let starts = lineStarts
        let dur = max(meta.durationSec, 0.1)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var accWork: URL?
            if let src = accSource {
                let out = RecordingStore.takeDir(takeId: takeId).appendingPathComponent("acc_work.caf")
                if AudioIO.convertTo48kCAF(from: src, to: out) { accWork = out }
            }
            // 分段不存在 / 句数变了 → 按 LRC 句边界切
            let needCount = RecordingStore.boundaries(lineStarts: starts, duration: dur).count
            if !RecordingStore.hasSegments(takeId: takeId) || RecordingStore.segmentCount(takeId: takeId) != needCount {
                _ = RecordingStore.sliceIntoSegments(takeId: takeId, lineStarts: starts, duration: dur)
            }
            let work = RecordingStore.assembleWorkVocal(takeId: takeId)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.accWorkURL = accWork
                self.vocalWorkURL = work
                guard let w = work else {
                    self.setStatus("找不到原始人声录音，无法编辑")
                    return
                }
                self.mixPlayer.load(accURL: accWork, vocalURL: w)
                self.mixPlayer.setReverb(self.reverbWet)
                self.segmentsReady = true
                if self.lyricLines.isEmpty {
                    self.setStatus("这首歌没有歌词时间，暂不能按句重唱")
                } else {
                    self.setStatus("点任意一句重唱；拖动「混响」可实时试听效果")
                }
                self.table.reloadData()
            }
        }
    }

    // MARK: - 试听

    @objc private func playTapped() {
        if stage == .countdown {
            cancelRetake()
            setStatus("已取消重唱")
            return
        }
        if stage != .idle {
            finishRetake()
            return
        }
        if mixPlayer.isPlaying {
            stopPreview()
            setStatus("已停止试听")
            return
        }
        playPreview(from: 0)
    }

    private func playPreview(from time: TimeInterval) {
        guard let w = vocalWorkURL, segmentsReady else { return }
        stopPreview()
        mixPlayer.load(accURL: accWorkURL, vocalURL: w)
        mixPlayer.setReverb(reverbWet)
        mixPlayer.play(from: time)
        updatePlayIcon(true)
        previewStart = Date()
        previewFrom = time
        previewDur = max(0.5, mixPlayer.totalDuration - time)
        setStatus("试听中…（含混响 \(Int((reverbWet * 100).rounded()))%）")
        previewTimer?.invalidate()
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self = self, let st = self.previewStart else { return }
            if Date().timeIntervalSince(st) >= self.previewDur || !self.mixPlayer.isPlaying {
                self.stopPreview()
                if self.stage == .idle { self.setStatus("试听结束 · 可重唱某句或调混响后再听") }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        previewTimer = t
    }

    private func stopPreview() {
        previewTimer?.invalidate()
        previewTimer = nil
        previewStart = nil
        if mixPlayer.isPlaying { mixPlayer.stopPlayback() }
        updatePlayIcon(false)
    }

    @objc private func reverbChanged() {
        reverbWet = reverbSlider.value
        reverbValue.text = "\(Int((reverbWet * 100).rounded()))%"
        mixPlayer.setReverb(reverbWet)
        if mixPlayer.isPlaying {
            setStatus("试听中…（含混响 \(Int((reverbWet * 100).rounded()))%）")
        }
    }

    // MARK: - 逐句重唱

    private func checkMic(_ action: @escaping () -> Void) {
        let s = AVAudioSession.sharedInstance()
        switch s.recordPermission {
        case .granted:
            action()
        case .undetermined:
            s.requestRecordPermission { granted in
                DispatchQueue.main.async {
                    if granted { action() } else { self.showAlert("需要麦克风权限才能重唱：请到 系统设置 > Melody 打开") }
                }
            }
        case .denied:
            showAlert("需要麦克风权限才能重唱：请到 系统设置 > Melody 打开")
        @unknown default:
            break
        }
    }

    private func startRetake(line: Int) {
        guard stage == .idle else { return }
        guard !lyricLines.isEmpty else { showAlert("这首歌没有歌词时间，无法按句重唱"); return }
        guard line >= 0, line < lyricLines.count else { return }
        guard segmentsReady, vocalWorkURL != nil else { setStatus("录音尚未准备好，请稍候再试"); return }
        guard let win = RecordingStore.window(forLine: line, lineStarts: lineStarts, duration: meta.durationSec) else {
            showAlert("这一句太靠后或太短，暂时无法单独重唱")
            return
        }
        checkMic { [weak self] in self?.startCountdown(line: line, win: win) }
    }

    /// 3 秒倒计时 → 结束再真正开始（伴奏从这句前 1 秒起播并录音）
    private func startCountdown(line: Int, win: (segment: Int, start: Double, end: Double)) {
        guard stage == .idle else { return }
        pendingRetake = (line, win)
        stage = .countdown
        countdownLabel.isHidden = false
        setStatus("准备重唱第 \(line + 1) 句 · 3 秒后开始")
        var n = 3
        countdownLabel.text = "\(n)"
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
            guard let self = self else { t.invalidate(); return }
            n -= 1
            if n > 0 {
                self.countdownLabel.text = "\(n)"
            } else {
                t.invalidate()
                self.countdownTimer = nil
                self.countdownLabel.isHidden = true
                self.countdownLabel.text = "开唱"
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.countdownLabel.isHidden = true
                }
                guard let p = self.pendingRetake else { return }
                self.pendingRetake = nil
                self.beginRetake(line: p.line, win: p.win)
            }
        }
    }

    private func beginRetake(line: Int, win: (segment: Int, start: Double, end: Double)) {
        stopPreview()
        engine.passthrough = false
        engine.volume = 0
        engine.recorder = recorder
        do {
            try engine.start(speaker: true)
        } catch {
            engine.recorder = nil
            showAlert("录音启动失败：\(error.localizedDescription)")
            return
        }
        let preRoll = 1.0   // 从这句前 1 秒起播并开始录音
        let playFrom = max(0, win.start - preRoll)
        accPlayer?.stop()
        accPlayer = nil
        if let acc = accWorkURL {
            let p = try? AVAudioPlayer(contentsOf: acc)
            p?.delegate = self
            p?.prepareToPlay()
            p?.currentTime = playFrom
            p?.play()
            accPlayer = p
        }
        retakeLine = line
        retakeWin = win
        stage = .preroll
        retakeStartDate = Date()

        // 标准音参考线 + 实时音准：挂音高跟踪器，显示音高线
        pitchTracker = PitchTracker()
        engine.pitchTracker = pitchTracker
        pitchTracker?.start()
        pitchLine.melody = melody
        pitchLine.isRecording = true
        pitchLine.startFresh()
        pitchLine.isHidden = false
        retakeScoreLabel.isHidden = false
        liveAccum = 0; liveCount = 0
        // 给当前句设置参考旋律（供音准打分）
        let start = lineStarts[line]
        let end: Double = line + 1 < lineStarts.count ? lineStarts[line + 1] : start + 4.0
        if let ref = MelodyStore.lineRef(melody: melody, lineStart: start, lineEnd: end) {
            scorer.setReference(frames: ref.frames, start: ref.start, hop: ref.hop)
        } else {
            scorer.setReference(frames: [], start: 0, hop: 0)
        }
        retakeScoreLabel.text = melody == nil ? "标准音参考 · 正在提取原唱旋律…" : "黄线=原唱 · 红线=你唱"

        var cfg = playBtn.configuration ?? UIButton.Configuration.filled()
        cfg.image = UIImage(systemName: "stop.fill",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        cfg.baseBackgroundColor = .systemRed
        playBtn.configuration = cfg
        setStatus("第 \(line + 1) 句：伴奏即将响起，跟着唱完这一句")

        retakeTimer?.invalidate()
        let t = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.retakeTick() }
        RunLoop.main.add(t, forMode: .common)
        retakeTimer = t
    }

    private func retakeTick() {
        guard let win = retakeWin else { return }
        let songT: Double
        if let p = accPlayer {
            songT = p.currentTime
        } else {
            let elapsed = retakeStartDate.map { Date().timeIntervalSince($0) } ?? 0
            songT = max(0, win.start - 1.0) + elapsed
        }
        if stage == .preroll && songT >= win.start - 1.0 {
            do {
                try recorder.start(at: RecordingStore.takeDir(takeId: meta.takeId).appendingPathComponent("retake_tmp.caf"))
                stage = .recording
                setStatus("● 正在重唱第 \((retakeLine ?? 0) + 1) 句（含句前 1 秒），跟着伴奏唱完这一句（点红色按钮提前结束）")
            } catch {
                finishRetake()
            }
        } else if stage == .recording && songT >= win.end {
            finishRetake()
        }

        // 标准音参考线 + 实时音准推进（与演唱页同款）
        if stage == .preroll || stage == .recording {
            let latest = pitchTracker?.latest()
            let midi = latest?.midi ?? 0
            pitchLine.appendUser(t: songT, midi: midi)
            if stage == .recording, midi > 40 {
                scorer.samplePitch(t: songT, midi: midi)
                if let acc = livePitchScore(at: songT, midi: midi) {
                    liveAccum += acc
                    liveCount += 1
                    let pct = Int((liveAccum / Float(max(1, liveCount))) * 100)
                    retakeScoreLabel.text = "实时音准 \(pct)% · 唱完结算进这一句分数"
                }
            }
            pitchLine.update(time: songT)
        }
    }

    /// 重唱实时音准：用户音高 vs 参考旋律（八度折叠），0~1
    private func livePitchScore(at t: Double, midi: Float) -> Float? {
        guard let mel = melody, mel.hopMs > 0, !mel.frames.isEmpty else { return nil }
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

    private func cancelRetake() {
        retakeTimer?.invalidate()
        retakeTimer = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownLabel.isHidden = true
        pendingRetake = nil
        if stage == .recording { _ = recorder.stop() }
        pitchTracker?.stop()
        engine.pitchTracker = nil
        pitchTracker = nil
        pitchLine.isHidden = true
        retakeScoreLabel.isHidden = true
        accPlayer?.stop()
        accPlayer = nil
        engine.recorder = nil
        engine.stop()
        stage = .idle
        retakeWin = nil
        retakeLine = nil
        updatePlayIcon(false)
    }

    private func finishRetake() {
        guard stage != .idle else { return }
        retakeTimer?.invalidate()
        retakeTimer = nil
        countdownTimer?.invalidate()   // 防止倒计时回调残留触发二次 beginRetake
        countdownTimer = nil
        countdownLabel.isHidden = true
        pendingRetake = nil
        let wasRecording = stage == .recording
        if wasRecording { _ = recorder.stop() }
        // 冻结本次重唱的音准分（stop 前先取平均分）
        let pitchScore: Int? = liveCount > 0 ? Int((liveAccum / Float(liveCount)) * 100) : nil
        pitchTracker?.stop()
        engine.pitchTracker = nil
        pitchTracker = nil
        pitchLine.isHidden = true
        retakeScoreLabel.isHidden = true
        accPlayer?.stop()
        accPlayer = nil
        engine.recorder = nil
        engine.stop()
        stage = .idle
        updatePlayIcon(false)

        let win = retakeWin
        let line = retakeLine
        retakeWin = nil
        retakeLine = nil
        guard wasRecording, let win = win, let line = line else {
            setStatus("已取消重唱")
            return
        }

        setStatus("正在保存第 \(line + 1) 句…")
        let takeId = meta.takeId
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // 先录到临时文件，正常结束才替换原句分段（中途取消不破坏原录音）
            let tmp = RecordingStore.takeDir(takeId: takeId).appendingPathComponent("retake_tmp.caf")
            guard let raw = AudioIO.readMono48k(url: tmp), !raw.isEmpty else {
                DispatchQueue.main.async {
                    self?.setStatus("没录到声音，本次重唱已取消")
                }
                return
            }
            // 录音从这句前 1 秒开始，先丢掉开头 1 秒前奏，再对齐原句时间线
            let sr = AudioIO.sr
            let preRoll = Int(1.0 * Double(sr))
            var seg = raw.count > preRoll ? Array(raw.dropFirst(preRoll)) : []
            let want = max(1, Int((win.end - win.start) * sr))
            if seg.count > want {
                seg = Array(seg.prefix(want))
            } else if seg.count < want {
                seg.append(contentsOf: [Float](repeating: 0, count: want - seg.count))
            }
            var newScore: Int?
            if let ps = pitchScore {
                // 优先用实时音准分（标准音参考对比得出）
                newScore = max(0, min(100, ps))
            } else {
                // 兜底：没有参考旋律时用音量估算
                var sum: Double = 0
                for s in seg { sum += Double(s * s) }
                let rms = sqrt(sum / Double(max(1, seg.count)))
                let loud = min(1.0, rms / 0.12)
                newScore = max(0, min(100, Int((55.0 + 45.0 * loud).rounded())))
            }
            _ = RecordingStore.replaceSegment(takeId: takeId, index: win.segment, samples: seg)
            try? FileManager.default.removeItem(at: tmp)
            let work = RecordingStore.assembleWorkVocal(takeId: takeId)
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let w = work else {
                    self.setStatus("重唱保存失败，请再试一次")
                    return
                }
                self.vocalWorkURL = w
                if let s = newScore, line < self.scores.count { self.scores[line] = s }
                self.persistEdits()
                self.table.reloadRows(at: [IndexPath(row: line, section: 0)], with: .automatic)
                self.setStatus("第 \(line + 1) 句已重唱 ✓ 正在播放这一句，可调混响或再唱一次")
                self.playPreview(from: max(0, win.start - 0.3))
            }
        }
    }

    private func exportNow(format: ExportFormat, completion: @escaping (ExportResult?) -> Void) {
        let metaSnap = meta
        let acc = accWorkURL
        let wet = reverbWet
        let preset = FXPresetStore.preset(id: meta.fxPresetId)
        let vv = MixPrefs.voiceVol
        let av = MixPrefs.accVol
        let takeId = meta.takeId
        DispatchQueue.global(qos: .userInitiated).async {
            let vocal = RecordingStore.readWorkVocal(takeId: takeId) ?? []
            let res = ExportKit.export(meta: metaSnap, vocal: vocal, accURL: acc, format: format,
                                       preset: preset, wet: wet, voiceVol: vv, accVol: av)
            DispatchQueue.main.async { completion(res) }
        }
    }

    @objc private func formatChanged() {
        exportFmt = formatPicker.selectedSegmentIndex == 1 ? .wav : .mp3
        lastExport = nil
    }

    // MARK: - 保存混音 / 分享

    @objc private func saveTapped() {
        guard segmentsReady, vocalWorkURL != nil else {
            showAlert("录音尚未准备好，请稍候再试")
            return
        }
        if stage != .idle { finishRetake() }
        stopPreview()
        saveBtn.isEnabled = false
        let fmt = exportFmt
        setStatus("正在导出 \(fmt.rawValue) + LRC 歌词 + 封面（含当前混响）…")
        exportNow(format: fmt) { [weak self] res in
            guard let self = self else { return }
            self.saveBtn.isEnabled = true
            if let res = res {
                self.lastExport = res
                self.hasMix = true
                self.persistEdits()
                let attrs = try? FileManager.default.attributesOfItem(atPath: res.audio.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                self.setStatus(String(format: "%@ 已导出（%.1f MB）+ LRC + 封面 ✓ 点「分享」一起发给朋友", fmt.rawValue, Double(size) / 1048576.0))
            } else {
                self.setStatus("导出失败，请重试")
            }
        }
    }

    @objc private func shareTapped() {
        guard segmentsReady, vocalWorkURL != nil else {
            showAlert("录音尚未准备好，请稍候再试")
            return
        }
        if stage != .idle { finishRetake() }
        stopPreview()
        shareBtn.isEnabled = false
        setStatus("正在生成分享包（音频 + LRC + 封面）…")
        let fmt = exportFmt
        exportNow(format: fmt) { [weak self] res in
            guard let self = self else { return }
            self.shareBtn.isEnabled = true
            if let res = res {
                self.lastExport = res
                self.hasMix = true
                self.persistEdits()
                self.setStatus("\(fmt.rawValue) 分享包已生成 ✓")
                self.presentShare(res)
            } else {
                self.setStatus("导出失败，请重试")
                self.showAlert("导出失败，请重试")
            }
        }
    }

    /// 分享三件套 + 默认文案：音频 + LRC 歌词 + 封面
    private func presentShare(_ res: ExportResult) {
        var items: [Any] = [res.audio]
        if FileManager.default.fileExists(atPath: res.lrc.path) { items.append(res.lrc) }
        if FileManager.default.fileExists(atPath: res.cover.path) { items.append(res.cover) }
        items.append(ExportKit.defaultCaption(meta))
        let av = UIActivityViewController(activityItems: items, applicationActivities: nil)
        av.popoverPresentationController?.sourceView = shareBtn
        present(av, animated: true)
    }

    // MARK: - 表格

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(1, lyricLines.count)
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        lyricLines.isEmpty ? nil : "歌词 · 点一句重唱（已重唱 \(scores.compactMap { $0 }.count) 句）"
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if lyricLines.isEmpty {
            let cell = tableView.dequeueReusableCell(withIdentifier: "hint", for: indexPath)
            cell.textLabel?.text = "这首歌没有歌词时间，暂不能按句重唱；仍可试听、调混响与导出"
            cell.textLabel?.numberOfLines = 0
            cell.textLabel?.font = .systemFont(ofSize: 14)
            cell.textLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "line", for: indexPath) as! LineEditorCell
        let i = indexPath.row
        cell.configure(text: lyricLines[i].text, score: scores[i],
                       canRetake: segmentsReady, busy: stage != .idle,
                       onRetake: { [weak self] in self?.startRetake(line: i) })
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !lyricLines.isEmpty else { return }
        startRetake(line: indexPath.row)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !lyricLines.isEmpty else { return nil }
        let i = indexPath.row
        let retake = UIContextualAction(style: .normal, title: "重唱") { [weak self] _, _, done in
            self?.startRetake(line: i); done(true)
        }
        retake.backgroundColor = Theme2.violet
        let mute = UIContextualAction(style: .normal, title: "静音") { [weak self] _, _, done in
            self?.muteLine(i); done(true)
        }
        mute.backgroundColor = .systemOrange
        let restore = UIContextualAction(style: .normal, title: "还原") { [weak self] _, _, done in
            self?.restoreLine(i); done(true)
        }
        restore.backgroundColor = .systemGray
        return UISwipeActionsConfiguration(actions: [retake, mute, restore])
    }

    /// 静音某句：先把原段备份成 .origbak，再写一段等长静音
    private func muteLine(_ line: Int) {
        guard segmentsReady, line < lineStarts.count,
              let segIdx = RecordingStore.window(forLine: line, lineStarts: lineStarts,
                                                  duration: meta.durationSec)?.segment else {
            showAlert("这句暂时无法静音"); return
        }
        let takeId = meta.takeId
        let src = RecordingStore.segmentURL(takeId: takeId, index: segIdx)
        let bak = src.deletingPathExtension().appendingPathExtension("origbak")
        if !FileManager.default.fileExists(atPath: bak.path) {
            try? FileManager.default.copyItem(at: src, to: bak)
        }
        guard let samples = AudioIO.readMono48k(url: src) else { showAlert("读取这句失败"); return }
        let silent = [Float](repeating: 0, count: samples.count)
        _ = RecordingStore.replaceSegment(takeId: takeId, index: segIdx, samples: silent)
        refreshAfterEdit(line: line)
    }

    /// 还原某句：从 .origbak 恢复原段
    private func restoreLine(_ line: Int) {
        guard segmentsReady, line < lineStarts.count,
              let segIdx = RecordingStore.window(forLine: line, lineStarts: lineStarts,
                                                  duration: meta.durationSec)?.segment else {
            showAlert("这句暂时无法还原"); return
        }
        let takeId = meta.takeId
        let bak = RecordingStore.segmentURL(takeId: takeId, index: segIdx)
            .deletingPathExtension().appendingPathExtension("origbak")
        guard FileManager.default.fileExists(atPath: bak.path),
              let samples = AudioIO.readMono48k(url: bak) else {
            showAlert("这句没有可还原的原声"); return
        }
        _ = RecordingStore.replaceSegment(takeId: takeId, index: segIdx, samples: samples)
        refreshAfterEdit(line: line)
    }

    private func refreshAfterEdit(line: Int) {
        vocalWorkURL = RecordingStore.assembleWorkVocal(takeId: meta.takeId)
        if line < scores.count { scores[line] = 100 }
        persistEdits()
        table.reloadRows(at: [IndexPath(row: line, section: 0)], with: .automatic)
        setStatus("第 \(line + 1) 句已更新")
    }

    // MARK: - 工具

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { }

    private func displayDate(_ s: String) -> String {
        guard let t = Double(s) else { return s }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }
}

// MARK: - 歌词行单元格

private final class LineEditorCell: UITableViewCell {

    private let lineLabel = UILabel()
    private let scoreLabel = UILabel()
    private let retakeBtn = UIButton(type: .system)
    private var onRetake: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .default

        lineLabel.font = .systemFont(ofSize: 15)
        lineLabel.numberOfLines = 3
        lineLabel.textColor = .label

        scoreLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        scoreLabel.textColor = Theme.accent
        scoreLabel.textAlignment = .center
        scoreLabel.layer.cornerRadius = 8
        scoreLabel.layer.masksToBounds = true
        scoreLabel.backgroundColor = Theme.accent.withAlphaComponent(0.12)
        scoreLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        scoreLabel.setContentHuggingPriority(.required, for: .horizontal)

        var cfg = UIButton.Configuration.tinted()
        cfg.title = "重唱"
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        retakeBtn.configuration = cfg
        retakeBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        retakeBtn.addTarget(self, action: #selector(retakeTapped), for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [lineLabel, scoreLabel, retakeBtn])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            scoreLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
            scoreLabel.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(text: String, score: Int?, canRetake: Bool, busy: Bool, onRetake: @escaping () -> Void) {
        self.onRetake = onRetake
        lineLabel.text = text
        if let s = score {
            scoreLabel.text = "\(s)分"
            scoreLabel.isHidden = false
        } else {
            scoreLabel.text = "—"
            scoreLabel.isHidden = false
        }
        retakeBtn.isEnabled = canRetake && !busy
        retakeBtn.alpha = retakeBtn.isEnabled ? 1 : 0.4
    }

    @objc private func retakeTapped() {
        onRetake?()
    }
}
