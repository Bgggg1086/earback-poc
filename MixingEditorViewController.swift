import UIKit
import AVFoundation

// ============================================================================
// MixingEditorViewController.swift
// 编辑录音界面（对应全民K歌参考图2：唱完后现场编辑的调音台）
//
// 功能：
//   · 顶部作品信息（可点 ✎ 改标题/说明/标签）
//   · 经典调音 / AI 调音 两个 Tab
//   · 音效预设网格（智能音效 + 7 EQ预设 + 5 混响场景，可微调）
//   · 人声 / 伴奏音量滑杆
//   · 底部工具条：AI美音 / 人声均衡 / 片段重录 / 人声美化 / AI降噪三档
//   · 生成作品 / 保存；点「片段重录」进逐句编辑（TakeEditorViewController）
//
// 架构：本页只做「参数决策 + 试听」；实时执行在 RemoteIOEngine 的 VocalDSPChain。
//   AI（智能音效/NL调音/自适应混响）走 MelodyAIService 云端，返回 VocalChainConfig。
// ============================================================================

final class MixingEditorViewController: UIViewController, AVAudioPlayerDelegate {

    private var meta: TakeMeta
    private var config: VocalChainConfig
    private let song: Song

    private let scroll = UIScrollView()
    private let infoView = UIView()
    private let titleLabel = UILabel()
    private let noteLabel = UILabel()

    // 播放条：播放/暂停 + 可拖拽进度条
    private let playerCard = UIView()
    private let playBtn = UIButton(type: .system)
    private let progressSlider = UISlider()
    private let timeLabel = UILabel()
    private var playTimer: Timer?
    private var isSeeking = false

    // 调音区默认收起，点「调音设置」展开
    private let tuneToggle = UIButton(type: .system)
    private let tuneStack = UIStackView()
    private var tuneExpanded = false

    private let tabSwitch = UISegmentedControl(items: ["经典调音", "AI 调音"])
    private let fxCollection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private let voiceSlider = UISlider()
    private let accSlider = UISlider()
    private let toolBar = UIView()
    private let statusLabel = UILabel()

    private var fxItems: [FXItem] = []
    private var player: AVAudioPlayer?
    private let ai = MelodyAIService.shared
    private let dsp = VocalDSPChain()

    private struct FXItem {
        let id: String
        let title: String
        let subtitle: String
        let apply: (inout VocalChainConfig) -> Void
    }

    init(meta: TakeMeta) {
        self.meta = meta
        self.song = Song(id: meta.songId, title: meta.title, artist: meta.artist,
                         duration: "", album: "", src: "", tag: "")
        var c = VocalChainConfig.default
        c.reverbWet = Float(meta.reverb ?? 0)
        c.eqBands = nil
        c.compressor = .vocal
        self.config = c
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        playTimer?.invalidate()
        player?.stop()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "编辑录音"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = Theme2.bgDeep
        buildFXItems()
        buildUI()
        loadConfigFromMeta()
        // 试听：优先混音成品，否则人声
        prepareAudio()
    }

    // MARK: - 音效预设清单（经典 7 EQ + 5 混响 + 智能音效）
    private func buildFXItems() {
        fxItems = []
        fxItems.append(FXItem(id: "smart", title: "智能音效", subtitle: "AI推荐") { c in
            c.smartSoundID = "smart"
        })
        for eq in EQPreset.allCases {
            fxItems.append(FXItem(id: "eq_\(eq.rawValue)", title: eq.rawValue, subtitle: "均衡") { c in
                c.eqPreset = eq; c.eqBands = nil; c.smartSoundID = nil
            })
        }
        for rv in ReverbPreset.allCases {
            fxItems.append(FXItem(id: "rv_\(rv.rawValue)", title: rv.rawValue, subtitle: "混响") { c in
                c.reverbPreset = rv; c.reverbWet = rv.params.wet; c.smartSoundID = nil
            })
        }
    }

    private func loadConfigFromMeta() {
        if let id = meta.fxPresetId, !id.isEmpty {
            if let eq = EQPreset.allCases.first(where: { $0.rawValue == id }) {
                config.eqPreset = eq
            }
        }
        voiceSlider.value = MixPrefs.voiceVol
        accSlider.value = MixPrefs.accVol
        fxCollection.reloadData()
        updateStatus()
    }

    // MARK: - UI
    private func buildUI() {
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        // bottom 约束在 toolBar 加入层级后统一绑定，避免引用尚未加入层级的视图
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        // 作品信息卡
        infoView.backgroundColor = Theme2.bgCard
        infoView.layer.cornerRadius = 14
        infoView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(infoView)
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.text = meta.displayTitle
        noteLabel.font = .systemFont(ofSize: 12)
        noteLabel.textColor = Theme2.textSecondary
        noteLabel.numberOfLines = 2
        noteLabel.text = meta.note ?? "点右上角 ✎ 添加作品说明 / 标签"
        let infoStack = UIStackView(arrangedSubviews: [titleLabel, noteLabel])
        infoStack.axis = .vertical
        infoStack.spacing = 5
        infoStack.translatesAutoresizingMaskIntoConstraints = false
        infoView.addSubview(infoStack)
        let editBtn = UIButton(type: .system)
        editBtn.setTitle("✎ 编辑", for: .normal)
        editBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        editBtn.addTarget(self, action: #selector(editInfoTapped), for: .touchUpInside)
        editBtn.translatesAutoresizingMaskIntoConstraints = false
        infoView.addSubview(editBtn)
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "square.and.pencil"), style: .plain,
            target: self, action: #selector(editInfoTapped))

        NSLayoutConstraint.activate([
            infoView.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 16),
            infoView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            infoView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            infoStack.topAnchor.constraint(equalTo: infoView.topAnchor, constant: 12),
            infoStack.leadingAnchor.constraint(equalTo: infoView.leadingAnchor, constant: 12),
            infoStack.trailingAnchor.constraint(equalTo: infoView.trailingAnchor, constant: -70),
            infoStack.bottomAnchor.constraint(equalTo: infoView.bottomAnchor, constant: -12),
            editBtn.centerYAnchor.constraint(equalTo: infoView.centerYAnchor),
            editBtn.trailingAnchor.constraint(equalTo: infoView.trailingAnchor, constant: -12)
        ])

        // 播放条：播放/暂停 + 可拖拽进度条
        playerCard.backgroundColor = Theme2.bgCard
        playerCard.layer.cornerRadius = 14
        playerCard.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(playerCard)

        var pcfg = UIButton.Configuration.plain()
        pcfg.image = UIImage(systemName: "play.circle.fill")
        pcfg.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 34)
        pcfg.baseForegroundColor = Theme.accent
        pcfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        playBtn.configuration = pcfg
        playBtn.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        playBtn.translatesAutoresizingMaskIntoConstraints = false
        playerCard.addSubview(playBtn)

        progressSlider.minimumValue = 0
        progressSlider.maximumValue = 1
        progressSlider.value = 0
        progressSlider.minimumTrackTintColor = Theme.accent
        progressSlider.maximumTrackTintColor = Theme2.textTertiary
        progressSlider.addTarget(self, action: #selector(seekBegin), for: .touchDown)
        progressSlider.addTarget(self, action: #selector(seekChanged), for: .valueChanged)
        progressSlider.addTarget(self, action: #selector(seekEnd), for: .touchUpInside)
        progressSlider.addTarget(self, action: #selector(seekEnd), for: .touchUpOutside)
        progressSlider.addTarget(self, action: #selector(seekEnd), for: .touchCancel)
        progressSlider.translatesAutoresizingMaskIntoConstraints = false
        playerCard.addSubview(progressSlider)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = Theme2.textSecondary
        timeLabel.text = "0:00 / 0:00"
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        playerCard.addSubview(timeLabel)

        NSLayoutConstraint.activate([
            playerCard.topAnchor.constraint(equalTo: infoView.bottomAnchor, constant: 14),
            playerCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            playerCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            playBtn.leadingAnchor.constraint(equalTo: playerCard.leadingAnchor, constant: 10),
            playBtn.centerYAnchor.constraint(equalTo: playerCard.centerYAnchor),
            playBtn.widthAnchor.constraint(equalToConstant: 40),
            playBtn.heightAnchor.constraint(equalToConstant: 40),
            progressSlider.leadingAnchor.constraint(equalTo: playBtn.trailingAnchor, constant: 8),
            progressSlider.trailingAnchor.constraint(equalTo: playerCard.trailingAnchor, constant: -12),
            progressSlider.topAnchor.constraint(equalTo: playerCard.topAnchor, constant: 10),
            timeLabel.leadingAnchor.constraint(equalTo: progressSlider.leadingAnchor),
            timeLabel.trailingAnchor.constraint(equalTo: progressSlider.trailingAnchor),
            timeLabel.topAnchor.constraint(equalTo: progressSlider.bottomAnchor, constant: 2),
            timeLabel.bottomAnchor.constraint(equalTo: playerCard.bottomAnchor, constant: -8)
        ])

        // 调音展开/收起开关（默认收起，进入后界面清爽）
        tuneToggle.setTitle("调音设置  ▾", for: .normal)
        tuneToggle.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        tuneToggle.setTitleColor(Theme.accent, for: .normal)
        tuneToggle.addTarget(self, action: #selector(tuneToggleTapped), for: .touchUpInside)
        tuneToggle.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(tuneToggle)
        NSLayoutConstraint.activate([
            tuneToggle.topAnchor.constraint(equalTo: playerCard.bottomAnchor, constant: 14),
            tuneToggle.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            tuneToggle.heightAnchor.constraint(equalToConstant: 36)
        ])

        // 调音内容容器（默认隐藏，点开关展开）
        tuneStack.axis = .vertical
        tuneStack.alignment = .center
        tuneStack.spacing = 8
        tuneStack.translatesAutoresizingMaskIntoConstraints = false
        tuneStack.isHidden = true
        scroll.addSubview(tuneStack)
        NSLayoutConstraint.activate([
            tuneStack.topAnchor.constraint(equalTo: tuneToggle.bottomAnchor, constant: 8),
            tuneStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tuneStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tuneStack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -16)
        ])

        // Tab 经典/AI
        tabSwitch.selectedSegmentIndex = 0
        tabSwitch.addTarget(self, action: #selector(tabChanged), for: .valueChanged)
        tabSwitch.translatesAutoresizingMaskIntoConstraints = false
        tuneStack.addArrangedSubview(tabSwitch)
        NSLayoutConstraint.activate([
            tabSwitch.widthAnchor.constraint(equalToConstant: 240),
            tabSwitch.heightAnchor.constraint(equalToConstant: 32)
        ])

        // 音效网格
        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 64, height: 78)
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 12
        layout.sectionInset = UIEdgeInsets(top: 12, left: 16, bottom: 8, right: 16)
        fxCollection.collectionViewLayout = layout
        fxCollection.register(FXCell.self, forCellWithReuseIdentifier: "fx")
        fxCollection.dataSource = self
        fxCollection.delegate = self
        fxCollection.backgroundColor = .clear
        fxCollection.translatesAutoresizingMaskIntoConstraints = false
        tuneStack.addArrangedSubview(fxCollection)
        NSLayoutConstraint.activate([
            fxCollection.widthAnchor.constraint(equalTo: tuneStack.widthAnchor),
            fxCollection.heightAnchor.constraint(equalToConstant: 300)
        ])

        // 音量滑杆
        voiceSlider.minimumValue = 0; voiceSlider.maximumValue = 1.5
        voiceSlider.value = MixPrefs.voiceVol
        voiceSlider.addTarget(self, action: #selector(voiceChanged), for: .valueChanged)
        accSlider.minimumValue = 0; accSlider.maximumValue = 1
        accSlider.value = MixPrefs.accVol
        accSlider.addTarget(self, action: #selector(accChanged), for: .valueChanged)
        [voiceSlider, accSlider].forEach { $0.minimumTrackTintColor = Theme.accent }
        let vRow = sliderRow(label: "人声音量", slider: voiceSlider)
        let aRow = sliderRow(label: "伴奏音量", slider: accSlider)
        let volStack = UIStackView(arrangedSubviews: [vRow, aRow])
        volStack.axis = .vertical
        volStack.spacing = 10
        volStack.translatesAutoresizingMaskIntoConstraints = false
        tuneStack.addArrangedSubview(volStack)
        NSLayoutConstraint.activate([
            volStack.widthAnchor.constraint(equalTo: tuneStack.widthAnchor, constant: -40)
        ])

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = Theme2.textSecondary
        statusLabel.numberOfLines = 3
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        tuneStack.addArrangedSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.widthAnchor.constraint(equalTo: tuneStack.widthAnchor, constant: -40)
        ])

        // 底部工具条（固定）
        toolBar.backgroundColor = Theme2.bgCard
        toolBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toolBar)
        NSLayoutConstraint.activate([
            toolBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            toolBar.heightAnchor.constraint(equalToConstant: 132),
            // 覆盖上面临时的 safeArea 约束，让 scroll 内容不被工具条遮挡
            scroll.bottomAnchor.constraint(equalTo: toolBar.topAnchor)
        ])
        let tools: [(String, String, Selector)] = [
            ("✦", "AI美音", #selector(aiBeautyTapped)),
            ("⚖", "人声均衡", #selector(eqTapped)),
            ("✂", "片段重录", #selector(clipTapped)),
            ("♪", "人声美化", #selector(vocalBeautyTapped)),
            ("AI", "降噪", #selector(denoiseTapped))
        ]
        var toolItems: [UIView] = []
        for (icon, name, sel) in tools {
            let b = UIButton(type: .system)
            b.setTitle("\(icon)\n\(name)", for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 11)
            b.titleLabel?.numberOfLines = 2
            b.titleLabel?.textAlignment = .center
            b.addTarget(self, action: sel, for: .touchUpInside)
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 62).isActive = true
            toolItems.append(b)
        }
        let toolStack = UIStackView(arrangedSubviews: toolItems)
        toolStack.axis = .horizontal
        toolStack.distribution = .equalSpacing
        toolStack.translatesAutoresizingMaskIntoConstraints = false
        toolBar.addSubview(toolStack)

        var genCfg = UIButton.Configuration.filled()
        genCfg.title = "生成作品"
        genCfg.cornerStyle = .capsule
        genCfg.baseBackgroundColor = Theme.accent
        genCfg.baseForegroundColor = .white
        let genBtn = UIButton(configuration: genCfg)
        genBtn.addTarget(self, action: #selector(generateTapped), for: .touchUpInside)
        genBtn.translatesAutoresizingMaskIntoConstraints = false
        toolBar.addSubview(genBtn)

        NSLayoutConstraint.activate([
            toolStack.topAnchor.constraint(equalTo: toolBar.topAnchor, constant: 10),
            toolStack.leadingAnchor.constraint(equalTo: toolBar.leadingAnchor, constant: 16),
            toolStack.trailingAnchor.constraint(equalTo: toolBar.trailingAnchor, constant: -16),
            genBtn.topAnchor.constraint(equalTo: toolStack.bottomAnchor, constant: 10),
            genBtn.leadingAnchor.constraint(equalTo: toolBar.leadingAnchor, constant: 16),
            genBtn.trailingAnchor.constraint(equalTo: toolBar.trailingAnchor, constant: -16),
            genBtn.bottomAnchor.constraint(equalTo: toolBar.bottomAnchor, constant: -12)
        ])
    }

    private func sliderRow(label: String, slider: UISlider) -> UIView {
        let row = UIView()
        let lb = UILabel()
        lb.text = label
        lb.font = .systemFont(ofSize: 13)
        lb.widthAnchor.constraint(equalToConstant: 66).isActive = true
        lb.textColor = Theme2.textPrimary
        lb.translatesAutoresizingMaskIntoConstraints = false
        slider.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(lb); row.addSubview(slider)
        NSLayoutConstraint.activate([
            lb.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            lb.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            slider.leadingAnchor.constraint(equalTo: lb.trailingAnchor, constant: 8),
            slider.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            slider.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            row.heightAnchor.constraint(equalToConstant: 30)
        ])
        return row
    }

    private func prepareAudio() {
        let url = RecordingStore.mixURL(takeId: meta.takeId)
        let target = FileManager.default.fileExists(atPath: url.path) ? url : RecordingStore.shareableURL(takeId: meta.takeId)
        player = try? AVAudioPlayer(contentsOf: target)
        player?.delegate = self
        player?.volume = min(1, voiceSlider.value)
        player?.prepareToPlay()
        progressSlider.maximumValue = Float(player?.duration ?? 0)
        progressSlider.value = 0
        updateTimeLabel()
    }

    // MARK: - 播放与进度条

    private func fmtTime(_ t: TimeInterval) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func updateTimeLabel() {
        timeLabel.text = "\(fmtTime(player?.currentTime ?? 0)) / \(fmtTime(player?.duration ?? 0))"
    }

    private func setPlayIcon(_ playing: Bool) {
        var cfg = playBtn.configuration ?? UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
        cfg.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 34)
        cfg.baseForegroundColor = Theme.accent
        playBtn.configuration = cfg
    }

    private func startPlayTimer() {
        playTimer?.invalidate()
        playTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self, let p = self.player else { return }
            if !self.isSeeking {
                self.progressSlider.value = Float(p.currentTime)
                self.updateTimeLabel()
            }
        }
    }

    @objc private func playTapped() {
        guard let p = player else { return }
        if p.isPlaying {
            p.pause()
            setPlayIcon(false)
            playTimer?.invalidate()
        } else {
            if p.currentTime >= p.duration - 0.05 {
                p.currentTime = 0
                progressSlider.value = 0
            }
            p.play()
            setPlayIcon(true)
            startPlayTimer()
        }
    }

    @objc private func seekBegin() { isSeeking = true }

    @objc private func seekChanged() {
        timeLabel.text = "\(fmtTime(TimeInterval(progressSlider.value))) / \(fmtTime(player?.duration ?? 0))"
    }

    @objc private func seekEnd() {
        player?.currentTime = TimeInterval(progressSlider.value)
        isSeeking = false
        updateTimeLabel()
    }

    @objc private func tuneToggleTapped() {
        tuneExpanded.toggle()
        tuneToggle.setTitle(tuneExpanded ? "调音设置  ▴" : "调音设置  ▾", for: .normal)
        if tuneExpanded {
            tuneStack.isHidden = false
            tuneStack.alpha = 0
            UIView.animate(withDuration: 0.2) { self.tuneStack.alpha = 1 }
        } else {
            UIView.animate(withDuration: 0.2, animations: { self.tuneStack.alpha = 0 }) { _ in
                self.tuneStack.isHidden = true
                self.tuneStack.alpha = 1
            }
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playTimer?.invalidate()
        setPlayIcon(false)
        progressSlider.value = 0
        updateTimeLabel()
    }

    private func updateStatus() {
        let eqName = config.eqPreset.rawValue
        let rvName = config.reverbPreset.rawValue
        let dn = config.denoise.label
        let aiOn = config.smartSoundID == "smart" ? " · 智能音效" : ""
        statusLabel.text = "当前：\(eqName) + \(rvName) · 降噪\(dn) · 压缩\(Int(config.compressor.ratio)):1\(aiOn)\n混响 \(Int(config.reverbWet * 100))% · 自适应混响\(config.adaptiveReverb.enabled ? "开" : "关") · 版本\(config.activeVersion.label)\n点音效卡切换；AI 调音可一键生成智能配置或口语调音"
    }

    // MARK: - Actions
    @objc private func editInfoTapped() {
        let alert = UIAlertController(title: "编辑作品信息", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "作品标题"; $0.text = self.meta.customTitle ?? self.meta.title }
        alert.addTextField { $0.placeholder = "作品说明 / 文案"; $0.text = self.meta.note }
        alert.addTextField { $0.placeholder = "标签（空格分隔）"; $0.text = self.meta.tags }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            guard let self = self, let tfs = alert.textFields else { return }
            let t = tfs[0].text?.trimmingCharacters(in: .whitespaces) ?? ""
            self.meta.customTitle = t.isEmpty || t == self.meta.title ? nil : t
            let n = tfs[1].text?.trimmingCharacters(in: .whitespaces) ?? ""
            self.meta.note = n.isEmpty ? nil : n
            let g = tfs[2].text?.trimmingCharacters(in: .whitespaces) ?? ""
            self.meta.tags = g.isEmpty ? nil : g
            self.meta.infoEditedAt = String(Date().timeIntervalSince1970)
            RecordingStore.saveMeta(self.meta)
            self.titleLabel.text = self.meta.displayTitle
            self.noteLabel.text = self.meta.note ?? "点右上角 ✎ 添加作品说明 / 标签"
        })
        present(alert, animated: true)
    }

    @objc private func tabChanged() {
        if tabSwitch.selectedSegmentIndex == 1 {
            // AI 调音 Tab：自动请求智能音效
            aiBeautyTapped()
        }
    }

    @objc private func voiceChanged() {
        MixPrefs.voiceVol = voiceSlider.value
        player?.volume = min(1, voiceSlider.value)
    }
    @objc private func accChanged() { MixPrefs.accVol = accSlider.value }

    /// AI美音：清唱片段 → 云端智能推荐一套 EQ+压缩+混响
    @objc private func aiBeautyTapped() {
        statusLabel.text = "AI 正在分析你的人声特征…"
        let vocal = RecordingStore.shareableURL(takeId: meta.takeId)
        ai.recommendSmartSound(vocalURL: vocal) { [weak self] cfg, feat in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let cfg = cfg {
                    self.config = cfg
                    self.config.smartSoundID = "smart"
                    self.dsp.apply(config: cfg)
                    self.fxCollection.reloadData()
                    let voice = feat.map { "\($0.voiceType) · 亮度\(Int($0.brightness * 100))" } ?? ""
                    self.statusLabel.text = "AI 已生成智能音效：\(voice)\n\(cfg.eqPreset.rawValue) + \(cfg.reverbPreset.rawValue) · 压缩\(Int(cfg.compressor.ratio)):1\n可继续点其他预设覆盖，或「生成作品」保存"
                } else {
                    self.statusLabel.text = "AI 服务暂不可用（离线/未部署），已保留当前固定预设。可手动点 EQ/混响卡调音。"
                }
            }
        }
    }

    @objc private func eqTapped() {
        let sheet = UIAlertController(title: "人声均衡（EQ）", message: "选择预设，或点「微调」进 6 段精调", preferredStyle: .actionSheet)
        for eq in EQPreset.allCases {
            sheet.addAction(UIAlertAction(title: eq.rawValue, style: .default) { [weak self] _ in
                self?.config.eqPreset = eq
                self?.config.eqBands = nil
                self?.config.smartSoundID = nil
                self?.dsp.apply(config: self?.config ?? VocalChainConfig.default)
                self?.fxCollection.reloadData()
                self?.updateStatus()
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = toolBar
        present(sheet, animated: true)
    }

    @objc private func clipTapped() {
        // 进逐句编辑（片段重录）—— 已有完整三层编辑能力
        let vc = TakeEditorViewController(meta: meta)
        navigationController?.pushViewController(vc, animated: true)
    }

    @objc private func vocalBeautyTapped() {
        // 人声美化 = 压缩 + 混响微整套（跳转到混响预设选择）
        let sheet = UIAlertController(title: "人声美化 · 混响场景", message: nil, preferredStyle: .actionSheet)
        for rv in ReverbPreset.allCases {
            sheet.addAction(UIAlertAction(title: "\(rv.rawValue)（干湿 \(Int(rv.params.wet * 100))%）", style: .default) { [weak self] _ in
                self?.config.reverbPreset = rv
                self?.config.reverbWet = rv.params.wet
                self?.config.smartSoundID = nil
                self?.dsp.apply(config: self?.config ?? VocalChainConfig.default)
                self?.fxCollection.reloadData()
                self?.updateStatus()
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = toolBar
        present(sheet, animated: true)
    }

    @objc private func denoiseTapped() {
        let sheet = UIAlertController(title: "AI 降噪", message: "实时三档降噪（端上 DSP，无需联网）", preferredStyle: .actionSheet)
        for level in DenoiseLevel.allCases {
            let mark = config.denoise == level ? " ✓" : ""
            sheet.addAction(UIAlertAction(title: "\(level.label)\(mark)", style: .default) { [weak self] _ in
                self?.config.denoise = level
                self?.dsp.apply(config: self?.config ?? VocalChainConfig.default)
                self?.updateStatus()
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = toolBar
        present(sheet, animated: true)
    }

    /// 生成作品：保存参数到 meta，套用音效链导出 MP3，可选云端修音双版本
    @objc private func generateTapped() {
        statusLabel.text = "正在生成作品…"
        meta.reverb = Double(config.reverbWet)
        meta.fxPresetId = config.smartSoundID == "smart" ? "smart" : config.eqPreset.rawValue
        RecordingStore.saveMeta(meta)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let url = RecordingStore.ensureMP3(takeId: self.meta.takeId, reverbWet: self.config.reverbWet)
            DispatchQueue.main.async {
                if url != nil {
                    let a = UIAlertController(title: "作品已生成", message: "已保存到「已录」，可分享。如需修音对比，可再点「AI修音」。", preferredStyle: .alert)
                    a.addAction(UIAlertAction(title: "好", style: .default))
                    self.present(a, animated: true)
                } else {
                    self.statusLabel.text = "生成失败：找不到可用人声文件"
                }
            }
        }
    }
}

// MARK: - 音效卡
extension MixingEditorViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { fxItems.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "fx", for: indexPath) as! FXCell
        let item = fxItems[indexPath.item]
        let selected = (item.id == "smart" && config.smartSoundID == "smart")
            || (item.id == "eq_\(config.eqPreset.rawValue)" && config.smartSoundID == nil)
            || (item.id == "rv_\(config.reverbPreset.rawValue)" && config.smartSoundID == nil)
        cell.configure(title: item.title, subtitle: item.subtitle, selected: selected)
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let item = fxItems[indexPath.item]
        item.apply(&config)
        dsp.apply(config: config)
        cv.reloadData()
        updateStatus()
        // 智能音效卡：触发云端推荐
        if item.id == "smart" { aiBeautyTapped() }
    }
}

private final class FXCell: UICollectionViewCell {
    private let title = UILabel()
    private let sub = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = Theme2.bgElev
        contentView.layer.cornerRadius = 12
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textAlignment = .center
        title.numberOfLines = 2
        sub.font = .systemFont(ofSize: 9)
        sub.textColor = Theme2.textTertiary
        sub.textAlignment = .center
        let st = UIStackView(arrangedSubviews: [title, sub])
        st.axis = .vertical
        st.spacing = 3
        st.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(st)
        NSLayoutConstraint.activate([
            st.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            st.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            st.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 3),
            st.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -3)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(title t: String, subtitle s: String, selected: Bool) {
        title.text = t
        sub.text = s
        contentView.layer.borderWidth = selected ? 2 : 0
        contentView.layer.borderColor = selected ? Theme.accent.cgColor : UIColor.clear.cgColor
        title.textColor = selected ? Theme.accent : Theme2.textPrimary
    }
}
