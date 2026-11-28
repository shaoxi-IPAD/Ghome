import Foundation

/// 离线自研打分器（逐函数移植 Android ScoreAnalyzer.java v4.5，算法完全一致）
/// 端点斜率对齐 + 起音补全 + 全局最近认领 + 背景中位数音高判定 + 噪声门限 + 错因诊断
enum ScoreAnalyzer {

    private static let SR = 16000
    private static let FRAME = 256
    private static let HOP = 64
    private static let NEI = 7
    private static let THRESH = 0.70
    private static let MIN_MIDI = 36
    private static let MAX_MIDI = 84
    private static let DEFAULT_PRE = 0.06
    private static let DEFAULT_LEN = 0.22
    private static let HARM_OFFSET = [12, 19, 24]
    private static let TEMPO_MIN = 0.40
    private static let TEMPO_MAX = 2.60
    private static let ACCEPT_BG = 2.0
    private static let ONSET_COMPLETE_TOL = 0.12
    private static let ONSET_NOISE_RATIO = 0.10
    private static let EARLY_LATE_SEC = 0.12
    private static let SOFT_RATIO = 0.55
    private static let LOUD_RATIO = 1.80

    private struct Col {
        var t: Double = 0
        var pitches: Set<Int> = []
        var noteIdx: Int = -1
    }

    static func analyze(notes: [Note], ppq: Int, bpm: Float, pcm: [Int16]) -> ScoreResult? {
        guard !notes.isEmpty, pcm.count >= SR else { return nil }
        let cols = buildColumns(notes, ppq: ppq, bpm: bpm)
        guard !cols.isEmpty else { return nil }

        var allExp = Set<Int>()
        for c in cols { allExp.formUnion(c.pitches) }
        var leakSet = Set<Int>()
        for e in allExp {
            for d in HARM_OFFSET {
                let h = e + d
                if h >= MIN_MIDI && h <= MAX_MIDI { leakSet.insert(h) }
            }
        }

        let env = energyEnvelope(pcm)
        var globalMaxTot = 0.0, maxEnv = 0.0
        for e in env {
            let sq = e * e
            if sq > globalMaxTot { globalMaxTot = sq }
            if e > maxEnv { maxEnv = e }
        }
        let absMin = max(1e4, globalMaxTot * 1e-4)
        let onsetFloor = max(400.0, maxEnv * 0.05)

        var onsets = detectAllOnsets(env, absFloor: onsetFloor)

        // 噪声门限：剔除能量过低的起音（首/尾强制保留以锚定端点）
        if !onsets.isEmpty {
            let origN = onsets.count
            var keep: [Double] = []
            for (i, o) in onsets.enumerated() {
                if i == 0 || i == origN - 1 { keep.append(o); continue }
                let f = Int(o * Double(SR) / Double(HOP))
                var pk = 0.0
                for d in -2...2 {
                    let fi = f + d
                    if fi >= 0 && fi < env.count && env[fi] > pk { pk = env[fi] }
                }
                if pk >= maxEnv * ONSET_NOISE_RATIO { keep.append(o) }
            }
            onsets = keep
        }

        // 端点斜率: real = A + B·score
        var A = 0.0, B = 1.0
        if onsets.count >= 2 && cols.count >= 2 {
            let t0 = cols[0].t
            let tN = cols[cols.count - 1].t
            B = (tN - t0) > 1e-6 ? (onsets.last! - onsets[0]) / (tN - t0) : 1.0
            B = clamp(B, TEMPO_MIN, TEMPO_MAX)
            A = onsets[0] - B * t0
        }

        // 起音补全
        let preds = cols.map { A + B * $0.t }
        var merged = onsets
        for p in preds {
            let near = merged.contains { abs($0 - p) <= ONSET_COMPLETE_TOL }
            if !near { merged.append(p) }
        }
        merged.sort()
        onsets = merged
        let nOn = onsets.count

        // 逐列判定
        let nCols = cols.count
        var status = [Int](repeating: 0, count: nCols)
        var foundA = [Double](repeating: 0, count: nCols)
        var predA = [Double](repeating: 0, count: nCols)
        var rmsA = [Double](repeating: 0, count: nCols)
        var expPA = [Int](repeating: -1, count: nCols)
        var locPA = [Int](repeating: -1, count: nCols)

        let WIN_B = 0.40
        let SEARCH_MAX = 4.0
        let D_WRONG = 0.50

        var oi = 0
        for ci in 0..<nCols {
            let c = cols[ci]
            let pred = A + B * c.t

            // 1) pred 附近全局最近起音
            var nearJ = -1
            var nearD = WIN_B
            for j in 0..<nOn {
                let oj = onsets[j]
                if oj < pred - WIN_B || oj > pred + WIN_B { continue }
                let d = abs(oj - pred)
                if d <= nearD { nearD = d; nearJ = j }
            }

            var foundJ = -1
            let found: Double
            if nearJ != -1 {
                found = onsets[nearJ]
                foundJ = nearJ
                oi = nearJ + 1
            } else {
                // 2) 恢复：前向搜期望音
                var bj = -1
                var j = oi
                while j < nOn {
                    let oj = onsets[j]
                    if oj < pred - 0.05 { j += 1; continue }
                    if oj > pred + SEARCH_MAX { break }
                    let ce = compAt(pcm, onsets, j, c.pitches, leakSet)
                    if ce.0 > absMin && ce.0 >= ce.1 * THRESH { bj = j; break }
                    j += 1
                }
                if bj != -1 {
                    found = onsets[bj]; foundJ = bj; oi = bj + 1
                } else {
                    // 错音(近距) → WRONG；否则漏弹 MISS
                    var bj2 = -1, bd = 1e9
                    var j2 = oi
                    while j2 < nOn {
                        let oj = onsets[j2]
                        if oj < pred - 0.10 { j2 += 1; continue }
                        if oj > pred + 0.60 { break }
                        let ce = compAt(pcm, onsets, j2, c.pitches, leakSet)
                        if ce.1 > absMin {
                            let d = abs(oj - pred)
                            if d <= D_WRONG && d < bd { bd = d; bj2 = j2 }
                        }
                        j2 += 1
                    }
                    if bj2 != -1 { found = onsets[bj2]; foundJ = bj2; oi = bj2 + 1 }
                    else { found = pred }
                }
            }

            predA[ci] = pred
            foundA[ci] = found
            var dbg = [Int](repeating: -1, count: 2)
            var en = [Double](repeating: 0, count: 2)
            status[ci] = classify(pcm, c, found, DEFAULT_PRE, DEFAULT_LEN, absMin, leakSet, allExp, &dbg, &en)
            expPA[ci] = dbg[0]
            locPA[ci] = dbg[1]
            rmsA[ci] = windowRms(pcm, found, DEFAULT_PRE, DEFAULT_LEN)
            _ = foundJ
        }

        // 多弹：只把远离所有列时间的孤立起音记为真正多弹
        let EXTRA_WIN = 0.25
        var extraOnsets: [Int] = []
        for j in 0..<nOn {
            let to = onsets[j]
            let nearCol = cols.contains { abs(to - $0.t) <= EXTRA_WIN }
            if !nearCol { extraOnsets.append(j) }
        }

        // 音量基准：命中列窗口能量中位数
        let okRms = (0..<nCols).compactMap { i -> Double? in
            (status[i] == 0 && rmsA[i] > 0) ? rmsA[i] : nil
        }
        let medRms = okRms.isEmpty ? 0.0 : median(okRms)

        // 逐列错因归类
        var results: [NoteResult] = []
        var nOk = 0, nWrong = 0, nMiss = 0, nSoft = 0, nLoud = 0, nEarly = 0, nLate = 0
        for ci in 0..<nCols {
            let dt = foundA[ci] - predA[ci]
            let ratio = medRms > 0 ? rmsA[ci] / medRms : 1.0
            var err: String
            if status[ci] == 2 { err = "miss"; nMiss += 1 }
            else if status[ci] == 1 { err = "wrong"; nWrong += 1 }
            else if dt < -EARLY_LATE_SEC { err = "early"; nEarly += 1 }
            else if dt > EARLY_LATE_SEC { err = "late"; nLate += 1 }
            else if medRms > 0 && ratio < SOFT_RATIO { err = "soft"; nSoft += 1 }
            else if medRms > 0 && ratio > LOUD_RATIO { err = "loud"; nLoud += 1 }
            else { err = "ok"; nOk += 1 }

            results.append(NoteResult(
                pitchStatus: status[ci],
                beatStatus: status[ci] == 2 ? 2 : 0,
                col: ci,
                noteIdx: cols[ci].noteIdx,
                err: err,
                dtMs: Int((dt * 1000.0).rounded()),
                rms: Int64(rmsA[ci]),
                rmsRatio: (ratio * 100.0).rounded() / 100.0,
                expP: expPA[ci],
                locP: locPA[ci],
                t: cols[ci].t,
                predT: predA[ci],
                foundT: foundA[ci]
            ))
        }

        // 多弹挂到时间最近的列
        var extras: [[String: Any]] = []
        for j in extraOnsets {
            let to = onsets[j]
            var nearest = 0, bd = 1e18
            for ci in 0..<nCols {
                let d = abs(cols[ci].t - to)
                if d < bd { bd = d; nearest = ci }
            }
            extras.append([
                "col": nearest,
                "noteIdx": cols[nearest].noteIdx,
                "t": (to * 100.0).rounded() / 100.0,
            ])
        }

        let sum: [String: Any] = [
            "total": nCols, "ok": nOk, "wrong": nWrong, "miss": nMiss,
            "extra": extraOnsets.count, "soft": nSoft, "loud": nLoud,
            "early": nEarly, "late": nLate,
        ]
        return ScoreResult(notes: results, extras: extras, summary: sum)
    }

    // MARK: - 内部算法

    private static func buildColumns(_ notes: [Note], ppq: Int, bpm: Float) -> [Col] {
        let secPerTick = 60.0 / (Double(ppq) * Double(bpm))
        var map: [Int: Col] = [:]
        var maxCol = -1
        for (i, n) in notes.enumerated() {
            var c = map[n.column] ?? Col()
            let t = Double(n.startTick) * secPerTick
            if map[n.column] == nil {
                c.t = t
                c.noteIdx = i
            } else if t < c.t {
                c.t = t
            }
            c.pitches.insert(n.pitch)
            map[n.column] = c
            if n.column > maxCol { maxCol = n.column }
        }
        var out: [Col] = []
        for k in 0...maxCol {
            if let c = map[k] { out.append(c) }
        }
        return out
    }

    private static func energyEnvelope(_ pcm: [Int16]) -> [Double] {
        let n = pcm.count
        let cnt = max(0, (n - FRAME) / HOP + 1)
        var env = [Double](repeating: 0, count: cnt)
        for i in 0..<cnt {
            let base = i * HOP
            var sq: Int64 = 0
            for j in 0..<FRAME {
                let v = Int64(pcm[base + j])
                sq += v * v
            }
            env[i] = sqrt(Double(sq) / Double(FRAME))
        }
        return env
    }

    private static func detectAllOnsets(_ env: [Double], absFloor: Double) -> [Double] {
        let n = env.count
        if n < 3 { return [] }
        var flux = [Double](repeating: 0, count: n)
        var mx = 0.0
        for k in 1..<n {
            let d = env[k] - env[k-1]
            flux[k] = d > 0 ? d : 0
            if flux[k] > mx { mx = flux[k] }
        }
        let fthr = max(mx * 0.10, 1.0)
        var cand: [(Double, Double)] = []
        for k in 1..<(n-1) {
            if flux[k] >= fthr && flux[k] >= flux[k-1] && flux[k] > flux[k+1] && env[k] > absFloor {
                cand.append((Double(k * HOP) / Double(SR), flux[k]))
            }
        }
        var mergedT: [Double] = []
        var mergedF: [Double] = []
        var lastT = -10.0
        for (t, f) in cand {
            if !mergedT.isEmpty && (t - lastT) < 0.10 {
                let last = mergedT.count - 1
                if f > mergedF[last] {
                    mergedT[last] = t; mergedF[last] = f; lastT = t
                }
            } else {
                mergedT.append(t); mergedF.append(f); lastT = t
            }
        }
        return mergedT
    }

    private static func classify(_ pcm: [Int16], _ c: Col, _ winBase: Double, _ pre: Double, _ len: Double,
                                 _ absMin: Double, _ leakSet: Set<Int>, _ allExp: Set<Int>,
                                 _ dbg: inout [Int], _ en: inout [Double]) -> Int {
        var st = Int((winBase + pre) * Double(SR))
        var enEnd = st + Int(len * Double(SR))
        if st < 0 { st = 0 }
        if enEnd > pcm.count { enEnd = pcm.count }
        let n = enEnd - st
        if n < 512 { return 2 }
        var sq: Int64 = 0
        for i in st..<enEnd {
            let v = Int64(pcm[i])
            sq += v * v
        }
        let tot = Double(sq) / Double(n)
        if tot < absMin { return 2 }

        var allE = [Double](repeating: 0, count: MAX_MIDI - MIN_MIDI + 1)
        for m in MIN_MIDI...MAX_MIDI { allE[m - MIN_MIDI] = complex(pcm, st, enEnd, m) }

        var lo = MAX_MIDI, hi = MIN_MIDI
        for m in c.pitches { if m < lo { lo = m }; if m > hi { hi = m } }
        lo = max(MIN_MIDI, lo - NEI)
        hi = min(MAX_MIDI, hi + NEI)

        var bestExp = 0.0, bestLocal = 0.0
        var bestExpPitch = -1, bestLocalPitch = -1
        if lo <= hi {
            for m in lo...hi {
                let cm = allE[m - MIN_MIDI]
                if c.pitches.contains(m) {
                    if cm > bestExp { bestExp = cm; bestExpPitch = m }
                } else {
                    if leakSet.contains(m) { continue }
                    if allExp.contains(m) { continue }   // 伴奏音不算错音信号
                    if cm > bestLocal { bestLocal = cm; bestLocalPitch = m }
                }
            }
        }
        dbg[0] = bestExpPitch; dbg[1] = bestLocalPitch
        en[0] = bestExp; en[1] = bestLocal

        let sorted = allE.sorted()
        let bg = sorted[sorted.count / 2]
        return bestExp >= bg * ACCEPT_BG ? 0 : 1
    }

    private static func compAt(_ pcm: [Int16], _ onsets: [Double], _ j: Int,
                               _ pitches: Set<Int>, _ leakSet: Set<Int>) -> (Double, Double) {
        let oj = onsets[j]
        var st = Int((oj + DEFAULT_PRE) * Double(SR))
        var enEnd = st + Int(DEFAULT_LEN * Double(SR))
        if st < 0 { st = 0 }
        if enEnd > pcm.count { enEnd = pcm.count }
        var allE = [Double](repeating: 0, count: MAX_MIDI - MIN_MIDI + 1)
        for m in MIN_MIDI...MAX_MIDI { allE[m - MIN_MIDI] = complex(pcm, st, enEnd, m) }
        var eExp = 0.0
        for p in pitches where p >= MIN_MIDI && p <= MAX_MIDI {
            let v = allE[p - MIN_MIDI]
            if v > eExp { eExp = v }
        }
        var lo = MAX_MIDI, hi = MIN_MIDI
        for m in pitches { if m < lo { lo = m }; if m > hi { hi = m } }
        lo = max(MIN_MIDI, lo - NEI)
        hi = min(MAX_MIDI, hi + NEI)
        var eLoc = 0.0
        if lo <= hi {
            for m in lo...hi {
                if pitches.contains(m) { continue }
                if leakSet.contains(m) { continue }
                let cc = allE[m - MIN_MIDI]
                if cc > eLoc { eLoc = cc }
            }
        }
        return (eExp, eLoc)
    }

    private static func windowRms(_ pcm: [Int16], _ winBase: Double, _ pre: Double, _ len: Double) -> Double {
        var st = Int((winBase + pre) * Double(SR))
        var enEnd = st + Int(len * Double(SR))
        if st < 0 { st = 0 }
        if enEnd > pcm.count { enEnd = pcm.count }
        let n = enEnd - st
        if n <= 0 { return 0 }
        var sq: Int64 = 0
        for i in st..<enEnd {
            let v = Int64(pcm[i])
            sq += v * v
        }
        return Double(sq) / Double(n)
    }

    private static func complex(_ pcm: [Int16], _ st: Int, _ enEnd: Int, _ m: Int) -> Double {
        if m < MIN_MIDI || m > MAX_MIDI { return 0 }
        let e1 = goertzel(pcm, st, enEnd, midiFreq(m))
        let e2 = (m + 12 <= MAX_MIDI) ? goertzel(pcm, st, enEnd, midiFreq(m + 12)) : 0
        let e3 = (m + 19 <= MAX_MIDI) ? goertzel(pcm, st, enEnd, midiFreq(m + 19)) : 0
        return e1 + 0.5 * e2 + 0.25 * e3
    }

    private static func midiFreq(_ m: Int) -> Double {
        440.0 * pow(2.0, Double(m - 69) / 12.0)
    }

    private static func goertzel(_ pcm: [Int16], _ start: Int, _ end: Int, _ freq: Double) -> Double {
        let n = end - start
        if n <= 0 { return 0 }
        let k = Int(0.5 + Double(n) * freq / Double(SR))
        if k <= 0 || k >= n { return 0 }
        let w = 2.0 * Double.pi * Double(k) / Double(n)
        let coeff = 2.0 * cos(w)
        var sPrev = 0.0, sPrev2 = 0.0
        for i in start..<end {
            let s = Double(pcm[i]) + coeff * sPrev - sPrev2
            sPrev2 = sPrev
            sPrev = s
        }
        let power = sPrev2 * sPrev2 + sPrev * sPrev - coeff * sPrev * sPrev2
        return power > 0 ? power : 0
    }

    private static func median(_ xs: [Double]) -> Double {
        if xs.isEmpty { return 0 }
        let s = xs.sorted()
        let m = s.count / 2
        if s.count % 2 == 1 { return s[m] }
        return 0.5 * (s[m-1] + s[m])
    }

    private static func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        max(lo, min(hi, x))
    }
}
