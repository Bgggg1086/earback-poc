import WidgetKit
import SwiftUI
import ActivityKit

/// Singing 歌词卡 Widget Extension。
/// - 同一份 Live Activity 渲染到 CarPlay 仪表盘（small family）、iPhone 锁屏、灵动岛
/// - CarPlay 尺寸约 240x78 / 240x100 / 170x78 pt：放当前句（主）+ 下一句（小、次要色）
@main
struct SingingWidget: WidgetBundle {
    var body: some Widget {
        LyricLiveActivity()
    }
}

struct LyricLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricActivityAttributes.self) { context in
            // 锁屏 / CarPlay 横幅大卡
            LockScreenLyricView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.82))
                .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 4) {
                        Text(context.state.currentLine)
                            .font(.headline)
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                        if !context.state.nextLine.isEmpty {
                            Text(context.state.nextLine)
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.55))
                                .lineLimit(1)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isPlaying ? "music.note" : "pause.fill")
                    .foregroundColor(.purple)
            } compactTrailing: {
                Text(context.state.currentLine)
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundColor(.white)
                    .frame(maxWidth: 110)
            } minimal: {
                Image(systemName: "music.note")
                    .foregroundColor(.purple)
            }
        }
        // 关键：让同一份 Activity 在 CarPlay 以 small family 呈现
        .supplementalActivityFamilies([.small])
    }
}

/// 锁屏 / CarPlay 卡：当前句 + 下一句；导唱 ON 时左侧竖条用香槟金
struct LockScreenLyricView: View {
    let state: LyricActivityAttributes.ContentState
    @Environment(\.activityFamily) private var family

    var body: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(state.guideOn ? Color(red: 0.90, green: 0.78, blue: 0.54) : Color.purple)
                .frame(width: 4)
                .cornerRadius(2)

            VStack(alignment: .leading, spacing: 3) {
                Text("\(state.songTitle) · \(state.artist)")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.5))
                    .lineLimit(1)
                Text(state.currentLine)
                    .font(family == .small ? .system(size: 14, weight: .semibold) : .headline)
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !state.nextLine.isEmpty {
                    Text(state.nextLine)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if state.isPlaying {
                Image(systemName: "waveform")
                    .foregroundColor(.purple)
                    .font(.caption)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
    }
}
