import Foundation
import MediaPlayer
import UIKit

/// 锁屏 / 车机屏 / CarPlay 仪表盘上显示的"正在播放"信息 + 方向盘/车机按键远程控制。
/// - 用 PlaybackQueue 维护上下首，远程命令通过 Notification 广播给当前播放器
/// - 封面 >=512px 才能在各屏清晰显示
final class NowPlayingCenter {
    static let shared = NowPlayingCenter()

    private var registered = false
    private var coverCache: [String: UIImage] = [:]

    private init() {}

    // MARK: - 注册远程命令（只注册一次）

    func registerCommands() {
        guard !registered else { return }
        registered = true
        let c = MPRemoteCommandCenter.shared()

        c.playCommand.isEnabled = true
        c.playCommand.addTarget { [weak self] _ in self?.post(.singingResume); return .success }

        c.pauseCommand.isEnabled = true
        c.pauseCommand.addTarget { [weak self] _ in self?.post(.singingPause); return .success }

        c.togglePlayPauseCommand.isEnabled = true
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.post(.singingTogglePlay); return .success }

        c.nextTrackCommand.isEnabled = true
        c.nextTrackCommand.addTarget { [weak self] _ in
            guard PlaybackQueue.shared.hasNext else { return .commandFailed }
            self?.post(.singingNextTrack); return .success
        }

        c.previousTrackCommand.isEnabled = true
        c.previousTrackCommand.addTarget { [weak self] _ in
            guard PlaybackQueue.shared.hasPrevious else { return .commandFailed }
            self?.post(.singingPrevTrack); return .success
        }

        c.changePlaybackPositionCommand.isEnabled = true
        c.changePlaybackPositionCommand.addTarget { event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            NotificationCenter.default.post(name: .singingSeek,
                                            object: nil,
                                            userInfo: ["time": e.positionTime])
            return .success
        }
    }

    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }

    // MARK: - 刷新正在播放信息

    /// - Parameters:
    ///   - queueIndex: 当前在第几首 / 共几首（写进 MPNowPlayingInfoPropertyQueueIndex / numberOfQueueItems）
    func show(song: Song,
              elapsed: TimeInterval,
              duration: TimeInterval,
              isPlaying: Bool,
              artwork: UIImage? = nil) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist.isEmpty ? "Melody" : song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: max(duration, 0),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(elapsed, 0),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        let q = PlaybackQueue.shared
        if q.songs.count > 0 {
            info["MPNowPlayingInfoPropertyPlaybackQueueIndex"] = q.index
            info["MPNowPlayingInfoPropertyPlaybackQueueCount"] = q.songs.count
        }
        if let art = artwork {
            let image = art.size.width < 512 ? scaleUp(art, to: 512) : art
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// 播放过程中只更新进度与速率（秒级调用，避免整包重建）
    func update(elapsed: TimeInterval, duration: TimeInterval, isPlaying: Bool) {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(elapsed, 0)
        info[MPMediaItemPropertyPlaybackDuration] = max(duration, 0)
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// 尝试从服务端封面地址取图；失败则生成一张渐变占位图（带歌名首字）
    func artwork(for song: Song, remoteURL: String?, completion: @escaping (UIImage?) -> Void) {
        let key = song.id.isEmpty ? song.title : song.id
        if let cached = coverCache[key] { completion(cached); return }
        let placeholder = placeholderArt(for: song)
        guard let raw = remoteURL, let url = URL(string: raw) else { completion(placeholder); return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let img = data.flatMap { UIImage(data: $0) } ?? placeholder
            self?.coverCache[key] = img
            completion(img)
        }.resume()
    }

    private func scaleUp(_ image: UIImage, to size: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { _ in image.draw(in: CGRect(x: 0, y: 0, width: size, height: size)) }
    }

    private func placeholderArt(for song: Song) -> UIImage {
        let size: CGFloat = 512
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { ctx in
            UIColor(red: 0.42, green: 0.33, blue: 0.93, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            let ch = song.title.first.map { String($0) } ?? "♪"
            let font = UIFont.systemFont(ofSize: 220, weight: .bold)
            (ch as NSString).draw(at: CGPoint(x: size / 2 - 110, y: size / 2 - 130),
                                  withAttributes: [.font: font, .foregroundColor: UIColor.white])
        }
    }
}
