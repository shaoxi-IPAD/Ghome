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
    // 速度先验：全局对齐原先只按「命中列数」取最大，退化解会胜出。
    // 实测（小蜜蜂 late 变体，23 列 / 52 个起音）：把整首压到 0.46 倍时，预测网格间距
    // 缩到 0.166s，在 0.08s 容差下被密集起音几乎全部吸收 —— 命中 23/23；
    // 而正确的 1.0 倍只有 22/23（有一个音被刻意推迟 0.2s）。于是 B 被拽到 0.46，
    // 每列 pred 偏移最大到 4s，本来干净的列集体被判「错音」（一轮 6 处误报）。
    // 修法：目标函数改为 命中数 − λ·|B−1|·列数。λ=0.5 表示「B 偏 1 两个单位才抵 1 个命中」：
    // 真学生 0.6~1.3 倍速演奏的命中数是压倒性的，依然能选对；
    // 但为了 1 个命中去换 0.54 的速度偏移已不可能。
    private static let TEMPO_PRIOR = 0.5
    private static let ACCEPT_BG = 2.0
    private static let ONSET_COMPLETE_TOL = 0.12
    private static let ONSET_NOISE_RATIO = 0.10
    // 抢拍/拖拍容差。起音检测窗口 DEFAULT_LEN 本身就是 0.12s（时域分辨率的一半），
    // 阈值取 0.12 等于卡在半个窗口上：8 首实测干净演奏的 early/late 误报 17 处里有 16 处
    // 落在 0.124~0.162s，全是刚过线。放宽到 0.18s（1.5 个窗口）后仅剩 1 处（0.291s）。
    private static let EARLY_LATE_SEC = 0.18
    // 真实声学下同曲不同列的能量差异比合成音频大得多（实测 iPad 拾音干净列在 0.5~1.6 波动），
    // 0.55/1.80 会把正常起伏误标成「太轻/太响」。
    // v2.0：8 首代表性曲目（890 列）实测，ok 列 ratio 的中位数在所有音区都是 1.00 —— 说明基准
    // 模型本身没有系统偏差；问题在离散度：72~77（C5~F5）组 p90=2.15，其它音区只有 1.1~1.5。
    // 固定 3.00 倍正好切在正常波动尾部，28 处 loud 误报全部落在 3.07~7.50，且高音区占九成。
    // 放宽到 4.00/0.25：误报 loud 28→9、soft 10→6；真实「砸琴键/几乎没碰」远超此区间仍能抓到。
    private static let SOFT_RATIO = 0.25
    private static let LOUD_RATIO = 4.00
    /// 起音能量低于邻域基线的这个比例时，认为不是真弹（多为残响假起音）→ 按漏处理
    private static let MISS_ENERGY_RATIO = 0.35
    /// 半音级核对：最强邻半音能量要压过期望音多少倍才判「错音」。
    /// 真机实测（小蜜蜂 wrong 变体 + 离线探针，23 列）：
    ///   干净列 ratio 中位数 0.01、p90 3.5；
    ///   注入 +2 半音那列 ratio = 123968，注入 -3 半音那列 = 131。
    /// 空档跨越 3 个数量级，取 8.0 既不会误伤干净列（最高 3.5），
    /// 又能在「期望音基本没响」时稳定抓到（真实错音必然如此）。
    private static let SEMITONE_WRONG_RATIO = 8.0

    private struct Col {
        var t: Double = 0
        var pitches: Set<Int> = []
        var noteIdx: Int = -1
        /// 小节号（从 1 起）与拍位（从 1 起，四分音符为一拍），用于把错因精确报到谱面位置
        var measure: Int = 0
        var beat: Double = 0
    }

    static func analyze(notes: [Note], ppq: Int, bpm: Float, pcm rawPcm: [Int16],
                        numerator: Int = 4, denominator: Int = 4) -> ScoreResult? {
        guard !notes.isEmpty, rawPcm.count >= SR else { return nil }

        // ---- 输入自动增益 ----
        // 设备麦克风在「PC 外放 + 房间另一侧」这类场景下电平可能只有满量程的 1~2%
        // （实测 iPad Air 1 外放拾音峰值仅 474/32767，约 -37dB）。起音检测有绝对门限，
        // 这么低的电平会被整体当成静音，整首判成「全部漏弹」。统一把 99.5 分位电平
        // 拉到满量程 50%，增益上限 64 倍（再高只会放大底噪）。
        let pcm = autoGain(rawPcm)
        // 换了一段录音就必须清空频谱缓存（窗口起点撞车会拿到上一遍的旧值）
        (Thread.current.threadDictionary[specCacheKey] as? NSMutableDictionary)?.removeAllObjects()
        let cols = buildColumns(notes, ppq: ppq, bpm: bpm, numerator: numerator, denominator: denominator)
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

        // 噪声门限：剔除能量过低的起音。
        // 【修正】旧版无条件保留首/尾起音，理由是「用首尾锚定端点」。但真机上第一个「起音」
        // 常常是录音启动的爆音或环境噪声，比真正的首音早 1~2s；它一旦被当成锚点，
        // B 与所有 pred 全盘偏移（实测 run_003/007/012：前 3 列 rms 只有满量程的 2%，
        // dt 从 +0.07 线性漂到 -0.20，漏音/多弹全乱）。现改为一律按能量过滤，
        // 只有过滤后剩不下 2 个起音时才退回原集合，避免把整首都很弱的录音清空。
        if onsets.count >= 3 {
            let keep = onsets.filter { o -> Bool in
                let f = Int(o * Double(SR) / Double(HOP))
                var pk = 0.0
                for d in -2...2 {
                    let fi = f + d
                    if fi >= 0 && fi < env.count && env[fi] > pk { pk = env[fi] }
                }
                return pk >= maxEnv * ONSET_NOISE_RATIO
            }
            if keep.count >= 2 && keep.count < onsets.count { onsets = keep }
        }

        // 真实起音留底：后面「起音补全」会把合成 pred 混进 onsets，
        // 多弹判定与「是否真的弹了」都只能看真实起音。
        let realOnsets = onsets

        // ---- 全局对齐 real = A + B·score（网格搜索）----
        // 不能用「首尾两个起音」直接求斜率：钢琴有踏板/混响，末音尾音常再触发一个假起音
        // （实测拜厄3 末音真值 7.50s 被检出成 7.892s），B 被高估成 1.054，后面每列 pred
        // 漂移 0.2~0.4s —— 干净演奏也会冒出「每列一个多弹」，时值判定也全乱。
        // 改为对 B 网格搜索，目标是「有起音落在 ±0.08s 内的列数」最多，再按命中列残差
        // 中位数精修 A；命中数相同时取残差更小的。变速/停顿仍由下方恢复分支承接。
        var A = 0.0, B = 1.0
        if onsets.count >= 2 && cols.count >= 2 {
            let HIT_TOL = 0.08
            let scoreN = Double(cols.count)
            var bestObj = -1e18
            var bestCost = 1e18
            var bestB = 1.0
            // 首音锚点不假定 onsets[0]：真机上它可能是没被噪声门限拦下的爆音。
            // 取前几个起音各当一次锚点，谁让「命中列」最多就信谁。
            let anchorPool = Array(onsets.prefix(4))
            for pass in 0..<2 {
                let lo = pass == 0 ? TEMPO_MIN : max(TEMPO_MIN, bestB - 0.02)
                let hi = pass == 0 ? TEMPO_MAX : min(TEMPO_MAX, bestB + 0.02)
                let step = pass == 0 ? 0.01 : 0.001
                var b = lo
                while b <= hi + 1e-9 {
                    for anch in anchorPool {
                        let a0 = anch - b * cols[0].t
                        var hit = 0
                        var cost = 0.0
                        for c in cols {
                            let q = a0 + b * c.t
                            var nd = 1e9
                            for o in onsets where abs(o - q) < nd { nd = abs(o - q) }
                            if nd <= HIT_TOL { hit += 1; cost += nd }
                        }
                        // 速度先验惩罚：防止「压缩整首」的退化解靠密集起音刷命中数
                        let obj = Double(hit) - TEMPO_PRIOR * abs(b - 1.0) * scoreN
                        if obj > bestObj + 1e-9 || (abs(obj - bestObj) <= 1e-9 && cost < bestCost) {
                            bestObj = obj; bestCost = cost; bestB = b
                        }
                    }
                    b += step
                }
            }
            B = clamp(bestB, TEMPO_MIN, TEMPO_MAX)
            var res: [Double] = []
            // 用「让命中列最多」的锚点重建 A（上面 while 里最后的 a0 不一定是最优锚点）
            var bestA0 = onsets[0] - B * cols[0].t
            var bestHit2 = -1
            var bestCost2 = 1e18
            for anch in Array(onsets.prefix(8)) {
                let a0 = anch - B * cols[0].t
                var hit = 0
                var cost = 0.0
                for c in cols {
                    let q = a0 + B * c.t
                    var nd = 1e9
                    for o in onsets where abs(o - q) < nd { nd = abs(o - q) }
                    if nd <= HIT_TOL { hit += 1; cost += nd }
                }
                if hit > bestHit2 || (hit == bestHit2 && cost < bestCost2) {
                    bestHit2 = hit; bestCost2 = cost; bestA0 = a0
                }
            }
            let a0 = bestA0
            for c in cols {
                let q = a0 + B * c.t
                var nd = 1e9
                var no = 0.0
                for o in onsets {
                    let d = abs(o - q)
                    if d < nd { nd = d; no = o }
                }
                if nd <= 0.12 { res.append(no - B * c.t) }
            }
            A = res.isEmpty ? a0 : median(res)
        }

        // 起音补全
        let preds = cols.map { A + B * $0.t }
        var merged = onsets
        for q in preds {
            let near = merged.contains { abs($0 - q) <= ONSET_COMPLETE_TOL }
            if !near { merged.append(q) }
        }
        merged.sort()
        onsets = merged
        let nOn = onsets.count

        // 标记补全插入的合成起音：它们只用来稳住判定窗口的锚点，绝不能被当成
        // 「孩子真的弹了这个音」的证据——否则整音删掉的那一列也能认领到一个起音。
        // （合成值只在离所有实测起音都超过 TOL 时插入，故不会与实测值重合。）
        var isSynth = [Bool](repeating: true, count: nOn)
        for k in 0..<nOn where realOnsets.contains(onsets[k]) { isSynth[k] = false }

        // 每个实测起音的窗口能量 + 全曲粗基准（用于判断认领到的起音是不是太弱）
        var onsetRms = [Double](repeating: 0, count: nOn)
        var roughR: [Double] = []
        for k in 0..<nOn where !isSynth[k] {
            onsetRms[k] = windowRms(pcm, onsets[k], DEFAULT_PRE, DEFAULT_LEN)
            if onsetRms[k] > 0 { roughR.append(onsetRms[k]) }
        }
        let roughMed = roughR.isEmpty ? 0.0 : median(roughR)

        // 逐列判定
        let nCols = cols.count
        var status = [Int](repeating: 0, count: nCols)
        var foundA = [Double](repeating: 0, count: nCols)
        var predA = [Double](repeating: 0, count: nCols)
        var rmsA = [Double](repeating: 0, count: nCols)
        var expPA = [Int](repeating: -1, count: nCols)
        var locPA = [Int](repeating: -1, count: nCols)
        var consumed = [Int](repeating: -1, count: nCols)   // 本列认领的起音下标，-1=未认领到真实起音

        let WIN_B = 0.40
        let SEARCH_MAX = 4.0
        let D_WRONG = 0.50

        var oi = 0
        for ci in 0..<nCols {
            let c = cols[ci]
            let pred = A + B * c.t

            // 1) pred 附近认领一个起音。三条规则协同：
            //  a. 真实起音优先：补全插在 pred 上的合成锚点距离恒为 0，若一起比「最近」永远赢，
            //     于是「延后 0.20s 弹」被认成按时（实测 late 变体 12 次全判 ok）。
            //  b. 同窗口相对能量竞争：低于最强者 50% 的候选不参与「最近」比较。钢琴尾音常在
            //     pred 附近再触发一个弱起音，比真起音更靠近 pred，会把「抢拍」洗成「弹得很轻」。
            //  c. 归属校验：起音必须离本列 pred 最近，否则它属于相邻列。这是密集段落里
            //     「漏弹」与「抢拍/拖拍」唯一的可靠分界（两者时间差完全相同）。
            var nearJ = -1
            var maxR = 0.0
            for j in 0..<nOn where !isSynth[j] {
                let oj = onsets[j]
                if oj < pred - WIN_B || oj > pred + WIN_B { continue }
                if onsetRms[j] > maxR { maxR = onsetRms[j] }
            }
            var nearD = WIN_B
            for j in 0..<nOn where !isSynth[j] {
                let oj = onsets[j]
                if oj < pred - WIN_B || oj > pred + WIN_B { continue }
                // 几乎正好落在期望时刻（±50ms）的起音不能被能量竞争降级：
                // 它不可能是「认错人」的候选。（实锤：哈农 col17 的真音 A4 在 5.416，
                // 被 0.40s 窗口里邻列 B4 的强音压到 0.39 倍而被过滤，于是去认领了
                // 5.548 那个杂散起音，本来干净的演奏被判「错音」。）
                if maxR > 0 && onsetRms[j] < maxR * 0.50 && abs(oj - pred) > 0.05 { continue }
                let d = abs(oj - pred)
                var ownedByOther = false
                for cj in 0..<nCols where cj != ci {
                    if abs(oj - preds[cj]) < d { ownedByOther = true; break }
                }
                if ownedByOther { continue }
                if d <= nearD { nearD = d; nearJ = j }
            }
            if nearJ == -1 {
                nearD = WIN_B
                for j in 0..<nOn where isSynth[j] {
                    let oj = onsets[j]
                    if oj < pred - WIN_B || oj > pred + WIN_B { continue }
                    let d = abs(oj - pred)
                    if d <= nearD { nearD = d; nearJ = j }
                }
            }

            var foundJ = -1
            var found: Double
            // 「远距恢复」标记：整音被删掉时，前向搜索常在 1~4s 后找到同音高的音（小星星这类
            // ABA 结构里几乎必然找到），把它当成「这一列弹了，只是晚了很多」→ 漏音被误报成
            // 拖拍。恢复认领只用于音高判定，不得参与时值判定，也不算「真的弹了」。
            var farRecover = false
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
                    if onsets[bj] - pred > 0.25 { farRecover = true }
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
                            // 归属校验：某列的「错音证据」必须是离该列最近的起音，
                            // 否则一个被删掉的音会顺手把相邻音当成自己的错音证据，
                            // 漏弹被误报成错音。
                            var skip = (d > D_WRONG || d >= bd)
                            if !skip {
                                for cj in 0..<nCols where cj != ci {
                                    if abs(oj - preds[cj]) < d { skip = true; break }
                                }
                            }
                            if !skip { bd = d; bj2 = j2 }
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
            var st = classify(pcm, c, found, DEFAULT_PRE, DEFAULT_LEN, absMin, leakSet, allExp, &dbg, &en)
            var rmsV = windowRms(pcm, found, DEFAULT_PRE, DEFAULT_LEN)

            // ---- 弱认领救援 ----
            // 「pred ±0.40s 内最近的那个起音」未必是本列的音：钢琴尾音/制音器释放常在 pred
            // 附近再触发一个弱起音，于是「抢拍 0.35s」会被认成「按时但弹得很轻」（实测拜厄3
            // 的 early 变体被判成 soft）。认领位置明显偏弱时，在 ±0.45s 内改挑「本列期望音
            // 能量最强」的真实起音，要求强 1.5 倍以上才换，避免把真·轻弹救成别的音。
            if foundJ >= 0 && !isSynth[foundJ] && roughMed > 0 && rmsV < roughMed * 0.45 {
                var bestE = compAt(pcm, onsets, foundJ, c.pitches, leakSet).0
                var bestJ = -1
                for j in 0..<nOn {
                    if j == foundJ || isSynth[j] { continue }
                    let oj = onsets[j]
                    if oj < pred - 0.45 || oj > pred + 0.45 { continue }
                    // 紧贴相邻列期望时刻（±80ms）的起音就是邻列的音，不许被救援抢走。
                    // 实锤：生日快乐 col14 期望 G5(79)，自己的音在 8.092 但很轻，
                    // 救援把 col13 的 7.812 抢了来 —— G4 的二次谐波正好是 G5，能量极大，
                    // 纯靠「期望音能量」分不开，只能靠归属。
                    var stealed = false
                    for cj in 0..<nCols where cj != ci {
                        if abs(oj - preds[cj]) <= 0.08 { stealed = true; break }
                    }
                    if stealed { continue }
                    let e = compAt(pcm, onsets, j, c.pitches, leakSet).0
                    if e > bestE * 1.5 { bestE = e; bestJ = j }
                }
                if bestJ != -1 {
                    found = onsets[bestJ]
                    foundJ = bestJ
                    foundA[ci] = found
                    st = classify(pcm, c, found, DEFAULT_PRE, DEFAULT_LEN, absMin, leakSet, allExp, &dbg, &en)
                    rmsV = windowRms(pcm, found, DEFAULT_PRE, DEFAULT_LEN)
                }
            }

            status[ci] = st
            expPA[ci] = dbg[0]
            locPA[ci] = dbg[1]
            rmsA[ci] = rmsV
            consumed[ci] = (foundJ >= 0 && !isSynth[foundJ] && !farRecover) ? foundJ : -1
        }

        // 音量基准：全曲中位数（多弹能量门限用）+ 音高邻域中位数（逐列音量判定用）
        let okRms = (0..<nCols).compactMap { i -> Double? in
            (status[i] == 0 && rmsA[i] > 0) ? rmsA[i] : nil
        }
        let medRms = okRms.isEmpty ? 0.0 : median(okRms)

        // 同一首曲子里低音区与高音区的采样能量差可达 2~3 倍（实测拜厄3：低音列 54~63M，
        // 中音列 25~38M），拿全曲中位数当基准必然把低音列判成「太响」。改为取「最低期望音
        // 落在 ±5 半音内」的命中列能量中位数作逐列基准，样本不足 2 个时回退全曲中位数。
        // 音量基准样本：(最小期望音, 按声部数归一后的 rms, 谱面时刻)。
        // 归一用 √音符数——多个音同时响时能量近似线性叠加、幅度按平方根增长，
        // 不归一的话「低音相同的三音和弦」会比「单音」响 3~8 倍，被整片判成「太响」
        // （实测卡农 32 处、裸体舞曲 15 处全属此类）。
        var okPV: [(Int, Double, Double)] = []
        for i in 0..<nCols where status[i] == 0 && rmsA[i] > 0 && !cols[i].pitches.isEmpty {
            let k = Double(max(1, cols[i].pitches.count)).squareRoot()
            okPV.append((cols[i].pitches.min()!, rmsA[i] / k, cols[i].t))
        }

        // 多弹：只把「远离所有列预测时刻」的孤立起音记为真正多弹。
        // 【口径修正】原实现拿实测起音时刻直接和谱面时刻比，两者差一个 A 偏移 + B 拉伸，
        // 于是每个合法起音都「离所有列很远」，干净演奏也能冒出几十个假多弹。必须与 preds 比。
        // 另加能量门限：滤掉混响/制音器尾音产生的假起音。
        let EXTRA_WIN = 0.25
        let EXTRA_MIN_ENERGY = 0.45
        var extraTimes: [Double] = []
        for to in realOnsets {
            var nearCol = false
            for i in 0..<nCols where abs(to - preds[i]) <= EXTRA_WIN { nearCol = true; break }
            if nearCol { continue }
            if medRms > 0 && windowRms(pcm, to, DEFAULT_PRE, DEFAULT_LEN) < medRms * EXTRA_MIN_ENERGY { continue }
            extraTimes.append(to)
        }

        // ---- 抢拍二次判定（v3.2）----
        // 全局对齐 A 会被「录音启动延迟 / 个别错位音」带偏，绝对 dt 并不可靠：
        // 实测抢拍变体两处都记成 ok（dt=-144/-188ms 被 A 吸收）。
        // 改用「相对全曲中位偏移」：低通量阈值重检起音（抢拍音可能被前音尾音掩蔽），
        // 按期望音基频能量就近认领，取所有命中列偏移的中位数当零点。
        // 小蜜蜂五场真机录音：抢拍 0/2 → 2/2，干净/错音/漏弹/拖拍 0 误报。
        let timingFix = timingOverrides(pcm, cols, preds, status, onsetFloor: onsetFloor, env: env)

        // 逐列错因归类
        var results: [NoteResult] = []
        var nOk = 0, nWrong = 0, nMiss = 0, nSoft = 0, nLoud = 0, nEarly = 0, nLate = 0
        for ci in 0..<nCols {
            // 本列是否真的认领到实测起音。false 时 found 是补全出来的合成值，dt 恒 0、
            // 窗口能量落在音符尾音上，直接拿它们判时值/音量会把「抢拍」误标成「太轻」。
            let reallyHit = consumed[ci] >= 0
            var dt = foundA[ci] - predA[ci]
            if !reallyHit {
                // 改用「离本列最近的真实起音」量时值偏差（仅作诊断输出，不参与 early/late 判定）
                var best = 1e9
                for ro in realOnsets {
                    let d = ro - predA[ci]
                    if abs(d) < abs(best) { best = d }
                }
                dt = abs(best) <= 0.60 ? best : 0.0
            }

            // 音量基准分四级（48 首干净演奏实测：±5 半音邻域中位数会把整个低音区/共振峰
            // 误判成「太响」，58 处误报）：
            //   ① 同音高且时间邻近（±20s）→ 归一化中位数 × √本次声部数（长曲子电平会缓慢漂移）；
            //   ② 同音高（全曲）→ 同上；
            //   ③ ±5 半音邻域中位数；④ 全曲中位数。
            var base = medRms
            if !okPV.isEmpty && !cols[ci].pitches.isEmpty {
                let mp = cols[ci].pitches.min()!
                let t0 = cols[ci].t
                let kn = Double(max(1, cols[ci].pitches.count)).squareRoot()
                let localSame = okPV.filter { $0.0 == mp && abs($0.2 - t0) <= 20.0 }.map { $0.1 }
                let allSame = okPV.filter { $0.0 == mp }.map { $0.1 }
                if localSame.count >= 2 {
                    base = median(localSame) * kn
                } else if allSame.count >= 2 {
                    base = median(allSame) * kn
                } else {
                    let near = okPV.filter { abs($0.0 - mp) <= 5 }.map { $0.1 }
                    if near.count >= 2 { base = median(near) * kn }
                }
            }
            let ratio = base > 0 ? rmsA[ci] / base : 1.0

            var err: String
            if status[ci] == 2 { err = "miss"; nMiss += 1 }
            else if !reallyHit {
                // 没认领到真实起音：此时 dt 只取到邻音的偏差，判 early/late 会把「整音删掉」
                // 的那一列说成抢拍；残响也不是本列弹错的证据。只区分「有音在响」与「什么都没有」。
                if status[ci] == 1 { err = "miss"; nMiss += 1 }
                // 音高在场但没有起音（弹得极轻，弱到起音检测没触发）→ 归为「太轻」而不是过
                else if base > 0 && ratio < SOFT_RATIO { err = "soft"; nSoft += 1 }
                else if base > 0 && ratio > LOUD_RATIO { err = "loud"; nLoud += 1 }
                else { err = "ok"; nOk += 1 }
            }
            else if dt < -EARLY_LATE_SEC { err = "early"; nEarly += 1 }
            else if dt > EARLY_LATE_SEC { err = "late"; nLate += 1 }
            else if status[ci] == 1 {
                // 起音有，但能量远低于邻域基线 → 多是被前一个音的残响蹭出来的假起音，按漏处理
                if base > 0 && ratio < MISS_ENERGY_RATIO { err = "miss"; nMiss += 1 }
                else { err = "wrong"; nWrong += 1 }
            }
            else if reallyHit && base > 0 && ratio < SOFT_RATIO { err = "soft"; nSoft += 1 }
            else if reallyHit && base > 0 && ratio > LOUD_RATIO { err = "loud"; nLoud += 1 }
            else { err = "ok"; nOk += 1 }

            var finalErr = err
            var finalDtMs = Int((dt * 1000.0).rounded())
            if err == "ok", let fix = timingFix[ci] {
                finalErr = fix.err
                finalDtMs = fix.dtMs
                if fix.err == "early" { nOk -= 1; nEarly += 1 }
                else if fix.err == "late" { nOk -= 1; nLate += 1 }
            }
            // 补判：弱抢拍音常被起音检测漏掉，但「预测时刻仍有该音的尾音 + 绝对偏差
            // 在 -0.14~-0.28s」足以区分抢拍与漏弹（漏弹时谱面时刻期望音基本不存在）。
            // 五场小蜜蜂真机录音：两处 GT 全中，干净/错音/漏弹/拖拍 0 误报。
            if !reallyHit && status[ci] == 0 && (finalErr == "ok" || finalErr == "soft")
                && dt < -0.16 && dt > -0.28 && ratio > 0.18
                && fundamentalRatioAt(pcm, predA[ci], cols[ci].pitches) > 50 {
                if finalErr == "soft" { nSoft -= 1 } else { nOk -= 1 }
                nEarly += 1
                finalErr = "early"
                finalDtMs = Int((dt * 1000.0).rounded())
            }

            results.append(NoteResult(
                pitchStatus: status[ci],
                beatStatus: status[ci] == 2 ? 2 : 0,
                col: ci,
                noteIdx: cols[ci].noteIdx,
                err: finalErr,
                dtMs: finalDtMs,
                rms: Int64(rmsA[ci]),
                rmsRatio: (ratio * 100.0).rounded() / 100.0,
                expP: expPA[ci],
                locP: locPA[ci],
                t: cols[ci].t,
                predT: predA[ci],
                foundT: foundA[ci],
                measure: cols[ci].measure,
                beat: cols[ci].beat
            ))
        }

        // 多弹挂到时间最近的列
        var extras: [[String: Any]] = []
        for to in extraTimes {
            var nearest = 0, bd = 1e18
            for ci in 0..<nCols {
                let d = abs(preds[ci] - to)      // 与预测时刻轴比较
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
            "extra": extraTimes.count, "soft": nSoft, "loud": nLoud,
            "early": nEarly, "late": nLate,
        ]
        return ScoreResult(notes: results, extras: extras, summary: sum)
    }

    /// 谱面时刻上「期望音基频能量 / 全谱中位」。漏弹时该比值接近 0，
    /// 抢拍时虽然起音早了，但预测时刻仍留有尾音，能量比通常上百倍。
    private static func fundamentalRatioAt(_ pcm: [Int16], _ t: Double, _ pitches: Set<Int>) -> Double {
        guard !pitches.isEmpty else { return 0 }
        var st = Int((t + DEFAULT_PRE) * Double(SR))
        var en = st + Int(DEFAULT_LEN * Double(SR))
        if st < 0 { st = 0 }
        if en > pcm.count { en = pcm.count }
        guard en - st >= 512 else { return 0 }
        var e = [Double](repeating: 0, count: MAX_MIDI - MIN_MIDI + 1)
        for m in MIN_MIDI...MAX_MIDI { e[m - MIN_MIDI] = goertzelHann(pcm, st, en, midiFreq(m)) }
        let med = median(e)
        if med <= 0 { return 0 }
        var best = 0.0
        for p in pitches where p >= MIN_MIDI && p <= MAX_MIDI {
            best = max(best, e[p - MIN_MIDI] / med)
        }
        return best
    }

    /// 抢拍二次判定：用「相对全曲中位偏移」代替绝对对齐时间。
    /// 返回被改写的列与错因。只判提前，不判拖拍（拖拍会被同音尾音抢走，宁可不报）。
    private static func timingOverrides(_ pcm: [Int16], _ cols: [Col], _ preds: [Double],
                                        _ status: [Int], onsetFloor: Double,
                                        env: [Double]) -> [Int: (err: String, dtMs: Int)] {
        // env 由调用方传入：原来这里又重算了一遍全曲包络（15s×16k 的整段扫描），纯浪费。
        let low = detectAllOnsets(env, absFloor: onsetFloor, fluxRatio: 0.04)
        guard low.count >= 2 else { return [:] }

        // 每个低阈值起音的「期望音基频能量 / 全谱中位」，用来挑出真正属于本列的起音。
        let len = Int(DEFAULT_LEN * Double(SR))
        let nPitch = MAX_MIDI - MIN_MIDI + 1
        // 只有「离某个待判列 ±0.40s 内」的起音才会被下面读到，其余整个音高谱纯属白算。
        // （结果与全算完全一致，因为未标记的 j 从不会被读取。）
        var need = [Bool](repeating: false, count: low.count)
        var needN = 0
        for ci in 0..<cols.count where status[ci] == 0 {
            for j in 0..<low.count where !need[j] {
                if abs(low[j] - preds[ci]) <= 0.40 { need[j] = true; needN += 1 }
            }
        }
        if needN == 0 { return [:] }
        // 各起音窗口互不相干，多核并行（老 iPad 双核约 2 倍，A12 以上 3~4 倍）。
        // 注意：并行里写的是裸指针而不是 Swift 数组——多个线程写同一数组的不同下标
        // 会踩 COW 与独占性检查，属于未定义行为。
        let needed = (0..<low.count).filter { need[$0] }
        let total = low.count * nPitch
        let ratioFlat = UnsafeMutablePointer<Double>.allocate(capacity: total)
        ratioFlat.initialize(repeating: 0, count: total)
        defer { ratioFlat.deinitialize(count: total); ratioFlat.deallocate() }
        let pcmRef = pcm
        let lowRef = low
        concurrentPerform(count: needed.count) { idx in
            let j = needed[idx]
            let o = lowRef[j]
            var st = Int((o + DEFAULT_PRE) * Double(SR))
            var en = st + len
            if st < 0 { st = 0 }
            if en > pcmRef.count { en = pcmRef.count }
            if en - st < 512 { return }
            let e = hannSpectrum(pcmRef, st, en)
            let med = median(e)
            if med <= 0 { return }
            let inv = 1.0 / max(med, 1e-9)
            for m in 0..<nPitch { ratioFlat[j * nPitch + m] = e[m] * inv }
        }

        var offsets = [Double?](repeating: nil, count: cols.count)
        for ci in 0..<cols.count where status[ci] == 0 {
            var bestD = 1e9
            var bestT = 0.0
            for j in 0..<low.count {
                let d = abs(low[j] - preds[ci])
                if d > 0.40 || d >= bestD { continue }
                var fit = 0.0
                for p in cols[ci].pitches where p >= MIN_MIDI && p <= MAX_MIDI {
                    fit = max(fit, ratioFlat[j * nPitch + p - MIN_MIDI])
                }
                if fit > 60 { bestD = d; bestT = low[j] }
            }
            if bestD < 1e9 { offsets[ci] = bestT - preds[ci] }
        }
        let vals = offsets.compactMap { $0 }
        guard vals.count >= 4 else { return [:] }
        let center = median(vals)
        var out: [Int: (err: String, dtMs: Int)] = [:]
        for ci in 0..<cols.count {
            guard let o = offsets[ci] else { continue }
            let adj = o - center
            if adj < -0.16 && adj > -0.40 {
                out[ci] = (err: "early", dtMs: Int((adj * 1000.0).rounded()))
            }
        }
        return out
    }

    // MARK: - 内部算法

    private static func buildColumns(_ notes: [Note], ppq: Int, bpm: Float,
                                    numerator: Int = 4, denominator: Int = 4) -> [Col] {
        let secPerTick = 60.0 / (Double(ppq) * Double(bpm))
        // 一小节多少 tick、一拍多少 tick（拍单位 = 四分音符，6/8 拍会显示成 1.5 拍这种）
        let beatsPerMeasure = max(1, numerator)
        let beatTicks = Double(ppq) * 4.0 / Double(max(1, denominator))
        let ticksPerMeasure = beatTicks * Double(beatsPerMeasure)
        var map: [Int: Col] = [:]
        var maxCol = -1
        for (i, n) in notes.enumerated() {
            var c = map[n.column] ?? Col()
            let t = Double(n.startTick) * secPerTick
            if map[n.column] == nil {
                c.t = t
                c.noteIdx = i
                // 小节与拍位：优先用 MIDI 自带的小节号，小节内偏移按拍长换算
                let m = n.measure > 0 ? n.measure : 1
                c.measure = m
                let inMeasure = Double(n.startTick) - Double(m - 1) * ticksPerMeasure
                let b = inMeasure / beatTicks
                c.beat = (b * 4).rounded() / 4   // 精确到 1/4 拍
                if c.beat < 1 { c.beat = 1 }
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

    private static func detectAllOnsets(_ env: [Double], absFloor: Double,
                                        fluxRatio: Double = 0.10) -> [Double] {
        let n = env.count
        if n < 3 { return [] }
        var flux = [Double](repeating: 0, count: n)
        var mx = 0.0
        for k in 1..<n {
            let d = env[k] - env[k-1]
            flux[k] = d > 0 ? d : 0
            if flux[k] > mx { mx = flux[k] }
        }
        let fthr = max(mx * fluxRatio, 1.0)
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

        let allE = spectrum(pcm, st, enEnd)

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

        // ---- 半音级核对（先做，比下面的谐波加权判定更可信）----
        // `complex()` 是「基频 + 0.5×高八度 + 0.25×高十二度」的谐波加权，本意是补足低音区
        // 基频被削掉的情况，副作用是会把「E4」认成「F3 的 +12 半音」，于是
        //   ① 弹成旁边半音时，期望音的谐波加权能量仍然够高 → 判成 ok（实测漏检 +2 半音替换）；
        //   ② locP 报出来的「实际音」常是低 5~7 个半音的谐波影子。
        // 这里另外用 Hann 窗、只比基频、只扫期望音 ±3 半音，专门回答「是不是弹成了旁边的音」。
        let scan = semitoneScan(pcm, st, enEnd, c.pitches)
        if scan.best >= 0, !c.pitches.contains(scan.best) {
            let ref = max(scan.expE, 1e-9)
            if scan.bestE > ref * SEMITONE_WRONG_RATIO {
                dbg[1] = scan.best      // 实际音高以半音级结果为准，报告里说人话
                return 1
            }
        }

        // 半音级扫出来的「最强邻半音」比谐波加权那套准得多，报告里就用它当「实际音」
        if scan.best >= 0, scan.bestE > scan.expE * 2.0 { dbg[1] = scan.best }

        if bestExp >= bg * ACCEPT_BG { return 0 }
        // 期望音不够强时，原来无条件判「错音」。但 bg 只是全谱各半音能量的中位数（≈噪声地板），
        // 而最低音区（G2~A2，98~110Hz）在笔记本喇叭上基频常被削掉：实测 48 首干净演奏的 5 处
        // 「错音」全部落在 expP=43~45，最强成分反而是同时响着的旋律音。
        // 改为「必须有外来音明显压过期望音」才判错——弹了别的音时那个音本身能量很高，
        // 仍会被抓到；期望音弱而外来音也不强，只说明低音区基频缺失，应判「在场」。
        if bestLocalPitch >= 0 && bestLocal > bestExp * 1.5 && bestLocal >= bg * ACCEPT_BG {
            // 低音区还有一层物理限制：分析窗 0.12s、采样率 16kHz 时 Goertzel 频点间隔约
            // 8.3Hz，而 D2(73Hz) 的半音间隔只有 4.1Hz——相邻半音在频谱上根本分不开，
            // 期望音的泄漏必然点亮隔壁频点。实测 41 处「错音」里 29 处是 expP≤50 且
            // 竞争音只差 2~4 个半音，全属此类。低音区只对差距 ≥4 半音的外来音判错。
            if bestExpPitch < 50 && abs(bestLocalPitch - bestExpPitch) <= 3 { return 0 }
            return 1
        }
        return 0
    }

    private static func compAt(_ pcm: [Int16], _ onsets: [Double], _ j: Int,
                               _ pitches: Set<Int>, _ leakSet: Set<Int>) -> (Double, Double) {
        let oj = onsets[j]
        var st = Int((oj + DEFAULT_PRE) * Double(SR))
        var enEnd = st + Int(DEFAULT_LEN * Double(SR))
        if st < 0 { st = 0 }
        if enEnd > pcm.count { enEnd = pcm.count }
        let allE = spectrum(pcm, st, enEnd)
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

    /// 半音级音高核对：在期望音 ±3 半音内逐个比基频能量（Hann 窗、不做谐波加权）。
    /// - Returns: (最强的那个半音, 它的能量, 期望音里最大的能量)
    private static func semitoneScan(_ pcm: [Int16], _ st: Int, _ enEnd: Int,
                                     _ expected: Set<Int>) -> (best: Int, bestE: Double, expE: Double) {
        guard !expected.isEmpty, enEnd - st >= 512 else { return (-1, 0, 0) }
        var lo = MAX_MIDI, hi = MIN_MIDI
        for p in expected {
            if p < lo { lo = p }
            if p > hi { hi = p }
        }
        lo = max(MIN_MIDI, lo - 3)
        hi = min(MAX_MIDI, hi + 3)
        var best = -1, bestE = 0.0, expE = 0.0
        for m in lo...hi {
            let e = goertzelHann(pcm, st, enEnd, midiFreq(m))
            if expected.contains(m) {
                if e > expE { expE = e }
            } else if e > bestE {
                bestE = e; best = m
            }
        }
        return (best, bestE, expE)
    }

    /// Hann 窗版 Goertzel：矩形窗的旁瓣太宽（±1 个半音只衰减十几 dB），
    /// 会让「没弹的音」也有一截能量，半音级比较就分不出来。
    private static func goertzelHann(_ pcm: [Int16], _ start: Int, _ end: Int, _ freq: Double) -> Double {
        return pcm.withUnsafeBufferPointer { pp in
            guard let base = pp.baseAddress else { return 0 }
            return goertzelHannRaw(base, start, end, freq)
        }
    }

    /// 与 `goertzelHann` 逐位一致的指针版本（省掉每样本的数组边界检查，并可在并发里用）
    private static func goertzelHannRaw(_ base: UnsafePointer<Int16>,
                                        _ start: Int, _ end: Int, _ freq: Double) -> Double {
        let n = end - start
        if n <= 0 { return 0 }
        let k = Int(0.5 + Double(n) * freq / Double(SR))
        if k <= 0 || k >= n { return 0 }
        let w = 2.0 * Double.pi * Double(k) / Double(n)
        let coeff = 2.0 * cos(w)
        var sPrev = 0.0, sPrev2 = 0.0
        let denom = Double(max(1, n - 1))
        for i in 0..<n {
            let win = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / denom)
            let s = Double(base[start + i]) * win + coeff * sPrev - sPrev2
            sPrev2 = sPrev
            sPrev = s
        }
        let power = sPrev2 * sPrev2 + sPrev * sPrev - coeff * sPrev * sPrev2
        return power
    }

    /// 49 个音高的 Hann 基频功率谱（不做谐波加权），供抢拍二次判定的归一化用。
    private static func hannSpectrum(_ pcm: [Int16], _ st: Int, _ en: Int) -> [Double] {
        var e = [Double](repeating: 0, count: MAX_MIDI - MIN_MIDI + 1)
        pcm.withUnsafeBufferPointer { pp in
            guard let base = pp.baseAddress else { return }
            for m in MIN_MIDI...MAX_MIDI {
                e[m - MIN_MIDI] = goertzelHannRaw(base, st, en, midiFreq(m))
            }
        }
        return e
    }

    /// 简单的并行 for（不引入 GCD 依赖到热路径之外）
    private static func concurrentPerform(count: Int, _ body: @escaping (Int) -> Void) {
        if count <= 1 {
            for i in 0..<max(count, 0) { body(i) }
            return
        }
        DispatchQueue.concurrentPerform(iterations: count, execute: body)
    }


    private static func midiFreq(_ m: Int) -> Double {
        440.0 * pow(2.0, Double(m - 69) / 12.0)
    }

    /// 逐窗口 49 个音高的谐波加权功率谱（= 原 `complex()` 逐音高调用的结果，数值完全一致）。
    ///
    /// 原来 classify / compAt / semitoneScan 三处都要为同一个窗口跑 49 次 `complex()`，
    /// 而每次 `complex()` 内部又要 3 次 goertzel（基频 + 高八度 + 高十二度）——一次打分
    /// 光这里就是「列数 × 3 处 × 49 × 3 × 3520」次乘加，老 iPad（A7）上要数秒。
    ///
    /// 两个等价优化：
    ///  ① 谐波项复用：`complex(m)` 的 m+12 项正好是 m+12 自己的基频项，故先算一张
    ///     g[36...103] 的基频表，再折叠成 complex —— goertzel 调用次数 147 → 68。
    ///  ② 同一窗口重复调用直接取缓存（救援重判、compAt 多次探测同一列）。
    /// 结果与旧实现逐位一致（同函数同参数），只是不再重复算。
    private static let specCacheKey = "SXScoreSpecCache"

    private static func spectrum(_ pcm: [Int16], _ st: Int, _ enEnd: Int) -> [Double] {
        let td = Thread.current.threadDictionary
        let cache = (td[specCacheKey] as? NSMutableDictionary) ?? {
            let d = NSMutableDictionary()
            td[specCacheKey] = d
            return d
        }()
        let key = NSNumber(value: st &* 100_0003 &+ enEnd)
        if let hit = cache[key] as? [Double] { return hit }

        let gLo = MIN_MIDI
        let gHi = min(MAX_MIDI + 19, 127)
        var g = [Double](repeating: 0, count: gHi - gLo + 1)
        for p in gLo...gHi { g[p - gLo] = goertzel(pcm, st, enEnd, midiFreq(p)) }
        var out = [Double](repeating: 0, count: MAX_MIDI - MIN_MIDI + 1)
        for m in MIN_MIDI...MAX_MIDI {
            let e1 = g[m - gLo]
            let e2 = (m + 12 <= MAX_MIDI) ? g[m + 12 - gLo] : 0
            let e3 = (m + 19 <= MAX_MIDI) ? g[m + 19 - gLo] : 0
            out[m - MIN_MIDI] = e1 + 0.5 * e2 + 0.25 * e3
        }
        if cache.count > 256 { cache.removeAllObjects() }
        cache[key] = out
        return out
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

    /// 输入自动增益：按 99.5 分位电平归一化，解决"录得太轻 → 全部判漏"。
    private static func autoGain(_ x: [Int16]) -> [Int16] {
        if x.isEmpty { return x }
        var samples: [Int] = []
        samples.reserveCapacity(x.count / 4 + 1)
        var i = 0
        while i < x.count { samples.append(abs(Int(x[i]))); i += 4 }
        samples.sort()
        let p995 = samples[min(samples.count - 1, Int(Double(samples.count) * 0.995))]
        if p995 <= 0 { return x }
        let target = 0.50 * 32767.0
        var g = target / Double(p995)
        if g > 64.0 { g = 64.0 }
        if g < 1.05 { return x }
        var out = [Int16](repeating: 0, count: x.count)
        for k in 0..<x.count {
            let v = Double(x[k]) * g
            out[k] = Int16(max(-32768.0, min(32767.0, v)))
        }
        return out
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

// MARK: - 实时定位支持（给边录边识别的 RealtimeLocator 用）
//
// 这些接口只做「最小暴露」：复用打分器已经调好的列构造与音高识别，
// 保证「实时高亮的位置」和「事后打分的归属」是同一套口径，不会出现
// 练的时候光标在 A 处、打完分报告说 A 是错音这种矛盾。

extension ScoreAnalyzer {

    /// 一列（同一时刻按下的所有音）的最小信息
    struct LiveCol {
        let t: Double            // 曲谱时间（秒，已按 bpm 换算）
        let pitches: Set<Int>    // 本列期望音高（MIDI）
        let noteIdx: Int         // 本列第一个音在 notes 数组里的下标（供谱面高亮定位）
    }

    /// 与 analyze 内部完全相同的列构造
    static func liveColumns(notes: [Note], ppq: Int, bpm: Float) -> [LiveCol] {
        buildColumns(notes, ppq: ppq, bpm: bpm).map {
            LiveCol(t: $0.t, pitches: $0.pitches, noteIdx: $0.noteIdx)
        }
    }

    /// 取 pcm 中 [start, start+len) 一段的最强音高。
    /// 返回 (最可能 MIDI 音高, 该音高能量, 全谱能量中位)。能量中位用于判断「这段到底有没有声音」。
    static func liveStrongestPitch(_ pcm: [Int16], start: Int, len: Int) -> (pitch: Int, peak: Double, floor: Double) {
        var st = max(0, start)
        var en = min(pcm.count, start + len)
        if en - st < 512 { return (-1, 0, 0) }
        st = max(0, st)
        en = min(pcm.count, en)
        let allE = spectrum(pcm, st, en)
        var best = -1
        var peak = 0.0
        for m in MIN_MIDI...MAX_MIDI {
            let v = allE[m - MIN_MIDI]
            if v > peak { peak = v; best = m }
        }
        let sorted = allE.sorted()
        let floor = sorted[sorted.count / 2]
        return (best, peak, floor)
    }

    /// 一段 pcm 的起音时刻（秒，相对 pcm 起点）。absFloor 为能量绝对下限。
    static func liveOnsets(_ pcm: [Int16], absFloor: Double) -> [Double] {
        detectAllOnsets(energyEnvelope(pcm), absFloor: absFloor)
    }

    /// 一段 pcm 的均方能量
    static func liveRms(_ pcm: [Int16], start: Int, len: Int) -> Double {
        let st = max(0, start)
        let en = min(pcm.count, start + len)
        let n = en - st
        if n <= 0 { return 0 }
        var sq: Int64 = 0
        for i in st..<en {
            let v = Int64(pcm[i])
            sq += v * v
        }
        return Double(sq) / Double(n)
    }
}
