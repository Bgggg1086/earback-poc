import AVFoundation

/// 音频会话统一管理：后台播放、听歌/演唱 category 切换、打断（来电/导航/Siri）与路由（拔线/接车机）监听。
/// 关键点：
/// - 听歌用 .playback；演唱用 .playAndRecord 且不带 .allowBluetooth（HFP 会把音质降到电话级并抢车机通话通道）
/// - 拔掉输出设备（oldDeviceUnavailable）立即暂停，绝不切回手机喇叭外放
/// - 接上 .carAudio（USB CarPlay）或 .bluetoothA2DP → 通知进入驾驶模式
final class AudioSessionManager {
    static let shared = AudioSessionManager()

    private var observing = false
    private var wasPlayingBeforeInterrupt = false

    private init() {}

    func startObserving() {
        guard !observing else { return }
        observing = true
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(onInterruption(_:)),
                       name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(onRouteChange(_:)),
                       name: AVAudioSession.routeChangeNotification, object: nil)
    }

    // MARK: - Category 切换

    /// 听歌 / 后台播放：不与其他 App 混音，锁屏与静音键下都能继续
    func activatePlayback() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [])
        try? s.setActive(true, options: [])
    }

    /// 演唱 / 耳返：录音 + 播放；defaultToSpeaker 让不插耳机时也能出声；不启用蓝牙 HFP
    func activateRecord() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try? s.setActive(true, options: [])
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 路由判断

    /// 是否连着车机（USB CarPlay / 蓝牙车机）
    func isCarRoute() -> Bool {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs
        return outs.contains { $0.portType == .carAudio }
    }

    func hasBluetoothOutput() -> Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            $0.portType == .bluetoothA2DP || $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE
        }
    }

    func outputSummary() -> String {
        AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portName }.joined(separator: ", ")
    }

    // MARK: - 打断

    @objc private func onInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterrupt = true
            NotificationCenter.default.post(name: .singingPause, object: nil)
        case .ended:
            guard let optRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt else { return }
            let opts = AVAudioSession.InterruptionOptions(rawValue: optRaw)
            // 导航播报类 shouldDuck：系统已自动压低，这里不额外处理；只有 shouldResume 才续播
            if opts.contains(.shouldResume) && wasPlayingBeforeInterrupt {
                NotificationCenter.default.post(name: .singingResume, object: nil)
            }
            wasPlayingBeforeInterrupt = false
        @unknown default:
            break
        }
    }

    // MARK: - 路由变化

    @objc private func onRouteChange(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        switch reason {
        case .oldDeviceUnavailable:
            // 拔 USB / 断蓝牙：立即暂停，防止从手机外放；同时退出驾驶模式
            NotificationCenter.default.post(name: .singingPause, object: nil)
            NotificationCenter.default.post(name: .singingCarDisconnected, object: nil)
        case .newDeviceAvailable:
            if isCarRoute() {
                NotificationCenter.default.post(name: .singingCarConnected, object: nil)
            }
        default:
            break
        }
    }
}
