import Foundation

// Song 全字段都是 String，自动合成 Codable 即可（不改原定义）
extension Song: Codable {}

/// 用户歌单模型
struct Playlist: Codable, Identifiable {
    let id: String
    var name: String
    var songs: [Song]
    var updatedAt: Double

    init(id: String = UUID().uuidString, name: String, songs: [Song] = []) {
        self.id = id
        self.name = name
        self.songs = songs
        self.updatedAt = Date().timeIntervalSince1970
    }
}

/// 我的收藏 + 我的歌单。
/// 策略：本地 JSON 为准（秒开、离线可用），每次变更后台尝试同步到服务端；
/// 启动时若服务端可用则拉取覆盖（换手机/换设备能看到同一份）。后端没升级也不影响本地使用。
final class FavStore {
    static let shared = FavStore()
    static let changed = Notification.Name("singing.favChanged")

    private let fm = FileManager.default
    private let q = DispatchQueue(label: "singing.favstore")
    private let api = MusicAPI()

    /// 设备级用户标识：同一台设备固定；换设备用"导入"或服务端同 uid 覆盖
    var uid: String {
        get {
            let d = UserDefaults.standard
            if let u = d.string(forKey: "fav_uid"), !u.isEmpty { return u }
            let u = UUID().uuidString
            d.set(u, forKey: "fav_uid")
            return u
        }
    }

    private var root: URL {
        let c = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        return c.appendingPathComponent("Singing/userdata", isDirectory: true)
    }
    private var favURL: URL { root.appendingPathComponent("fav.json") }
    private var playlistURL: URL { root.appendingPathComponent("playlists.json") }

    private(set) var favs: [Song] = []
    private(set) var playlists: [Playlist] = []

    private init() {
        loadLocal()
    }

    // MARK: - 本地读写

    private func loadLocal() {
        if let d = try? Data(contentsOf: favURL),
           let arr = try? JSONDecoder().decode([Song].self, from: d) { favs = arr }
        if let d = try? Data(contentsOf: playlistURL),
           let arr = try? JSONDecoder().decode([Playlist].self, from: d) { playlists = arr }
    }

    private func saveLocal() {
        q.async {
            try? self.fm.createDirectory(at: self.root, withIntermediateDirectories: true)
            if let d = try? JSONEncoder().encode(self.favs) { try? d.write(to: self.favURL, options: .atomic) }
            if let d = try? JSONEncoder().encode(self.playlists) { try? d.write(to: self.playlistURL, options: .atomic) }
        }
        NotificationCenter.default.post(name: FavStore.changed, object: nil)
    }

    // MARK: - 收藏

    func isFav(_ song: Song) -> Bool { favs.contains { $0.id == song.id } }

    func toggleFav(_ song: Song) -> Bool {
        let added: Bool
        if let i = favs.firstIndex(where: { $0.id == song.id }) {
            favs.remove(at: i); added = false
        } else {
            favs.insert(song, at: 0); added = true
        }
        saveLocal()
        pushServer()
        return added
    }

    // MARK: - 歌单

    @discardableResult
    func createPlaylist(named name: String) -> Playlist {
        let p = Playlist(name: name)
        playlists.append(p)
        saveLocal(); pushServer()
        return p
    }

    func renamePlaylist(id: String, to name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].name = name
        playlists[i].updatedAt = Date().timeIntervalSince1970
        saveLocal(); pushServer()
    }

    func deletePlaylist(id: String) {
        playlists.removeAll { $0.id == id }
        saveLocal(); pushServer()
    }

    func add(song: Song, to playlistID: String) -> Bool {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return false }
        if playlists[i].songs.contains(where: { $0.id == song.id }) { return false }
        playlists[i].songs.append(song)
        playlists[i].updatedAt = Date().timeIntervalSince1970
        saveLocal(); pushServer()
        return true
    }

    func remove(songID: String, from playlistID: String) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].songs.removeAll { $0.id == songID }
        playlists[i].updatedAt = Date().timeIntervalSince1970
        saveLocal(); pushServer()
    }

    // MARK: - 服务端同步（失败静默，本地始终可用）

    /// 启动时拉取：服务端有数据才覆盖本地（避免空数据冲掉本地）
    func pullServer(completion: (() -> Void)? = nil) {
        api.fetchUserFavs(uid: uid) { [weak self] result in
            guard let self = self else { completion?(); return }
            if case .success(let (favs, lists)) = result {
                if !favs.isEmpty || !lists.isEmpty {
                    self.favs = favs
                    self.playlists = lists
                    self.saveLocal()
                }
            }
            completion?()
        }
    }

    private func pushServer() {
        api.syncUserFavs(uid: uid, favs: favs, playlists: playlists) { _ in }
    }
}
