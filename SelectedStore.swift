import Foundation

/// 已选歌曲：本地清单（不自动下载，用户自己管理）。只存 Song 的可序列化字段。
struct SelectedSong: Codable, Equatable {
    let id: String
    let title: String
    let artist: String
    let duration: String
    let album: String
    let src: String
    let tag: String

    init(_ s: Song) {
        id = s.id; title = s.title; artist = s.artist
        duration = s.duration; album = s.album; src = s.src; tag = s.tag
    }

    var asSong: Song {
        Song(id: id, title: title, artist: artist, duration: duration, album: album, src: src, tag: tag)
    }
}

enum SelectedStore {
    private static let key = "selected_songs"

    static var all: [SelectedSong] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let arr = try? JSONDecoder().decode([SelectedSong].self, from: data) else { return [] }
            return arr
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    @discardableResult
    static func add(_ song: Song) -> Bool {
        let item = SelectedSong(song)
        var arr = all
        if arr.contains(item) { return false }
        arr.insert(item, at: 0)
        all = arr
        return true
    }

    static func remove(id: String) {
        all = all.filter { $0.id != id }
    }

    static func contains(id: String) -> Bool {
        all.contains { $0.id == id }
    }
}
