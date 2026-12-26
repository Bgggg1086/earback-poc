import Foundation
import AVFoundation
import MediaPlayer

extension Notification.Name {
    /// 后台播放器状态（播放/暂停/切源）变化，听歌页监听此通知刷新 UI
    static let audioPlaybackStateChanged = Notification.Name("audio.playback.stateChanged")
    /// 当前曲目自然播完（区别于手动下一首）：听歌页据此按播放模式决定循环/随机/顺序
    static let singingTrackFinished = Notification.Name("singing.track.finished")
}

/// 后台听歌播放器：持有 AVAudioPlayer 实例，脱离听歌页后仍继续播放。
/// 听歌页（ListeningViewController）退页 deinit 时只释放自身 UI，播放器由本单例持有，
/// 因此退回发现页/切 Tab 后音乐不会中断；同时接管锁屏/车机的播放、暂停、拖进度远程命令。
final class AudioPlaybackStore: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioPlaybackStore()

    private(set) var origPlayer: AVAudioPlayer?
    private(set) var accPlayer: AVAudioPlayer?
    private(set) var listeningOriginal = true
    private(set) var song: Song?
    private(set) var queue: [Song] = []

    private var progressTimer: Timer?
    private var registered = false

    var currentPlayer: AVAudioPlayer? { listeningOriginal ? origPlayer : accPlayer }
    var isPlaying: Bool { currentPlayer?.isPlaying ?? false }
    var currentTime: TimeInterval { currentPlayer?.currentTime ?? 0 }
    var duration: TimeInterval { currentPlayer?.duration ?? 0 }

    private override init() { super.init() }

    /// 听歌页加载音频后调用：把两个播放器交给单例托管（同一实例），启动进度更新与远程命令。
    /// 新歌来临会先停掉旧播放器，避免双份声音。
    func keep(orig: AVAudioPlayer?, acc: AVAudioPlayer?, song: Song, queue: [Song], preferOriginal: Bool) {
        origPlayer?.stop()
        accPlayer?.stop()
        self.origPlayer = orig
        self.accPlayer = acc
        self.song = song
        self.queue = queue
        self.listeningOriginal = preferOriginal && orig != nil
        if currentPlayer == nil { listeningOriginal = false }
        orig?.delegate = self
        acc?.delegate = self
        startProgressTimer()
        registerRemoteIfNeeded()
        postState()
    }

    /// 退出登录/切换演唱等场景彻底停止托管播放器
    func stopAll() {
        origPlayer?.stop(); accPlayer?.stop()
        origPlayer = nil; accPlayer = nil
        progressTimer?.invalidate(); progressTimer = nil
    }

    // MARK: - 播放控制（远程命令与听歌页共用）
    func toggle() {
        guard let p = currentPlayer else { return }
        if p.isPlaying { p.pause() } else { p.play() }
        syncNowPlaying()
        postState()
    }
    func pause() { currentPlayer?.pause(); syncNowPlaying(); postState() }
    func resume() { currentPlayer?.play(); syncNowPlaying(); postState() }
    func seek(_ t: TimeInterval) {
        guard let p = currentPlayer else { return }
        p.currentTime = max(0, min(t, p.duration))
        syncNowPlaying()
    }
    /// 原唱/伴奏切换：对齐进度，保持播放态
    func switchSource(toOriginal: Bool) {
        guard toOriginal != listeningOriginal else { return }
        let t = currentPlayer?.currentTime ?? 0
        let wasPlaying = currentPlayer?.isPlaying ?? false
        listeningOriginal = toOriginal && origPlayer != nil
        if currentPlayer == nil { listeningOriginal = false }
        currentPlayer?.currentTime = min(t, currentPlayer?.duration ?? t)
        if wasPlaying { currentPlayer?.play() }
        syncNowPlaying()
        postState()
    }

    private func postState() {
        NotificationCenter.default.post(name: .audioPlaybackStateChanged, object: nil)
    }

    private func syncNowPlaying() {
        guard let p = currentPlayer else { return }
        NowPlayingCenter.shared.update(elapsed: p.currentTime, duration: p.duration, isPlaying: p.isPlaying)
    }

    private func startProgressTimer() {
        progressTimer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.syncNowPlaying()
        }
        RunLoop.main.add(t, forMode: .common)
        progressTimer = t
    }

    // MARK: - 远程命令（只注册一次，脱离听歌页后仍有效）
    private func registerRemoteIfNeeded() {
        guard !registered else { return }
        registered = true
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(remoteToggle), name: .singingTogglePlay, object: nil)
        nc.addObserver(self, selector: #selector(remotePause), name: .singingPause, object: nil)
        nc.addObserver(self, selector: #selector(remoteResume), name: .singingResume, object: nil)
        nc.addObserver(self, selector: #selector(remoteSeek(_:)), name: .singingSeek, object: nil)
    }
    @objc private func remoteToggle() { toggle() }
    @objc private func remotePause() { pause() }
    @objc private func remoteResume() { resume() }
    @objc private func remoteSeek(_ n: Notification) {
        guard let t = n.userInfo?["time"] as? TimeInterval else { return }
        seek(t)
    }

    // MARK: - 播完：通知听歌页按播放模式处理（顺序/单曲/随机）
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard flag else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .singingTrackFinished, object: nil)
        }
    }
}
