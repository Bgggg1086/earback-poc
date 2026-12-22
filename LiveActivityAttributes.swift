import Foundation
import ActivityKit

/// Live Activity 歌词卡的数据契约（主 App 与 Widget 扩展共享此文件）。
/// 同一份 Activity 同时出现在：CarPlay 仪表盘（small family）、iPhone 锁屏、灵动岛。
struct LyricActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var songTitle: String
        var artist: String
        var currentLine: String
        var nextLine: String
        var elapsed: TimeInterval
        var duration: TimeInterval
        var isPlaying: Bool
        /// 导唱（原唱伴唱）是否开启，ON 时显示香槟金
        var guideOn: Bool
    }

    var songID: String
}
