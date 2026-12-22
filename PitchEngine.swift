import Foundation
import UIKit

// MARK: - YIN 基频估计（12kHz 采样，人声足够；窗口 50ms）

/// 对 x[0..<W+tauMax] 做 YIN，返回 midi（0 = 无声/不可信）与置信度 0~1。
/// scratch 长度必须 >= tauMax + 1。
func yinEstimate(x: UnsafePointer<Float>, W: Int, tauMin: Int, tauMax: Int, sr: Double, scratch: UnsafeMutablePointer<Float>) -> (midi: Float, conf: Float) {
    scratch[0] = 0
    for tau in 1...tauMax {
        var sum: Float = 0
        for j in 0..<W {
            let d = x[j] - x[j + tau]
            sum += d * d
        }
        scratch[tau] = sum
    }
    var running: Float = 0
    for tau in 1...tauMax {
        running += scratch[tau]
        scratch[tau] = running > 0 ? scratch[tau] * Float(tau) / running : 1.0
    }
    var bestTau = -1
    for tau in tauMin...tauMax {
        if scratch[tau] < 0.15 {
            var t = tau
            while t + 1 <= tauMax && scratch[t + 1] < scratch[t] { t += 1 }
            bestTau = t
            break
        }
    }
    if bestTau < 0 {
        var minVal: Float = 2.0
        for tau in tauMin...tauMax where scratch[tau] < minVal {
            minVal = scratch[tau]
            bestTau = tau
        }
        if minVal >= 0.32 { return (0, 0) }
    }
    let conf = max(0, min(1, 1 - scratch[bestTau]))
    if conf < 0.2 { return (0, 0) }
    var tauF = Float(bestTau)
    if bestTau > 1 && bestTau < tauMax {
        let s0 = scratch[bestTau - 1]
        let s1 = scratch[bestTau]
        let s2 = scratch[bestTau + 1]
        let denom = s0 - 2 * s1 + s2
        if abs(denom) > 1e-6 {
            let shift = 0.5 * (s0 - s2) / denom
            tauF = Float(bestTau) + max(-0.5, min(0.5, shift))
        }
    }
    guard tauF > 1 else { return (0, 0) }
    let f0 = sr / Double(tauF)
    let midi = Float(69 + 12 * log2(f0 / 440.0))
    if midi < 45 || midi > 95 { return (0, 0) }
    return (midi, conf)
}

// MARK: - 实时音高跟踪（RemoteIO 采集回调喂样本，后台队列每 40ms 出一次音高）

final class PitchTracker {

    private let lock = NSLock()
    private let sr12: Double = 12000
    private let W = 600          // 50ms 分析窗
    private let tauMin = 12      // 约 1000Hz
    private let tauMax = 170     // 约 70Hz
    private let ringSize = 4096

    private var ring = [Float](repeating: 0, count: 4096)
    private var writePos = 0
    private var total12k = 0
    private var accum: Float = 0
    private var dsCount = 0
    private var active = false

    private var latestMidi: Float = 0
    private var latestConf: Float = 0
    private var latestRel: Double = 0

    private var xbuf = [Float](repeating: 0, count: 770)
    private var scratch = [Float](repeating: 0, count: 171)

    private let queue = DispatchQueue(label: "singing.pitch.tracker", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    /// 音频线程快速判断（start/stop 在主线程写；ARM 上 Bool 读写不会撕裂）
    private(set) var isFeeding = false

    func start() {
        lock.lock()
        active = true
        writePos = 0
        total12k = 0
        accum = 0
        dsCount = 0
        latestMidi = 0
        latestConf = 0
        latestRel = 0
        lock.unlock()
        isFeeding = true
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.06, repeating: 0.04)
        t.setEventHandler { [weak self] in self?.analyze() }
        timer = t
        t.resume()
    }

    func stop() {
        isFeeding = false
        timer?.cancel()
        timer = nil
        lock.lock()
        active = false
        latestMidi = 0
        latestConf = 0
        lock.unlock()
    }

    /// 音频线程调用：48k -> 12k 四点平均降采样写入环形缓冲
    func feed(_ src: UnsafePointer<Float>, count: Int) {
        guard isFeeding else { return }
        lock.lock()
        guard active else { lock.unlock(); return }
        var a = accum
        var dc = dsCount
        var wp = writePos
        var tot = total12k
        for i in 0..<count {
            a += src[i]
            dc += 1
            if dc >= 4 {
                ring[wp] = a * 0.25
                wp += 1
                if wp >= ringSize { wp = 0 }
                tot += 1
                a = 0
                dc = 0
            }
        }
        accum = a
        dsCount = dc
        writePos = wp
        total12k = tot
        lock.unlock()
    }

    private func analyze() {
        lock.lock()
        guard active, total12k > 1000 else { lock.unlock(); return }
        let len = W + tauMax
        var pos = writePos - len
        if pos < 0 { pos += ringSize }
        for i in 0..<len {
            xbuf[i] = ring[pos]
            pos += 1
            if pos >= ringSize { pos = 0 }
        }
        let rel = Double(total12k) / sr12 - Double(len - W / 2) / sr12
        var energy: Float = 0
        for i in (len - W)..<len { energy += xbuf[i] * xbuf[i] }
        let rms = sqrt(energy / Float(W))
        lock.unlock()

        // 低于约 -44dBFS 视为静音/底噪，不出音高
        if rms < 0.006 {
            setLatest(midi: 0, conf: 0, rel: rel)
            return
        }
        var outMidi: Float = 0
        var outConf: Float = 0
        xbuf.withUnsafeBufferPointer { xp in
            scratch.withUnsafeMutableBufferPointer { sp in
                if let xb = xp.baseAddress, let sb = sp.baseAddress {
                    let r = yinEstimate(x: xb, W: W, tauMin: tauMin, tauMax: tauMax, sr: sr12, scratch: sb)
                    if r.conf > 0.25 {
                        outMidi = r.midi
                        outConf = r.conf
                    }
                }
            }
        }
        setLatest(midi: outMidi, conf: outConf, rel: rel)
    }

    private func setLatest(midi: Float, conf: Float, rel: Double) {
        lock.lock()
        latestMidi = midi
        latestConf = conf
        latestRel = rel
        lock.unlock()
    }

    /// 主线程 0.08s 轮询：最近一次音高（midi=0 表示静音/不可信）、置信度、相对 start() 的时间（秒）
    func latest() -> (midi: Float, conf: Float, rel: Double) {
        lock.lock()
        defer { lock.unlock() }
        return (latestMidi, latestConf, latestRel)
    }
}

// MARK: - 目标旋律（从原唱音频在本机自动提取并缓存；不依赖服务器）

struct Melody: Codable {
    var hopMs: Int
    var frames: [Float]      // 每帧 MIDI 音高，0 = 无旋律/静音
    var version: Int = 1
}

enum MelodyStore {
    static let hopMs = 40        // 40ms 一帧，音高线足够顺滑，也控制提取耗时
    static let hopSamples = 480  // 40ms @ 12kHz

    static func cacheDir() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("Singing/melody", isDirectory: true)
    }

    static func cacheURL(key: String) -> URL {
        // 歌曲 id 可能含冒号/斜杠等字符：只留字母数字与 - _，其余替换为 _；过长则用稳定哈希
        var safe = ""
        for u in key.unicodeScalars {
            let v = u.value
            let alnum = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 45 || v == 95
            safe.append(alnum ? Character(u) : "_")
        }
        if safe.isEmpty || safe.count > 80 {
            var h: UInt32 = 2166136261
            for b in key.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
            safe = "k" + String(h, radix: 16)
        }
        return cacheDir().appendingPathComponent("\(safe).json")
    }

    static func cacheLoad(key: String) -> Melody? {
        guard let d = try? Data(contentsOf: cacheURL(key: key)) else { return nil }
        return try? JSONDecoder().decode(Melody.self, from: d)
    }

    static func cacheSave(key: String, _ m: Melody) {
        let dir = cacheDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(m) {
            try? d.write(to: cacheURL(key: key), options: .atomic)
        }
    }

    /// 若有缓存立即回调；否则后台从原唱音频提取（首次进入某首歌约 1~4 秒，不阻塞演唱）
    static func ensure(origURL: URL, key: String, completion: @escaping (Melody?) -> Void) {
        if let c = cacheLoad(key: key) {
            DispatchQueue.main.async { completion(c) }
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let m = build(origURL: origURL)
            if let m = m { cacheSave(key: key, m) }
            DispatchQueue.main.async { completion(m) }
        }
    }

    /// 取某一句歌词时间窗内的参考旋律（含时窗起点与帧长），供音准评分对齐
    static func lineRef(melody: Melody?, lineStart: Double, lineEnd: Double) -> (frames: [Float], start: Double, hop: Double)? {
        guard let m = melody, m.hopMs > 0, !m.frames.isEmpty, lineEnd > lineStart else { return nil }
        let hop = Double(m.hopMs) / 1000.0
        let s = max(0, Int((lineStart / hop).rounded(.down)))
        let e = min(m.frames.count, Int((lineEnd / hop).rounded(.up)) + 1)
        guard e > s + 1 else { return nil }
        let slice = Array(m.frames[s..<e])
        guard slice.contains(where: { $0 > 0 }) else { return nil }
        return (slice, Double(s) * hop, hop)
    }
}

extension MelodyStore {
    /// 离线提取：48k -> 12k -> 每 40ms 做一次 YIN -> 八度折叠到 G3~D6 -> 五点中值滤波
    static func build(origURL: URL) -> Melody? {
        guard let raw = AudioIO.readMono48k(url: origURL), raw.count >= 12000 * 4 else { return nil }
        let n12 = raw.count / 4
        var ds = [Float](repeating: 0, count: n12)
        for i in 0..<n12 {
            let j = i * 4
            ds[i] = (raw[j] + raw[j + 1] + raw[j + 2] + raw[j + 3]) * 0.25
        }
        let W = 600
        let tauMin = 12
        let tauMax = 170
        let L = W + tauMax
        let hop = hopSamples
        let maxFrames = 7500     // 最多分析前 300 秒
        var x = [Float](repeating: 0, count: L)
        var scratch = [Float](repeating: 0, count: tauMax + 1)
        var frames: [Float] = []
        frames.reserveCapacity(min(maxFrames, n12 / hop + 1))
        var start = 0
        while start + L <= n12 && frames.count < maxFrames {
            var energy: Float = 0
            for i in 0..<L {
                let v = ds[start + i]
                x[i] = v
                if i >= (L - W) { energy += v * v }
            }
            let rms = sqrt(energy / Float(W))
            if rms < 0.008 {
                frames.append(0)
            } else {
                var midi: Float = 0
                x.withUnsafeBufferPointer { xp in
                    scratch.withUnsafeMutableBufferPointer { sp in
                        if let xb = xp.baseAddress, let sb = sp.baseAddress {
                            let r = yinEstimate(x: xb, W: W, tauMin: tauMin, tauMax: tauMax, sr: 12000, scratch: sb)
                            if r.conf > 0.22 { midi = r.midi }
                        }
                    }
                }
                frames.append(midi)
            }
            start += hop
        }
        guard frames.count > 20 else { return nil }
        // 八度折叠到 55...86（G3 约 196Hz ~ D6 约 1175Hz）
        for i in 0..<frames.count where frames[i] > 0 {
            var m = frames[i]
            while m < 55 { m += 12 }
            while m > 86 { m -= 12 }
            frames[i] = m
        }
        // 五点中值滤波（去掉毛刺，保留 0 表示无旋律）
        var out = frames
        if frames.count >= 5 {
            for i in 2..<(frames.count - 2) {
                let win = [frames[i - 2], frames[i - 1], frames[i], frames[i + 1], frames[i + 2]].filter { $0 > 0 }.sorted()
                if win.count >= 2 {
                    out[i] = win[win.count / 2]
                } else if frames[i] == 0 {
                    out[i] = 0
                }
            }
        }
        return Melody(hopMs: hopMs, frames: out, version: 1)
    }
}

// MARK: - 音高线视图（黄条/黄线 = 原唱目标旋律；红线 = 你实时唱出的音高；竖线 = 播放头）

final class PitchLineView: UIView {

    var melody: Melody? {
        didSet { updateHint(); setNeedsDisplay() }
    }
    private var points: [(t: Double, midi: Float)] = []
    private var currentTime: Double = 0
    var isRecording = false {
        didSet { updateHint() }
    }
    private let hintLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        backgroundColor = .secondarySystemBackground
        clipsToBounds = true
        hintLabel.font = .systemFont(ofSize: 11, weight: .medium)
        hintLabel.textColor = .tertiaryLabel
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 2
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hintLabel)
        NSLayoutConstraint.activate([
            hintLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            hintLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        ])
        updateHint()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func startFresh() {
        points.removeAll()
        updateHint()
        setNeedsDisplay()
    }

    func appendUser(t: Double, midi: Float?) {
        guard let m = midi, m > 40, m < 100 else { return }
        points.append((t, m))
        if points.count > 2000 { points.removeFirst(points.count - 1500) }
    }

    /// 0.08s 定时器调用：推进播放头时间、清掉滚出窗口的旧点
    func update(time: Double) {
        currentTime = time
        let cutoff = time - 14
        if let first = points.first, first.t < cutoff {
            points.removeAll { $0.t < cutoff }
        }
        updateHint()
        setNeedsDisplay()
    }

    private func updateHint() {
        if melody == nil {
            hintLabel.text = "音高线 · 正在从原唱提取旋律…"
            hintLabel.isHidden = false
        } else if points.isEmpty {
            hintLabel.text = isRecording ? "对着黄线唱，红线是你的音高" : "黄线 = 原唱旋律 · 红线 = 你的音高"
            hintLabel.isHidden = false
        } else {
            hintLabel.isHidden = true
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let w = bounds.width
        let h = bounds.height
        guard w > 10, h > 10 else { return }
        let t = currentTime
        let lead = 2.5
        let span = 9.0
        let t0 = t - lead
        let t1 = t0 + span
        let lo: Float = 52
        let hi: Float = 86
        let padTop: CGFloat = 7
        let padBot: CGFloat = 7

        func yFor(_ m: Float) -> CGFloat {
            let f = CGFloat(max(0, min(1, (m - lo) / (hi - lo))))
            return (h - padBot) - f * (h - padTop - padBot)
        }
        func xFor(_ time: Double) -> CGFloat {
            return CGFloat((time - t0) / span) * w
        }

        ctx.saveGState()
        ctx.clip(to: bounds)

        // 横向音高参考线（每 6 个半音一条）
        ctx.setStrokeColor(UIColor.separator.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(0.5)
        for m in stride(from: 54, through: 84, by: 6) {
            let y = yFor(Float(m))
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: w, y: y))
            ctx.strokePath()
        }

        // 原唱目标旋律条：黄色（唱过更实、未来更淡），全程都是黄线，不用灰色
        if let mel = melody, mel.hopMs > 0, !mel.frames.isEmpty {
            let hop = Double(mel.hopMs) / 1000.0
            let sIdx = max(0, Int((t0 / hop).rounded(.down)))
            let eIdx = min(mel.frames.count - 1, Int((t1 / hop).rounded(.up)))
            if eIdx >= sIdx {
                let barW = max(2.0, CGFloat(hop / span) * w - 0.8)
                let refColor = SkinManager.palette.pitchRef
                for idx in sIdx...eIdx {
                    let m = mel.frames[idx]
                    if m <= 0 { continue }
                    let time = Double(idx) * hop
                    let x = xFor(time)
                    let y = yFor(m)
                    let color = time <= t ? refColor.withAlphaComponent(0.85) : refColor.withAlphaComponent(0.32)
                    ctx.setFillColor(color.cgColor)
                    let r = CGRect(x: x, y: y - 5, width: barW, height: 10)
                    ctx.addPath(UIBezierPath(roundedRect: r, cornerRadius: 3).cgPath)
                    ctx.fillPath()
                }
            }
        }

        // 我唱的实时音高曲线（红线）
        let inWin = points.filter { $0.t >= t0 - 0.1 && $0.t <= t1 }
        if inWin.count >= 2 {
            let path = UIBezierPath()
            var started = false
            var lastT = -100.0
            for p in inWin {
                if p.t - lastT > 0.4 { started = false }
                let pt = CGPoint(x: xFor(p.t), y: yFor(p.midi))
                if started { path.addLine(to: pt) } else { path.move(to: pt); started = true }
                lastT = p.t
            }
            // 我唱的音高线固定用红色（pitchUser），与黄色原唱线区分
            let userColor = SkinManager.palette.pitchUser
            ctx.setStrokeColor(userColor.cgColor)
            ctx.setLineWidth(2.5)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.addPath(path.cgPath)
            ctx.strokePath()
            if let last = inWin.last {
                let pt = CGPoint(x: xFor(last.t), y: yFor(last.midi))
                ctx.setFillColor(userColor.cgColor)
                ctx.fillEllipse(in: CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7))
            }
        }

        // 播放头竖线
        let px = xFor(t)
        ctx.setStrokeColor(UIColor.label.withAlphaComponent(0.4).cgColor)
        ctx.setLineWidth(1.2)
        ctx.move(to: CGPoint(x: px, y: 0))
        ctx.addLine(to: CGPoint(x: px, y: h))
        ctx.strokePath()
        ctx.restoreGState()
    }
}
