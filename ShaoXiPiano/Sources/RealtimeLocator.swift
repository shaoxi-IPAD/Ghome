import Foundation

/// 边录边定位器：从实时 PCM 流中判断「刚弹到曲谱的第几列」，供谱面黄色高亮。
///
/// 设计要点（与事后打分 ScoreAnalyzer 的区别）：
/// 1. **没有全局对齐可用**。事后打分能拿整段录音跑端点网格回归 `real = A + B·score`，
///    实时只能用「第一个可信起音」做一次锚定，之后靠音高匹配 + 时间软跟随往前推。
/// 2. **宁可不动，不可乱跳**。一次误跳会把后面整段光标带错，比不跟随更糟。
///    所以每次最多前进 3 列，且音高不匹配时只靠时间兜底小幅推进。
/// 3. **复用打分器的列构造与音高识别**（`ScoreAnalyzer.liveColumns/liveStrongestPitch`），
///    保证练的时候高亮的位置和事后打分的列归属是同一套口径。
final class RealtimeLocator {

    // MARK: 参数

    /// 分析步进：每积累这么多音频就分析一次
    private static let STEP_SEC = 0.25
    /// 缓冲保留时长（够覆盖一次分析窗 + 起音搜索窗即可）
    private static let KEEP_SEC = 3.0
    /// 每次分析时回看的起音搜索窗
    private static let ONSET_WIN_SEC = 0.32
    /// 起音后取多长做音高判定（比打分器的 0.22 略短，换取实时性）
    private static let PITCH_LEN_SEC = 0.20
    /// 起音后延迟多少开始取样（避开起音的攻击瞬态）
    private static let PITCH_PRE_SEC = 0.03
    /// 音高匹配的时间容差
    private static let MATCH_TOL = 0.65
    /// 单次最多往前看几列
    private static let LOOKAHEAD = 8
    /// 单次最多前进几列（防止一跳到底）
    private static let MAX_JUMP = 3
    /// 峰值太小视为噪声：要求超过全谱能量中位的这个倍数
    private static let PEAK_OVER_FLOOR = 2.0
    /// 首次锚定时愿意信任的头部列数（孩子练琴基本都从头弹）
    private static let HEAD_COLS = 4

    // MARK: 状态

    private let cols: [ScoreAnalyzer.LiveCol]
    private let sr = 16000
    private let q = DispatchQueue(label: "shaoxi.realtime.locator")

    /// 滚动缓冲：buf[0] 对应整段录音的第 bufStart 个采样
    private var buf: [Int16] = []
    private var bufStart = 0
    /// 已分析到的绝对采样位置
    private var analyzedTo = 0

    /// 当前列索引
    private var posIdx = 0
    /// 锚定：real = anchor + col.t
    private var anchor: Double?

    private var announced = -1

    /// 位置变化回调：(列索引, 这次是否由真实起音匹配驱动)。主线程调用。
    var onMove: ((Int, Bool) -> Void)?

    init(columns: [ScoreAnalyzer.LiveCol]) {
        self.cols = columns
    }

    var columnCount: Int { cols.count }

    func reset() {
        q.sync {
            buf.removeAll(keepingCapacity: true)
            bufStart = 0
            analyzedTo = 0
            posIdx = 0
            anchor = nil
            announced = -1
        }
    }

    /// 送入一块实时 PCM。offset 为这块在整段录音中的起始采样偏移。
    /// 在音频线程调用，内部自行串行化。
    func feed(_ chunk: [Int16], offset: Int) {
        guard !chunk.isEmpty, !cols.isEmpty else { return }
        q.async { [weak self] in
            guard let self = self else { return }
            // 缓冲对齐：若这是第一块，把它的偏移当作 buf[0]
            if self.buf.isEmpty && self.bufStart == 0 { self.bufStart = offset }
            // 极端情况下丢块会导致偏移对不上，这里做一次纠正
            let expectOffset = self.bufStart + self.buf.count
            if offset != expectOffset {
                if offset > expectOffset {
                    // 中间缺数据：补零，保持时间轴连续
                    self.buf.append(contentsOf: [Int16](repeating: 0, count: offset - expectOffset))
                } else if offset < expectOffset {
                    return   // 重复块，忽略
                }
            }
            self.buf.append(contentsOf: chunk)

            let step = Int(Double(self.sr) * RealtimeLocator.STEP_SEC)
            while true {
                let target = self.analyzedTo + step
                if target > self.bufStart + self.buf.count { break }
                self.analyzedTo = target
                self.analyze(absEnd: target)
            }
            // 裁剪
            let keep = Int(Double(self.sr) * RealtimeLocator.KEEP_SEC)
            let cutoff = self.analyzedTo - keep
            if cutoff > self.bufStart {
                let drop = cutoff - self.bufStart
                if drop > 0 && drop <= self.buf.count {
                    self.buf.removeFirst(drop)
                    self.bufStart = cutoff
                }
            }
        }
    }

    // MARK: 单次分析

    private func analyze(absEnd: Int) {
        let winLen = Int(Double(sr) * RealtimeLocator.ONSET_WIN_SEC)
        let winStart = max(bufStart, absEnd - winLen)
        let lo = winStart - bufStart
        let hi = absEnd - bufStart
        guard lo >= 0, hi <= buf.count, hi - lo > 512 else { return }
        let sub = Array(buf[lo..<hi])

        // 起音检测要先归一化电平：detectAllOnsets 的谱通量门限里带一个绝对下限 1.0，
        // 而 iPad 在「PC 外放 + 房间另一侧」这类场景拾音峰值可能只有满量程的 1%~2%，
        // 此时全部谱通量都低于 1.0，整场一个起音都检不出来。按 p99 电平拉齐即可。
        // 音高判定不必归一化——它比的是 peak/floor 比值，与增益无关。
        let norm = RealtimeLocator.normalize(sub)
        let rms = (ScoreAnalyzer.liveRms(norm, start: 0, len: norm.count)).squareRoot()
        let absFloor = max(120.0, rms * 0.35)

        let onsets = ScoreAnalyzer.liveOnsets(norm, absFloor: absFloor)
        guard let lastOnset = onsets.last else { return }

        // 起音在整段录音中的绝对时刻（秒）
        let onsetAbs = Double(winStart + Int(lastOnset * Double(sr))) / Double(sr)

        // 取起音后的音高（用原始 PCM，比值判据不受增益影响）
        let pStart = winStart + Int((lastOnset + RealtimeLocator.PITCH_PRE_SEC) * Double(sr))
        let pLen = Int(RealtimeLocator.PITCH_LEN_SEC * Double(sr))
        guard pStart >= bufStart, pStart + pLen <= bufStart + buf.count else { return }
        let (pitch, peak, floor) = ScoreAnalyzer.liveStrongestPitch(
            buf, start: pStart - bufStart, len: pLen)
        guard pitch >= 0, peak > floor * RealtimeLocator.PEAK_OVER_FLOOR else { return }

        if anchor == nil {
            anchorByFirstNote(pitch: pitch, onsetAbs: onsetAbs)
            return
        }
        matchAndAdvance(pitch: pitch, onsetAbs: onsetAbs)
    }

    /// 按 p99 电平把一段 PCM 拉到一个稳定量级，只用于起音检测
    private static func normalize(_ x: [Int16]) -> [Int16] {
        if x.isEmpty { return x }
        var mags = [Int]()
        mags.reserveCapacity(x.count / 2 + 1)
        var i = 0
        while i < x.count { mags.append(abs(Int(x[i]))); i += 2 }
        mags.sort()
        let p99 = mags[min(mags.count - 1, Int(Double(mags.count) * 0.99))]
        if p99 <= 0 { return x }
        var g = 6000.0 / Double(p99)
        if g > 64.0 { g = 64.0 }
        if g < 1.05 { return x }
        var out = [Int16](repeating: 0, count: x.count)
        for k in 0..<x.count {
            out[k] = Int16(max(-32768.0, min(32767.0, Double(x[k]) * g)))
        }
        return out
    }

    /// 首个可信起音：用它把音频时间轴锚到曲谱时间轴上
    private func anchorByFirstNote(pitch: Int, onsetAbs: Double) {
        // 优先信头部若干列里有该音高的列（从第一句开弹的常见情形）
        let headEnd = min(RealtimeLocator.HEAD_COLS, cols.count) - 1
        if headEnd >= 0 {
            var bestJ = -1
            for j in 0...headEnd where pitchMatches(pitch, cols[j].pitches) {
                bestJ = j
                break
            }
            if bestJ >= 0 {
                anchor = onsetAbs - cols[bestJ].t
                setPos(bestJ, matched: true, force: true)
                return
            }
        }
        // 头部对不上：仍然按「从头开始」锚定到第 0 列（宁可起点略偏，也比一直不动好）
        anchor = onsetAbs - cols[0].t
        setPos(0, matched: false, force: true)
    }

    private func matchAndAdvance(pitch: Int, onsetAbs: Double) {
        guard let a = anchor else { return }

        // 1) 优先在前方有限列里找「音高对得上 + 时间对得上」的
        let fwdEnd = min(cols.count - 1, posIdx + RealtimeLocator.LOOKAHEAD)
        var hit = -1
        var hitErr = Double.greatestFiniteMagnitude
        if posIdx <= fwdEnd {
            for j in posIdx...fwdEnd where pitchMatches(pitch, cols[j].pitches) {
                let err = abs(a + cols[j].t - onsetAbs)
                if err <= RealtimeLocator.MATCH_TOL && err < hitErr {
                    hit = j
                    hitErr = err
                }
            }
        }
        if hit >= 0 {
            setPos(hit, matched: true)
            return
        }

        // 2) 前方没有：往前几列找（可能是漏检后回补，或轻微回弹）
        let backStart = max(0, posIdx - 2)
        if backStart < posIdx {
            for j in backStart..<posIdx where pitchMatches(pitch, cols[j].pitches) {
                let err = abs(a + cols[j].t - onsetAbs)
                if err <= RealtimeLocator.MATCH_TOL {
                    return   // 已经弹过的地方，不动
                }
            }
        }

        // 3) 音高没匹配上：按时间软跟随（弹错了也要往下走，不能卡在原地）
        let scoreT = onsetAbs - a
        var j = posIdx
        while j + 1 < cols.count && cols[j + 1].t <= scoreT + 0.15 { j += 1 }
        if j > posIdx {
            setPos(min(j, posIdx + RealtimeLocator.MAX_JUMP), matched: false)
        }
    }

    /// 音高匹配：允许八度等价（基频缺失时最强成分常是 2 次谐波）
    private func pitchMatches(_ p: Int, _ set: Set<Int>) -> Bool {
        if set.contains(p) { return true }
        if set.contains(p - 12) { return true }
        if set.contains(p + 12) { return true }
        return false
    }

    private func setPos(_ idx: Int, matched: Bool, force: Bool = false) {
        let clamped = max(0, min(cols.count - 1, idx))
        let changed = (clamped != posIdx)
        posIdx = clamped
        guard changed || force else { return }
        guard clamped != announced else { return }
        announced = clamped
        let cb = onMove
        DispatchQueue.main.async { cb?(clamped, matched) }
    }
}
