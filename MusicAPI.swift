import Foundation

// MARK: - 数据模型

struct Song: Codable {
    let id: String
    let title: String
    let artist: String
    let duration: String
    let album: String
    let src: String
    let tag: String
    /// 服务端部分歌单（extra/netease/mine）直接带封面直链；hot/lizhi 无此字段时为空字符串
    var cover: String = ""

    /// 显式成员初始化器（定义了 init(from:) 后编译器不再自动合成，必须手写，cover 带默认值兼容旧调用）
    init(id: String, title: String, artist: String, duration: String,
         album: String, src: String, tag: String, cover: String = "") {
        self.id = id
        self.title = title
        self.artist = artist
        self.duration = duration
        self.album = album
        self.src = src
        self.tag = tag
        self.cover = cover
    }

    /// 兼容旧存档：早期序列化的 Song 没有 cover 字段，缺失时用空串
    enum CodingKeys: String, CodingKey {
        case id, title, artist, duration, album, src, tag, cover
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id       = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        title    = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist   = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        duration = try c.decodeIfPresent(String.self, forKey: .duration) ?? ""
        album    = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        src      = try c.decodeIfPresent(String.self, forKey: .src) ?? ""
        tag      = try c.decodeIfPresent(String.self, forKey: .tag) ?? ""
        cover    = try c.decodeIfPresent(String.self, forKey: .cover) ?? ""
    }

    /// 是否伴奏：本地伴奏库 acc: 条目、或标题/标签里带伴奏、伴唱、KTV 等关键词
    var isAccompaniment: Bool {
        if id.hasPrefix("acc:") || tag == "伴奏" || src == "伴奏" { return true }
        let t = title.lowercased()
        let keys = ["伴奏", "伴唱", "ktv", "纯音乐", "消音", "instrumental", "卡拉ok", "钢琴版", "吉他版", "演奏版"]
        for k in keys where t.contains(k) { return true }
        return false
    }
}

/// 一首歌解析出的全部播放源（原唱 + 真实伴奏；伴奏可能没有）
struct SongSources: Codable {
    let songId: String
    let title: String
    let artist: String
    let lyric: String
    let origURL: String
    /// 只有服务端伴奏库 /api/acc 真实存在的伴奏才非空。
    /// 注意：/api/search 里标题带「KTV版伴奏」的咪咕条目实测是原唱文件，不可信，绝不当作伴奏。
    let accURL: String?
    let accSource: String?

    /// 从缓存的播放源还原出 Song（本地音乐列表用）
    var asSong: Song {
        Song(id: songId, title: title, artist: artist,
             duration: "", album: "", src: "", tag: "")
    }
}

// MARK: - 伴奏索引（曲库伴奏不全，按“标准化歌名”匹配）
/// 服务端 /api/acc/list 返回全量伴奏索引；App 启动时拉一次并落盘缓存。
/// 播放时按标准化歌名查：有真实伴奏就用伴奏直链，没有就明确回退原唱（不再假装是伴奏）。
enum AccIndex {
    private static var byTitle: [String: String] = [:]   // 标准歌名 -> 相对URL
    private static var meta: [String: String] = [:]      // 标准歌名 -> 来源(官方KTV伴奏/AI分离/...)
    private static var artistByTitle: [String: String] = [:]
    private static let lock = NSLock()

    private static var cacheURL: URL {
        let c = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return c.appendingPathComponent("Singing/acc_index.json")
    }

    /// 去掉括号内容、空格、标点，统一大小写，用于歌名匹配
    static func normalized(_ s: String) -> String {
        var t = s.lowercased()
        // 去掉中英文括号及其内容（如 (Live)、（伴奏））
        t = t.replacingOccurrences(of: "\\([^)]*\\)", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "（[^）]*）", with: "", options: .regularExpression)
        // 只保留字母、数字、CJK 统一汉字，去掉空格与标点
        var out = ""
        for scalar in t.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (v >= 48 && v <= 57) || (v >= 97 && v <= 122)   // 0-9, a-z
            let isCJK = (v >= 0x4E00 && v <= 0x9FFF)                          // 常用汉字
            if isAlphaNum || isCJK { out.unicodeScalars.append(scalar) }
        }
        return out
    }

    /// 独立伴奏/纯音乐条目（如「理想（伴奏）」）：与同名原唱隔离，不串用自动匹配映射
    static func isAccompanimentTitle(_ s: String) -> Bool {
        let lower = s.lowercased()
        return lower.contains("伴奏") || lower.contains("纯音乐")
            || lower.contains("instrumental") || lower.contains("(inst")
    }

    /// 索引 key：标准歌名 + 独立伴奏隔离后缀
    static func cacheKey(_ s: String) -> String {
        let base = normalized(s)
        guard !base.isEmpty else { return "" }
        return isAccompanimentTitle(s) ? base + "#acc" : base
    }

    /// 读取上次落盘的索引（冷启动立即有数据，不依赖网络先返回）
    static func loadFromDisk() {
        guard let data = try? Data(contentsOf: cacheURL),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        merge(arr, persist: false, normalizedKeys: true)
    }

    /// 合并索引；normalizedKeys=true 时 song 字段本身就是已落盘的 key
    static func merge(_ list: [[String: Any]], persist: Bool = true, normalizedKeys: Bool = false) {
        var changed = false
        lock.lock()
        for it in list {
            guard let song = it["song"] as? String,
                  let url = it["url"] as? String, !song.isEmpty, !url.isEmpty else { continue }
            let key = normalizedKeys ? song : cacheKey(song)
            guard !key.isEmpty else { continue }
            if byTitle[key] == nil {
                byTitle[key] = url
                meta[key] = (it["source"] as? String) ?? ""
                artistByTitle[key] = (it["artist"] as? String) ?? ""
                changed = true
            }
        }
        lock.unlock()
        if changed && persist { saveToDisk() }
    }

    /// 服务端 /api/acc/list 是权威全量列表：整体替换本地旧映射，
    /// 修复旧版「只增不更新」导致手机一直沿用过期伴奏 URL 的问题。
    static func replace(_ list: [[String: Any]]) {
        // 服务端异常返回空列表时不清空本地已有索引
        guard list.count >= 10 else { return }
        var newByTitle: [String: String] = [:]
        var newMeta: [String: String] = [:]
        var newArtist: [String: String] = [:]
        for it in list {
            guard let song = it["song"] as? String,
                  let url = it["url"] as? String, !song.isEmpty, !url.isEmpty else { continue }
            let key = cacheKey(song)
            guard !key.isEmpty else { continue }
            // 列表内同名条目保持服务端顺序（先到先得）
            if newByTitle[key] == nil {
                newByTitle[key] = url
                newMeta[key] = (it["source"] as? String) ?? ""
                newArtist[key] = (it["artist"] as? String) ?? ""
            }
        }
        lock.lock()
        byTitle = newByTitle
        meta = newMeta
        artistByTitle = newArtist
        lock.unlock()
        saveToDisk()
    }

    /// 单条命中（/api/acc 按歌查询返回）也并入索引并刷新旧 URL
    static func mergeOne(song: String, artist: String, url: String, source: String) {
        let key = cacheKey(song)
        guard !key.isEmpty, !url.isEmpty else { return }
        lock.lock()
        let changed = (byTitle[key] != url) || (meta[key] != source) || (artistByTitle[key] != artist)
        byTitle[key] = url
        meta[key] = source
        artistByTitle[key] = artist
        lock.unlock()
        if changed { saveToDisk() }
    }

    private static func saveToDisk() {
        lock.lock()
        var arr: [[String: Any]] = []
        for (k, u) in byTitle {
            arr.append(["song": k, "artist": artistByTitle[k] ?? "", "url": u, "source": meta[k] ?? ""])
        }
        lock.unlock()
        let dir = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: arr) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    static func url(for title: String) -> String? { lock.lock(); defer { lock.unlock() }; return byTitle[cacheKey(title)] }
    static func source(for title: String) -> String? { lock.lock(); defer { lock.unlock() }; return meta[cacheKey(title)] }
    static var count: Int { lock.lock(); defer { lock.unlock() }; return byTitle.count }
}

// MARK: - 服务器配置（可在“我的 → 服务器配置”里改）

struct ServerConfig {
    // 新平台地址（2026-12-20 实测可用：曲库更全、有伴奏接口）
    static let defaultBase = "https://melody-music.app.workbuddy.host"
    static let defaultShareCode = "CJZZHM3SZJ"
    static let defaultKey = "1122333"

    static var base: String {
        get {
            let v = UserDefaults.standard.string(forKey: "srv_base") ?? ""
            return v.isEmpty ? defaultBase : v
        }
        set { UserDefaults.standard.set(newValue, forKey: "srv_base") }
    }

    static var shareCode: String {
        get {
            let v = UserDefaults.standard.string(forKey: "srv_sharecode") ?? ""
            return v.isEmpty ? defaultShareCode : v
        }
        set { UserDefaults.standard.set(newValue, forKey: "srv_sharecode") }
    }

    static var key: String {
        get {
            let v = UserDefaults.standard.string(forKey: "srv_key") ?? ""
            return v.isEmpty ? defaultKey : v
        }
        set { UserDefaults.standard.set(newValue, forKey: "srv_key") }
    }

    /// 旧版已下线的公网地址（403 / 无伴奏接口）自动迁回当前默认服务，避免升级后仍连旧地址
    static func migrateIfNeeded() {
        let d = UserDefaults.standard
        if let b = d.string(forKey: "srv_base"), !b.isEmpty {
            let staleHosts = ["my-music-player-96559.app.workbuddy.host"]
            if staleHosts.contains(where: { b.contains($0) }) {
                d.removeObject(forKey: "srv_base")
                d.removeObject(forKey: "srv_sharecode")
                if (d.string(forKey: "srv_key") ?? "") == "1122333" {
                    d.removeObject(forKey: "srv_key")
                }
            }
        }
        if let sc = d.string(forKey: "srv_sharecode"), sc == "LE6KMPODAY" {
            d.removeObject(forKey: "srv_sharecode")
        }
    }
}

// MARK: - 本机记忆：上次开唱 + 耳返默认值

enum RecentStore {
    private static let key = "last_song"

    static var last: Song? {
        get {
            guard let d = UserDefaults.standard.dictionary(forKey: key) as? [String: String],
                  let id = d["id"], let title = d["title"], !id.isEmpty else { return nil }
            return Song(id: id, title: title,
                        artist: d["artist"] ?? "",
                        duration: d["duration"] ?? "",
                        album: d["album"] ?? "",
                        src: d["src"] ?? "",
                        tag: d["tag"] ?? "")
        }
        set {
            if let s = newValue {
                UserDefaults.standard.set([
                    "id": s.id, "title": s.title, "artist": s.artist,
                    "duration": s.duration, "album": s.album, "src": s.src, "tag": s.tag
                ], forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}

enum EarbackPrefs {
    private static let onKey = "eb_on"
    private static let volKey = "eb_volume"

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: onKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: onKey) }
    }

    /// 耳返增益 0~3（默认 1.2）。上限从 2 提到 3，解决“声音偏小”。
    static let maxVolume: Float = 3.0
    static var volume: Float {
        get {
            let v = (UserDefaults.standard.object(forKey: volKey) as? Double) ?? 1.2
            return Float(max(0.0, min(Double(maxVolume), v)))
        }
        set { UserDefaults.standard.set(Double(max(0.0, min(maxVolume, newValue))), forKey: volKey) }
    }
}

// MARK: - 网络接口

final class MusicAPI {

    enum APIError: LocalizedError {
        case badURL
        case server(String)
        case decode

        var errorDescription: String? {
            switch self {
            case .badURL: return "服务地址无效，请在“我的 → 服务器配置”里检查"
            case .server(let msg): return msg
            case .decode: return "服务返回的数据异常"
            }
        }
    }

    private let session: URLSession

    /// 全 App 共用（避免临时实例被释放导致启动时索引请求被取消）
    static let shared = MusicAPI()

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 60
        session = URLSession(configuration: cfg)
    }

    private func trimmedBase() -> String {
        var b = ServerConfig.base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        return b
    }

    private func makeURL(path: String, query: [String: String]) -> URL? {
        var comps = URLComponents(string: trimmedBase() + path)
        var items: [URLQueryItem] = []
        for (k, v) in query { items.append(URLQueryItem(name: k, value: v)) }
        items.append(URLQueryItem(name: "sharecode", value: ServerConfig.shareCode))
        items.append(URLQueryItem(name: "k", value: ServerConfig.key))
        comps?.queryItems = items
        return comps?.url
    }

    private func getJSON(_ url: URL, completion: @escaping (Result<[String: Any], Error>) -> Void) {
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: req) { data, _, err in
            if let err = err {
                completion(.failure(err))
                return
            }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  let dict = obj as? [String: Any] else {
                completion(.failure(APIError.decode))
                return
            }
            completion(.success(dict))
        }.resume()
    }

    /// 统一解析 {code, list:[...]} 结构
    private func parseList(_ dict: [String: Any], failMsg: String) -> Result<[Song], Error> {
        let code = (dict["code"] as? Int) ?? -1
        if code != 1 {
            return .failure(APIError.server((dict["msg"] as? String) ?? failMsg))
        }
        var songs: [Song] = []
        if let list = dict["list"] as? [[String: Any]] {
            for it in list {
                let id = (it["id"] as? String) ?? ""
                let title = (it["title"] as? String) ?? ""
                if id.isEmpty || title.isEmpty { continue }
                songs.append(Song(
                    id: id,
                    title: title,
                    artist: (it["artist"] as? String) ?? "",
                    duration: (it["duration"] as? String) ?? "",
                    album: (it["album"] as? String) ?? "",
                    src: (it["src"] as? String) ?? "",
                    tag: (it["tag"] as? String) ?? "",
                    cover: (it["cover"] as? String) ?? ""))
            }
        }
        return .success(songs)
    }

    /// 搜索歌曲 / 伴奏
    func search(_ query: String, completion: @escaping (Result<[Song], Error>) -> Void) {
        guard let url = makeURL(path: "/api/search", query: ["q": query]) else {
            completion(.failure(APIError.badURL))
            return
        }
        getJSON(url) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let dict):
                completion(self.parseList(dict, failMsg: "搜索失败"))
            }
        }
    }

    /// 热门点唱（服务端 /api/hot；artist 传歌手名 → 该歌手的歌单）
    func hot(artist: String, completion: @escaping (Result<[Song], Error>) -> Void) {
        guard let url = makeURL(path: "/api/hot", query: ["a": artist]) else {
            completion(.failure(APIError.badURL))
            return
        }
        getJSON(url) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let dict):
                completion(self.parseList(dict, failMsg: "热门点唱加载失败"))
            }
        }
    }

    /// Melody 曲库歌单：热歌 / 李志304 / ccpiggycc / 我喜欢的 / 新增补入 / 音综现场
    /// 对应后端 /api/hot /api/lizhi /api/netease /api/mine /api/extra /api/variety
    enum PlaylistKind: String {
        case hot, lizhi, netease, mine, extra, variety
    }
    func playlist(_ kind: PlaylistKind, completion: @escaping (Result<[Song], Error>) -> Void) {
        guard let url = makeURL(path: "/api/\(kind.rawValue)", query: [:]) else {
            completion(.failure(APIError.badURL)); return
        }
        getJSON(url) { result in
            switch result {
            case .failure(let err): completion(.failure(err))
            case .success(let dict): completion(self.parseList(dict, failMsg: "歌单加载失败"))
            }
        }
    }

    /// 拉取全量伴奏索引（App 启动/进点歌页时调一次，缓存到 AccIndex）
    func loadAccIndex(completion: (() -> Void)? = nil) {
        guard let url = makeURL(path: "/api/acc/list", query: [:]) else { completion?(); return }
        getJSON(url) { result in
            if case .success(let dict) = result,
               let list = dict["list"] as? [[String: Any]] {
                AccIndex.replace(list)
            }
            DispatchQueue.main.async { completion?() }
        }
    }

    /// 取歌曲封面地址（已录列表专辑封面用）：复用 /api/play 的 cover 字段。
    /// 取不到返回 nil，调用方用首字渐变占位。成功结果缓存，避免重复请求。
    private static let coverURLCache = NSCache<NSString, NSString>()
    func coverURL(title: String, artist: String, songId: String,
                  completion: @escaping (String?) -> Void) {
        let ck = "\(songId)|\(title)|\(artist)" as NSString
        if let cached = MusicAPI.coverURLCache.object(forKey: ck) {
            completion(cached as String)
            return
        }
        let finish: (String?) -> Void = { raw in
            if let raw = raw, !raw.isEmpty { MusicAPI.coverURLCache.setObject(raw as NSString, forKey: ck) }
            completion(raw)
        }
        guard let url = makeURL(path: "/api/play", query: [
            "id": songId, "t": title, "a": artist
        ]) else { finish(nil); return }
        getJSON(url) { [weak self] result in
            if case .success(let dict) = result,
               let raw = dict["cover"] as? String, !raw.isEmpty {
                finish(raw)
            } else {
                // hot/lizhi/variety 歌单服务端常不带 cover，用 iTunes 公开接口按歌名补专辑封面
                self?.itunesCover(title: title, artist: artist) { finish($0) }
            }
        }
    }

    /// iTunes Search API 兜底专辑封面（免鉴权、覆盖广），返回 600x600 高清图
    private func itunesCover(title: String, artist: String, completion: @escaping (String?) -> Void) {
        let queryArtist = !artist.isEmpty
        let search: (String, @escaping (String?) -> Void) -> Void = { term, done in
            guard var comps = URLComponents(string: "https://itunes.apple.com/search") else { done(nil); return }
            comps.queryItems = [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "limit", value: "8")
            ]
            guard let url = comps.url else { done(nil); return }
            URLSession.shared.dataTask(with: url) { data, _, _ in
                guard let data = data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let results = obj["results"] as? [[String: Any]], !results.isEmpty else { done(nil); return }
                let big: (String) -> String = { $0.replacingOccurrences(of: "100x100bb", with: "600x600bb") }
                let t = title.lowercased()
                let a = artist.lowercased()
                for r in results {
                    let rt = ((r["trackName"] as? String) ?? "").lowercased()
                    let ra = ((r["artistName"] as? String) ?? "").lowercased()
                    if rt.contains(t) && (a.isEmpty || ra.contains(a) || a.contains(ra)),
                       let art = r["artworkUrl100"] as? String {
                        done(big(art)); return
                    }
                }
                if let art = results.first?["artworkUrl100"] as? String { done(big(art)) }
                else { done(nil) }
            }.resume()
        }
        let term = queryArtist ? "\(title) \(artist)" : title
        search(term) { [weak self] url in
            if let url = url { completion(url); return }
            if queryArtist { search(title, completion) }
            else { completion(nil) }
        }
    }

    /// 解析一首歌的「原唱直链 + 真实伴奏直链 + 歌词」
    /// - 原唱/歌词来自 /api/play
    /// - 伴奏：先查本地索引（已落盘），未命中再按歌名查 /api/acc；都没有则 accURL = nil（不拿「KTV版伴奏」假条目冒充）
    func resolve(song: Song, completion: @escaping (Result<SongSources, Error>) -> Void) {
        guard let url = makeURL(path: "/api/play", query: [
            "id": song.id,
            "t": song.title,
            "a": song.artist,
            "d": song.duration
        ]) else {
            completion(.failure(APIError.badURL))
            return
        }
        getJSON(url) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let dict):
                let code = (dict["code"] as? Int) ?? -1
                if code != 1 {
                    completion(.failure(APIError.server((dict["msg"] as? String) ?? "取播放地址失败")))
                    return
                }
                guard let raw = dict["url"] as? String, !raw.isEmpty else {
                    completion(.failure(APIError.server("没有播放地址")))
                    return
                }
                let orig = self.absoluteMediaURL(raw)
                let title = (dict["title"] as? String) ?? song.title
                let artist = (dict["artist"] as? String) ?? song.artist
                let lyric = (dict["lyric"] as? String) ?? ""
                self.lookupAcc(song: song) { accRaw, accSrc in
                    let accAbs = accRaw.map { self.absoluteMediaURL($0) }
                    completion(.success(SongSources(
                        songId: song.id, title: title, artist: artist, lyric: lyric,
                        origURL: orig, accURL: accAbs, accSource: accSrc)))
                }
            }
        }
    }

    /// 查真实伴奏（先索引，再按歌名现查 /api/acc）
    private func lookupAcc(song: Song, completion: @escaping (String?, String?) -> Void) {
        if let u = AccIndex.url(for: song.title) {
            completion(u, AccIndex.source(for: song.title) ?? "伴奏")
            return
        }
        guard let url = makeURL(path: "/api/acc", query: ["song": song.title, "artist": song.artist]) else {
            completion(nil, nil)
            return
        }
        getJSON(url) { result in
            if case .success(let dict) = result,
               (dict["code"] as? Int) == 1,
               let list = dict["list"] as? [[String: Any]],
               let first = list.first,
               let u = first["url"] as? String, !u.isEmpty {
                let src = (first["source"] as? String) ?? "伴奏"
                AccIndex.mergeOne(song: song.title, artist: song.artist, url: u, source: src)
                completion(u, src)
            } else {
                completion(nil, nil)
            }
        }
    }

    /// 相对地址（/acc/xxx.mp3）补成完整地址并带上 sharecode / k
    func absoluteMediaURL(_ raw: String) -> String {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return raw }
        let base = trimmedBase()
        var s = raw.hasPrefix("/") ? base + raw : base + "/" + raw
        let sc = ServerConfig.shareCode.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let key = ServerConfig.key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        s += (s.contains("?") ? "&" : "?") + "sharecode=" + sc + "&k=" + key
        return s
    }
}

// MARK: - LRC / QRC / XLYRIC 歌词解析（整行 + 逐字时间戳）

struct LyricWord {
    let time: TimeInterval
    let text: String
}

struct LyricLine {
    let time: TimeInterval
    let text: String
    /// 非空表示逐字歌词，供播放时逐字高亮
    var words: [LyricWord] = []
}

enum LRC {
    /// [mm:ss.xx] 或 网易云 [mm:ss.xx,0.20]
    private static let timestampRegex = try! NSRegularExpression(pattern: "\\[(\\d{1,2}):(\\d{1,2})(?:(?:\\.|:)(\\d{1,3}))?(?:,\\d+)?\\]")
    /// QQ 音乐 QRC 词级标签 <mm:ss.xx>
    private static let qrcTagRegex = try! NSRegularExpression(pattern: "<(\\d{1,2}):(\\d{1,2})(?:\\.(\\d{1,3}))?>")

    private static func timeOf(_ m: NSTextCheckingResult, _ ns: NSString, group: Int = 1) -> TimeInterval {
        let mm = Double(ns.substring(with: m.range(at: group))) ?? 0
        let ss = Double(ns.substring(with: m.range(at: group + 1))) ?? 0
        var frac = 0.0
        if m.range(at: group + 2).location != NSNotFound {
            let fs = ns.substring(with: m.range(at: group + 2))
            frac = (Double(fs) ?? 0) / pow(10.0, Double(fs.count))
        }
        return mm * 60.0 + ss + frac
    }

    static func parse(_ raw: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let ns = line as NSString
            let ms = timestampRegex.matches(in: line, options: [], range: NSRange(location: 0, length: ns.length))
            if ms.isEmpty { continue }

            // 1) QRC 逐字：[行首时间]字<时间>字<时间>...
            let qrc = qrcTagRegex.matches(in: line, options: [], range: NSRange(location: 0, length: ns.length))
            if !qrc.isEmpty {
                let lineTime = timeOf(ms[0], ns)
                var words: [LyricWord] = []
                var cursor = ms[0].range.location + ms[0].range.length
                for tag in qrc {
                    let seg = ns.substring(with: NSRange(location: cursor, length: max(0, tag.range.location - cursor)))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !seg.isEmpty {
                        words.append(LyricWord(time: words.isEmpty ? lineTime : timeOf(tag, ns, group: 1), text: seg))
                    }
                    cursor = tag.range.location + tag.range.length
                }
                let tail = ns.substring(from: min(cursor, ns.length)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty {
                    words.append(LyricWord(time: qrc.last.map { timeOf($0, ns, group: 1) } ?? lineTime, text: tail))
                }
                let full = words.map { $0.text }.joined()
                if full.isEmpty || isMeta(full) { continue }
                out.append(LyricLine(time: words.first?.time ?? lineTime, text: full, words: words))
                continue
            }

            // 2) 判断是否为内联逐字（网易云 XLYRIC：[00:12.34]我[00:12.54]的）
            //    普通 LRC 的多个时间戳连续排在行首，时间戳之间夹着文字才是逐字
            var inlineWord = false
            if ms.count > 1 {
                for i in 0..<(ms.count - 1) {
                    let between = ns.substring(with: NSRange(
                        location: ms[i].range.location + ms[i].range.length,
                        length: max(0, ms[i + 1].range.location - ms[i].range.location - ms[i].range.length)))
                    if !between.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        inlineWord = true
                        break
                    }
                }
            }
            if inlineWord {
                var words: [LyricWord] = []
                for (i, m) in ms.enumerated() {
                    let start = m.range.location + m.range.length
                    let end = (i + 1 < ms.count) ? ms[i + 1].range.location : ns.length
                    let seg = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !seg.isEmpty { words.append(LyricWord(time: timeOf(m, ns), text: seg)) }
                }
                let full = words.map { $0.text }.joined()
                if full.isEmpty || isMeta(full) { continue }
                out.append(LyricLine(time: words[0].time, text: full, words: words))
                continue
            }

            // 3) 普通整行 LRC：行首一个或多个时间戳共享同一句歌词
            let times = ms.map { timeOf($0, ns) }
            guard let last = ms.last else { continue }
            let start = last.range.location + last.range.length
            if start >= ns.length { continue }
            let text = ns.substring(from: start).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || isMeta(text) { continue }

            for t in times { out.append(LyricLine(time: t, text: text)) }
        }
        out.sort { $0.time < $1.time }
        return out
    }

    /// 过滤“作词：XX / 作曲：XX / 编曲：XX”等制作信息行
    private static func isMeta(_ text: String) -> Bool {
        let lower = text.lowercased()
        for p in ["作词", "作曲", "编曲", "演唱", "歌曲名", "歌手名", "制作", "lyrics", "by:"] {
            if lower.hasPrefix(p) { return true }
        }
        let sep: Character = text.contains("：") ? "：" : ":"
        if let idx = text.firstIndex(of: sep), idx != text.startIndex {
            let head = String(text[text.startIndex..<idx]).trimmingCharacters(in: .whitespaces)
            let roles: Set<String> = [
                "词", "曲", "词曲", "词/曲", "曲/词", "鼓", "吉他", "贝斯", "合声", "和声",
                "混音", "录音", "母带", "监制", "出品", "配唱", "人声", "弦乐", "键盘",
                "制作", "制作人", "编曲", "作词", "作曲", "演唱", "原唱", "歌手", "program"
            ]
            if head.count <= 6 && roles.contains(head.lowercased()) { return true }
        }
        return false
    }
}

// MARK: - 收藏 / 歌单 服务端同步（可选增强；失败静默，本地 FavStore 始终可用）
extension MusicAPI {

    /// 拉取某用户的收藏与歌单。服务端未升级时返回 code != 1，静默降级。
    func fetchUserFavs(uid: String,
                       completion: @escaping (Result<([Song], [Playlist]), Error>) -> Void) {
        guard let url = makeURL(path: "/api/userdata", query: ["uid": uid]) else {
            completion(.failure(APIError.badURL)); return
        }
        getJSON(url) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let dict):
                guard (dict["code"] as? Int) == 1 else {
                    completion(.failure(APIError.server("服务端未开放收藏同步"))); return
                }
                let favs = Self.decodeSongs(dict["favs"])
                let lists = Self.decodePlaylists(dict["playlists"])
                completion(.success((favs, lists)))
            }
        }
    }

    /// 把本地收藏与歌单整体推到服务端（POST body），失败静默。
    func syncUserFavs(uid: String, favs: [Song], playlists: [Playlist],
                      completion: ((Result<Bool, Error>) -> Void)? = nil) {
        guard let url = makeURL(path: "/api/userdata/sync", query: ["uid": uid]) else {
            completion?(.failure(APIError.badURL)); return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "uid": uid,
            "favs": Self.encodeSongs(favs),
            "playlists": Self.encodePlaylists(playlists)
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        session.dataTask(with: req) { data, _, err in
            DispatchQueue.main.async {
                if let err = err { completion?(.failure(err)); return }
                let ok = (try? JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any])?["code"] as? Int == 1
                completion?(.success(ok))
            }
        }.resume()
    }

    private static func encodeSongs(_ arr: [Song]) -> [[String: String]] {
        arr.map { ["id": $0.id, "title": $0.title, "artist": $0.artist,
                   "duration": $0.duration, "album": $0.album, "src": $0.src, "tag": $0.tag] }
    }
    private static func decodeSongs(_ any: Any?) -> [Song] {
        guard let arr = any as? [[String: Any]] else { return [] }
        return arr.compactMap { it in
            guard let id = it["id"] as? String, let title = it["title"] as? String else { return nil }
            return Song(id: id, title: title,
                        artist: (it["artist"] as? String) ?? "",
                        duration: (it["duration"] as? String) ?? "",
                        album: (it["album"] as? String) ?? "",
                        src: (it["src"] as? String) ?? "",
                        tag: (it["tag"] as? String) ?? "")
        }
    }
    private static func encodePlaylists(_ arr: [Playlist]) -> [[String: Any]] {
        arr.map { ["id": $0.id, "name": $0.name, "songs": encodeSongs($0.songs),
                   "updatedAt": $0.updatedAt] as [String: Any] }
    }
    private static func decodePlaylists(_ any: Any?) -> [Playlist] {
        guard let arr = any as? [[String: Any]] else { return [] }
        return arr.compactMap { it in
            guard let id = it["id"] as? String, let name = it["name"] as? String else { return nil }
            var p = Playlist(id: id, name: name, songs: decodeSongs(it["songs"]))
            p.updatedAt = (it["updatedAt"] as? Double) ?? Date().timeIntervalSince1970
            return p
        }
    }
}
