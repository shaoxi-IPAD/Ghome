import Foundation

/// 把打分结果整理成「谱面红标 + 错误清单」共用的数据。
///
/// 设计要点：
/// - 位置以 **列号 + 小节/拍位** 双口径给出。列号用于在五线谱上定位（OSMD 光标按时间位置步进，
///   与 App 的列口径一致），小节/拍位用于给孩子看「是第几小节第几拍弹错了」。
/// - 同一列可能有多个音（和弦），只画一个标记，取最严重的那条错因。
/// - 文案尽量具体：错音说清「期望什么音、实际响的是什么音、差几个半音」，
///   节奏说清「早/晚多少毫秒」，避免只给一个「错」字。
enum ScoreMarkPayload {

    struct Out {
        var list: [[String: Any]] = []
        var colCount: Int = 0
        var items: [Item] = []
    }

    struct Item {
        var col: Int
        var type: String        // wrong / miss / early / late / soft / loud / extra
        var measure: Int
        var beat: Double
        var expP: Int
        var locP: Int
        var dtMs: Int
        var title: String       // 「错音」「抢拍」…
        var detail: String      // 「第 3 小节第 2 拍：期望 C4，实际 D4」
        /// 不带位置前缀的短句（报告页把位置单列出来，避免重复）
        var shortDetail: String {
            let pos = ScoreMarkPayload.posText(measure: measure, beat: beat)
            let head = pos.isEmpty ? "" : pos + "："
            return detail.hasPrefix(head) ? String(detail.dropFirst(head.count)) : detail
        }
        var label: String       // 谱面上那一行小字：「3·2」
        var noteIdx: Int
    }

    // MARK: - 取值（JSONSerialization 给出的是 NSNumber，as? Int/Double 不一定成立）

    private static func intOf(_ v: Any?) -> Int {
        if let n = v as? Int { return n }
        if let n = v as? NSNumber { return n.intValue }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String, let n = Int(s) { return n }
        return -1
    }

    private static func dblOf(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        if let n = v as? NSNumber { return n.doubleValue }
        if let i = v as? Int { return Double(i) }
        return 0
    }

    // MARK: - 音名

    private static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// MIDI 音高 -> 科学音名（C4 = 60）
    static func pitchName(_ p: Int) -> String {
        guard p >= 0 else { return "—" }
        let oct = p / 12 - 1
        return names[((p % 12) + 12) % 12] + String(oct)
    }

    /// 拍位文字：整数不带小数点，1.5 这种照原样
    static func beatText(_ b: Double) -> String {
        if abs(b - b.rounded()) < 0.001 { return String(Int(b.rounded())) }
        return String(format: "%.2f", b).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    }

    static func posText(measure: Int, beat: Double) -> String {
        if measure <= 0 { return "" }
        return "第 \(measure) 小节第 \(beatText(beat)) 拍"
    }

    static func errTitle(_ code: String) -> String {
        switch code {
        case "wrong": return "错音"
        case "miss":  return "漏弹"
        case "early": return "抢拍"
        case "late":  return "拖拍"
        case "soft":  return "太轻"
        case "loud":  return "太响"
        case "extra": return "多弹"
        default:      return "问题"
        }
    }

    /// 严重度：同一列只标最要命的那条
    static func severity(_ code: String) -> Int {
        switch code {
        case "miss":  return 6
        case "wrong": return 5
        case "early", "late": return 4
        case "extra": return 2
        case "soft", "loud": return 1
        default: return 0
        }
    }

    static func detail(code: String, measure: Int, beat: Double,
                       expP: Int, locP: Int, dtMs: Int, ratio: Double = 1.0) -> String {
        let pos = posText(measure: measure, beat: beat)
        let head = pos.isEmpty ? "" : pos + "："
        switch code {
        case "wrong":
            let d = (locP >= 0 && expP >= 0) ? locP - expP : 0
            let dir = d > 0 ? "偏高 \(d) 个半音" : (d < 0 ? "偏低 \(-d) 个半音" : "音高不符")
            return head + "期望 \(pitchName(expP))，实际响的是 \(pitchName(locP))（\(dir)）"
        case "miss":
            return head + "这一拍该弹 \(pitchName(expP))，但没有听到起音"
        case "early":
            return head + "该弹 \(pitchName(expP))，比标准节奏早了 \(abs(dtMs)) 毫秒"
        case "late":
            return head + "该弹 \(pitchName(expP))，比标准节奏晚了 \(abs(dtMs)) 毫秒"
        case "soft":
            return head + "\(pitchName(expP)) 弹得太轻，音量只有周围的 \(Int((ratio * 100).rounded()))%"
        case "loud":
            return head + "\(pitchName(expP)) 弹得太重，音量是周围的 \(Int((ratio * 100).rounded()))%"
        case "extra":
            return head + "这一拍谱上没有音，但听到了多余的起音（可能多弹了音）"
        default:
            return head + pitchName(expP)
        }
    }

    // MARK: - 构建

    /// 从 ScoreResult（练琴页实时得到的结果）构建
    static func build(result: ScoreResult, extras: [[String: Any]]) -> Out {
        build(notes: result.notes.map { $0.dict() }, extras: extras, total: result.notes.count)
    }

    /// 从已序列化的 notes 字典构建（回看页 / 离线分析共用）
    static func build(notes: [[String: Any]], extras: [[String: Any]], total: Int) -> Out {
        var out = Out()
        let lastCol = notes.last.map { intOf($0["col"]) } ?? -1
        out.colCount = max(total, lastCol + 1)

        // 同一列合并，取最严重
        var byCol: [Int: [String: Any]] = [:]
        for n in notes {
            let err = n["err"] as? String ?? "ok"
            if err == "ok" { continue }
            let col = intOf(n["col"])
            if col < 0 { continue }
            if let old = byCol[col], let oe = old["err"] as? String,
               severity(oe) >= severity(err) { continue }
            byCol[col] = n
        }

        var items: [Item] = []
        for (col, n) in byCol.sorted(by: { $0.key < $1.key }) {
            let code = n["err"] as? String ?? "wrong"
            let measure = max(0, intOf(n["measure"]))
            let beat = dblOf(n["beat"])
            let expP = intOf(n["expP"])
            let locP = intOf(n["locP"])
            let dtMs = intOf(n["dtMs"])
            let ratio = dblOf(n["rmsRatio"])
            var it = Item(col: col, type: code, measure: measure, beat: beat,
                          expP: expP, locP: locP, dtMs: dtMs,
                          title: errTitle(code), detail: "", label: "", noteIdx: intOf(n["noteIdx"]))
            it.detail = detail(code: code, measure: measure, beat: beat,
                               expP: expP, locP: locP, dtMs: dtMs, ratio: ratio)
            it.label = measure > 0 ? "\(measure)·\(beatText(beat))" : "\(col + 1)"
            items.append(it)
        }

        // 多弹：挂到最近列的 marks 上（不新增红标，只补一条清单）
        for e in extras {
            let col = intOf(e["col"])
            if col < 0 { continue }
            let t = dblOf(e["t"])
            var it = Item(col: col, type: "extra", measure: 0, beat: 0,
                          expP: -1, locP: -1, dtMs: Int((t * 1000).rounded()),
                          title: "多弹", detail: "",
                          label: "", noteIdx: intOf(e["noteIdx"]))
            it.detail = "演奏到第 \(String(format: "%.2f", t)) 秒附近时，听到了谱子上没有的音（多弹）"
            items.append(it)
        }
        items.sort { a, b in a.col == b.col ? severity(a.type) > severity(b.type) : a.col < b.col }

        out.items = items
        out.list = items.compactMap { (it: Item) -> [String: Any]? in
            guard it.type != "extra" else { return nil }
            return ["col": it.col, "type": it.type, "seq": it.col + 1,
                    "label": it.label, "idx": it.noteIdx]
        }
        return out
    }
}
