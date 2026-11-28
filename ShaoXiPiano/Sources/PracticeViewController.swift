import UIKit
import WebKit
import AVFoundation

/// 练琴页：OSMD 五线谱 + 录音 + 逐列评分 + 回听/标准答案
final class PracticeViewController: UIViewController, WKScriptMessageHandler {
    var song: Song!
    private var parsed: ParsedSong?
    private var web: WKWebView!
    private var recorder = AudioRecorder()
    private var recordBtn: UIButton!
    private var statusLv: UILabel!
    private var levelBar: UIProgressView!
    private var modeSeg: UISegmentedControl!
    private var speedSeg: UISegmentedControl!
    private var audioPlayer: AVAudioPlayer?
    private var scoreResult: ScoreResult?
    private var scoreTimer: Timer?
    private var scoreStartTime: Date?
    private var isScoring = false
    /// 实时定位：边录边判断弹到第几列，谱面黄色高亮
    private var locator: RealtimeLocator?
    private var liveCols: [ScoreAnalyzer.LiveCol] = []
    private var pendingIndexTries = 0
    /// 谱面预扫描到的音符框数量（0 = 扫描失败，黄色高亮不会生效）
    private var noteBoxCount = 0
    /// 实时高亮轨迹（诊断用，录音结束时落盘 Diag/ui_runs/<曲>/last_live.txt）
    private var liveLog: [String] = []
    /// 逐节点追踪（Diag/live_trace.txt，用来定位「高亮不生效」到底卡在哪一步）
    private var trace: [String] = []

    private var liveStart: Date?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = song.name
        view.backgroundColor = UIColor(white: 0.97, alpha: 1)
        edgesForExtendedLayout = []
        parsed = Catalog.shared.parse(song: song)

        setupScoreWeb()
        setupToolbar()
        setupBottom()
        setupLive()
        tr("vdl web=\(web != nil) parsed=\(parsed?.notes.count ?? -1) cols=\(liveCols.count)")
    }

    private func tr(_ s: String) {
        let t = String(format: "%.2f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 10000))
        trace.append(t + "\t" + s)
        Diag.write("live_trace.txt", trace.joined(separator: "\n") + "\n")
    }

    /// 构建实时定位器（列口径与事后打分完全一致）
    private func setupLive() {
        guard let ps = parsed, !ps.notes.isEmpty else { return }
        liveCols = ScoreAnalyzer.liveColumns(
            notes: ps.notes, ppq: ps.ppq, bpm: Float(AppSettings.shared.defaultBpm))
        guard !liveCols.isEmpty else { return }

        let loc = RealtimeLocator(columns: liveCols)
        loc.onMove = { [weak self] idx, matched in
            guard let self = self else { return }
            guard idx >= 0, idx < self.liveCols.count else { return }
            let noteIdx = self.liveCols[idx].noteIdx
            let colCount = self.liveCols.count
            let noteCount = self.parsed?.notes.count ?? 0
            // 黄色高亮：JS 侧会自行决定用列索引还是音符索引（两者可能都不等于光标步进数）
            self.web.evaluateJavaScript(
                "highlightLive(\(noteIdx),\(idx),\(colCount),\(noteCount))",
                completionHandler: nil)
            self.tr("move col=\(idx)/\(colCount) matched=\(matched) noteIdx=\(noteIdx)")
            if self.recorder.isRecording {
                self.statusLv.text = matched
                    ? "弹到第 \(idx + 1)/\(colCount) 列"
                    : "跟随到第 \(idx + 1)/\(colCount) 列（未对上音高）"
            }
        }
        locator = loc
    }

    private func setupScoreWeb() {
        let cfg = WKWebViewConfiguration()
        let cc = WKUserContentController()
        cc.add(self, name: "iosBridge")
        cfg.userContentController = cc
        web = WKWebView(frame: .zero, configuration: cfg)
        web.translatesAutoresizingMaskIntoConstraints = false
        web.backgroundColor = .white
        view.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -150),
        ])
        loadScore()
    }

    private func loadScore() {
        // 优先真实 MusicXML（保留原始节奏/小节），缺失才用 MIDI 拼兜底谱
        let xml: String
        if let real = ScoreXml.load(for: song) {
            xml = real
        } else if let ps = parsed {
            xml = ScoreXml.fallback(from: ps)
        } else {
            xml = ScoreXml.empty()
        }
        let noteN = parsed?.notes.count ?? 0
        // 自包含 HTML（osmd 已内联），baseURL 传 nil 也能正常跑
        let html = ScoreHtml.build(xml: xml, noteCount: noteN)
        web.loadHTMLString(html, baseURL: nil)
    }

    private func setupToolbar() {
        modeSeg = UISegmentedControl(items: ["识谱", "乐句", "全曲"])
        modeSeg.selectedSegmentIndex = AppSettings.shared.mode
        modeSeg.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        speedSeg = UISegmentedControl(items: ["0.7×", "1.0×", "1.3×"])
        speedSeg.selectedSegmentIndex = 1

        let stack = UIStackView(arrangedSubviews: [modeSeg, speedSeg])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 8
        stack.distribution = .fillEqually
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
        ])
    }

    private func setupBottom() {
        recordBtn = UIButton(type: .system)
        recordBtn.setTitle("● 开始练琴", for: .normal)
        recordBtn.titleLabel?.font = .boldSystemFont(ofSize: 18)
        recordBtn.backgroundColor = UIColor(red: 0.85, green: 0.30, blue: 0.25, alpha: 1)
        recordBtn.setTitleColor(.white, for: .normal)
        recordBtn.layer.cornerRadius = 8
        recordBtn.addTarget(self, action: #selector(toggleRecord), for: .touchUpInside)

        let listenBtn = smallButton("回听", #selector(playRecording))
        let stdBtn = smallButton("标准", #selector(playStandard))
        let row = UIStackView(arrangedSubviews: [listenBtn, stdBtn])
        row.axis = .horizontal
        row.spacing = 8
        row.distribution = .fillEqually

        statusLv = UILabel()
        statusLv.text = "点「开始练琴」，弹完后自动打分"
        statusLv.font = .systemFont(ofSize: 13)
        statusLv.textColor = .darkGray
        statusLv.textAlignment = .center

        levelBar = UIProgressView(progressViewStyle: .default)
        levelBar.progress = 0

        let vstack = UIStackView(arrangedSubviews: [recordBtn, row, statusLv, levelBar])
        vstack.translatesAutoresizingMaskIntoConstraints = false
        vstack.axis = .vertical
        vstack.spacing = 6
        view.addSubview(vstack)
        NSLayoutConstraint.activate([
            vstack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            vstack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            vstack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])
    }

    private func smallButton(_ title: String, _ sel: Selector) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 15)
        b.backgroundColor = UIColor(white: 0.88, alpha: 1)
        b.layer.cornerRadius = 6
        b.addTarget(self, action: sel, for: .touchUpInside)
        return b
    }

    @objc private func modeChanged() {
        AppSettings.shared.mode = modeSeg.selectedSegmentIndex
        let z = [2.2, 1.5, 1.0][modeSeg.selectedSegmentIndex]
        web.evaluateJavaScript("setZoom(\(z))", completionHandler: nil)
    }

    @objc private func toggleRecord() {
        if recorder.isRecording {
            finishRecord()
        } else {
            do {
                try recorder.start()
                recordBtn.setTitle("■ 完成并打分", for: .normal)
                statusLv.text = "正在听你弹…（谱面黄色区域跟着你走）"
                recorder.onLevel = { [weak self] lv in
                    DispatchQueue.main.async { self?.levelBar.progress = lv }
                }
                // 实时定位：每块 PCM 都交给定位器（音频线程 → 定位器内部串行队列）
                locator?.reset()
                liveLog.removeAll()
                liveStart = Date()
                tr("record start boxes=\(noteBoxCount)")
                recorder.onChunk = { [weak self] chunk, offset in
                    self?.locator?.feed(chunk, offset: offset)
                }
                // 录音期间隐藏 OSMD 自带绿色光标，避免与黄色高亮重复指示
                web.evaluateJavaScript("hideCursor();clearLive();clearMarks();resetCursor()",
                                       completionHandler: nil)
            } catch {
                statusLv.text = "录音启动失败：\(error.localizedDescription)"
            }
        }
    }

    private func finishRecord() {
        recorder.onChunk = nil
        let pcm = recorder.stop()
        recordBtn.setTitle("● 开始练琴", for: .normal)
        levelBar.progress = 0
        web.evaluateJavaScript("clearLive();showCursor()", completionHandler: nil)
        // 实时高亮轨迹落盘（与 last_score.json 同目录，便于一次拉取核对）
        do {
            let runDir = Diag.dir.appendingPathComponent("ui_runs")
                .appendingPathComponent(song.id)
            try? FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
            var txt = "# boxes=\(noteBoxCount) cols=\(liveCols.count) live=\(liveLog.count)\n"
            txt += "# 时间\t音符索引\tbbox左上\t宽x高\t预扫描长度\n"
            txt += liveLog.joined(separator: "\n")
            if !liveLog.isEmpty { txt += "\n" }
            let url = runDir.appendingPathComponent("last_live.txt")
            do {
                try txt.data(using: .utf8)?.write(to: url, options: .atomic)
                tr("write live ok \(txt.count) bytes")
            } catch {
                tr("write live FAIL \(error.localizedDescription)")
            }
        }
        liveStart = nil
        tr("finish pcm=\(pcm.count) live=\(liveLog.count) boxes=\(noteBoxCount)")
        guard let ps = parsed, pcm.count >= 16000 else {
            statusLv.text = "录音太短，请重试"
            return
        }
        statusLv.text = "正在打分…"
        // 打分放后台线程，避免卡 UI（iPad Air 1 A7 需数秒）
        DispatchQueue.global(qos: .userInitiated).async {
            let result = ScoreAnalyzer.analyze(
                notes: ps.notes, ppq: ps.ppq,
                bpm: Float(AppSettings.shared.defaultBpm), pcm: pcm,
                numerator: ps.numerator, denominator: ps.denominator)
            DispatchQueue.main.async {
                guard let r = result else {
                    self.statusLv.text = "打分失败，请重试"
                    return
                }
                self.scoreResult = r
                let rec = ScoreStore.shared.add(songId: self.song.id, songName: self.song.name, result: r)
                let sum = r.summary
                let ok = sum["ok"] as? Int ?? 0
                let tot = sum["total"] as? Int ?? 0
                let wr = sum["wrong"] as? Int ?? 0
                let ms = sum["miss"] as? Int ?? 0
                let ex = sum["extra"] as? Int ?? 0
                self.statusLv.text = "命中 \(ok)/\(tot)　错音 \(wr)　漏音 \(ms)　多弹 \(ex)"
                // 诊断物料落盘（Documents/Diag/），便于导出复核
                Diag.dump(song: self.song, parsed: ps, bpm: AppSettings.shared.defaultBpm,
                          pcm: pcm, result: r)
                // 五线谱红标（留档，返回本页仍可见）
                self.markErrors(r)
                // 录音落盘，供报告页「回听」
                let wav = self.wavURL(from: pcm)
                // 跳报告页（两位小数 + 分项 + 回听/标准/回看）
                let rv = ReportViewController()
                rv.record = rec
                rv.recordingURL = wav
                self.navigationController?.pushViewController(rv, animated: true)
            }
        }
    }

    private func markErrors(_ r: ScoreResult) {
        let payload = ScoreMarkPayload.build(result: r, extras: r.extras)
        guard !payload.list.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: payload.list, options: []),
              let s = String(data: data, encoding: .utf8) else { return }
        // 注意函数名必须是 score.html 里的 markErrors（历史上误写成 drawMarks，
        // WKWebView 对未定义函数不报错、静默失败，红标一次都没画出来过）
        web.evaluateJavaScript("markErrors(\(s),\(payload.colCount))") { _, err in
            if let e = err { self.tr("markErrors JS err \(e.localizedDescription)") }
        }
    }

    @objc private func playRecording() {
        // 录音回听：把 PCM 包装成 wav 播放
        let pcm = recorder.stop()
        guard !pcm.isEmpty else { statusLv.text = "还没有录音"; return }
        if let url = wavURL(from: pcm) {
            play(url: url)
            statusLv.text = "回听你的演奏"
        }
    }

    @objc private func playStandard() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PianoSongs")
        let base = (song.file as NSString).deletingPathExtension
        let candidates = [docs.appendingPathComponent(base + "_std.wav"),
                          Bundle.main.url(forResource: base + "_std", withExtension: "wav", subdirectory: "Songs")]
        guard let url = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            statusLv.text = "未找到标准答案音频"
            return
        }
        play(url: url)
        statusLv.text = "播放标准答案"
    }

    private func play(url: URL) {
        audioPlayer?.stop()
        audioPlayer = try? AVAudioPlayer(contentsOf: url)
        audioPlayer?.play()
    }

    private func wavURL(from pcm: [Int16]) -> URL? {
        let sr: Int32 = 16000
        var data = Data()
        let n = pcm.count * 2
        func appendStr(_ s: String) { data.append(s.data(using: .ascii)!) }
        func append32(_ v: UInt32) { var x = v.littleEndian; data.append(withUnsafeBytes(of: &x) { Data($0) }) }
        func append16(_ v: UInt16) { var x = v.littleEndian; data.append(withUnsafeBytes(of: &x) { Data($0) }) }
        appendStr("RIFF"); append32(UInt32(36 + n)); appendStr("WAVE")
        appendStr("fmt "); append32(16); append16(1); append16(1)
        append32(UInt32(sr)); append32(UInt32(sr) * 2); append16(2); append16(16)
        appendStr("data"); append32(UInt32(n))
        for s in pcm { var x = s.littleEndian; data.append(withUnsafeBytes(of: &x) { Data($0) }) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("last_take.wav")
        try? data.write(to: url)
        return url
    }

    // MARK: WKScriptMessageHandler
    //
    // H5 侧通过 ScoreHtml 注入的垫片统一回传 ["类型", 参数...]：
    //   ["ready", n]                              谱面渲染完成
    //   ["live", noteIdx, x, y, w, h, boxCount]  黄色高亮实际画出的位置（诊断用）
    //   ["err", msg]                              页面报错
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let arr = message.body as? [Any], let kind = arr.first as? String else { return }

        switch kind {
        case "marks":
            // [marks, drawn, total, boxes, colCount, offTable]
            let drawn = (arr.count > 1 ? (arr[1] as? NSNumber)?.intValue : nil) ?? -1
            let total = (arr.count > 2 ? (arr[2] as? NSNumber)?.intValue : nil) ?? -1
            let boxes = (arr.count > 3 ? (arr[3] as? NSNumber)?.intValue : nil) ?? -1
            let cc = (arr.count > 4 ? (arr[4] as? NSNumber)?.intValue : nil) ?? -1
            let off = (arr.count > 5 ? (arr[5] as? NSNumber)?.intValue : nil) ?? -1
            tr("marks drawn=\(drawn)/\(total) boxes=\(boxes) cols=\(cc) offTable=\(off)")
            return
        case "ready":
            // 等 fitView 的 setTimeout 链跑完再扫描，否则 bbox 可能还没定
            tr("onReady arg=\(arr.count > 1 ? String(describing: arr[1]) : "-")")
            scheduleIndexBoxes(after: 1.0)

        case "live":
            guard arr.count >= 6 else { return }
            let idx = (arr[1] as? NSNumber)?.intValue ?? -1
            let x = (arr[2] as? NSNumber)?.intValue ?? -1
            let y = (arr[3] as? NSNumber)?.intValue ?? -1
            let bw = (arr[4] as? NSNumber)?.intValue ?? -1
            let bh = (arr[5] as? NSNumber)?.intValue ?? -1
            let total = arr.count > 6 ? ((arr[6] as? NSNumber)?.intValue ?? -1) : -1
            let t = liveStart.map { Date().timeIntervalSince($0) } ?? 0
            liveLog.append(String(format: "%.2f\t%d\t%d,%d\t%d x %d\tboxes=%d",
                                  t, idx, x, y, bw, bh, total))

        case "err":
            if arr.count >= 2, let s = arr[1] as? String, !s.isEmpty {
                statusLv.text = "谱面提示：\(s)"
            }

        default:
            break
        }
    }

    /// 预扫描每个音符的 bbox 供黄色高亮使用。
    /// 若页面还没准备好（返回 0），退避重试几次——iPad Air 1 上 render 比 onReady 略慢。
    private func scheduleIndexBoxes(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }
            // 期望至少拿到「列数的 80%」：OSMD 光标按时间位置步进，和弦算一步，
            // 所以长度应接近列数。拿不够说明这一轮扫描半途中止，值得再试。
            let want = max(4, Int(Double(self.liveCols.count) * 0.8))
            self.web.evaluateJavaScript("indexNoteBoxes()") { res, _ in
                let n = (res as? NSNumber)?.intValue ?? 0
                self.tr("indexNoteBoxes -> \(n) (want>=\(want) try \(self.pendingIndexTries))")
                if self.pendingIndexTries == 0 {
                    // 把 JS 侧的扫描诊断（走了哪条取坐标的路、多少空位）记下来，
                    // 免得每次「高亮不出现」都要靠猜
                    self.web.evaluateJavaScript("JSON.stringify(idxDiag)") { d, _ in
                        self.tr("idxDiag \(d as? String ?? "-")")
                    }
                }
                if n > self.noteBoxCount { self.noteBoxCount = n }
                if n >= want {
                    self.pendingIndexTries = 0
                    return
                }
                self.pendingIndexTries += 1
                if self.pendingIndexTries <= 10 {
                    self.scheduleIndexBoxes(after: 0.8)
                }
            }
        }
    }
}
