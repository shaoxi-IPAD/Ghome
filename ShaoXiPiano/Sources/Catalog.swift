import Foundation

/// 曲库加载：从 bundle 读 catalog.json；支持用户导入（Documents/PianoSongs）
final class Catalog {
    static let shared = Catalog()
    private(set) var songs: [Song] = []

    private init() { reload() }

    func reload() {
        var list: [Song] = []
        if let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "Songs"),
           let data = try? Data(contentsOf: url),
           let arr = try? JSONDecoder().decode([Song].self, from: data) {
            list = arr
        }
        // 用户导入曲谱：支持 Documents/PianoSongs/ 与 Documents/ 根目录两种放法
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let searchDirs = [docs.appendingPathComponent("PianoSongs", isDirectory: true), docs]
        for dir in searchDirs {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in names where name.lowercased().hasSuffix(".mid") {
                let base = (name as NSString).deletingPathExtension
                let sid = "local_" + base
                if list.contains(where: { $0.id == sid }) { continue }
                var s = Song()
                s.id = sid
                s.name = base + "（导入）"
                s.book = "本地导入"
                s.file = name
                s.musicxml = base + ".musicxml"
                s.source = "files"
                list.append(s)
            }
        }
        songs = list
    }

    func song(id: String) -> Song? { songs.first { $0.id == id } }

    /// 读取曲谱 MIDI 字节
    func midiData(for song: Song) -> Data? {
        if song.source == "files" {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let dirs = [docs.appendingPathComponent("PianoSongs", isDirectory: true), docs]
            for d in dirs {
                let p = d.appendingPathComponent(song.file)
                if let data = try? Data(contentsOf: p) { return data }
            }
            return nil
        }
        let base = (song.file as NSString).deletingPathExtension
        let ext = (song.file as NSString).pathExtension
        return Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "Songs")
            .flatMap { try? Data(contentsOf: $0) }
    }

    /// 解析曲谱（返回已分配 column 的 ParsedSong）
    func parse(song: Song) -> ParsedSong? {
        guard let data = midiData(for: song) else { return nil }
        var arr = [UInt8](repeating: 0, count: data.count)
        data.copyBytes(to: &arr, count: data.count)
        return try? MidiParser.parse(arr)
    }
}
