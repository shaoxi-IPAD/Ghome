import Foundation

/// 曲谱 MusicXML 读取：优先用真实 MusicXML（保留原始节奏/小节/调号），
/// 缺失时才用 MIDI 音符拼一个最简谱兜底。
enum ScoreXml {

    /// 读取曲目对应的 MusicXML 文本。
    /// - 内置曲目：Bundle/Songs/<musicxml>
    /// - 本地导入：Documents/PianoSongs/<musicxml>（也兼容 .musicxml.gz 已解压为 .musicxml）
    static func load(for song: Song) -> String? {
        var name = song.musicxml
        if name.isEmpty {
            name = (song.file as NSString).deletingPathExtension + ".musicxml"
        }
        // 兼容历史命名：.musicxml.gz（iOS 侧统一按已解压的 .musicxml 处理）
        if name.hasSuffix(".gz") { name = String(name.dropLast(3)) }

        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension.isEmpty ? "musicxml" : (name as NSString).pathExtension

        if song.source == "files" {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let dirs = [docs.appendingPathComponent("PianoSongs", isDirectory: true), docs]
            for d in dirs {
                let p = d.appendingPathComponent(name)
                if let s = try? String(contentsOf: p, encoding: .utf8), !s.isEmpty { return s }
            }
        }
        if let url = Bundle.main.url(forResource: stem, withExtension: ext, subdirectory: "Songs"),
           let s = try? String(contentsOf: url, encoding: .utf8), !s.isEmpty {
            return s
        }
        return nil
    }

    /// 兜底：由 MIDI 音符拼一个最简 MusicXML（节奏一律四分音符，仅保证能显示）。
    static func fallback(from ps: ParsedSong) -> String {
        var sb = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<score-partwise version=\"4.0\">\n"
        sb += "  <part-list><score-part id=\"P1\"><part-name>Piano</part-name></score-part></part-list>\n"
        sb += "  <part id=\"P1\">\n"
        let perMeasure = 4
        var inMeasure = 0, measure = 0
        for n in ps.notes {
            if inMeasure == 0 {
                if measure > 0 { sb += "    </measure>\n" }
                measure += 1
                sb += "    <measure number=\"\(measure)\">\n"
                if measure == 1 {
                    sb += "      <attributes><divisions>1</divisions><key><fifths>0</fifths></key>"
                    sb += "<time><beats>4</beats><beat-type>4</beat-type></time>"
                    sb += "<clef><sign>G</sign><line>2</line></clef></attributes>\n"
                }
            }
            let nm = MidiParser.midiToName(n.pitch)
            sb += "      <note><pitch><step>\(nm.0)</step><alter>\(nm.1)</alter><octave>\(nm.2)</octave></pitch>"
            sb += "<duration>1</duration><type>quarter</type></note>\n"
            inMeasure = (inMeasure + 1) % perMeasure
        }
        if measure > 0 { sb += "    </measure>\n" }
        sb += "  </part>\n</score-partwise>\n"
        return sb
    }

    static func empty() -> String {
        "<?xml version=\"1.0\"?><score-partwise version=\"4.0\"></score-partwise>"
    }
}
