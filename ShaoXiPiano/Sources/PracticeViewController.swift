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

    override func viewDidLoad() {
        super.viewDidLoad()
        title = song.name
        view.backgroundColor = UIColor(white: 0.97, alpha: 1)
        edgesForExtendedLayout = []
        parsed = Catalog.shared.parse(song: song)

        setupScoreWeb()
        setupToolbar()
        setupBottom()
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
                statusLv.text = "正在听你弹…"
                recorder.onLevel = { [weak self] lv in
                    DispatchQueue.main.async { self?.levelBar.progress = lv }
                }
            } catch {
                statusLv.text = "录音启动失败：\(error.localizedDescription)"
            }
        }
    }

    private func finishRecord() {
        let pcm = recorder.stop()
        recordBtn.setTitle("● 开始练琴", for: .normal)
        levelBar.progress = 0
        guard let ps = parsed, pcm.count >= 16000 else {
            statusLv.text = "录音太短，请重试"
            return
        }
        statusLv.text = "正在打分…"
        // 打分放后台线程，避免卡 UI（iPad Air 1 A7 需数秒）
        DispatchQueue.global(qos: .userInitiated).async {
            let result = ScoreAnalyzer.analyze(
                notes: ps.notes, ppq: ps.ppq,
                bpm: Float(AppSettings.shared.defaultBpm), pcm: pcm)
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
        let bad = r.notes.filter { $0.err != "ok" }.map { ["idx": $0.noteIdx, "err": $0.err] as [String: Any] }
        guard let data = try? JSONSerialization.data(withJSONObject: bad, options: []),
              let s = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("drawMarks(\(s))", completionHandler: nil)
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
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        // 接收 H5 就绪/错误通知，可扩展
    }
}
