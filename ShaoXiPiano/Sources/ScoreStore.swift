import Foundation

/// 打分记录存储（对应 Android ScoreStore，用 UserDefaults + JSON 持久化）
struct ScoreRecord: Codable {
    var recordId: Int64 = 0
    var songId: String = ""
    var songName: String = ""
    var date: String = ""
    var score: Double = 0.0
    var total: Int = 0
    var ok: Int = 0
    var wrong: Int = 0
    var miss: Int = 0
    var extra: Int = 0
    var summaryJSON: String = "{}"   // ScoreResult 完整 JSON，供回看页红标
}

final class ScoreStore {
    static let shared = ScoreStore()
    private let key = "shaoxi.records.v1"
    private let seqKey = "shaoxi.seq.v1"
    private let defaults = UserDefaults.standard

    private init() {}

    func allRecords() -> [ScoreRecord] {
        guard let data = defaults.data(forKey: key),
              let arr = try? JSONDecoder().decode([ScoreRecord].self, from: data) else { return [] }
        return arr.sorted { $0.recordId > $1.recordId }
    }

    func records(for songId: String) -> [ScoreRecord] {
        allRecords().filter { $0.songId == songId }
    }

    @discardableResult
    func add(songId: String, songName: String, result: ScoreResult) -> ScoreRecord {
        var rec = ScoreRecord()
        let seq = (defaults.object(forKey: seqKey) as? Int64 ?? 0) + 1
        defaults.set(seq, forKey: seqKey)
        rec.recordId = Int64(Date().timeIntervalSince1970 * 1000) * 1000 + (seq % 1000)
        rec.songId = songId
        rec.songName = songName
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        rec.date = df.string(from: Date())
        let sum = result.summary
        rec.total = sum["total"] as? Int ?? 0
        rec.ok = sum["ok"] as? Int ?? 0
        rec.wrong = sum["wrong"] as? Int ?? 0
        rec.miss = sum["miss"] as? Int ?? 0
        rec.extra = sum["extra"] as? Int ?? 0
        // score = 音准 50% + 节奏 30% + 完整度 20%（与 Android ReportActivity 一致）
        let pitchPct = rec.total > 0 ? Double(rec.ok - rec.wrong) / Double(rec.total) : 0
        let beatPct = rec.total > 0 ? Double(rec.total - (sum["early"] as? Int ?? 0) - (sum["late"] as? Int ?? 0)) / Double(rec.total) : 0
        let completePct = rec.total > 0 ? Double(rec.total - rec.miss) / Double(rec.total) : 0
        rec.score = (max(0, pitchPct) * 0.5 + max(0, beatPct) * 0.3 + max(0, completePct) * 0.2) * 100
        rec.score = (rec.score * 100).rounded() / 100   // 两位小数
        rec.summaryJSON = result.jsonString()
        var arr = allRecords()
        arr.insert(rec, at: 0)
        if let data = try? JSONEncoder().encode(arr) { defaults.set(data, forKey: key) }
        return rec
    }

    func record(id: Int64) -> ScoreRecord? {
        allRecords().first { $0.recordId == id }
    }

    func delete(id: Int64) {
        var arr = allRecords()
        arr.removeAll { $0.recordId == id }
        if let data = try? JSONEncoder().encode(arr) { defaults.set(data, forKey: key) }
    }
}

/// 设置（BPM 覆盖、模式、C4 校准偏移）
final class AppSettings {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard
    var defaultBpm: Int {
        get { let v = defaults.integer(forKey: "shaoxi.bpm"); return v > 0 ? v : 100 }
        set { defaults.set(newValue, forKey: "shaoxi.bpm") }
    }
    var mode: Int {
        get { defaults.integer(forKey: "shaoxi.mode") }
        set { defaults.set(newValue, forKey: "shaoxi.mode") }
    }
    var c4Offset: Int {
        get { defaults.integer(forKey: "shaoxi.c4") }
        set { defaults.set(newValue, forKey: "shaoxi.c4") }
    }
}
