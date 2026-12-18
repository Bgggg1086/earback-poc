import Foundation

// MARK: - 数据模型

struct Song {
    let id: String
    let title: String
    let artist: String
    let duration: String
    let album: String
    let src: String
    let tag: String

    /// 是否伴奏：本地伴奏库 acc: 条目、或标题/标签里带伴奏、伴唱、KTV 等关键词
    var isAccompaniment: Bool {
        if id.hasPrefix("acc:") || tag == "伴奏" || src == "伴奏" { return true }
        let t = title.lowercased()
        let keys = ["伴奏", "伴唱", "ktv", "纯音乐", "消音", "instrumental", "卡拉ok", "钢琴版", "吉他版", "演奏版"]
        for k in keys where t.contains(k) { return true }
        return false
    }
}

struct PlayResult {
    let url: String
    let title: String
    let artist: String
    let lyric: String
    let src: String
}

// MARK: - 服务器配置（可在“我的 → 服务器配置”里改）

struct ServerConfig {
    static let defaultBase = "https://my-music-player-96559.app.workbuddy.host"
    static let defaultShareCode = "LE6KMPODAY"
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

    /// 耳返增益 0~2，默认 1.2（阶段一实测偏小，略推一点）
    static var volume: Float {
        get {
            let v = (UserDefaults.standard.object(forKey: volKey) as? Double) ?? 1.2
            return Float(max(0.0, min(2.0, v)))
        }
        set { UserDefaults.standard.set(Double(max(0.0, min(2.0, newValue))), forKey: volKey) }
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
                    tag: (it["tag"] as? String) ?? ""))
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

    /// 热门点唱（服务端 /api/hot；artist 传歌手名 → 该歌手的歌单，由调用方取前 10 首）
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

    /// 取播放直链 + 歌词
    func play(song: Song, completion: @escaping (Result<PlayResult, Error>) -> Void) {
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
                let info = PlayResult(
                    url: self?.absoluteMediaURL(raw) ?? raw,
                    title: (dict["title"] as? String) ?? song.title,
                    artist: (dict["artist"] as? String) ?? song.artist,
                    lyric: (dict["lyric"] as? String) ?? "",
                    src: (dict["src"] as? String) ?? "")
                completion(.success(info))
            }
        }
    }

    /// 相对地址（/acc/xxx.mp3）补成完整地址并带上 sharecode / k
    private func absoluteMediaURL(_ raw: String) -> String {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return raw }
        let base = trimmedBase()
        var s = raw.hasPrefix("/") ? base + raw : base + "/" + raw
        let sc = ServerConfig.shareCode.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let key = ServerConfig.key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        s += (s.contains("?") ? "&" : "?") + "sharecode=" + sc + "&k=" + key
        return s
    }
}

// MARK: - LRC 歌词解析（整行时间戳）

struct LyricLine {
    let time: TimeInterval
    let text: String
}

enum LRC {
    private static let timestampRegex = try! NSRegularExpression(pattern: "\\[(\\d{1,2}):(\\d{1,2})(?:(?:\\.|:)(\\d{1,3}))?\\]")

    static func parse(_ raw: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let ns = line as NSString
            let ms = timestampRegex.matches(in: line, options: [], range: NSRange(location: 0, length: ns.length))
            if ms.isEmpty { continue }

            var times: [TimeInterval] = []
            for m in ms {
                let mm = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let ss = Double(ns.substring(with: m.range(at: 2))) ?? 0
                var frac = 0.0
                if m.range(at: 3).location != NSNotFound {
                    let fs = ns.substring(with: m.range(at: 3))
                    frac = (Double(fs) ?? 0) / pow(10.0, Double(fs.count))
                }
                times.append(mm * 60.0 + ss + frac)
            }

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
