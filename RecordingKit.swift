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

    /// 开始录音：写到 Documents/Singing/takes/<takeId>/vocal.caf
    func start(takeId: String) throws {
        try start(at: RecordingStore.vocalURL(takeId: takeId))
    }

    /// 开始录音到指定文件（逐句重唱写某个分段、整首演唱写 vocal.caf 都用它）
    func start(at url: URL) throws {
        stateLock.lock()
        let already = isRecording
        stateLock.unlock()
        if already { return }

        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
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

    /// 停止录音：残余刷盘、关闭文件；返回是否录到了样本（时长校验交给调用方）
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
        return frames > 0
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
    /// 原始 LRC 歌词（逐句编辑按它显示与定位）
    var lyricRaw: String? = nil
    /// 每句歌词的开始时间（秒），与分段一一对应
    var lineStarts: [Double]? = nil
    /// 混响湿度 0~1（上次保存的值）
    var reverb: Double? = nil
    /// 录唱时使用的返听音效预设 id（导出时复现同一套 FX 链）
    var fxPresetId: String? = nil
    /// 录唱时该歌曲的专辑封面直链（部分歌单带 cover；空则已录页走首字占位）
    var cover: String? = nil

    // MARK: - 用户可编辑的作品信息（已录页右上角 ✎ 编辑）
    /// 作品自定义标题（nil = 用 song.title 默认）
    var customTitle: String? = nil
    /// 作品说明 / 文案（发布时展示）
    var note: String? = nil
    /// 标签（空格分隔，如"抒情 民谣 cover"）
    var tags: String? = nil
    /// 用户编辑过信息的时间戳
    var infoEditedAt: String? = nil

    /// 展示用标题（优先自定义）
    var displayTitle: String { customTitle ?? title }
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
        guard let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var out: [TakeMeta] = []
        for d in dirs {
            // Xcode 27：URL.isDirectory 已不可用，改用 resourceValues
            let isDir = (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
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
        var total: Int64 = 0
        for t in allTakes() {
            total += dirSize(takeDir(takeId: t.takeId))
        }
        return total
    }

    // MARK: - 逐句分段（录音按歌词句边界切开存，供逐句重唱替换）

    static func segmentsDir(takeId: String) -> URL {
        takeDir(takeId: takeId).appendingPathComponent("segments", isDirectory: true)
    }

    static func segmentURL(takeId: String, index: Int) -> URL {
        segmentsDir(takeId: takeId).appendingPathComponent(String(format: "%03d.caf", index))
    }

    /// 拼接后的工作人声（编辑试听 / 混音导出用）
    static func workVocalURL(takeId: String) -> URL {
        takeDir(takeId: takeId).appendingPathComponent("vocal_work.caf")
    }

    /// 混音成品固定为 MP3（分享要求）
    static func mixURL(takeId: String) -> URL {
        takeDir(takeId: takeId).appendingPathComponent("mix.mp3")
    }

    /// 边录边混音的成品轨（48k mono CAF，录完即可转 MP3，不必再离线 renderMix）
    static func liveMixURL(takeId: String) -> URL {
        takeDir(takeId: takeId).appendingPathComponent("live_mix.caf")
    }

    /// 有实时混音成品轨（录唱时已把伴奏+人声混好）
    static func hasLiveMix(takeId: String) -> Bool {
        guard let s = AudioIO.readMono48k(url: liveMixURL(takeId: takeId)), !s.isEmpty else { return false }
        return true
    }

    /// 跳过前奏时，成品混音轨前面补上对应的伴奏（干轨补静音，成品轨补真伴奏，保证两者时间轴一致）
    static func padLiveMixLeadingAcc(takeId: String, seconds: Double, accURL: URL?) {
        guard seconds > 0.02, let acc = accURL.flatMap({ AudioIO.readMono48k(url: $0) }), !acc.isEmpty else { return }
        let url = liveMixURL(takeId: takeId)
        guard let raw = AudioIO.readMono48k(url: url), !raw.isEmpty else { return }
        let padCount = min(Int(seconds * AudioIO.sr), acc.count)
        guard padCount > 0 else { return }
        var padded = Array(acc.prefix(padCount))
        padded.append(contentsOf: raw)
        _ = AudioIO.writeCAF(padded, to: url)
    }

    /// 实时混音成品轨 → MP3（分享用）。优先用录制时混好的成品，避免逐句重录后重复渲染。
    @discardableResult
    static func exportLiveMixToMP3(takeId: String) -> URL? {
        let mp3 = mixURL(takeId: takeId)
        if FileManager.default.fileExists(atPath: mp3.path) { return mp3 }
        guard let s = AudioIO.readMono48k(url: liveMixURL(takeId: takeId)), !s.isEmpty else { return nil }
        return MP3Encoder.encode(samples: s, sampleRate: 48000, bitrate: 128, to: mp3) ? mp3 : nil
    }

    /// 分享用文件：优先 MP3 混音；不存在时尝试即时生成 MP3，失败才退回原始人声
    static func shareableURL(takeId: String) -> URL {
        let m = mixURL(takeId: takeId)
        if FileManager.default.fileExists(atPath: m.path) { return m }
        if let mp3 = ensureMP3(takeId: takeId) { return mp3 }
        return vocalURL(takeId: takeId)
    }

    /// 保证该录音有一份 MP3 可分享：
    /// 1) 已有 mix.mp3 直接用；2) 旧版 mix.m4a 转码成 MP3；3) 用工作人声 + 已存混响导出人声版 MP3。
    @discardableResult
    static func ensureMP3(takeId: String, reverbWet: Float? = nil) -> URL? {
        let mp3 = mixURL(takeId: takeId)
        if FileManager.default.fileExists(atPath: mp3.path) { return mp3 }

        let legacy = takeDir(takeId: takeId).appendingPathComponent("mix.m4a")
        if FileManager.default.fileExists(atPath: legacy.path),
           let s = AudioIO.readMono48k(url: legacy), !s.isEmpty,
           MP3Encoder.encode(samples: s, sampleRate: 48000, bitrate: 128, to: mp3) {
            return mp3
        }

        let meta = loadMeta(takeId: takeId)
        let wet = reverbWet ?? Float(meta?.reverb ?? 0)
        var vocal = readWorkVocal(takeId: takeId) ?? []
        if vocal.isEmpty {
            vocal = AudioIO.readMono48k(url: vocalURL(takeId: takeId)) ?? []
        }
        guard !vocal.isEmpty else { return nil }
        let voc = AudioIO.reverb(vocal, wet: wet)
        return MP3Encoder.encode(samples: voc, sampleRate: 48000, bitrate: 128, to: mp3) ? mp3 : nil
    }

    /// 跳过前奏录音时，在已录人声开头补静音，让整条人声与歌曲时间轴对齐
    static func padLeadingSilence(takeId: String, seconds: Double) {
        guard seconds > 0.02 else { return }
        let url = vocalURL(takeId: takeId)
        guard let raw = AudioIO.readMono48k(url: url), !raw.isEmpty else { return }
        let padCount = Int(seconds * AudioIO.sr)
        guard padCount > 0 else { return }
        var padded = [Float](repeating: 0, count: padCount)
        padded.append(contentsOf: raw)
        _ = AudioIO.writeCAF(padded, to: url)
    }

    static func hasSegments(takeId: String) -> Bool {
        return segmentCount(takeId: takeId) > 0
    }

    static func segmentCount(takeId: String) -> Int {
        guard let files = try? FileManager.default.contentsOfDirectory(at: segmentsDir(takeId: takeId), includingPropertiesForKeys: nil) else { return 0 }
        return files.filter { $0.pathExtension == "caf" }.count
    }

    /// 句边界：边界[0] = 0（前奏/第 0 段），边界[i+1] = 第 i 句开始前 0.25s。
    /// 段落 i 覆盖 [边界[i], 边界[i+1])，最后一段到录音结尾。
    static func boundaries(lineStarts: [Double], duration: Double) -> [Double] {
        guard duration > 0.2 else { return [] }
        var fixed: [Double] = [0]
        for t in lineStarts {
            let want = max(0.05, min(t - 0.25, duration))
            let prev = fixed.last ?? 0
            let v = min(duration, max(want, prev + 0.05))
            if v < duration - 0.01 { fixed.append(v) }
        }
        return fixed
    }

    /// 第 lineIndex 句歌词对应的分段号（= lineIndex + 1）与时间窗
    static func window(forLine lineIndex: Int, lineStarts: [Double], duration: Double) -> (segment: Int, start: Double, end: Double)? {
        let b = boundaries(lineStarts: lineStarts, duration: duration)
        let seg = lineIndex + 1
        guard seg >= 0, seg < b.count else { return nil }
        let start = b[seg]
        let end = seg + 1 < b.count ? b[seg + 1] : duration
        guard end - start > 0.15 else { return nil }
        return (seg, start, end)
    }

    @discardableResult
    static func sliceIntoSegments(takeId: String, lineStarts: [Double], duration: Double) -> Bool {
        let vocal = vocalURL(takeId: takeId)
        guard let raw = AudioIO.readMono48k(url: vocal), !raw.isEmpty else { return false }
        let total = Double(raw.count) / AudioIO.sr
        let b = boundaries(lineStarts: lineStarts, duration: max(duration, 0.1))
        guard !b.isEmpty, total > 0 else { return false }

        let segDir = segmentsDir(takeId: takeId)
        try? FileManager.default.createDirectory(at: segDir, withIntermediateDirectories: true)
        // 清掉旧分段
        if let old = try? FileManager.default.contentsOfDirectory(at: segDir, includingPropertiesForKeys: nil) {
            for f in old { try? FileManager.default.removeItem(at: f) }
        }

        var allOK = true
        for i in 0..<b.count {
            let s = max(0, min(Int(b[i] * AudioIO.sr), raw.count - 1))
            let e = i + 1 < b.count ? min(Int(b[i + 1] * AudioIO.sr), raw.count) : raw.count
            let seg = Array(raw[s..<max(s + 1, e)])
            if !AudioIO.writeCAF(seg, to: segmentURL(takeId: takeId, index: i)) { allOK = false }
        }
        return allOK
    }

    /// 把所有分段（含重唱替换后的）拼成完整工作人声，返回文件 URL
    @discardableResult
    static func assembleWorkVocal(takeId: String) -> URL? {
        let segDir = segmentsDir(takeId: takeId)
        guard let files = try? FileManager.default.contentsOfDirectory(at: segDir, includingPropertiesForKeys: nil) else { return nil }
        let ordered = files.filter { $0.pathExtension == "caf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !ordered.isEmpty else { return nil }
        var out: [Float] = []
        for f in ordered {
            if let s = AudioIO.readMono48k(url: f) { out.append(contentsOf: s) }
        }
        guard !out.isEmpty else { return nil }
        let url = workVocalURL(takeId: takeId)
        return AudioIO.writeCAF(out, to: url) ? url : nil
    }

    /// 保存重唱后的单段
    @discardableResult
    static func replaceSegment(takeId: String, index: Int, samples: [Float]) -> Bool {
        guard !samples.isEmpty else { return false }
        let dir = segmentsDir(takeId: takeId)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return AudioIO.writeCAF(samples, to: segmentURL(takeId: takeId, index: index))
    }

    /// 整段采样（重唱评分 / 调试用）
    static func readWorkVocal(takeId: String) -> [Float]? {
        if let s = AudioIO.readMono48k(url: workVocalURL(takeId: takeId)), !s.isEmpty { return s }
        if let s = AudioIO.readMono48k(url: vocalURL(takeId: takeId)), !s.isEmpty { return s }
        return nil
    }

    static func updateMeta(_ meta: TakeMeta) {
        saveMeta(meta)
    }

    private static func dirSize(_ url: URL) -> Int64 {
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in en {
            if let n = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(n) }
        }
        return total
    }
}
