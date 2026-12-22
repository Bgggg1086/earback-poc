import UIKit
import AVFoundation

/// 驾驶模式（USB CarPlay / 蓝牙车机自动进入）：
/// - 大字当前句 + 小字下一句（逐句高亮，不做逐字填色）
/// - 上一首 / 播放暂停 / 下一首 三个超大键（触控区 >= 88pt，屏幕下半单手区）
/// - 三个来源：本地音乐 / 我的歌单 / 最近播放；隐藏麦克风/耳返/录音/搜索/歌词逐字
/// - 横竖屏自适应（横：封面左·控制右；竖：封面在上·控制在下）
/// - 拔线/断连自动退出并记位；可手动切回普通模式
final class DrivingModeViewController: UIViewController, AVAudioPlayerDelegate {

    private let media = MediaStore.shared
    private let npc = NowPlayingCenter.shared
    private var queue: [Song] = []
    private var song: Song?
    private var source: SongSources?
    private var player: AVAudioPlayer?
    private var lines: [LyricLine] = []
    private var activeIndex = -1
    private var timer: Timer?
    private var loadToken = 0

    // UI
    private let cover = UIImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let lyricCurrent = UILabel()
    private let lyricNext = UILabel()
    private let prevBtn = UIButton(type: .system)
    private let playBtn = UIButton(type: .system)
    private let nextBtn = UIButton(type: .system)
    private let sourcesStack = UIStackView()
    private var exitBtn: UIButton = UIButton(type: .system)

    private let leftColumn = UIStackView()
    private let rightColumn = UIStackView()
    private let horizontal = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme2.bgDeep
        buildUI()
        registerRemote()
        // 恢复上次队列/进度：优先本地音乐
        let pinned = media.pinnedSongs()
        queue = pinned.isEmpty ? [] : pinned
        if let last = RecentStore.last { queue.append(last) }
        if queue.isEmpty { queue = media.pinnedSongs() }
        setQueue(queue, start: 0)
        showNowPlaying()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let landscape = view.bounds.width > view.bounds.height
        horizontal.axis = landscape ? .horizontal : .vertical
        horizontal.spacing = landscape ? 28 : 20
        for b in [prevBtn, playBtn, nextBtn] {
            b.layer.cornerRadius = 44
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate(); timer = nil
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: - UI

    private func buildUI() {
        cover.contentMode = .scaleAspectFill
        cover.layer.cornerRadius = 24
        cover.clipsToBounds = true
        cover.backgroundColor = Theme2.bgElev
        cover.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 30, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.text = "Singing"

        artistLabel.font = .systemFont(ofSize: 17, weight: .medium)
        artistLabel.textColor = Theme2.textSecondary
        artistLabel.textAlignment = .center

        lyricCurrent.font = .systemFont(ofSize: 34, weight: .bold)
        lyricCurrent.textColor = .white
        lyricCurrent.textAlignment = .center
        lyricCurrent.numberOfLines = 3
        lyricCurrent.text = "♪ 准备播放"

        lyricNext.font = .systemFont(ofSize: 19, weight: .medium)
        lyricNext.textColor = Theme2.textTertiary
        lyricNext.textAlignment = .center
        lyricNext.numberOfLines = 2

        prevBtn.setImage(UIImage(systemName: "backward.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .bold)), for: .normal)
        playBtn.setImage(UIImage(systemName: "pause.circle.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .bold)), for: .normal)
        nextBtn.setImage(UIImage(systemName: "forward.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .bold)), for: .normal)
        for b in [prevBtn, playBtn, nextBtn] {
            b.tintColor = .white
            b.backgroundColor = Theme2.glassFill
            b.layer.borderWidth = 1
            b.layer.borderColor = Theme2.glassBorder.cgColor
            b.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                b.widthAnchor.constraint(equalToConstant: 88),
                b.heightAnchor.constraint(equalToConstant: 88)
            ])
        }
        prevBtn.addTarget(self, action: #selector(prevTapped), for: .touchUpInside)
        playBtn.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        nextBtn.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)

        let controls = UIStackView(arrangedSubviews: [prevBtn, playBtn, nextBtn])
        controls.axis = .horizontal
        controls.alignment = .center
        controls.distribution = .equalSpacing
        controls.spacing = 36

        leftColumn.axis = .vertical
        leftColumn.alignment = .center
        leftColumn.spacing = 16
        leftColumn.addArrangedSubview(cover)
        leftColumn.addArrangedSubview(titleLabel)
        leftColumn.addArrangedSubview(artistLabel)

        rightColumn.axis = .vertical
        rightColumn.alignment = .center
        rightColumn.spacing = 24
        rightColumn.addArrangedSubview(lyricCurrent)
        rightColumn.addArrangedSubview(lyricNext)
        rightColumn.addArrangedSubview(controls)
        rightColumn.addArrangedSubview(sourcesStack)

        horizontal.axis = .vertical
        horizontal.alignment = .center
        horizontal.spacing = 20
        horizontal.addArrangedSubview(leftColumn)
        horizontal.addArrangedSubview(rightColumn)
        horizontal.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(horizontal)

        // 三个来源
        let local = sourceButton("本地音乐", "internaldrive")
        let playlist = sourceButton("我的歌单", "music.note.list")
        let recent = sourceButton("最近播放", "clock.arrow.circlepath")
        local.addTarget(self, action: #selector(openLocal), for: .touchUpInside)
        playlist.addTarget(self, action: #selector(openPlaylist), for: .touchUpInside)
        recent.addTarget(self, action: #selector(openRecent), for: .touchUpInside)
        sourcesStack.axis = .horizontal
        sourcesStack.spacing = 12
        sourcesStack.addArrangedSubview(local)
        sourcesStack.addArrangedSubview(playlist)
        sourcesStack.addArrangedSubview(recent)

        exitBtn = PillButton(title: "退出驾驶模式", symbol: "xmark", filled: false)
        exitBtn.addTarget(self, action: #selector(exitTapped), for: .touchUpInside)
        exitBtn.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(exitBtn)

        NSLayoutConstraint.activate([
            cover.widthAnchor.constraint(equalToConstant: 200),
            cover.heightAnchor.constraint(equalToConstant: 200),

            horizontal.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            horizontal.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            horizontal.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            horizontal.bottomAnchor.constraint(equalTo: exitBtn.topAnchor, constant: -12),

            exitBtn.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            exitBtn.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        ])
    }

    private func sourceButton(_ title: String, _ symbol: String) -> UIButton {
        let b = UIButton(type: .system)
        var c = UIButton.Configuration.tinted()
        c.title = title
        c.image = UIImage(systemName: symbol)
        c.imagePadding = 5
        c.cornerStyle = .capsule
        c.baseForegroundColor = Theme2.violetLt
        c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        b.configuration = c
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }

    // MARK: - 队列与播放

    private func setQueue(_ list: [Song], start: Int) {
        queue = list
        PlaybackQueue.shared.setSongs(list, startAt: start)
        if !list.isEmpty, start < list.count { load(list[start]) }
        else { lyricCurrent.text = "本地还没有歌曲"; lyricNext.text = "退出驾驶模式可点歌或下载" }
    }

    private func load(_ s: Song) {
        song = s
        loadToken += 1
        let token = loadToken
        titleLabel.text = s.title
        artistLabel.text = s.artist
        lyricCurrent.text = "♪ 准备播放"
        lyricNext.text = ""
        media.prepare(song: s, preferAcc: false, progress: nil) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, token == self.loadToken else { return }
                switch result {
                case .failure:
                    self.lyricCurrent.text = "加载失败\n请检查网络或先下载到本地"
                case .success(let ps):
                    self.source = ps.sources
                    self.lines = LRC.parse(ps.sources.lyric)
                    self.activeIndex = -1
                    if let u = ps.origLocal ?? ps.accLocal { self.play(u) }
                    self.npc.artwork(for: s, remoteURL: nil) { [weak self] img in
                        guard let self = self, let img = img else { return }
                        self.cover.image = img
                    }
                }
            }
        }
    }

    private func play(_ url: URL) {
        player?.stop()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            p.volume = 1.0
            p.play()
            player = p
            setPlayIcon(true)
            startTimer()
            showNowPlaying()
        } catch { lyricCurrent.text = "播放失败" }
    }

    @objc private func togglePlay() {
        guard let p = player else { return }
        if p.isPlaying { p.pause(); setPlayIcon(false) } else { p.play(); setPlayIcon(true) }
        showNowPlaying()
    }

    @objc private func prevTapped() {
        if let i = queue.firstIndex(where: { $0.id == song?.id }), i > 0 {
            load(queue[i - 1]); PlaybackQueue.shared.setSongs(queue, startAt: i - 1)
        } else { player?.currentTime = 0 }
    }

    @objc private func nextTapped() {
        if let i = queue.firstIndex(where: { $0.id == song?.id }), i + 1 < queue.count {
            load(queue[i + 1]); PlaybackQueue.shared.setSongs(queue, startAt: i + 1)
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self] in self?.nextTapped() }
    }

    // MARK: - 远程控制

    private func registerRemote() {
        NowPlayingCenter.shared.registerCommands()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(remoteToggle), name: .singingTogglePlay, object: nil)
        nc.addObserver(self, selector: #selector(remotePause), name: .singingPause, object: nil)
        nc.addObserver(self, selector: #selector(remoteResume), name: .singingResume, object: nil)
        nc.addObserver(self, selector: #selector(remoteNext), name: .singingNextTrack, object: nil)
        nc.addObserver(self, selector: #selector(remotePrev), name: .singingPrevTrack, object: nil)
        nc.addObserver(self, selector: #selector(remoteSeek(_:)), name: .singingSeek, object: nil)
        nc.addObserver(self, selector: #selector(routeDisconnected), name: .singingCarDisconnected, object: nil)
    }

    @objc private func remoteToggle() { togglePlay() }
    @objc private func remotePause() { player?.pause(); setPlayIcon(false) }
    @objc private func remoteResume() { player?.play(); setPlayIcon(true) }
    @objc private func remoteNext() { nextTapped() }
    @objc private func remotePrev() { prevTapped() }
    @objc private func remoteSeek(_ n: Notification) {
        guard let t = n.userInfo?["time"] as? TimeInterval else { return }
        player?.currentTime = t
    }
    @objc private func routeDisconnected() { exitTapped() }

    // MARK: - 来源 / 退出

    @objc private func openLocal() {
        let vc = LocalMusicViewController()
        navigationController?.pushViewController(vc, animated: true)
    }
    @objc private func openPlaylist() {
        let vc = PlaylistViewController()
        navigationController?.pushViewController(vc, animated: true)
    }
    @objc private func openRecent() {
        let vc = RecentSongsViewController()
        vc.onPick = { [weak self] s in self?.load(s) }
        navigationController?.pushViewController(vc, animated: true)
    }
    @objc private func exitTapped() {
        dismiss(animated: true)
    }

    // MARK: - 定时器 / 歌词

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard let p = player else { return }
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
        lyricNext.text = idx + 1 < lines.count ? lines[idx + 1].text : ""
    }

    private func showNowPlaying() {
        guard let s = song else { return }
        npc.show(song: s, elapsed: player?.currentTime ?? 0,
                 duration: player?.duration ?? 0, isPlaying: player?.isPlaying ?? false,
                 artwork: cover.image)
    }

    private func setPlayIcon(_ playing: Bool) {
        playBtn.setImage(UIImage(systemName: playing ? "pause.circle.fill" : "play.circle.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .bold)), for: .normal)
    }
}
