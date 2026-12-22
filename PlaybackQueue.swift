import Foundation

// MARK: - 全局播放事件（播放器 / 驾驶模式 / 听歌页 / 远程命令 之间解耦通信）
extension Notification.Name {
    static let singingTogglePlay   = Notification.Name("singing.togglePlay")
    static let singingResume       = Notification.Name("singing.resume")
    static let singingPause        = Notification.Name("singing.pause")
    static let singingNextTrack    = Notification.Name("singing.nextTrack")
    static let singingPrevTrack    = Notification.Name("singing.prevTrack")
    /// userInfo: ["time": TimeInterval] 跳到指定秒
    static let singingSeek         = Notification.Name("singing.seek")
    static let singingCarConnected = Notification.Name("singing.carConnected")
    static let singingCarDisconnected = Notification.Name("singing.carDisconnected")
}

/// 播放队列：驾驶模式 / 听歌页 / 车机方向盘切歌共用。
/// 当前播放器把 onLoad 设为"加载这首歌"，队列负责推进索引并回调。
final class PlaybackQueue {
    static let shared = PlaybackQueue()

    private let lock = NSLock()
    private(set) var songs: [Song] = []
    private(set) var index: Int = -1

    /// 请求加载指定歌曲（主线程回调，由当前播放器监听执行）
    var onLoad: ((Song) -> Void)?
    /// 队列变化（增删/切歌）时通知界面刷新
    var onChanged: (() -> Void)?

    private init() {}

    func setSongs(_ list: [Song], startAt i: Int = 0) {
        lock.lock()
        songs = list
        index = list.isEmpty ? -1 : max(0, min(i, list.count - 1))
        let s = index >= 0 && index < songs.count ? songs[index] : nil
        lock.unlock()
        DispatchQueue.main.async { self.onChanged?() }
        if let s = s { DispatchQueue.main.async { self.onLoad?(s) } }
    }

    var current: Song? {
        lock.lock(); defer { lock.unlock() }
        return index >= 0 && index < songs.count ? songs[index] : nil
    }

    var hasNext: Bool {
        lock.lock(); defer { lock.unlock() }
        return index >= 0 && index + 1 < songs.count
    }

    var hasPrevious: Bool {
        lock.lock(); defer { lock.unlock() }
        return index > 0
    }

    @discardableResult
    func next() -> Song? { move(to: index + 1) }

    @discardableResult
    func previous() -> Song? { move(to: index - 1) }

    /// 播完自动续播：有下一首则推进，否则停在末尾
    func advanceAfterFinish() { if hasNext { _ = next() } }

    private func move(to i: Int) -> Song? {
        lock.lock()
        guard i >= 0, i < songs.count else { lock.unlock(); return nil }
        index = i
        let s = songs[i]
        lock.unlock()
        DispatchQueue.main.async { self.onChanged?() }
        DispatchQueue.main.async { self.onLoad?(s) }
        return s
    }

    /// 单曲播放时也把这首歌设为队列，保证方向盘上下首/播完续播有语境
    func ensureSingle(_ song: Song) {
        lock.lock()
        if songs.count != 1 || songs.first?.id != song.id {
            songs = [song]
            index = 0
        }
        lock.unlock()
        DispatchQueue.main.async { self.onChanged?() }
    }
}
