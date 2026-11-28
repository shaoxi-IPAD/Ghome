import Foundation

// MARK: - 曲谱音符（对应 Android MidiParser.Note）
struct Note {
    var pitch: Int
    var startTick: Int64
    var durationTick: Int64
    var measure: Int
    var column: Int = 0
}

// MARK: - 解析后的曲谱
struct ParsedSong {
    var notes: [Note] = []
    var ppq: Int = 480
    var numerator: Int = 4
    var denominator: Int = 4
    var totalTicks: Int64 = 0
    var totalMeasures: Int = 1
    var columnCount: Int = 1
}

// MARK: - 曲库条目（对应 Android Song）
struct Song: Codable {
    var id: String = ""
    var name: String = ""
    var book: String = ""
    var bpm: Int = 100
    var file: String = ""
    var musicxml: String = ""
    var ppq: Int = 480
    var hands: Int = 2
    var level: Int = 0
    var composer: String = ""
    var source: String = "assets"

    enum CodingKeys: String, CodingKey {
        case id, name, book, bpm, file, musicxml, ppq, hands, level, composer, source
    }

    /// 显式默认构造：声明了 init(from:) 后系统不再自动合成 init()
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        book = try c.decodeIfPresent(String.self, forKey: .book) ?? ""
        bpm = try c.decodeIfPresent(Int.self, forKey: .bpm) ?? 100
        file = try c.decodeIfPresent(String.self, forKey: .file) ?? ""
        musicxml = try c.decodeIfPresent(String.self, forKey: .musicxml) ?? ""
        ppq = try c.decodeIfPresent(Int.self, forKey: .ppq) ?? 480
        hands = try c.decodeIfPresent(Int.self, forKey: .hands) ?? 2
        level = try c.decodeIfPresent(Int.self, forKey: .level) ?? 0
        composer = try c.decodeIfPresent(String.self, forKey: .composer) ?? ""
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "assets"
        if musicxml.isEmpty && !file.isEmpty {
            musicxml = file.replacingOccurrences(of: ".mid", with: ".musicxml")
        }
    }
}

// MARK: - 逐列判定结果（对应 ScoreAnalyzer 输出的 note 对象）
struct NoteResult {
    var pitchStatus: Int = 0
    var beatStatus: Int = 0
    var col: Int = 0
    var noteIdx: Int = -1
    var err: String = "ok"
    var dtMs: Int = 0
    var rms: Int64 = 0
    var rmsRatio: Double = 1.0
    var expP: Int = -1
    var locP: Int = -1
    // 诊断附加：谱面时刻 / 预测时刻 / 实际认领起音时刻（秒）
    var t: Double = 0
    var predT: Double = 0
    var foundT: Double = 0
    /// 谱面位置：小节号（1 起）+ 小节内拍位（1 起，四分音符为一拍）
    var measure: Int = 0
    var beat: Double = 0

    func dict() -> [String: Any] {
        return [
            "pitch_status": pitchStatus,
            "beat_status": beatStatus,
            "col": col,
            "noteIdx": noteIdx,
            "err": err,
            "dtMs": dtMs,
            "rms": rms,
            "rmsRatio": rmsRatio,
            "expP": expP,
            "locP": locP,
            "t": t,
            "predT": predT,
            "foundT": foundT,
            "measure": measure,
            "beat": beat,
        ]
    }
}

// MARK: - 完整打分报告
struct ScoreResult {
    var notes: [NoteResult] = []
    var extras: [[String: Any]] = []
    var summary: [String: Any] = [:]
    var source: String = "local_scorer"

    func jsonString() -> String {
        let root: [String: Any] = [
            "notes": notes.map { $0.dict() },
            "extras": extras,
            "summary": summary,
            "source": source,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: []),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }
}
