import Foundation
import AVFoundation

// MARK: - 录音核心：实时线程只做 memcpy，后台队列用 AVAudioFile 落盘
/// 只录麦克风人声（不录伴奏）。48kHz mono PCM，与耳返同采样率免重采样。
/// 实时回调里只把样本拷进预分配数组；每 2 秒交给后台队列写盘，不在音频线程做磁盘 IO。
final class VocalRecorder {
    let sampleRate: Double = 48000
    private let chunkFrames = 96000          // 2 秒
    private var pending = [Float]()          // 实时线程写，预分配避免 realloc
    private let drainQueue = DispatchQueue(label: "singing.recorder.drain", qos: .utility)
    private var audioFile: AVAudioFile?
    private var audioFormat: AVAudioFormat?
    private var totalFrames: Int = 0

    private let stateLock = NSLock()
    private(set) var isRecording = false
    private var peakValue: Float = 0         // 电平条用

    /// 开始录音：在 Documents/Singing/takes/<takeId>/ 建目录并打开 vocal.caf
    func start(takeId: String) throws {
        stateLock.lock()
        let already = isRecording
        stateLock.unlock()
        if already { return }

        let dir = RecordingStore.takeDir(takeId: takeId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        let url = dir.appendingPathComponent("vocal.caf")
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: nil)

        let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let af = try AVAudioFile(forWriting: url, settings: fmt.settings, commonFormat: .pcmFormatFloat32, interleaved: false)

        stateLock.lock()
        self.audioFile = af
        self.audioFormat = fmt
        self.pending.removeAll(keepingCapacity: true)
        self.pending.reserveCapacity(chunkFrames + 4096)
        self.totalFrames = 0
        self.peakValue = 0
        self.isRecording = true
        stateLock.unlock()
    }

    /// 实时线程调用：拷贝 Float 麦克风样本到缓冲，写满一批交给后台落盘
    func write(_ src: UnsafePointer<Float>, count: Int) {
        stateLock.lock()
        guard isRecording else { stateLock.unlock(); return }
        for i in 0..<count {
            let s = src[i]
            pending.append(s)
            let a = abs(s)
            if a > peakValue { peakValue = a }
        }
        totalFrames += count
        var batch: [Float]? = nil
        if pending.count >= chunkFrames {
            batch = Array(pending.prefix(chunkFrames))
            pending.removeFirst(chunkFrames)
        }
        stateLock.unlock()

        if let batch = batch { drainQueue.async { [weak self] in self?.flush(batch) } }
    }

    /// 停止录音：残余刷盘、关闭文件，返回是否录到足够时长（≥3 秒）
    @discardableResult
    func stop() -> Bool {
        stateLock.lock()
        guard isRecording else { stateLock.unlock(); return false }
        isRecording = false
        let tail = pending
        pending.removeAll(keepingCapacity: true)
        let frames = totalFrames
        stateLock.unlock()

        if !tail.isEmpty { flush(tail) }
        drainQueue.sync { }               // 等所有 async flush 完成
        audioFile = nil
        return frames > Int(sampleRate) * 3
    }

    /// 当前电平 0~1（主线程读）
    func currentLevel() -> Float {
        stateLock.lock(); defer { stateLock.unlock() }
        return min(1.0, peakValue)
    }

    /// 重置电平峰值（UI 每次刷新后调用，做出跳动效果）
    func resetPeak() { stateLock.lock(); peakValue = 0; stateLock.unlock() }

    /// 录音时长（秒）
    func durationSec() -> Double {
        stateLock.lock(); defer { stateLock.unlock() }
        return Double(totalFrames) / sampleRate
    }

    private func flush(_ samples: [Float]) {
        guard let af = audioFile, let fmt = audioFormat else { return }
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        if let ch = buf.floatChannelData {
            for i in 0..<samples.count { ch[0][i] = samples[i] }
        }
        try? af.write(from: buf)
    }
}

// MARK: - 录音元数据与目录管理

struct TakeMeta: Codable {
    var takeId: String
    var songId: String
    var title: String
    var artist: String
    var startedAt: String
    var durationSec: Double
    var sampleRate: Int
    var isAccompaniment: Bool
    var totalScore: Int?
    var grade: String?
    var lineScores: [Int]?
}

enum RecordingStore {
    static var root: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("Singing/takes", isDirectory: true)
    }

    static func takeDir(takeId: String) -> URL {
        return root.appendingPathComponent(takeId, isDirectory: true)
    }

    static func ensureRoot() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: nil)
    }

    static func saveMeta(_ meta: TakeMeta) {
        ensureRoot()
        let url = takeDir(takeId: meta.takeId).appendingPathComponent("meta.json")
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadMeta(takeId: String) -> TakeMeta? {
        let url = takeDir(takeId: takeId).appendingPathComponent("meta.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TakeMeta.self, from: data)
    }

    /// 所有录音，按开始时间倒序
    static func allTakes() -> [TakeMeta] {
        ensureRoot()
        guard let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [TakeMeta] = []
        for d in dirs where (try? d.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            if let m = loadMeta(takeId: d.lastPathComponent) { out.append(m) }
        }
        return out.sorted { $0.startedAt > $1.startedAt }
    }

    /// 按歌曲聚合：歌名+歌手 -> 该歌的多个版本
    static func grouped() -> [(key: String, title: String, artist: String, takes: [TakeMeta])] {
        let all = allTakes()
        var map: [String: [TakeMeta]] = [:]
        for t in all {
            let key = t.songId.isEmpty ? "\(t.title)|\(t.artist)" : t.songId
            map[key, default: []].append(t)
        }
        return map.map { (key: $0.key, title: $0.value.first?.title ?? "", artist: $0.value.first?.artist ?? "", takes: $0.value) }
            .sorted { $0.takes.first?.startedAt ?? "" > $1.takes.first?.startedAt ?? "" }
    }

    static func vocalURL(takeId: String) -> URL {
        return takeDir(takeId: takeId).appendingPathComponent("vocal.caf")
    }

    static func remove(takeId: String) {
        try? FileManager.default.removeItem(at: takeDir(takeId: takeId))
    }

    static func usedBytes() -> Int64 {
        ensureRoot()
        guard let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for d in dirs where (try? d.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            if let files = try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: [.fileSizeKey]) {
                for f in files {
                    if let n = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(n) }
                }
            }
        }
        return total
    }
}
