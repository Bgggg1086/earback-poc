import Foundation

extension Notification.Name {
    /// 本地歌曲缓存有变化（下载完成 / 清理 / 清除）
    static let mediaCacheChanged = Notification.Name("singing.mediaCacheChanged")
}

/// 准备就绪的歌曲：原唱 / 伴奏的本地文件（已缓存到本机）
struct PreparedSong {
    let sources: SongSources
    let accLocal: URL?
    let origLocal: URL?
}

/// 歌曲本地缓存：点开一首歌 → 后台同时下载「伴奏 + 原唱」两份音频到 Caches/Singing/media/
/// - 首选曲目（唱=伴奏，听=原唱）下载完即回调开始播放，另一份继续后台下载
/// - 再次点开同一首直接读本地文件，秒开、不重复下载
/// - 总量上限 2GB，超出按最近使用时间 LRU 淘汰
final class MediaStore {

    static let shared = MediaStore()
    static let maxBytes: Int64 = 2 * 1024 * 1024 * 1024

    enum Kind {
        case acc, orig
        var file: String { self == .acc ? "acc.mp3" : "orig.mp3" }
        var label: String { self == .acc ? "伴奏" : "原唱" }
    }

    private struct StoredMeta: Codable {
        var sources: SongSources
        var lastUsed: Double
        var pinned: Bool = false   // 用户主动下载到「本地音乐」：LRU 不淘汰
        var cachedAt: Double?      // 元数据取链时间（可选，兼容旧缓存）
        var schema: Int?           // 缓存结构版本（可选，旧版缓存后台强制重新取链）
    }

    private let metaSchema = 2
    private let metaMaxAge: Double = 7 * 86400

    private final class Job {
        let key: String
        var sources: SongSources?
        var accDone = false
        var origDone = false
        var accFailed = false
        var startedAcc = false
        var startedOrig = false
        var waiters: [(preferAcc: Bool, needFull: Bool, progress: ((String, Double) -> Void)?, done: (Result<PreparedSong, Error>) -> Void)] = []
        var downloaders: [FileDownloader] = []
        init(key: String) { self.key = key }
    }

    private let api = MusicAPI()
    private let fm = FileManager.default
    private let q = DispatchQueue(label: "singing.mediastore")
    private var jobs: [String: Job] = [:]

    // MARK: - 路径

    var root: URL {
        let c = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return c.appendingPathComponent("Singing/media", isDirectory: true)
    }

    /// 用「标准化歌名 + 歌手」做稳定 key（FNV-1a 十六进制，不含中文避免路径问题）
    /// 独立伴奏条目加 |acc 隔离，避免「理想（伴奏）」与「理想」串用同一份缓存音频
    func key(for song: Song) -> String {
        let suffix = AccIndex.isAccompanimentTitle(song.title) ? "|acc" : ""
        let raw = AccIndex.normalized(song.title) + suffix + "|" + AccIndex.normalized(song.artist)
        var h: UInt32 = 2166136261
        for b in raw.utf8 {
            h ^= UInt32(b)
            h = h &* 16777619
        }
        return String(format: "%08x", h)
    }

    func dir(key: String) -> URL { root.appendingPathComponent(key, isDirectory: true) }

    private func fileExists(key: String, name: String) -> Bool {
        let u = dir(key: key).appendingPathComponent(name)
        guard let sz = (try? fm.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.intValue else { return false }
        return sz >= 4096   // 过滤下载中断的 0 字节 / 极小损坏文件
    }

    /// 已缓存的本地文件（没有返回 nil）
    func localURL(song: Song, kind: Kind) -> URL? {
        let k = key(for: song)
        let u = dir(key: k).appendingPathComponent(kind.file)
        return fm.fileExists(atPath: u.path) ? u : nil
    }

    // MARK: - meta 读写

    private func readMeta(key: String) -> StoredMeta? {
        let u = dir(key: key).appendingPathComponent("meta.json")
        guard let d = try? Data(contentsOf: u) else { return nil }
        return try? JSONDecoder().decode(StoredMeta.self, from: d)
    }

    private func writeMeta(key: String, meta: StoredMeta) {
        let d = dir(key: key)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: d.appendingPathComponent("meta.json"), options: .atomic)
        }
    }

    private func touch(key: String) {
        guard var m = readMeta(key: key) else { return }
        m.lastUsed = Date().timeIntervalSince1970
        writeMeta(key: key, meta: m)
    }

    /// 旧版缓存（http 明文直链 / 空歌词 / 超过 7 天）需后台静默重新取链，不影响本次秒开
    private func metaNeedsRefresh(_ m: StoredMeta) -> Bool {
        let now = Date().timeIntervalSince1970
        if m.schema != metaSchema { return true }
        if m.sources.origURL.hasPrefix("http://") { return true }
        if let t = m.cachedAt, now - t > metaMaxAge { return true }
        if m.sources.lyric.isEmpty, let t = m.cachedAt, now - t > 3600 { return true }
        return false
    }

    private func refreshMeta(key k: String, song: Song) {
        guard let m = readMeta(key: k), metaNeedsRefresh(m) else { return }
        api.resolve(song: song) { [weak self] result in
            guard let self = self, case .success(let src) = result else { return }
            self.q.async {
                guard var old = self.readMeta(key: k) else { return }
                old.sources = src
                old.cachedAt = Date().timeIntervalSince1970
                old.schema = self.metaSchema
                self.writeMeta(key: k, meta: old)
            }
        }
    }

    // MARK: - 对外入口

    /// 准备一首歌：需要的那一份就绪即回调，另一份继续后台下载。
    /// 回调都在主线程。
    func prepare(song: Song,
                 preferAcc: Bool,
                 progress: ((String, Double) -> Void)? = nil,
                 completion: @escaping (Result<PreparedSong, Error>) -> Void) {
        let k = key(for: song)
        q.async { [weak self] in
            guard let self = self else { return }

            if let job = self.jobs[k] {
                job.waiters.append((preferAcc, false, progress, completion))
                self.tryDeliver(job)
                return
            }

            // 命中本地缓存：首选曲目已在本地则直接返回，同时把缺的那份补下（不阻塞）
            if let cached = self.cachedResult(key: k, preferAcc: preferAcc) {
                let stale = self.readMeta(key: k).map { self.invalidateStaleAcc(key: k, meta: $0, song: song) } ?? false
                if !stale {
                    self.touch(key: k)
                    DispatchQueue.main.async { completion(.success(cached)) }
                    self.fillMissing(key: k)
                    self.refreshMeta(key: k, song: song)
                    return
                }
            }

            let job = Job(key: k)
            job.waiters.append((preferAcc, false, progress, completion))
            self.jobs[k] = job
            self.resolve(job: job, song: song)
        }
    }

    /// 点「唱」专用：把整包（伴奏 + 原唱 + 歌词元数据）全部下载到本地音乐后才回调。
    /// - 本地已有整包：直接秒开，不重复下载；并重新确认 pinned（进「本地音乐」）
    /// - 否则：伴奏与原唱都下完才回调（waitingFull），下载期间上报进度
    /// - 只有伴奏失败（无伴奏源）时允许用原唱开唱；原唱失败则明确报错
    /// 回调都在主线程。
    func prepareForSinging(song: Song,
                           progress: ((String, Double) -> Void)? = nil,
                           completion: @escaping (Result<PreparedSong, Error>) -> Void) {
        let k = key(for: song)
        q.async { [weak self] in
            guard let self = self else { return }

            // 已有整包（伴奏+原唱都在）→ 秒开、标记进本地音乐
            if let full = self.fullCachedResult(key: k) {
                let stale = self.readMeta(key: k).map { self.invalidateStaleAcc(key: k, meta: $0, song: song) } ?? false
                if !stale {
                    self.pin(key: k)
                    DispatchQueue.main.async { completion(.success(full)) }
                    self.refreshMeta(key: k, song: song)
                    return
                }
            }

            if let job = self.jobs[k] {
                job.waiters.append((true, true, progress, completion))
                self.tryDeliver(job)
                return
            }

            let job = Job(key: k)
            job.waiters.append((true, true, progress, completion))
            self.jobs[k] = job
            self.resolve(job: job, song: song)
        }
    }

    /// 整包是否齐全：原唱必须到位；伴奏有源则也必须到位（无伴奏源视为齐全）
    private func fullCachedResult(key k: String) -> PreparedSong? {
        guard let m = readMeta(key: k) else { return nil }
        let accU = fileExists(key: k, name: "acc.mp3") ? dir(key: k).appendingPathComponent("acc.mp3") : nil
        let origU = fileExists(key: k, name: "orig.mp3") ? dir(key: k).appendingPathComponent("orig.mp3") : nil
        guard origU != nil else { return nil }
        if m.sources.accURL != nil && accU == nil { return nil }
        return PreparedSong(sources: m.sources, accLocal: accU, origLocal: origU)
    }

    /// 只预取不等待（例如从列表点开时提前开始下载）
    func prefetch(song: Song) {
        prepare(song: song, preferAcc: true, progress: nil) { _ in }
    }

    /// 缓存统计（给「我的」页显示）
    func stats() -> (count: Int, bytes: Int64) {
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var count = 0
        var bytes: Int64 = 0
        for d in dirs where d.hasDirectoryPath {
            let hasAudio = fm.fileExists(atPath: d.appendingPathComponent("acc.mp3").path)
                || fm.fileExists(atPath: d.appendingPathComponent("orig.mp3").path)
            guard hasAudio else { continue }
            count += 1
            bytes += dirSize(d)
        }
        return (count, bytes)
    }

    /// 清除全部本地歌曲缓存（正在下载的任务先取消）
    func clearAll() {
        q.async { [weak self] in
            guard let self = self else { return }
            for (_, job) in self.jobs {
                job.downloaders.forEach { $0.cancel() }
            }
            self.jobs.removeAll()
            if let dirs = try? self.fm.contentsOfDirectory(at: self.root, includingPropertiesForKeys: nil) {
                for d in dirs { try? self.fm.removeItem(at: d) }
            }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .mediaCacheChanged, object: nil)
            }
        }
    }

    // MARK: - 内部

    /// 伴奏索引更新后，若本地缓存记录的伴奏 URL 与当前服务端映射不一致，
    /// 只丢弃旧的 acc.mp3（原唱缓存保留），让下次点歌自动重新下载正确伴奏。
    private func invalidateStaleAcc(key k: String, meta: StoredMeta, song: Song) -> Bool {
        guard AccIndex.count > 0 else { return false }   // 索引还没加载时不做判定，避免误删
        let expected = AccIndex.url(for: song.title).map { api.absoluteMediaURL($0) }
        guard meta.sources.accURL != expected else { return false }
        let p = dir(key: k).appendingPathComponent("acc.mp3")
        if fm.fileExists(atPath: p.path) { try? fm.removeItem(at: p) }
        return true
    }

    private func cachedResult(key k: String, preferAcc: Bool) -> PreparedSong? {
        guard let m = readMeta(key: k) else { return nil }
        let accU = fileExists(key: k, name: "acc.mp3") ? dir(key: k).appendingPathComponent("acc.mp3") : nil
        let origU = fileExists(key: k, name: "orig.mp3") ? dir(key: k).appendingPathComponent("orig.mp3") : nil
        if preferAcc && m.sources.accURL != nil {
            guard accU != nil else { return nil }
        } else {
            guard origU != nil else { return nil }
        }
        return PreparedSong(sources: m.sources, accLocal: accU, origLocal: origU)
    }

    /// 缓存已命中首选但另一份缺失 → 后台补齐
    private func fillMissing(key k: String) {
        guard let m = readMeta(key: k) else { return }
        let src = m.sources
        let accThere = fileExists(key: k, name: "acc.mp3")
        let origThere = fileExists(key: k, name: "orig.mp3")
        if src.accURL == nil || accThere { return }
        if jobs[k] != nil { return }
        if !origThere { return }        // 原唱都没下齐，交给下次正常 prepare 处理
        let job = Job(key: k)
        job.sources = src
        job.accDone = false
        job.origDone = true
        jobs[k] = job
        if let acc = src.accURL {
            job.startedAcc = true
            download(job: job, urlString: acc, name: "acc.mp3", label: "伴奏")
        }
    }

    private func resolve(job: Job, song: Song) {
        api.resolve(song: song) { [weak self] result in
            guard let self = self else { return }
            self.q.async {
                guard self.jobs[job.key] === job else { return }
                switch result {
                case .failure(let err):
                    let ws = job.waiters
                    job.waiters.removeAll()
                    self.jobs[job.key] = nil
                    DispatchQueue.main.async {
                        ws.forEach { $0.done(.failure(err)) }
                    }
                case .success(let src):
                    if let m = self.readMeta(key: job.key) {
                        _ = self.invalidateStaleAcc(key: job.key, meta: m, song: song)
                    }
                    job.sources = src
                    let now = Date().timeIntervalSince1970
                    self.writeMeta(key: job.key, meta: StoredMeta(sources: src, lastUsed: now, cachedAt: now, schema: self.metaSchema))
                    let accThere = self.fileExists(key: job.key, name: "acc.mp3")
                    let origThere = self.fileExists(key: job.key, name: "orig.mp3")
                    job.accDone = (src.accURL == nil) || accThere
                    job.origDone = origThere
                    self.tryDeliver(job)
                    if !job.accDone, !job.startedAcc, let acc = src.accURL {
                        job.startedAcc = true
                        self.download(job: job, urlString: acc, name: "acc.mp3", label: "伴奏")
                    }
                    if !job.origDone, !job.startedOrig {
                        job.startedOrig = true
                        self.download(job: job, urlString: src.origURL, name: "orig.mp3", label: "原唱")
                    }
                    self.checkFinish(job)
                }
            }
        }
    }

    private func download(job: Job, urlString: String, name: String, label: String) {
        guard let url = URL(string: urlString) else {
            markDone(job: job, name: name, ok: false)
            return
        }
        let dest = dir(key: job.key).appendingPathComponent(name)
        let dl = FileDownloader(url: url, destination: dest, progress: { [weak self] p in
            self?.q.async {
                for w in job.waiters { w.progress?(label, p) }
            }
        }, done: { [weak self] ok in
            self?.q.async {
                self?.markDone(job: job, name: name, ok: ok)
            }
        })
        job.downloaders.append(dl)
        dl.start()
    }

    private func markDone(job: Job, name: String, ok: Bool) {
        job.downloaders.removeAll()
        if name == "acc.mp3" {
            job.accDone = true
            if !ok {
                // 伴奏下载失败 → 允许退回原唱，不阻塞
                job.accFailed = true
                try? fm.removeItem(at: dir(key: job.key).appendingPathComponent(name))
            }
        } else {
            job.origDone = true
            if !ok {
                try? fm.removeItem(at: dir(key: job.key).appendingPathComponent(name))
                // 原唱都下不来 → 明确报错，不让界面一直转圈
                let ws = job.waiters
                job.waiters.removeAll()
                job.accDone = true          // 原唱失败时不再等伴奏
                let err = MusicAPI.APIError.server("原唱下载失败，请检查网络后重试")
                DispatchQueue.main.async {
                    ws.forEach { $0.done(.failure(err)) }
                }
            }
        }
        tryDeliver(job)
        checkFinish(job)
    }

    private func tryDeliver(_ job: Job) {
        guard let src = job.sources else { return }
        let k = job.key
        let accF = fileExists(key: k, name: "acc.mp3") ? dir(key: k).appendingPathComponent("acc.mp3") : nil
        let origF = fileExists(key: k, name: "orig.mp3") ? dir(key: k).appendingPathComponent("orig.mp3") : nil
        let hasAccSource = (src.accURL != nil) && !job.accFailed

        var remaining: [(preferAcc: Bool, needFull: Bool, progress: ((String, Double) -> Void)?, done: (Result<PreparedSong, Error>) -> Void)] = []
        for w in job.waiters {
            let ready: Bool
            if w.needFull {
                // 整包：伴奏（无伴奏源则跳过）与原唱都要落盘；伴奏失败允许用原唱开唱
                let accReady = !hasAccSource || (job.accDone && accF != nil)
                ready = accReady && job.origDone && origF != nil
            } else if w.preferAcc && hasAccSource {
                ready = job.accDone && accF != nil
            } else {
                ready = job.origDone && origF != nil
            }
            if ready {
                let ps = PreparedSong(sources: src, accLocal: accF, origLocal: origF)
                if w.needFull { self.pin(key: k) }   // 整包下完 → 进「本地音乐」，LRU 不淘汰
                DispatchQueue.main.async { w.done(.success(ps)) }
            } else {
                remaining.append(w)
            }
        }
        job.waiters = remaining
    }

    private func checkFinish(_ job: Job) {
        guard job.waiters.isEmpty, job.accDone, job.origDone else { return }
        jobs[job.key] = nil
        touch(key: job.key)
        enforceLimit()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .mediaCacheChanged, object: nil)
        }
    }

    private func enforceLimit() {
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var entries: [(URL, Int64, Double)] = []
        var total: Int64 = 0
        for d in dirs where d.hasDirectoryPath {
            let s = dirSize(d)
            total += s
            let lu = readMeta(key: d.lastPathComponent)?.lastUsed ?? 0
            entries.append((d, s, lu))
        }
        guard total > Self.maxBytes else { return }
        entries.sort { $0.2 < $1.2 }
        for e in entries where total > Self.maxBytes {
            let k = e.0.lastPathComponent
            if jobs[k] != nil { continue }
            // pinned（用户主动存到本地音乐）永不自动淘汰
            if readMeta(key: k)?.pinned == true { continue }
            try? fm.removeItem(at: e.0)
            total -= e.1
        }
    }

    // MARK: - 本地音乐（pinned）管理

    /// 标记/取消「本地音乐」：pinned 后 LRU 不淘汰；取消后恢复可被自动清理
    func setPinned(song: Song, _ pinned: Bool) {
        let k = key(for: song)
        q.async { [weak self] in
            guard let self = self, var m = self.readMeta(key: k) else { return }
            m.pinned = pinned
            m.lastUsed = Date().timeIntervalSince1970
            self.writeMeta(key: k, meta: m)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .mediaCacheChanged, object: nil)
            }
        }
    }

    func isPinned(song: Song) -> Bool {
        readMeta(key: key(for: song))?.pinned == true
    }

    /// 同步标记（仅在 self.q 串行队列内调用，勿直接外部调用）
    private func pin(key k: String) {
        guard var m = readMeta(key: k) else { return }
        guard !m.pinned else { return }
        m.pinned = true
        m.lastUsed = Date().timeIntervalSince1970
        writeMeta(key: k, meta: m)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .mediaCacheChanged, object: nil)
        }
    }

    /// 列出所有 pinned 本地歌曲（从 meta 还原 Song）
    func pinnedSongs() -> [Song] {
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var out: [Song] = []
        for d in dirs where d.hasDirectoryPath {
            guard let m = readMeta(key: d.lastPathComponent), m.pinned else { continue }
            let hasAcc = fm.fileExists(atPath: d.appendingPathComponent("acc.mp3").path)
            let hasOrig = fm.fileExists(atPath: d.appendingPathComponent("orig.mp3").path)
            guard hasAcc || hasOrig else { continue }
            out.append(m.sources.asSong)
        }
        return out
    }

    /// 只删本地缓存文件（列表条目保留，可重新下载）
    func removeLocal(song: Song) {
        let k = key(for: song)
        q.async { [weak self] in
            guard let self = self else { return }
            if let job = self.jobs[k] { job.downloaders.forEach { $0.cancel(); self.jobs.removeValue(forKey: k) } }
            try? self.fm.removeItem(at: self.dir(key: k))
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .mediaCacheChanged, object: nil)
            }
        }
    }

    private func dirSize(_ url: URL) -> Int64 {
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in enumerator {
            if let n = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(n) }
        }
        return total
    }
}

// MARK: - 单文件下载器（带进度）

final class FileDownloader: NSObject, URLSessionDownloadDelegate {

    private let request: URLRequest
    private let dest: URL
    private let onProgress: (Double) -> Void
    private let onDone: (Bool) -> Void
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var finished = false
    private var cancelled = false

    init(url: URL, destination: URL, progress: @escaping (Double) -> Void, done: @escaping (Bool) -> Void) {
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        self.request = req
        self.dest = destination
        self.onProgress = progress
        self.onDone = done
        super.init()
    }

    func start() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 120
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        let t = s.downloadTask(with: request)
        task = t
        t.resume()
    }

    func cancel() {
        cancelled = true
        task?.cancel()
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0, !cancelled else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard !cancelled else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(false)
            return
        }
        // 校验真实 MP3 头（ID3 / 帧同步），防止 CDN 风控返回 HTML 验证页被当作音频缓存
        guard let fh = try? FileHandle(forReadingFrom: location),
              let head = try? fh.read(upToCount: 3) else { finish(false); return }
        try? fh.close()
        let isMP3 = (head.count >= 3 && head.prefix(3) == Data([0x49, 0x44, 0x33]))
            || (head.count >= 2 && head[0] == 0xFF && (head[1] & 0xE0) == 0xE0)
        guard isMP3 else { finish(false); return }
        do {
            let fm = FileManager.default
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: location, to: dest)
            finish(true)
        } catch {
            finish(false)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil || cancelled { finish(false) }
    }

    private func finish(_ ok: Bool) {
        if finished { return }
        finished = true
        session?.finishTasksAndInvalidate()
        onDone(ok)
    }
}
