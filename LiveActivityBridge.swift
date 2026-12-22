import Foundation
import ActivityKit

/// 主 App 侧：启动/更新/结束歌词 Live Activity。
/// 用 @available(iOS 16.2, *) 保护；低于 16.2 或不显示时静默跳过，不影响主流程。
/// 按句更新（每句 3~6s 调一次 update），不是逐字刷新。
final class LiveActivityBridge {
    static let shared = LiveActivityBridge()

    private var activity: Activity<LyricActivityAttributes>?

    private init() {}

    @available(iOS 16.2, *)
    func start(song: Song, currentLine: String, nextLine: String,
               elapsed: TimeInterval, duration: TimeInterval, guideOn: Bool) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // 同一首歌已有则更新，不重复起
        let attrs = LyricActivityAttributes(songID: song.id.isEmpty ? song.title : song.id)
        let state = makeState(song: song, currentLine: currentLine, nextLine: nextLine,
                              elapsed: elapsed, duration: duration, guideOn: guideOn)
        if let existing = activity {
            Task { try? await existing.update(using: state) }
            return
        }
        let content = ActivityContent(state: state, staleDate: nil)
        if let a = try? Activity.request(attributes: attrs, content: content) {
            activity = a
        }
    }

    @available(iOS 16.2, *)
    func update(song: Song, currentLine: String, nextLine: String,
                elapsed: TimeInterval, duration: TimeInterval, guideOn: Bool, isPlaying: Bool) {
        guard let activity = activity else { return }
        let state = makeState(song: song, currentLine: currentLine, nextLine: nextLine,
                              elapsed: elapsed, duration: duration, guideOn: guideOn)
        var s = state
        s.isPlaying = isPlaying
        Task { try? await activity.update(using: s) }
    }

    @available(iOS 16.2, *)
    func end() {
        guard let activity = activity else { return }
        Task { try? await activity.end(dismissalPolicy: .immediate) }
        self.activity = nil
    }

    @available(iOS 16.2, *)
    private func makeState(song: Song, currentLine: String, nextLine: String,
                           elapsed: TimeInterval, duration: TimeInterval, guideOn: Bool) -> LyricActivityAttributes.ContentState {
        LyricActivityAttributes.ContentState(
            songTitle: song.title, artist: song.artist,
            currentLine: currentLine, nextLine: nextLine,
            elapsed: elapsed, duration: duration,
            isPlaying: true, guideOn: guideOn)
    }
}
